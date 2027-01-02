import AppKit
import Network
import Carbon.HIToolbox
import ServiceManagement

struct RemoteApp: Codable { let id: String, name: String }

/// What reader.rs says, one of these at a time.
struct HelperMessage: Codable {
    var ready: Bool?, a11y: Bool?
    var menu: UInt64?, sub: Int?, items: [MenuEntry]?, ms: Double?
    var dialog: UInt64?, form: [Field]?, title: String?
    var alert: Int?, pid: Int?, gone: Int?
    var icon: String?, name: String?, png: String?
    var apps: [RemoteApp]?
    var failed: Int?
    var preview: UInt64?, small: String?
    var note: Note?
    var drag: DragSaid?, dragged: Dragged?
    var qt: [Int]?
    var open: Opening?
    var found: Int?, files: [Found]?
    var burger: UInt64?, bar: BurgerBar?
    struct Found: Codable { let path: String, dir: Bool }
}

final class Controller: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    let link = Link()
    /// Tuxlight itself: menu bar item, system dialogs, and a Mac app per program of the PC (unless --one).
    let isMain = onlyApp == nil
    let separate = onlyApp == nil && !quiet && !CommandLine.arguments.contains("--one")
    private(set) var windows: [RemoteWindow] = []
    /// Pixels in a point on the PC's screen, and the list it sent, in pixels.
    private var density = 1.0, raw: [RemoteWindow] = []
    private var mirrors: [UInt32: Mirror] = [:]
    private var desktop: Desktop?
    private var streams: [UInt32: RemoteView] = [:]   // who gets what, also read by the reader thread
    private let lock = NSLock()
    private var nextSid: UInt32 = 1
    /// The windows of the PC at the last list, and what they were: a window may get its program or come out of the Dock later.
    private var known: [UInt64: String] = [:], reopen = Set<UInt64>(), detached = Set<UInt64>()
    private var back = Set<UInt64>()   // windows from before the connection was lost, to be filmed again
    private var clock: (offset: Double, rtt: Double)?
    private var status: NSStatusItem?
    private var connected = false, locked = false, extensionLoaded = true, greeted = false, listed = false, retry = 0.5
    private var reads = false, ready = false   // the PC can describe its menus and dialogs; it answers questions
    private var programs: [RemoteApp] = [] { didSet { catalog.programs = programs } }
    let catalog = Catalog()
    private lazy var launcher = Launcher(catalog)
    private let sound = SoundPlayer()
    private let defaults = UserDefaults.standard
    private(set) lazy var clipboard = Clipboard(link)
    /// Tuxlight itself also brings the files, the notifications, and takes the microphone there.
    private(set) lazy var files = Files()
    private(set) lazy var microphone = Microphone(link)
    let notes = Notes()
    private(set) lazy var openers = Openers(self)
    private var alone: Bool { separate && inputFile == nil }   // tests take none of the user's own
    private func here(_ test: String) -> Bool { isMain && (alone || option(test) != nil) }
    private var filesHere: Bool { here("--share") }
    private var microphoneHere: Bool { here("--microphone") }
    private var notesHere: Bool { here("--notes") }
    private var openersHere: Bool { here("--openers") }
    private var clipboardHere: Bool { isMain && (option("--pasteboard") != nil || separate && inputFile == nil) }   // tests stay away from the real one
    private(set) var mode = Mode.windows { didSet { catalog.mode = mode } }
    var isConnected: Bool { connected && !link.away }
    /// Ready for an action of Spotlight: the PC has said what it has.
    var answers: Bool { isConnected && ready && listed && !programs.isEmpty }
    /// Started for such an action: the launcher does not open by itself.
    func unseen() { greeted = true }
    private var finds: [Int: CheckedContinuation<[String], Never>] = [:], asks = 0
    /// Files of the PC by name, or the last ones used there: paths from its home folder, with / after a folder.
    @MainActor func find(_ text: String) async -> [String] {
        asks += 1; let k = asks
        return await withCheckedContinuation { c in
            finds[k] = c; link.tell(["find": text, "key": k])
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [self] in finds.removeValue(forKey: k)?.resume(returning: []) }
        }
    }
    /// To the PC and back, in milliseconds.
    var delay: Double? { connected ? (link.state?.rtt ?? clock?.rtt).map { $0 / 1000 } : nil }
    private var awake: NSObjectProtocol?, told: DispatchSourceSignal?

    func mirror(_ id: UInt64) -> Mirror? { id == 0 ? nil : mirrors.values.first { $0.info.id == id } }

    /// Milliseconds since the PC captured something, using the best clock offset seen so far.
    func age(_ captured: UInt64) -> Double? {
        guard let clock else { return nil }
        return (Double(nowMicros()) + clock.offset - Double(captured)) / 1000
    }

    /// A moment of the PC's clock on ours.
    func here(_ t: UInt64) -> UInt64 { UInt64(max(0, Double(t) - (clock?.offset ?? 0))) }

    // MARK: Life

    func applicationDidFinishLaunching(_ n: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        // No App Nap: a question asked by the PC must not wait because our windows are covered.
        awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "windows of \(host)")
        // Started by macOS when the session opens: nobody asked to see anything.
        greeted = CommandLine.arguments.contains("--background") || NSAppleEventManager.shared().currentAppleEvent?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        // Asked to stop by an update or by the system: leave as with Quit, without files half written or a dead disk in the Finder.
        signal(SIGTERM, SIG_IGN); told = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main); told!.setEventHandler { NSApp.terminate(nil) }; told!.resume()
        buildMenus()
        link.onMessage = { [unowned self] in receive($0, $1, $2) }
        link.onClose = { [unowned self] in disconnected() }; link.onAway = { [unowned self] in away($0) }
        // AppKit swallows key-up events while Cmd is held; a monitor still sees them.
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [unowned self] e in keyboard(e) ? nil : e }
        every(1) { [unowned self] in link.send("P") { $0.put(nowMicros()) }; sound.tick(); writeStats(); icons(); mirrors.values.forEach { $0.look() }; desktop?.look(); prove() }
        watchNetwork()
        if inputFile != nil { every(0.1) { [unowned self] in replay() } }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        if isMain {
            if separate || here("--actions") { Actions.app = self }
            if separate { Link.holdMaster(); Link.holdRelay(); Bundles.work.async { Bundles.refresh() }; startLauncher(); startModes(); watchFront() }
            if clipboardHere { every(0.2) { [unowned self] in clipboard.look() } }
            if openersHere { files.onReady = { [unowned self] in openers.ready = $0 }; if inputFile != nil { openers.ready = true } }
            if alone { NSApp.servicesProvider = openers }
            if alone { notes.start(); notes.onOpen = { [unowned self] in open(from: $0, site: $1) } }
            if alone { Task { @MainActor in await Setup.follow(); connect(after: 40) } } else { connect(after: separate ? 40 : 0) }
        } else {
            if isDesktop {
                desktop = Desktop(app: self); desktop!.show()
                Mode.heard { [unowned self] in if $0 == .windows { byUs = true; NSApp.terminate(nil) } else { mode = $0; buildMenus() } }
                if Mode.current == .windows { Mode.change(.desktop) } else { mode = Mode.current; buildMenus() }
            } else { Mode.heard { if $0 != .windows { NSApp.terminate(nil) } }; if !behind { expect() } }   // back as an icon, or not at all
            DistributedNotificationCenter.default().addObserver(forName: Bundles.openWindow, object: nil, queue: .main) { [unowned self] n in
                guard let s = n.object as? String, let id = UInt64(s), let w = windows.first(where: { $0.id == id }), w.appId == onlyApp else { return }
                solicited = ProcessInfo.processInfo.systemUptime; detached.remove(id); open(w)
            }
            // Tuxlight holds the connection of all these apps.
            if quiet { return connect(after: 5) }
            if NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).isEmpty, let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
                let c = NSWorkspace.OpenConfiguration(); c.activates = false; c.arguments = ["--background"]
                NSWorkspace.shared.openApplication(at: u, configuration: c)
            }
            connect(after: 40)
        }
    }
    private func every(_ s: Double, _ f: @escaping () -> Void) { RunLoop.main.add(Timer(timeInterval: s, repeats: true) { _ in f() }, forMode: .common) }

    /// Waits a little for the shared connection, then goes on without it.
    private func connect(after tries: Int) {
        if tries > 0, !FileManager.default.fileExists(atPath: Link.socket) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [self] in connect(after: tries - 1) } } else { link.connect() }
    }
    func applicationWillTerminate(_ n: Notification) { releaseKeys(); if isDesktop, !byUs { Mode.change(.windows) }; if filesHere { files.stop() }; link.stop(); if separate { Link.dropMaster() } }
    /// Before the PC side goes away: nothing here uses it any more, and nothing comes back.
    func quiesce() { files.stop(); again?.cancel(); link.onClose = nil; link.stop(); Link.dropMaster(); for id in Bundles.programs() + [desktopId] { Bundles.running(id)?.terminate() } }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
    func applicationDidResignActive(_ n: Notification) { releaseKeys() }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if let desktop { desktop.window_.deminiaturize(nil); desktop.show(); return false }
        solicited = ProcessInfo.processInfo.systemUptime
        if hasVisibleWindows, waiting == nil { return true }
        if let onlyApp {
            if mirrors.values.contains(where: { $0.isTop && $0.window_.isMiniaturized }) { return true }   // macOS brings one back
            let hidden = mirrors.values.filter { $0.isTop && !$0.window_.isVisible }
            if !hidden.isEmpty { hidden.forEach(bringOut) }
            else { detached = []; let mine = windows.filter { belongs($0) }; expect(); if connected { if mine.isEmpty { launchHere() } else { mine.forEach(open) } } }
        } else if separate { launcher.show() }
        return true
    }
    // MARK: Launcher and previews

    private func startLauncher() {
        launcher.onOpen = { [unowned self] in open($0) }
        launcher.onLaunch = { [unowned self] a, new in if new, mode != .windows || Bundles.running(a.id) != nil { link.tell(["launch": a.id]); if mode != .windows { showDesktop() } } else { openApp(a.id, window: nil) } }
        catalog.onMode = { [unowned self] in launcher.hide(); choose($0) }
        catalog.onChoose = { [unowned self] in choose($0, $1) }
        launcher.onShow = { [unowned self] in previews(); showChosen() }
        HotKey.start { [unowned self] in launcher.toggle() }
        every(3) { [unowned self] in if launcher.visible { previews() } }
        let all = (try? FileManager.default.contentsOfDirectory(at: Controller.icons, includingPropertiesForKeys: nil)) ?? []
        for u in all { if let i = NSImage(contentsOf: u) { catalog.icons[u.deletingPathExtension().lastPathComponent] = i } }
        publish()
    }

    // MARK: Windows, desktop, or both

    private var byUs = false, before: [String] = [], moved = 0.0
    private func startModes() {
        mode = Mode.current; shared.set(mode.rawValue, forKey: "mode"); if mode == .windows { Stub.windows = [:] }
        Mode.heard { [unowned self] in enter($0) }
        Signal.bring.hear { [unowned self] s in
            let a = s.split(separator: " ").map(String.init)
            if let id = a.last.flatMap(UInt64.init), a.count > 1 { bring(id) } else { bring(program: s) }
        }
        Signal.choose.hear { [unowned self] s in choose(String(s.dropFirst(2)), s.hasPrefix("1")) }
        Signal.close.hear { [unowned self] s in for w in windows where w.appId == s && !w.popup && w.dialog != true { link.send("Q") { $0.put(w.id) } } }
        // Closing the desktop is leaving that mode.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [unowned self] n in
            guard (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == Bundles.identifier(desktopId) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in desktopClosed() }   // macOS still counts it for a moment
        }
    }
    private func desktopClosed() { if mode != .windows, Bundles.running(desktopId) == nil { before = []; Mode.change(.windows) } }
    @objc private func chooseMode(_ i: NSMenuItem) { if let m = (i.representedObject as? String).flatMap(Mode.init) { choose(m) } }
    func choose(_ m: Mode) { if m != mode { Mode.change(m) } else if m != .windows, separate { showDesktop() } }

    private func enter(_ m: Mode) {
        guard m != mode else { return }
        let old = mode; mode = m; moved = ProcessInfo.processInfo.systemUptime
        log("mode: \(m.name)")
        askScreen(); if openersHere { openers.tell() }
        link.send("N") { $0.put(UInt8(m == .windows ? 1 : 0)) }   // on its desktop, the PC keeps its own title bars
        if m == .windows { system?.dismiss(); system = nil; systemForm = nil; Stub.windows = [:] }
        if old == .windows { before = Bundles.programs(); for x in Array(mirrors.values) { close(x) }; system?.dismiss(); system = nil; systemForm = nil }
        // The apps of the previous mode leave by themselves; the same ones may have to come back for the new one.
        if m == .windows { let again = before; before = []; whenGone { [self] in again.forEach { openApp($0, window: nil) } } } else { showDesktop() }
        publish()
    }
    private func whenGone(_ tries: Int = 40, _ then: @escaping () -> Void) {
        if tries == 0 || !Bundles.anyRunning { return then() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [self] in whenGone(tries - 1, then) }
    }
    private func showDesktop() {
        do {
            let u = try Bundles.existing(desktopId).flatMap { Bundles.fresh($0) || Bundles.running(desktopId) != nil ? $0 : nil } ?? Bundles.make(desktopId, name: loc("\(host) Desktop"), icon: nil)
            Bundles.open(u, appId: desktopId, window: nil)
        } catch { log("desktop: \(error)") }
    }
    private func bring(_ id: UInt64) { link.send("F") { $0.put(id) } }
    /// Its last used window, or the program is started.
    private func bring(program: String) {
        if let w = tops.filter({ $0.appId == program }).max(by: { (used[$0.id] ?? 0, $1.id) < (used[$1.id] ?? 0, $0.id) }) { bring(w.id) } else { link.tell(["launch": program]) }
    }
    /// Mixed mode: one icon in the Dock per program that has a window on the PC.
    private var gone: [String: Int] = [:]
    private func icons() {
        if separate, ProcessInfo.processInfo.systemUptime - moved > 10 { desktopClosed() }   // it never came, or left unseen
        guard separate, mode == .both, connected, listed, Bundles.running(desktopId) != nil else { return }
        let open = Dictionary(grouping: tops.filter { !$0.appId.hasPrefix("window:") }, by: \.appId), now = open.mapValues { $0.map { ["\($0.id)", $0.shortTitle] } }
        if Stub.windows != now { Stub.windows = now }
        let there = Set(Bundles.programs())
        for a in there { gone[a] = open[a] == nil ? gone[a, default: 0] + 1 : 0; if gone[a]! > 2 { Signal.leave.send(a) } }   // some programs change windows as they start
        guard ProcessInfo.processInfo.systemUptime - moved > 1.5 else { return }   // the apps of the previous mode are leaving
        for a in open.keys where !there.contains(a) && pending[a] == nil { openApp(a, window: nil, .silent) }
    }

    private var used: [UInt64: Int] = [:], turn = 0, focused: UInt64 = 0, asked = Set<String>()
    private var tops: [RemoteWindow] { windows.filter { !$0.popup && $0.parent == 0 && $0.dialog != true }.sorted { ($0.app, $0.title, $0.id) < ($1.app, $1.title, $1.id) } }
    /// Why there is no window to show.
    var trouble: String? {
        locked ? loc("\(host) is locked: the windows come back when it is unlocked") : !isConnected ? loc("Connecting to \(host)…") : !extensionLoaded ? loc("The GNOME extension is not running on \(host): log out and back in there") : nil
    }
    private func publish() {
        guard separate || Actions.app === self else { return }
        // Last used first. The PC does not say it, so it is known from the moment we are connected.
        for w in windows where w.focus && !w.popup && w.dialog != true && w.id != focused { focused = w.id; turn += 1; used[w.parent == 0 ? w.id : w.parent] = turn }
        let t = tops.enumerated().sorted { (used[$0.1.id] ?? 0, -$0.0) > (used[$1.1.id] ?? 0, -$1.0) }.map(\.1)
        if catalog.windows != t { catalog.windows = t }
        askIcons(t.map(\.appId).filter { !$0.hasPrefix("window:") })
        if catalog.status != trouble { catalog.status = trouble }
        let ids = Set(t.map(\.id))
        if catalog.previews.keys.contains(where: { !ids.contains($0) }) { catalog.previews = catalog.previews.filter { ids.contains($0.key) } }
    }
    /// Asks what the windows look like now; pictures arrive one by one.
    private func previews() { if connected, extensionLoaded, !tops.isEmpty { link.tell(["preview": tops.map(\.id), "width": 480]) } }

    /// Small pictures of the programs, kept from one time to the next and asked again after a week.
    private static let icons = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Caches/Tuxlight/icons-\(host)")
    func askIcons(_ ids: [String]) {
        guard ready else { return }   // the PC's reader is not there yet; asked again as soon as it is
        try? FileManager.default.createDirectory(at: Controller.icons, withIntermediateDirectories: true)
        let old = Set(ids).filter { !$0.contains("/") && asked.insert($0).inserted }.filter { id in
            let d = (try? FileManager.default.attributesOfItem(atPath: Controller.icons.appendingPathComponent(id + ".png").path))?[.modificationDate] as? Date
            return d == nil || d!.timeIntervalSinceNow < -7 * 86400
        }
        if !old.isEmpty { link.tell(["icons": Array(old)]) }
    }
    private func gotIcon(_ id: String, _ png: Data) {
        guard !id.contains("/"), let i = NSImage(data: png) else { return }
        catalog.icons[id] = i; try? png.write(to: Controller.icons.appendingPathComponent(id + ".png"))
    }

    // MARK: Sound

    /// Each app plays the sound of its own program; turned off, the PC plays it.
    private var soundHere: Bool { defaults.object(forKey: "sound") as? Bool ?? true }
    private func askSound() { if let onlyApp, connected { let on = soundHere; link.send("S") { $0.put(UInt8(on ? 1 : 0)); $0.append(Data((isDesktop ? "*" : onlyApp).utf8)) } } }
    @objc private func toggleSound(_ i: NSMenuItem) { defaults.set(!soundHere, forKey: "sound"); i.state = soundHere ? .on : .off; if !soundHere { sound.stop() }; askSound() }

    // MARK: Messages

    private func receive(_ type: UInt8, _ sid: UInt32, _ d: Data) {   // reader thread
        lock.lock(); let m = streams[sid]; lock.unlock()
        switch Character(UnicodeScalar(type)) {
        case "V": m?.video(d, sid)
        case "T": if isMain { clipboard.receive(d) }
        case "S": if soundHere { sound.push(d) }   // what was still on its way when it was turned off
        case "s": if soundHere { sound.pushSmall(d) }
        case "U": let on = d.first == 1; DispatchQueue.main.async { [self] in microphone.listen(on) }
        case "P":
            let sent = Double(d.get(0, as: UInt64.self)), remote = Double(d.get(8, as: UInt64.self)), t = Double(nowMicros()), rtt = t - sent
            DispatchQueue.main.async { [self] in
                heard = ProcessInfo.processInfo.systemUptime; word = .now
                if let u = unsure, u.there == .max, d.get(0, as: UInt64.self) >= u.asked { unsure!.there = d.get(8, as: UInt64.self) }
                if let c = clock, c.rtt < rtt { clock!.rtt = c.rtt * 1.02 } else { clock = (remote - (sent + rtt / 2), rtt) }
            }
        case "H":
            let ext = String(decoding: d, as: UTF8.self).contains("\"extension\":true")
            DispatchQueue.main.async { [self] in
                connected = true; missed = 0; locked = false; extensionLoaded = ext; retry = 0.5; back = Set(mirrors.values.map(\.info.id))
                if waiting != nil { tellWaiting() }
                for _ in 0..<5 { link.send("P") { $0.put(nowMicros()) } }
                if mode == .windows { link.send("N") { $0.put(UInt8(1)) } }   // Linux title bars: buttons on the left, ours go over them
                if clipboardHere { clipboard.hello() }
                if microphoneHere { microphone.hello() }
                if filesHere { files.start() }
                if isDesktop { desktop?.ask() } else { askScreen() }
                if here("--programs") { link.tell(["apps": 1]) }
                askSound(); publish()
                log("connected, extension=\(ext)")
                // Opened by hand: show what there is.
                if separate, !greeted { greeted = true; DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in if !Bundles.anyRunning, !launcher.visible { launcher.show() } } }
            }
        case "Z": if d.count == 6 { DispatchQueue.main.async { [self] in locked = true; publish(); tellWaiting(); mirrors.values.forEach { $0.explain() }; desktop?.say(loc("\(host) is locked: the desktop comes back when it is unlocked")); log("the PC is locked") } }
        case "W":
            guard let list = try? JSONDecoder().decode([RemoteWindow].self, from: d) else { log("bad window list"); return }
            DispatchQueue.main.async { [self] in raw = list; update(list.map { $0.scaled(density) }) }
        case "D": let k = Double(Float(bitPattern: d.get(0, as: UInt32.self))); DispatchQueue.main.async { [self] in rescale(k) }
        case "J":
            guard let o = try? JSONDecoder().decode(HelperMessage.self, from: d) else { trace("bad helper message \(String(decoding: d.prefix(200), as: UTF8.self))"); return }
            if dumpDir != nil { trace("helper \(String(decoding: d.prefix(1500), as: UTF8.self))") }
            DispatchQueue.main.async { [self] in helper(o) }
        case "i": if isMain { clipboard.expect(d) }
        case "L": DispatchQueue.main.async { (m as? Mirror)?.mask(d) }
        case "C": DispatchQueue.main.async { m?.setCursor(d) }
        case "c": let n = String(decoding: d, as: UTF8.self); DispatchQueue.main.async { m?.setCursor(name: n) }
        case "R": let id = d.get(0, as: UInt64.self); DispatchQueue.main.async { [self] in mirror(id)?.resized() }
        case "E": DispatchQueue.main.async { [self] in if let m = m as? Mirror { m.isTop && m.sid == sid ? m.ended() : close(m) } else if let desktop, desktop.sid == sid { desktop.ended() } }
        case "G":
            let id = d.get(0, as: UInt64.self), moving = d[8] != 0
            DispatchQueue.main.async { [self] in mirror(id)?.remoteGrab(moving: moving) }
        default: break
        }
    }

    // MARK: The PC's screen

    /// The PC puts its windows on a screen like the Mac's, with room for their shadows: on its own one, four times fewer
    /// pixels, text would be blurry on Retina.
    var sharp: Bool { option("--sharp").map { $0 != "0" } ?? (shared.object(forKey: "sharp") as? Bool ?? true) }
    func askScreen() {
        guard connected, !isDesktop else { return }
        let all = NSScreen.screens, k = all.map(\.backingScaleFactor).max() ?? 2, on = sharp && mode == .windows && !all.isEmpty
        let w = ((all.map(\.frame.width).max() ?? 0) + 160) * k, h = ((all.map(\.frame.height).max() ?? 0) + 200) * k
        link.send("D") { $0.put(UInt16(on ? min(w, 8000) : 0)); $0.put(UInt16(on ? min(h, 8000) : 0)); $0.put(UInt8(on ? k : 0)) }
    }
    @objc private func screensChanged() { askScreen() }
    /// Everything it says from now on is in other pixels, and its captures have the size of the screen of before.
    private func rescale(_ k: Double) {
        guard k > 0, k != density else { return }
        log("the PC's screen: \(k) pixels per point"); density = k
        if isDesktop { return }
        windows = raw.map { $0.scaled(k) }
        // The windows of the Mac keep their size, those of the PC get it back. While it is away there is nothing to film.
        if connected { for m in Array(mirrors.values) { revive(m, windows.first { $0.id == m.info.id } ?? m.info) } }
        if !raw.isEmpty { update(windows) }
    }

    private func belongs(_ w: RemoteWindow) -> Bool { !w.popup && w.dialog != true && w.appId == onlyApp && !detached.contains(w.id) }

    private func update(_ list: [RemoteWindow]) {
        let first = !listed
        if !list.isEmpty || connected { listed = true }
        windows = list
        if isDesktop { return }
        let ids = Set(list.map(\.id))
        for m in Array(mirrors.values) {
            if let i = list.first(where: { $0.id == m.info.id }) { if back.remove(m.info.id) != nil { revive(m, i) } else { m.update(i) } } else if connected || !m.isTop { close(m) }
        }
        if let menu, !ids.contains(menu.popup) { menu.cancel() }
        for id in questions.keys where !ids.contains(id) { questions.removeValue(forKey: id)?.dismiss() }
        for w in list where mirror(w.id) == nil {
            // Also one that got its program only now, or that the PC took out of its own Dock.
            let isNew = known[w.id] != state(w) && !(w.minimized && known[w.id] != nil), family = mirror(w.parent) != nil
            if w.popup { if family, isNew { popup(w) } }                                       // menus of a mirrored window
            else if w.dialog == true { continue }
            else if reopen.remove(w.id) != nil { open(w) }                                     // after a reconnection
            else if onlyApp != nil { if belongs(w) && (isNew || first) && (!w.minimized || option("--window") == "\(w.id)") || isNew && family { open(w) } }
            else if isNew, !first, separate, mode == .windows { follow(w) }
            else if isNew, !first, family || mirrors.values.contains(where: { $0.info.appId == w.appId }) { open(w) }
            else if isNew, let q = autoOpen, (w.appId + w.title).localizedCaseInsensitiveContains(q) { open(w) }
        }
        known = Dictionary(uniqueKeysWithValues: list.map { ($0.id, state($0)) }); detached.formIntersection(ids); publish(); comeBack()
        if isMain, mode == .windows { systemDialog(list.last { $0.dialog == true }) }
        if first, onlyApp != nil, connected, mirrors.isEmpty {   // started from the Dock or Spotlight
            let mine = list.filter(belongs)
            if mine.isEmpty { launchHere() } else { mine.forEach(open) }
        }
    }
    /// A program of the PC opened another one: a file in its editor, a link in its browser. Its window comes to the Mac if that is
    /// where the user is working; what opens by itself on the PC stays there. An app that is running takes care of its own windows.
    private func follow(_ w: RemoteWindow) {
        guard w.parent == 0, ours || ProcessInfo.processInfo.systemUptime - max(oursAt, solicited) < 15 else { return }
        if w.appId.hasPrefix("window:") { return open(w) }
        // Its app may be about to appear: started by the user, or by us for another of its windows.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [self] in
            guard Bundles.running(w.appId) == nil, pending[w.appId] == nil, let now = windows.first(where: { $0.id == w.id }), !now.minimized else { return }
            log("\(w.appId) was opened by another program"); openApp(w.appId, window: w.id)
        }
    }
    private var ours: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier?.hasPrefix(Bundles.prefix) == true || NSApp.isActive }
    private var oursAt = 0.0   // when the user left them
    private func watchFront() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main) { [unowned self] n in
            if (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier?.hasPrefix(Bundles.prefix) == true { oursAt = ProcessInfo.processInfo.systemUptime }
        }
    }
    private func state(_ w: RemoteWindow) -> String { w.minimized && !w.popup ? "-" : w.appId }

    func open(_ w: RemoteWindow) {
        if separate, mode != .windows { bring(w.id); return showDesktop() }
        if separate, w.dialog != true, !w.appId.hasPrefix("window:") { return openApp(w.appId, window: w.id) }   // "window:": a program without a launcher, shown here
        if let m = mirror(w.id) { if !quiet { NSApp.activate(ignoringOtherApps: true) }; m.window_.deminiaturize(nil); m.window_.makeKeyAndOrderFront(nil); return }
        let question = reads && mirror(w.parent) != nil && (w.kind == "modal" || w.kind == "dialog")
        start(w, hold: question)
        if question { DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in if self?.questions[w.id] == nil { self?.mirror(w.id)?.release() } } }
    }
    private func start(_ w: RemoteWindow, hold: Bool) {
        let m = Mirror(sid: nextSid, info: w, app: self, hold: hold, density: density)
        mirrors[newSid(for: m)] = m
        if separate, m.isTop { NSApp.setActivationPolicy(.regular) }
        m.start()
        if !w.popup { link.send("F") { $0.put(w.id) } }
    }

    /// The number of a stream about to be opened for this view; the ones it had before are forgotten.
    func newSid(for v: RemoteView) -> UInt32 {
        lock.lock(); defer { lock.unlock() }
        let s = nextSid; nextSid += 1
        streams = streams.filter { $0.value !== v }; streams[s] = v; return s
    }

    private func close(_ m: Mirror) {
        lock.lock(); streams[m.sid] = nil; lock.unlock(); mirrors[m.sid] = nil
        link.send("X", m.sid); m.close()
        if separate, !mirrors.values.contains(where: { $0.isTop }) { NSApp.setActivationPolicy(.accessory) }
    }

    private func disconnected() {
        // The windows stay where they are, with their last picture, until the PC is back; only menus and questions go away.
        reopen.formUnion(mirrors.values.filter { !$0.info.popup && !$0.isTop }.map(\.info.id))
        menu?.cancel(); questions.values.forEach { $0.dismiss() }; questions = [:]; system?.dismiss(); system = nil; systemForm = nil
        for m in Array(mirrors.values) { if m.isTop { m.suspend() } else { close(m) } }
        clipboard.bye(); drops.bye(); dragged = nil; if microphoneHere { microphone.bye() }; if !locked { desktop?.say(loc("Reconnecting to \(host)…")) }
        if !connected { missed += 1 }
        connected = false; locked = false; known = [:]; windows = []; raw = []; clock = nil; downKeys = []; mods = []; reads = false; ready = false; listed = !mirrors.isEmpty || isMain; sound.stop(); unsure = nil; publish()
        let w = DispatchWorkItem { [self] in again = nil; tried = ProcessInfo.processInfo.systemUptime; connect(after: separate || isMain || quiet ? 0 : 30) }
        again = w; DispatchQueue.main.asyncAfter(deadline: .now() + retry, execute: w)
        retry = min(retry * 2, mirrors.isEmpty ? 20 : 6)
    }

    /// Nothing goes through, not even SSH (Link): the windows say so when they would without a connection, but nothing is closed, the PC goes on from there.
    private func away(_ on: Bool) {
        if on { releaseKeys(); drops.left(); clipboard.bye() } else if clipboardHere { clipboard.hello() }
        for m in mirrors.values where !m.info.popup { m.away(on) }
        desktop?.pause(on ? trouble : nil); tellWaiting(); publish()
        if on { return }
        let t = nowMicros(); unsure = (t, .max, unsure?.seconds ?? 0, shown.count, false); link.send("P") { $0.put(t) }
        for v in shown { v.owes = true; link.send("w", v.sid) }
    }
    private var shown: [RemoteView] { mirrors.values.filter(\.isTop) + (desktop.map { [$0] } ?? []) }
    /// A session that was kept has to show that it still works, by an answer and a new picture of every window, still ones too: asked when, what time it was
    /// there, for how many seconds nothing of it has come (cuts do not count, nor start it again), how many windows are missing, and whether whole pictures
    /// were asked for. Without them, another session, as if it had not been kept. A window that opens meanwhile owes nothing.
    private var unsure: (asked: UInt64, there: UInt64, seconds: Int, late: Int, whole: Bool)?
    func isNew(_ made: UInt64) -> Bool { unsure.map { made > $0.there } ?? true }
    private func prove() {   // every second, if something comes at all
        guard var u = unsure, !locked, !link.away, let s = link.state, s.silent < 1.5e6 else { return }
        let late = shown.filter(\.owes)
        if u.there != .max, late.isEmpty { unsure = nil; return }
        if late.count < u.late { (u.late, u.seconds) = (late.count, 0) }   // a slow line takes its time with each of them
        if u.seconds > 0, !u.whole { u.whole = true; late.forEach { link.send("I", $0.sid) } }   // drawing it again gave none: the desktop, or a window GNOME does not draw
        if u.seconds == 10 { log("the session no longer gives what it should"); link.stop() }
        u.seconds += 1; unsure = u
    }

    // MARK: Coming back

    private var again: DispatchWorkItem?, tried = 0.0, heard = 0.0, word = ContinuousClock.now
    private let network = NWPathMonitor()
    private func watchNetwork() {
        let c = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] { c.addObserver(forName: n, object: nil, queue: .main) { [unowned self] _ in hurry() } }
        // The key of the Mac only signs once it is unlocked.
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [unowned self] _ in hurry() }
        var last: [String]?
        network.pathUpdateHandler = { [unowned self] p in
            let now = p.status == .satisfied ? p.availableInterfaces.map(\.name) : []
            defer { last = now }; if let l = last, l != now, !now.isEmpty { hurry() }
        }
        network.start(queue: .main)
    }
    /// The Mac woke up, or is on another network: no waiting for the next try, nor for SSH to notice that its connection is dead.
    private func hurry() {
        retry = 0.5; link.elsewhere()
        if let a = again { a.cancel(); again = nil; tried = ProcessInfo.processInfo.systemUptime; connect(after: separate || isMain || quiet ? 0 : 30); return }
        let asked = ProcessInfo.processInfo.systemUptime
        if !connected { if asked - tried > 2 { link.stop() }; return }   // a try from before
        link.send("P") { $0.put(nowMicros()) }; if link.state != nil { Link.ask() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [self] in
            guard connected, heard < asked else { return }
            log("no answer from the PC"); link.doubt(word.duration(to: .now), since: ProcessInfo.processInfo.systemUptime - asked, online: network.currentPath.status == .satisfied)
        }
    }
    /// Tries in a row without the PC.
    private(set) var missed = 0
    /// Somebody waits for it. Returns how many of them say that it is not there: one that started before this does not count.
    func soon() -> Int { let now = again != nil; if now { hurry() }; return missed + (now ? 1 : 2) }
    /// The PC stopped filming a window. It is still there: once more, in the same window.
    func again(_ m: Mirror) {
        guard connected, mirrors[m.sid] === m, let i = windows.first(where: { $0.id == m.info.id }) else { return }
        revive(m, i)
    }
    private func revive(_ m: Mirror, _ i: RemoteWindow) {
        link.send("X", m.sid); mirrors[m.sid] = nil
        let s = newSid(for: m); mirrors[s] = m; m.revive(i, s, density: density)
    }
    /// Closed here while the PC is away.
    func forget(_ m: Mirror) { detached.insert(m.info.id); close(m) }

    // MARK: Windows on their way

    /// The user asked for something here: what appears now may come to the front. A window that opens by itself is only seen.
    private var solicited = 0.0, waiting: Waiting?
    /// The user just asked for something that opens a window on the PC.
    func expectWindow() { solicited = ProcessInfo.processInfo.systemUptime }
    private func launchHere() { if let onlyApp { link.tell(["launch": onlyApp]) } }
    /// A window is expected: until it is there, another one says so.
    private func expect() {
        guard onlyApp != nil, !isDesktop, !quiet || option("--waiting") != nil else { return }
        let from = ProcessInfo.processInfo.systemUptime; solicited = from
        func late(_ s: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s) { [self] in if solicited == from, !mirrors.values.contains(where: { $0.isTop }) { f() } } }
        late(0.35) { [self] in
            if waiting == nil {
                let vis = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
                let r = lastFrame.map { $0.intersection(screen(at: $0).visibleFrame) } ?? NSRect(x: vis.midX - 450, y: vis.midY - 300, width: 900, height: 600)
                waiting = Waiting(frame: r, title: name, retry: { [unowned self] in expect(); connected ? launchHere() : hurry() }, close: { [unowned self] in waiting = nil; solicited = 0 })
                bringOut(waiting!.window)
            }
            tellWaiting()
        }
        late(option("--waiting").flatMap(Double.init) ?? 25) { [self] in if trouble == nil { waiting?.say(loc("\(name) shows no window"), retry: true) } }
    }
    private var name: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? appName }
    private func tellWaiting() { waiting?.say(trouble ?? loc("Opening \(name)…")) }
    func appeared(_ m: Mirror) { if m.isTop, let w = waiting { waiting = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { w.dismiss() } } }

    private func bringOut(_ w: NSWindow) {
        if quiet || inputFile != nil || behind && !NSApp.isActive { return w.orderBack(nil) }
        if NSApp.isActive || ProcessInfo.processInfo.systemUptime - solicited < 20 || !separate && onlyApp == nil { NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil) }
        else { w.orderFrontRegardless() }   // seen, without taking the keyboard from another app
    }
    func bringOut(_ m: Mirror) { bringOut(m.window_) }
    func icon(_ i: RemoteWindow) -> NSImage? { onlyApp != nil ? NSApp.applicationIconImage : catalog.icons[i.appId] ?? NSApp.applicationIconImage }

    /// Our windows without the pointer: the one of the PC goes aside.
    func pointerLeft() {
        guard menu == nil, connected, !mirrors.values.contains(where: { $0.pressed }) else { return }
        let n = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
        if !(NSApp.window(withWindowNumber: n)?.contentView is RemoteView) { link.send("l") }
    }

    private func helper(_ o: HelperMessage) {
        if o.ready == true { ready = true; reads = o.a11y ?? false; if let onlyApp { link.tell(["only": onlyApp]) }; if notesHere { link.tell(["notifications": 1]) }; if openersHere { openers.tell() }; log("menus and dialogs readable: \(reads)"); publish() }
        else if let q = o.qt { qt.formUnion(q) }
        else if let q = o.open { openers.open(q) }
        else if let k = o.found { finds.removeValue(forKey: k)?.resume(returning: (o.files ?? []).map { $0.path + ($0.dir ? "/" : "") }) }
        else if let d = o.drag { drops.told(d) }
        else if let d = o.dragged { dragging(d); if dumpDir != nil { trace("dragged \(d)") } }
        else if let n = o.note { show(n) }
        else if let id = o.burger { if let b = o.bar { burger?.told(id, b) } }
        else if let id = o.menu { described(id, o.items ?? [], sub: o.sub) }
        else if let id = o.dialog { question(id, o.form, o.title ?? "") }
        else if let key = o.alert { inner(key, pid: o.pid ?? 0, o.form ?? [], o.title ?? "") }
        else if let key = o.gone { inside.removeValue(forKey: key)?.dismiss() }
        else if let a = o.apps { programs = a.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }; log("\(a.count) programs on the PC"); if separate { askIcons(a.map(\.id)) }; tidy(); comeBack() }
        else if let id = o.preview, let i = o.png.flatMap({ Data(base64Encoded: $0) }).flatMap(NSImage.init(data:)) { catalog.previews[id] = i; thumbnails[id]?.image = thumbnail(id) }
        else if let id = o.small, let p = o.png.flatMap({ Data(base64Encoded: $0) }) { gotIcon(id, p) }
        else if let id = o.icon { made(id, o.name, o.png.flatMap { Data(base64Encoded: $0) }) }
        else if o.failed != nil { log("the PC could not do it"); NSSound.beep() }
    }

    // MARK: Menus of the PC

    private var menu: NativeMenu?, closed: (menu: NativeMenu, time: TimeInterval)?
    var lastPress: (time: TimeInterval, right: Bool) = (0, false), lastKey: TimeInterval = 0

    /// A menu window appeared on the PC. After a click, wait a moment for its description: macOS may be able to show it.
    private func popup(_ w: RemoteWindow) {
        if menu != nil { return }   // a submenu; the open Mac menu shows it
        let now = ProcessInfo.processInfo.systemUptime
        if let c = closed, now - c.time < 1.5, lastPress.time < c.time, lastKey < c.time { return }   // opened again only to reach the chosen item
        let hold = reads && mute[w.appId, default: 0] < 2 && w.kind != "tooltip" && now - lastPress.time < 1 && lastPress.time > lastKey
        start(w, hold: hold)
        // Nobody describes it: its picture.
        if hold { DispatchQueue.main.asyncAfter(deadline: .now() + (lastPress.right ? 0.5 : 0.3)) { [weak self] in if let self, (menu ?? closed?.menu)?.popup != w.id { mirror(w.id)?.release() } } }
    }
    /// Apps that did not describe their last menus: show the picture at once. One description and they are trusted again.
    private var mute: [String: Int] = [:]

    private func described(_ id: UInt64, _ items: [MenuEntry], sub: Int?) {
        if let sub {
            guard let menu = menu ?? closed?.menu else { return }
            return menu.fillSub(sub, items.map { var e = $0; if e.key != nil, e.text == nil { e.text = "?" }; return e })
        }
        if let w = windows.first(where: { $0.id == id }), lastPress.right { mute[w.appId] = items.isEmpty ? mute[w.appId, default: 0] + 1 : 0 }
        guard let m = mirror(id), m.onHold, menu == nil else { return }
        // Better its picture than a menu with a line nobody can name.
        guard items.contains(where: { $0.key != nil }), !items.contains(where: { $0.key != nil && $0.text == nil }) else { m.release(); return }
        show(m, items)
    }

    private func show(_ m: Mirror, _ entries: [MenuEntry]) {
        let id = m.info.id, parent = mirror(m.info.parent), now = ProcessInfo.processInfo.systemUptime
        var at = m.corner() ?? NSEvent.mouseLocation
        if let r = parent?.lastRightDown, now - r.time < 1.5 { at = r.at }
        mirrors.values.forEach { $0.releaseButtons() }; releaseKeys()
        let n = NativeMenu(popup: id, entries: entries, app: self); menu = n
        RunLoop.main.perform(inModes: [.common]) { [self] in
            n.run(at: at); menu = nil; closed = (n, ProcessInfo.processInfo.systemUptime)
            if let k = n.chosen {
                log("menu: chose \(k)"); n.commit(k)
                DispatchQueue.main.asyncAfter(deadline: .now() + (n.waits ? 1.2 : 0.6)) { [weak self] in self?.dismiss(id) }
            } else { log("menu: cancelled"); dismiss(id) }
        }
    }
    /// Escape until the menu is closed on the PC too.
    private func dismiss(_ id: UInt64, tries: Int = 5) {
        guard tries > 0, menu == nil, windows.contains(where: { $0.id == id }) else { return }
        let on = !link.away; if on { tap(Combo(code: PC.escape)) }
        DispatchQueue.main.asyncAfter(deadline: .now() + (on ? 0.15 : 1)) { [weak self] in self?.dismiss(id, tries: on ? tries - 1 : tries) }
    }

    // MARK: Dialogs of the PC

    private var questions: [UInt64: NativeDialog] = [:], inside: [Int: NativeDialog] = [:]
    private var system: NativeDialog?, systemForm: [Field]?, systemAsked = 0.0, tries: [String: Int] = [:]
    private func picture(_ appId: String) -> NSImage? { onlyApp == nil ? Bundles.existing(appId).map { NSWorkspace.shared.icon(forFile: $0.path) } : nil }

    /// A dialog window of a mirrored app.
    private func question(_ id: UInt64, _ form: [Field]?, _ title: String) {
        guard let m = mirror(id), m.onHold else { return }
        guard let form, questions[id] == nil else { m.release(); return }
        let d = NativeDialog(form: form, title: title, icon: picture(m.info.appId), tried: tries[title, default: 0] > 0); questions[id] = d
        d.present(on: mirror(m.info.parent)?.window_) { [self] a in
            tries[title, default: 0] += 1
            answer(a)
            // Still there a moment later: something is wrong with the answer, show the real thing.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.questions[id] = nil; self?.mirror(id)?.release() }
        }
    }
    private func answer(_ a: Answer) { if let k = a.buttonKey { link.tell(["answer": k, "values": a.keyed.map { [$0.0, $0.1] as [Any] }, "toggle": a.toggles]) } }

    /// A question inside a window (GTK 4 apps).
    private func inner(_ key: Int, pid: Int, _ form: [Field], _ title: String) {
        let own = mirrors.values.filter { $0.info.pid == pid && $0.isTop }
        guard let m = own.first(where: { $0.info.focus }) ?? own.first, m.window_.attachedSheet == nil else { return }
        let d = NativeDialog(form: form, title: title, icon: picture(m.info.appId)); inside[key] = d
        d.present(on: m.window_) { [self] a in inside[key] = nil; answer(a) }
    }

    /// Passwords and permissions asked by GNOME itself. They block every window of the PC, so the Mac asks.
    private func systemDialog(_ w: RemoteWindow?) {
        guard let w else { system?.dismiss(); system = nil; systemForm = nil; tries["system"] = nil; return }
        guard !mirrors.isEmpty || Bundles.anyRunning else { return }
        guard let form = w.form, form.contains(where: { $0.kind == "button" }) else { if mirror(w.id) == nil { start(w, hold: false) }; return }
        let now = ProcessInfo.processInfo.systemUptime
        if form == systemForm, system != nil || now - systemAsked < 3 { return }   // on screen, or just answered
        system?.dismiss(); systemForm = form
        let d = NativeDialog(form: form, title: w.title, icon: nil, tried: tries["system", default: 0] > 0); system = d
        let front = (NSApp.keyWindow?.contentView as? Mirror)?.window_ ?? mirrors.values.first { $0.isTop && $0.window_.isVisible }?.window_
        d.present(on: front) { [self] a in
            system = nil; systemAsked = ProcessInfo.processInfo.systemUptime; tries["system", default: 0] += 1
            guard let id = windows.last(where: { $0.dialog == true })?.id else { return }
            link.tell(["shell": id, "values": a.values, "button": a.button])
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.1) { [weak self] in if let self { systemDialog(windows.last { $0.dialog == true }) } }
        }
    }

    // MARK: One Mac app per program

    private var pending: [String: (window: UInt64?, way: Bundles.Way)] = [:], adding = Set<String>()
    func openApp(_ appId: String, window: UInt64?, _ way: Bundles.Way = .front) {
        if mode != .windows, way == .front { bring(program: appId); return showDesktop() }
        if let u = Bundles.existing(appId), Bundles.fresh(u) || Bundles.running(appId) != nil { return Bundles.open(u, appId: appId, window: window, way) }
        pending[appId] = (window, way); link.tell(["icon": appId])
    }
    /// The picture of a program arrived: its app is made, then opened, or put in Spotlight.
    private func made(_ appId: String, _ name: String?, _ png: Data?) {
        let p = pending.removeValue(forKey: appId), add = adding.contains(appId), name = programs.first { $0.id == appId }?.name ?? windows.first { $0.appId == appId }?.app ?? name ?? appId
        guard p != nil || add else { return }
        Bundles.work.async { [self] in
            do {
                let u = try Bundles.existing(appId).flatMap { Bundles.fresh($0) ? $0 : nil } ?? Bundles.make(appId, name: name, icon: png)
                DispatchQueue.main.async { [self] in
                    if let p { Bundles.open(u, appId: appId, window: p.window, p.way) }
                    if adding.remove(appId) != nil { choose(appId, true) }
                }
            } catch {
                log("app for \(appId): \(error)")
                RunLoop.main.perform { [self] in
                    adding.remove(appId); showChosen()
                    let a = NSAlert(); a.messageText = loc("\(name) could not be prepared"); a.informativeText = error.localizedDescription; a.runModal()
                }
            }
        }
    }

    /// Spotlight only knows the programs of the PC that the user chose: none at first.
    private func choose(_ appId: String, _ on: Bool) {
        if !on, adding.remove(appId) != nil { return showChosen() }
        if on, Bundles.existing(appId) == nil { adding.insert(appId); showChosen(); link.tell(["icon": appId]); return }
        Bundles.work.async { [self] in
            do { try Bundles.choose(appId, on) } catch { log("choose \(appId): \(error)"); NSSound.beep() }
            DispatchQueue.main.async { [self] in showChosen() }
        }
    }
    func showChosen() { let c = Bundles.chosen.union(adding); if catalog.chosen != c { catalog.chosen = c } }
    /// In the menu of a small app: Tuxlight does it.
    @objc private func toggleChosen() { if let onlyApp { Signal.choose.send((Bundles.chosen.contains(onlyApp) ? "0 " : "1 ") + onlyApp) } }
    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        if i.action == #selector(toggleChosen), let onlyApp { i.state = Bundles.chosen.contains(onlyApp) ? .on : .off }
        return true
    }

    /// The app of a program that is gone from the PC goes too.
    private func tidy() {
        guard here("--programs"), programs.count > 3 else { return }
        let ids = Set(programs.map(\.id)), gone = Set(shared.stringArray(forKey: "programs") ?? []).subtracting(ids)
        for (id, u) in Bundles.all where gone.contains(id) && Bundles.running(id) == nil { log("no longer on the PC: \(id)"); try? FileManager.default.removeItem(at: u) }
        rmdir(Bundles.shown.path)   // only if it is empty
        shared.set(ids.sorted(), forKey: "programs"); showChosen()
    }
    /// After an update, the apps that were running come back behind the others, if they still have a window on the PC.
    private var leftOpen = option("--reopen")?.split(separator: "|").map(String.init) ?? []
    private func comeBack() {
        guard listed, !programs.isEmpty, mode == .windows else { return }
        for id in leftOpen where Bundles.running(id) == nil && tops.contains(where: { $0.appId == id }) { openApp(id, window: nil, .behind) }
        leftOpen = []
    }

    // MARK: Notifications

    /// Which window a notification comes from: browsers say the site, the others their program.
    private func source(_ app: String, _ site: String) -> RemoteWindow? {
        let id = app + ".desktop", last = tops.sorted { used[$0.id] ?? 0 > used[$1.id] ?? 0 }
        return (site.isEmpty ? nil : last.first { $0.wmClass?.localizedCaseInsensitiveContains(site) == true }) ?? last.first { $0.appId == id }
    }
    private func show(_ n: Note) {
        let w = source(n.app, n.site), id = w?.appId ?? n.app + ".desktop"
        let name = w?.app ?? programs.first { $0.id == id }?.name ?? (n.name.isEmpty ? host : n.name)
        log("notification from \(id)")
        if alone { notes.show(n, from: name, icon: catalog.icons[id]) } else { trace("notification: \(name) | \(n.title) | \(n.body) | \(n.site) | \(n.png?.count ?? 0)") }   // tests
    }
    private func open(from app: String, site: String) {
        if let w = source(app, site) { open(w) } else if programs.contains(where: { $0.id == app + ".desktop" }) { openApp(app + ".desktop", window: nil) } else { launcher.show() }
    }

    /// The programs of the PC with a window, and some more, by name.
    func programsNow(and more: [String]) -> [(String, String)] {
        let names = Dictionary(tops.filter { !$0.appId.hasPrefix("window:") }.map { ($0.appId, $0.app) } + more.map { id in (id, programs.first { $0.id == id }?.name ?? id) }, uniquingKeysWith: { a, _ in a })
        return names.map { ($0.key, $0.value) }.sorted { $0.1.localizedCompare($1.1) == .orderedAscending }
    }

    // MARK: Files

    lazy var drops = Drops(self)
    /// The programs whose title bars are drawn by Qt: nothing in them belongs to the program.
    private var qt = Set<Int>()
    func isQt(_ w: RemoteWindow) -> Bool { w.pid.map(qt.contains) == true }
    /// What is being dragged in the PC's window under the mouse, until the button goes up.
    var dragged: Dragged?, coming: Fetch?, tookOut: [NSPasteboardWriting] = []
    private var sending: Upload?

    /// Files copied on the Mac and pasted in a window of the PC. Only those it does not have yet are copied there.
    func pasteFiles(_ urls: [URL]) {
        let (mine, there) = Files.split(urls), v = front
        guard !mine.isEmpty else { return paste(there) }
        let u = Upload(on: v); sending = u
        u.done = { [self] p in sending = nil; if let p { u.hide(); paste(there + p) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { if u.running { u.show() } }
        u.start(mine)
    }
    private func paste(_ paths: [String]) {
        keepForPaste(paths)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [self] in tap(Combo(mods: [PC.ctrl], code: 47)) }
    }
    func keepForPaste(_ paths: [String]) { link.tell(["files": paths]) }

    // MARK: Positions

    /// The last frame of a window of that program.
    private var lastFrame: NSRect? { onlyApp.flatMap { defaults.string(forKey: "frame.\($0)") }.map(NSRectFromString) }
    func screen(at f: NSRect) -> NSScreen {
        func part(_ s: NSScreen) -> CGFloat { let i = s.frame.intersection(f); return i.isNull ? 0 : i.width * i.height }
        let best = NSScreen.screens.max { part($0) < part($1) }
        return best.flatMap { part($0) > 0 ? $0 : nil } ?? NSScreen.main ?? NSScreen.screens[0]
    }
    func screen(for m: Mirror) -> NSScreen { screen(at: firstFrame(m, m.outer(CGSize(width: m.info.w, height: m.info.h)))) }
    /// Where a window goes: where it was, even if the PC made it smaller meanwhile; a new one, where the last one of its program was.
    func firstFrame(_ m: Mirror, _ size: NSSize) -> NSRect {
        func whole(_ f: NSRect) -> Bool { NSScreen.screens.contains { $0.visibleFrame.insetBy(dx: -40, dy: -40).contains(NSPoint(x: f.midX, y: f.maxY)) } }
        if let s = (defaults.dictionary(forKey: "frames") as? [String: String])?["\(m.info.id)"], case let f = NSRectFromString(s), whole(f) { return m.info.resizable ? f : NSRect(x: f.minX, y: f.maxY - size.height, width: size.width, height: size.height) }
        let old = defaults.string(forKey: "frame.\(m.info.appId)").map { let f = NSRectFromString($0); return NSPoint(x: f.minX, y: f.maxY) } ?? defaults.string(forKey: "pos.\(m.info.appId)").map(NSPointFromString)
        if var p = old {
            while mirrors.values.contains(where: { $0 !== m && $0.isTop && $0.window_.isVisible && abs($0.window_.frame.minX - p.x) < 8 && abs($0.window_.frame.maxY - p.y) < 8 }) { p.x += 24; p.y -= 24 }
            let f = NSRect(x: p.x, y: p.y - size.height, width: size.width, height: size.height)
            if whole(f) { return f }
        }
        let vis = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        return NSRect(x: (vis.midX - size.width / 2).rounded(), y: (vis.midY - size.height / 2 + vis.height / 20).rounded(), width: size.width, height: size.height)
    }
    private var writing = false
    func remember(_ m: Mirror) {
        guard inputFile == nil || !channel.isEmpty, !m.info.appId.hasPrefix("window:"), !writing else { return }
        writing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [self] in   // not at every step of a move
            writing = false
            guard !windows.isEmpty else { return }
            let old = defaults.dictionary(forKey: "frames") as? [String: String] ?? [:]
            var all = old.filter { k, _ in windows.contains { "\($0.id)" == k } }
            for m in mirrors.values where m.isTop && m.window_.isVisible && !m.window_.styleMask.contains(.fullScreen) {
                all["\(m.info.id)"] = NSStringFromRect(m.window_.frame)
                if m.window_.isMainWindow || m.info.focus { defaults.set(NSStringFromRect(m.window_.frame), forKey: "frame.\(m.info.appId)") }
            }
            if all != old { defaults.set(all, forKey: "frames") }
        }
    }

    // MARK: Keyboard

    private var downKeys = Set<UInt32>(), mods = Set<UInt32>(), switching = false
    private var front: RemoteView? { (NSApp.keyWindow?.contentView as? RemoteView) ?? (quiet ? desktop ?? mirrors.values.first { $0.isTop && $0.info.focus } ?? mirrors.values.first { $0.isTop } : nil) }

    private func raw(_ code: UInt32, _ down: Bool) {
        let go = { [self] in link.send("K") { $0.put(code); $0.put(UInt8(down ? 1 : 0)) } }
        if let m = front { m.afterFocus(go) } else { go() }
    }
    private func hold(_ m: Set<UInt32>) {
        let m = link.away ? [] : m   // not pressed there (Link.send): once more with the next key
        for k in mods.subtracting(m) { raw(k, false) }
        for k in m.subtracting(mods) { raw(k, true) }
        mods = m
    }
    /// One key press with exactly these modifiers, whatever is held right now.
    func tap(_ c: Combo) {
        let before = mods
        hold(c.mods); raw(c.code, true); raw(c.code, false); hold(before)
    }
    /// Text that did not come from a key: emoji, dictation, accents, passwords. Real keys when they exist; the rest goes to
    /// the PC's input method. A password never goes through a clipboard.
    func type(_ s: String, secret: Bool = false) {
        var rest = ""
        func flush() { if !rest.isEmpty { link.tell(["type": rest, "paste": !secret]); rest = "" } }
        if s.contains(where: { Typist.keys[$0] == nil }) && !secret { rest = s; flush(); return }   // in one piece, in order
        for c in s { if let k = Typist.keys[c] { flush(); tap(k) } else { rest.append(c) } }
        flush()
    }
    func releaseKeys() { for k in downKeys { raw(k, false) }; downKeys = []; switching = false; hold([]) }
    /// Ctrl + one notch of the wheel.
    func zoom(_ bigger: Bool, _ m: RemoteView) {
        let before = mods
        hold([PC.ctrl]); m.afterFocus { [self] in link.send("A", m.sid) { $0.put(Float(0)); $0.put(Float(bigger ? -40 : 40)); $0.put(UInt8(2)) } }; hold(before)
    }

    /// true when the event went to the PC.
    private func keyboard(_ e: NSEvent) -> Bool {
        guard let m = front, m.window_.attachedSheet == nil else { return false }
        switch e.type {
        case .flagsChanged:
            if Int(e.keyCode) == kVK_CapsLock { raw(58, true); raw(58, false); return true }
            let m = PC.natural(e.modifierFlags)
            hold(switching && m.contains(PC.altGr) ? m.subtracting([PC.altGr]).union([PC.alt]) : m); switching = mods.contains(PC.alt); return true
        case .keyDown:
            guard let code = e.linuxKey else { return false }
            // These stay on the Mac: quit, hide, minimize, next window, detach, full screen.
            let f = e.modifierFlags.intersection([.command, .option, .control]), ch = e.charactersIgnoringModifiers?.lowercased() ?? ""
            if f.contains(.command), ["q", "h", "m", "`", "<", ">"].contains(ch) || (ch == "w" && f.contains(.option)) || f.contains(.control) { releaseKeys(); return false }
            lastKey = e.timestamp
            if f == .command, ch == "v", !e.isARepeat, let u = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !u.isEmpty { pasteFiles(u); return true }
            // On the desktop, Option + Tab goes through the windows as long as Option is held: Cmd + Tab is the Mac's.
            if isDesktop, Int(e.keyCode) == kVK_Tab, f == .option || switching { switching = true; hold(e.modifierFlags.contains(.shift) ? [PC.alt, PC.shift] : [PC.alt]); raw(15, true); raw(15, false); return true }
            if let c = PC.remap(e, in: m.target) { c.forEach(tap); return true }
            hold(PC.natural(e.modifierFlags))
            if !e.isARepeat, downKeys.insert(code).inserted { raw(code, true) }   // GNOME apps repeat by themselves
            return true
        case .keyUp:
            guard let code = e.linuxKey else { return false }
            if downKeys.remove(code) != nil { raw(code, false) }
            return true
        default: return false
        }
    }

    // MARK: Menu bar

    /// A menu item that presses keys on the PC.
    private func press(_ m: NSMenu, _ title: String, _ key: String, _ mods: NSEvent.ModifierFlags = .command, _ combo: Combo) {
        let i = m.addItem(withTitle: title, action: #selector(menuPress(_:)), keyEquivalent: key)
        i.keyEquivalentModifierMask = mods; i.target = self; i.representedObject = combo
    }
    @objc private func menuPress(_ i: NSMenuItem) {
        guard let c = i.representedObject as? Combo, let m = front else { return }
        if c.code == 47, c.mods == [PC.ctrl], let u = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !u.isEmpty { return pasteFiles(u) }
        tap(m.target?.isTerminal == true && [46, 47].contains(c.code) ? Combo(mods: [PC.ctrl, PC.shift], code: c.code) : c)
    }
    /// A whole shortcut of the PC by its name, "ctrl+comma": it finds the keys.
    func shortcut(_ name: String) {
        guard let m = front else { return }
        let before = mods; hold([])
        m.afterFocus { [self] in link.send("k", hand: true) { $0.append(Data(name.utf8)) } }
        hold(before)
    }
    /// The PC key that types this letter with the Mac's layout.
    private func key(_ ch: Character) -> UInt32 {
        for (mac, linux) in evdev where mac < 0x33 && UCKey.char(UInt16(mac))?.lowercased() == String(ch) { return linux }
        return 0
    }

    /// What a GNOME program has behind its "burger" button goes in the menu bar.
    private lazy var burger: Burger? = onlyApp == nil || isDesktop ? nil : Burger(self) { [unowned self] in buildMenus() }
    /// This window came in front.
    func inFront(_ m: Mirror) { if m.isTop { burger?.ask(m.info.id) } }

    private func buildMenus() {
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? appName, ctrl = PC.ctrl, shift = PC.shift
        UserDefaults.standard.register(defaults: ["NSFullScreenMenuItemEverywhere": false])   // ours is in View: no second one from macOS
        let main = NSMenu(); NSApp.mainMenu = main
        func add(_ t: String) -> NSMenu { let i = NSMenuItem(), m = NSMenu(title: t); i.submenu = m; main.addItem(i); return m }
        let browser = onlyApp == nil || ["edge", "chrom", "firefox", "brave"].contains { onlyApp!.lowercased().contains($0) }

        burger?.begin()
        /// What programs have in common: the command the program offers, if it tells them (`Burger`), else the keys they all know. Not there when it is known to have no such thing.
        func usual(_ m: NSMenu, _ what: String, _ title: String, _ k: String, _ combo: Combo, _ mods: NSEvent.ModifierFlags = .command, always: Bool = false) {
            // Keys do as well as an action that cannot be reached, and files of the Mac can be pasted with them.
            if burger?.standard(what)?.action != nil, what != "paste" { burger!.add(m, what, title, k, mods) }
            else if always || burger?.whole != true || burger?.standard(what) != nil { press(m, title, k, mods, combo) }
        }
        let a = add(name); burger?.app(a)
        if separate { a.addItem(withTitle: loc("Settings…"), action: #selector(showSettings), keyEquivalent: ",").target = self; a.addItem(.separator()) }
        if onlyApp != nil { if !isDesktop, burger?.add(a, "settings", loc("Settings…"), ",") != true, burger?.whole != true { press(a, loc("Settings…"), ",", .command, Combo(mods: [ctrl], code: 51)) }
            let i = a.addItem(withTitle: loc("Sound on the Mac"), action: #selector(toggleSound(_:)), keyEquivalent: ""); i.target = self; i.state = soundHere ? .on : .off
            if !isDesktop { a.addItem(withTitle: loc("Show in Spotlight"), action: #selector(toggleChosen), keyEquivalent: "").target = self }
            a.addItem(.separator()) }
        let services = NSMenu(); a.addItem(withTitle: "Services", action: nil, keyEquivalent: "").submenu = services; NSApp.servicesMenu = services
        a.addItem(.separator())
        a.addItem(withTitle: loc("Hide \(name)"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        a.addItem(withTitle: loc("Hide Others"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h").keyEquivalentModifierMask = [.command, .option]
        a.addItem(withTitle: loc("Show All"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        a.addItem(.separator())
        a.addItem(withTitle: loc("Quit \(name)"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        if onlyApp != nil, !isDesktop { let q = a.addItem(withTitle: loc("Also Quit on \(host)"), action: #selector(quitBoth), keyEquivalent: "q"); q.keyEquivalentModifierMask = [.command, .option]; q.target = self }

        let f = add(loc("File"))
        burger?.add(f, "new", nil, "n")
        if burger?.add(f, "new-tab", loc("New Tab"), "t") != true, browser { press(f, loc("New Tab"), "t", .command, Combo(mods: [ctrl], code: key("t"))) }
        if burger?.standard("new-window") != nil || burger?.standard("new") == nil { usual(f, "new-window", loc("New Window"), "n", Combo(mods: [ctrl], code: key("n"))) }
        usual(f, "open", loc("Open…"), "o", Combo(mods: [ctrl], code: key("o")))
        burger?.file(f); Burger.line(f)
        usual(f, "close", loc("Close"), "w", Combo(mods: [ctrl], code: key("w")), always: true)
        usual(f, "save", loc("Save"), "s", Combo(mods: [ctrl], code: key("s")))
        usual(f, "save-as", loc("Save As…"), "s", Combo(mods: [ctrl, shift], code: key("s")), [.command, .shift])
        for n in ["rename", "properties", "trash"] { burger?.add(f, n) }
        if burger?.whole != true || burger?.standard("print") != nil { Burger.line(f) }
        usual(f, "print", loc("Print…"), "p", Combo(mods: [ctrl], code: key("p")))

        let e = add(loc("Edit"))
        usual(e, "undo", loc("Undo"), "z", Combo(mods: [ctrl], code: key("z")), always: true)
        usual(e, "redo", loc("Redo"), "z", Combo(mods: [ctrl, shift], code: key("z")), [.command, .shift], always: true)
        e.addItem(.separator())
        usual(e, "cut", loc("Cut"), "x", Combo(mods: [ctrl], code: key("x")), always: true)
        usual(e, "copy", loc("Copy"), "c", Combo(mods: [ctrl], code: key("c")), always: true)
        usual(e, "paste", loc("Paste"), "v", Combo(mods: [ctrl], code: key("v")), always: true)
        press(e, loc("Paste and Match Style"), "v", [.command, .shift], Combo(mods: [ctrl, shift], code: key("v")))
        usual(e, "select-all", loc("Select All"), "a", Combo(mods: [ctrl], code: key("a")), always: true)
        burger?.edit(e); Burger.line(e)
        usual(e, "find", loc("Find…"), "f", Combo(mods: [ctrl], code: key("f")))
        burger?.add(e, "find-next", loc("Find Next"), "g"); burger?.add(e, "find-previous", loc("Find Previous"), "g", [.command, .shift]); burger?.add(e, "replace", loc("Find and Replace…"))
        Burger.line(e)
        let p = e.addItem(withTitle: loc("Fill In a Password…"), action: #selector(fillLogin), keyEquivalent: ""); p.target = self

        let v = add(loc("View")); burger?.view(v)
        if isDesktop {
            Mode.items(mode, self, #selector(chooseMode(_:))).forEach(v.addItem); v.addItem(.separator())
            let o = v.addItem(withTitle: loc("Overview"), action: #selector(overview), keyEquivalent: String(UnicodeScalar(NSUpArrowFunctionKey)!)); o.keyEquivalentModifierMask = [.command, .control]; o.target = self
            press(v, loc("All Apps"), "a", [.command, .control], Combo(mods: [PC.superKey], code: key("a")))
            let x = v.addItem(withTitle: loc("Fit the PC's Screen to the Window"), action: #selector(toggleFit(_:)), keyEquivalent: ""); x.target = self; x.state = desktop?.fits != false ? .on : .off
            v.addItem(.separator())
        }
        if browser {
            press(v, loc("Reload Page"), "r", .command, Combo(mods: [ctrl], code: key("r")))
            press(v, loc("Previous Page"), "[", .command, Combo(mods: [PC.alt], code: PC.left)); press(v, loc("Next Page"), "]", .command, Combo(mods: [PC.alt], code: PC.right)); v.addItem(.separator())
        }
        burger?.add(v, "sidebar"); burger?.add(v, "reload", loc("Reload"), "r"); Burger.line(v)
        usual(v, "zoom-reset", loc("Actual Size"), "0", Combo(mods: [ctrl], code: 82))
        usual(v, "zoom-in", loc("Zoom In"), "+", Combo(mods: [ctrl], code: 78)); usual(v, "zoom-out", loc("Zoom Out"), "-", Combo(mods: [ctrl], code: 74))
        Burger.line(v); v.addItem(withTitle: loc("Enter Full Screen"), action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f").keyEquivalentModifierMask = [.command, .control]

        burger?.others(add)

        let w = add(loc("Window"))
        w.addItem(withTitle: loc("Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        w.addItem(withTitle: loc("Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        if !isDesktop { let d = w.addItem(withTitle: loc("Stop Showing on the Mac"), action: #selector(detach), keyEquivalent: "w"); d.keyEquivalentModifierMask = [.command, .option]; d.target = self }
        burger?.window(w)
        Burger.line(w); w.addItem(withTitle: loc("Bring All to Front"), action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = w
        if let burger {
            if burger.helps { let h = add(loc("Help")); burger.help(h); NSApp.helpMenu = h }
            main.items.compactMap(\.submenu).forEach { $0.delegate = burger }
        }

        guard isMain, status == nil else { return }
        let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength); status = i
        i.button?.image = Art.glyph; i.button?.setAccessibilityLabel(appName)
        let s = NSMenu(); s.delegate = self; i.menu = s
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        fill(menu); previews()
        if separate {
            menu.addItem(.separator()); menu.addItem(withTitle: loc("Settings…"), action: #selector(showSettings), keyEquivalent: ",").target = self
        } else { menu.addItem(.separator()) }
        menu.addItem(withTitle: loc("Quit \(appName)"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
    }
    func applicationDockMenu(_ s: NSApplication) -> NSMenu? {
        let m = NSMenu()
        if let onlyApp { let i = m.addItem(withTitle: loc("New Window"), action: #selector(launch(_:)), keyEquivalent: ""); i.target = self; i.representedObject = onlyApp } else { fill(m) }
        return m
    }

    private var thumbnails: [UInt64: NSMenuItem] = [:]   // those of the open menu
    private func fill(_ menu: NSMenu) {
        menu.removeAllItems(); thumbnails = [:]
        if separate { let i = menu.addItem(withTitle: loc("Launcher…  \(HotKey.text)"), action: #selector(showLauncher), keyEquivalent: ""); i.target = self; if files.ready { menu.addItem(withTitle: loc("Files on \(host)"), action: #selector(showFiles), keyEquivalent: "").target = self }; menu.addItem(.separator()) }
        if let t = trouble { menu.addItem(withTitle: t, action: nil, keyEquivalent: "").isEnabled = false; return }
        if tops.isEmpty { menu.addItem(withTitle: loc("No window open on \(host)"), action: nil, keyEquivalent: "").isEnabled = false }
        for w in tops {
            let t = w.shortTitle
            let i = menu.addItem(withTitle: t.count > 60 ? String(t.prefix(59)) + "…" : t, action: #selector(pick(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = w.id; i.state = mirror(w.id) == nil ? .off : .on; i.subtitle = w.minimized ? loc("\(w.app), minimized") : w.app; i.show(thumbnail(w.id)); thumbnails[w.id] = i
        }
        guard separate, !programs.isEmpty else { return }
        menu.addItem(.separator())
        let all = NSMenu(); menu.addItem(withTitle: loc("Open an App on \(host)"), action: nil, keyEquivalent: "").submenu = all
        for p in programs { let i = all.addItem(withTitle: p.name, action: #selector(start(_:)), keyEquivalent: ""); i.target = self; i.representedObject = p.id; i.show(catalog.icons[p.id].map { let c = $0.copy() as! NSImage; c.size = NSSize(width: 18, height: 18); return c }) }
    }
    /// A window seen from far, the icon of its program in the corner; always the same size, so that the menu does not move when pictures arrive.
    private func thumbnail(_ id: UInt64) -> NSImage {
        let p = catalog.previews[id], icon = windows.first { $0.id == id }.flatMap { catalog.icons[$0.appId] }
        return NSImage(size: NSSize(width: 104, height: 66), flipped: false) { all in
            let box = all.insetBy(dx: 5, dy: 5), s = p?.size ?? NSSize(width: 16, height: 10), k = min(box.width / s.width, box.height / s.height)
            let r = NSRect(x: box.midX - s.width * k / 2, y: box.midY - s.height * k / 2, width: s.width * k, height: s.height * k), shape = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
            NSGraphicsContext.saveGraphicsState()
            let d = NSShadow(); d.shadowColor = NSColor.black.withAlphaComponent(0.35); d.shadowBlurRadius = 3; d.shadowOffset = NSSize(width: 0, height: -1); d.set()
            NSColor.windowBackgroundColor.setFill(); shape.fill()
            NSGraphicsContext.restoreGraphicsState()
            NSGraphicsContext.saveGraphicsState(); shape.addClip(); NSGraphicsContext.current?.imageInterpolation = .high; p?.draw(in: r); NSGraphicsContext.restoreGraphicsState()
            icon?.draw(in: NSRect(x: all.maxX - 26, y: 0, width: 26, height: 26))
            return true
        }
    }
    @objc private func showSettings() { MainActor.assumeIsolated { SettingsWindow.show(self) } }
    @objc private func showFiles() { files.show() }
    @objc private func overview() { releaseKeys(); link.tell(["overview": 1]) }
    @objc private func toggleFit(_ i: NSMenuItem) { guard let desktop else { return }; desktop.fits.toggle(); i.state = desktop.fits ? .on : .off }
    @objc func showLauncher() { launcher.show() }
    @objc private func pick(_ i: NSMenuItem) { if let id = i.representedObject as? UInt64, let w = windows.first(where: { $0.id == id }) { open(w) } }
    @objc private func start(_ i: NSMenuItem) { if let id = i.representedObject as? String { openApp(id, window: nil) } }
    @objc private func launch(_ i: NSMenuItem) { if let id = i.representedObject as? String { link.tell(["launch": id]) } }
    @objc private func detach() { if let m = NSApp.keyWindow?.contentView as? Mirror { detached.insert(m.info.id); close(m) } }
    @objc private func quitBoth() {
        for w in windows where w.appId == onlyApp && !w.popup { if let m = mirror(w.id) { link.send("Q", m.sid) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [self] in if !windows.contains(where: { $0.appId == onlyApp }) { NSApp.terminate(nil) } }   // else it is asking something
    }
    private let filler = LoginFiller()
    @objc private func fillLogin() {
        guard let m = front else { return }
        filler.run(on: m.window_) { [self] u, p in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [self] in   // the PC's window has the focus again
                if !u.isEmpty { type(u, secret: true) }
                if !u.isEmpty, !p.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [self] in tap(Combo(code: 15)) } }
                if !p.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + (u.isEmpty ? 0 : 0.3)) { [self] in type(p, secret: true) } }
            }
        }
    }

    // MARK: Tests

    private var replayed = 0
    /// Lines played as real AppKit events of that window:
    /// click|rclick|dclick <title> <x> <y>, key <title> <mac key code> [cmd,shift,option,control], drag <title> x y dx dy,
    /// pull <title> dx dy [left] [top] [back] (an edge), open <title>, pick <words>, cancel, press <button> [text], size <title> w h, text <title> <words>, files <title> <path>
    private func replay() {
        guard let inputFile, let text = try? String(contentsOfFile: inputFile, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n").map(String.init)
        let new = lines.dropFirst(replayed); replayed = lines.count
        for l in new {
            let a = l.split(separator: " ").map(String.init), t = ProcessInfo.processInfo.systemUptime, rest = a.dropFirst().joined(separator: " ")
            switch a[0] {
            case "pick": menu?.pick(rest) ?? log("replay: no menu"); continue
            case "cancel": menu?.cancel(); continue
            case "bar": burger?.play(rest); continue
            case "front": mirrors.values.first { $0.isTop }.map(inFront); continue
            case "action": Task { @MainActor in await Actions.play(a.count > 1 ? a[1] : "", a.dropFirst(2).joined(separator: " ")) }; continue
            case "launcher": rest == "hide" ? launcher.hide() : launcher.show(choosing: rest == "choose"); continue
            case "choose", "unchoose": choose(rest, a[0] == "choose"); continue
            case "search": catalog.query = rest; log("found \(catalog.shownWindows.map(\.title)) \(catalog.shownPrograms.map(\.name))"); continue
            case "move": a.dropFirst().forEach { catalog.move($0 == "left" ? .left : $0 == "right" ? .right : $0 == "up" ? .up : .down) }; log("selected \(catalog.selected) of \(catalog.shownWindows.count) + \(catalog.shownPrograms.count)"); continue
            case "there": openers.openThere(rest.components(separatedBy: "|").map { URL(fileURLWithPath: $0) }); continue
            case "dark": NSApp.appearance = NSAppearance(named: .darkAqua); continue
            case "speak": MainActor.assumeIsolated { SettingsModel(self).speak(rest, sure: true) }; continue
            case "settings": MainActor.assumeIsolated { SettingsWindow.show(self, a.count > 1 ? SettingsModel.Page(rawValue: a[1]) : nil) }; continue
            case "openers": for k in Kind.known { log("opens \(k.name) \(openers.of(k).name) \(k.with ?? "")"); if a.count > 2, k.name.hasPrefix(a[1]), let n = Int(a[2]) { openers.set(k, Place.allCases[n]) } }
                for (id, name) in programsNow(and: Array(openers.programs.keys)) { log("opens \(name) \(openers.programs[id]?.name ?? "-")"); if a.count > 2, name.hasPrefix(a[1]), let n = Int(a[2]) { openers.set(id, n == 0 ? nil : Place.allCases[n - 1]) } }
                continue
            case "enter": launcher.open(catalog.selected); continue
            case "press-key": for k in a.dropFirst().compactMap(UInt16.init) { if let p = launcher.panel, let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: t, windowNumber: p.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: k) { p.sendEvent(e) } }; log("launcher visible \(launcher.visible), selected \(catalog.selected)"); continue
            case "mode": if let m = Mode(rawValue: rest) { choose(m) }; continue
            case "copy": NSPasteboard(name: .init(option("--pasteboard") ?? "essai")).clearContents(); NSPasteboard(name: .init(option("--pasteboard") ?? "essai")).setString(rest, forType: .string); continue
            case "screen": if let w = desktop?.window_, a.count > 2 { rest == "full" ? w.toggleFullScreen(nil) : w.setContentSize(NSSize(width: Double(a[1])!, height: Double(a[2])!)) }; continue
            case "fits": desktop?.fits = rest == "1"; continue
            case "overview": overview(); continue
            case "menu": if let m = status?.menu { RunLoop.main.perform { m.popUp(positioning: nil, at: NSPoint(x: 80, y: 900), in: nil) }; DispatchQueue.main.asyncAfter(deadline: .now() + 3) { m.cancelTracking() } }; continue
            case "open": if let w = windows.first(where: { !$0.popup && ($0.app + $0.title).localizedCaseInsensitiveContains(rest) }) { open(w) } else { log("replay: no window \(rest)") }; continue
            case "press": let d = system ?? questions.values.first { $0.open } ?? inside.values.first { $0.open }; d?.press(a[1], a.count > 2 ? a[2] : nil) ?? log("replay: no dialog"); continue
            default: break
            }
            guard a.count > 2, let m: RemoteView = (a[1] == "Bureau" ? desktop : nil) ?? mirrors.values.first(where: { $0.isTop && ($0.info.app + $0.info.title).localizedCaseInsensitiveContains(a[1]) }) ?? mirrors.values.first(where: { ($0.info.app + $0.info.title).localizedCaseInsensitiveContains(a[1]) }) else { log("replay: no window for \(l)"); continue }
            let n = m.window_.windowNumber, num = a.dropFirst(2).compactMap(Double.init)
            func mouse(_ k: NSEvent.EventType, _ x: Double, _ y: Double, _ dt: Double, _ count: Int = 1) {
                if let e = NSEvent.mouseEvent(with: k, location: m.convert(NSPoint(x: x, y: y), to: nil), modifierFlags: [], timestamp: t + dt, windowNumber: n, context: nil, eventNumber: 0, clickCount: count, pressure: 1) { NSApp.postEvent(e, atStart: false) }
            }
            switch a[0] {
            case "click" where num.count > 1: mouse(.leftMouseDown, num[0], num[1], 0); mouse(.leftMouseUp, num[0], num[1], 0.05)
            case "dclick" where num.count > 1: for i in 0..<2 { mouse(.leftMouseDown, num[0], num[1], Double(i) * 0.1, i + 1); mouse(.leftMouseUp, num[0], num[1], Double(i) * 0.1 + 0.05, i + 1) }
            case "rclick" where num.count > 1: mouse(.rightMouseDown, num[0], num[1], 0); mouse(.rightMouseUp, num[0], num[1], 0.05)
            case "size" where num.count > 1: var f = m.window_.frame; f.origin.y += f.height - num[1]; f.size = NSSize(width: num[0], height: num[1]); m.window_.setFrame(f, display: true)
            case "place" where num.count > 1: m.window_.setFrameOrigin(NSPoint(x: num[0], y: num[1] < 0 ? (NSScreen.screens.first { $0.frame.minX <= num[0] && num[0] < $0.frame.maxX }?.visibleFrame.minY ?? 0) + 40 : num[1]))
            case "zoom": m.window_.zoom(nil)
            case "pull" where num.count > 1:   // an edge or a corner, like a hand: pull <title> dx dy [left] [top]; there and back with "back"
                func later(_ dt: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + dt, execute: f) }
                let w = m.window_, s = w.frame, left = a.contains("left"), top = a.contains("top"), back = a.contains("back"), steps = 60
                let p = NSPoint(x: left ? s.minX + 1 : s.maxX - 1, y: num[1] == 0 ? s.midY : top ? s.maxY - 1 : s.minY + 1)
                func hand(_ k: NSEvent.EventType, _ i: Int) {   // the window moves under the mouse
                    let part = Double(i) / Double(steps), z = back ? 1 - abs(2 * part - 1) : part, q = NSPoint(x: p.x + num[0] * z, y: p.y - num[1] * z)
                    if let e = NSEvent.mouseEvent(with: k, location: w.convertPoint(fromScreen: q), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: n, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
                    if dumpDir != nil { log("hand \(Int(q.x)),\(Int(q.y)) window \(w.frame) picture \(m.frameSize_) live \(w.inLiveResize)") }
                }
                hand(.leftMouseDown, 0); for i in 1...steps { later(0.05 + Double(i) / 60) { hand(.leftMouseDragged, i) } }; later(1.15) { hand(.leftMouseUp, steps) }; later(1.8) { hand(.mouseMoved, steps) }
            // bench <title> keys <n> | scroll <seconds>: what a hand would feel, in one line
            case "bench" where num.count > 0: bench(m, a[2], num[0])
            case "secret": type(a.dropFirst(2).joined(separator: " "), secret: true)
            case "text": m.insertText(a.dropFirst(2).joined(separator: " "), replacementRange: NSRange(location: NSNotFound, length: 0))
            case "bundle": pending[a[2]] = (nil, .front); link.tell(["icon": a[2]])
            case "files": pasteFiles(a.dropFirst(2).joined(separator: " ").components(separatedBy: "|").map { URL(fileURLWithPath: $0) })
            // drop|hover <title> x y <steps> <path|path>, or =text; took: what was dragged out of the last window
            case "drop" where a.count > 5, "hover" where a.count > 5:
                let what = a.dropFirst(5).joined(separator: " ")
                TestDrag(m, files: what.components(separatedBy: "|"), text: what.hasPrefix("=") ? String(what.dropFirst()) : nil).play(m, NSPoint(x: num[0], y: num[1]), steps: Int(num[2]), drop: a[0] == "drop")
            case "took": log("took \(tookOut.map { w in w.writableTypes(for: .general).map { "\($0.rawValue)=\((w as? NSPasteboardItem)?.string(forType: $0) ?? "")" } })"); if a.count > 1 { tookOut.forEach { ($0 as? Promise)?.write(in: URL(fileURLWithPath: a[1])) } }
            case "lights": log("lights \(a[2]): \((m as? Mirror)?.describeLights() ?? "")")
            case "point" where num.count > 1: if let e = NSEvent.mouseEvent(with: .mouseMoved, location: m.convert(NSPoint(x: num[0], y: num[1]), to: nil), modifierFlags: [], timestamp: t, windowNumber: n, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) { m.mouseMoved(with: e) }
            case "drag" where num.count > 3:   // at the speed of a hand
                func later(_ dt: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + dt, execute: f) }
                let slow = num.count > 4 ? num[4] : 1   // then how many times slower
                mouse(.leftMouseDown, num[0], num[1], 0); for i in 1...20 { later(0.1 + Double(i) * 0.02 * slow) { mouse(.leftMouseDragged, num[0] + num[2] * Double(i) / 20, num[1] + num[3] * Double(i) / 20, 0) } }; later(0.2 + 0.4 * slow) { mouse(.leftMouseUp, num[0] + num[2], num[1] + num[3], 0) }
            case "light": ((m as? Mirror)?.closer ?? m.window_.standardWindowButton(a[2] == "close" ? .closeButton : a[2] == "min" ? .miniaturizeButton : .zoomButton))?.performClick(nil)
            case "alttab":
                func post(_ k: NSEvent.EventType, _ code: Int, _ f: NSEvent.ModifierFlags) { if let e = NSEvent.keyEvent(with: k, location: .zero, modifierFlags: f, timestamp: t, windowNumber: n, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code)) { NSApp.postEvent(e, atStart: false) } }
                for (i, f) in [{ post(.flagsChanged, kVK_Option, .option) }, { post(.keyDown, kVK_Tab, .option); post(.keyUp, kVK_Tab, .option) }, { post(.keyDown, kVK_Tab, .option); post(.keyUp, kVK_Tab, .option) }, { post(.flagsChanged, kVK_Option, []) }].enumerated() { DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.2, execute: f) }
            case "key" where UInt16(a[2]) != nil:
                let code = UInt16(a[2])!, names = a.count > 3 ? a[3].split(separator: ",").map(String.init) : []
                let table: [(String, NSEvent.ModifierFlags, UInt, Int)] = [("cmd", .command, 0x8, kVK_Command), ("shift", .shift, 0x2, kVK_Shift), ("option", .option, 0x20, kVK_Option), ("control", .control, 0x1, kVK_Control)]
                var raw: UInt = 0
                func post(_ k: NSEvent.EventType, _ c: UInt16) {
                    let chars = k == .flagsChanged ? "" : (UCKey.char(c) ?? "")
                    if let e = NSEvent.keyEvent(with: k, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: raw), timestamp: t, windowNumber: n, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: c) { NSApp.postEvent(e, atStart: false) }
                }
                let held = table.filter { names.contains($0.0) }
                for x in held { raw |= x.1.rawValue | x.2; post(.flagsChanged, UInt16(x.3)) }
                post(.keyDown, code); post(.keyUp, code)
                for x in held.reversed() { raw &= ~(x.1.rawValue | x.2); post(.flagsChanged, UInt16(x.3)) }
            default: log("replay: ? \(l)")
            }
        }
    }

    // MARK: Measurements

    private func bench(_ m: RemoteView, _ what: String, _ n: Double) {
        func later(_ dt: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + dt, execute: f) }
        func q(_ l: [Double], _ p: Double) -> Int { l.isEmpty ? -1 : Int(l.sorted()[Int(Double(l.count - 1) * p)].rounded()) }
        let t0 = nowMicros(); m.shots = []; var at = 0.05
        if what == "keys" {
            var sent: [UInt64] = []
            for i in 0..<Int(n) {
                later(at) { [self] in let c = UInt32(30 + i % 8); sent.append(nowMicros()); link.send("K") { $0.put(c); $0.put(UInt8(1)) }; link.send("K") { $0.put(c); $0.put(UInt8(0)) } }
                at += 0.14 + Double.random(in: 0...0.05)
            }
            // Until the picture that shows it, or one filmed after it, is there.
            later(at + 1.5) { [self] in
                // 20 ms of doubt about that half: the pictures of the key before are older than that, and skipping the right one would count the next key.
                let half = (link.state?.best_rtt ?? clock?.rtt ?? 0) / 2 - 20_000
                let d = sent.compactMap { t in m.shots.first { Double($0.captured) > Double(t) + half }.map { Double($0.shown - t) / 1000 } }
                log("bench keys: \(d.count) of \(sent.count), key to picture med \(q(d, 0.5)) p95 \(q(d, 0.95)) max \(q(d, 1)) ms, rtt \(Int((link.state?.best_rtt ?? clock?.rtt ?? 0) / 1000))")
            }
        } else {
            // Not asyncAfter: macOS groups those of an app that is not in front.
            let t = DispatchSource.makeTimerSource(flags: .strict, queue: .global(qos: .userInteractive)), sid = m.sid; var i = 0
            t.schedule(deadline: .now() + at, repeating: 1 / 120.0, leeway: .nanoseconds(0))
            t.setEventHandler { [self] in link.send("A", sid) { $0.put(Float(0)); $0.put(Float(i % 240 < 150 ? 14 : -14)); $0.put(UInt8(4)) }; i += 1; if Double(i) > n * 120 { t.cancel() } }
            t.resume()
            later(at + n + 1.5) { [self] in
                let s = m.shots.filter { $0.shown > t0 + 250_000 && Double($0.captured) < Double(t0) + n * 1e6 }, gaps = zip(s, s.dropFirst()).map { Double($1.shown - $0.shown) / 1000 }, age = s.map { Double($0.shown) - Double($0.captured) }.map { $0 / 1000 }
                let secs = Double((s.last?.shown ?? 1) - (s.first?.shown ?? 0)) / 1e6
                log("bench scroll: \(Int(Double(s.count) / max(secs, 0.01))) pictures/s, gap p95 \(q(gaps, 0.95)) max \(q(gaps, 1)) ms, filmed to shown med \(q(age, 0.5)) p95 \(q(age, 0.95)) max \(q(age, 1)) ms, \(s.isEmpty ? 0 : s.map(\.bytes).reduce(0, +) / s.count / 1024) kB each, rtt \(Int((clock?.rtt ?? 0) / 1000))")
            }
        }
    }

    private func writeStats() {
        guard let statsFile else { return }
        let n = link.state
        var lines: [String] = ["{\"rtt_ms\":\((clock?.rtt ?? 0) / 1000),\"udp\":\(n != nil),\"loss\":\(n?.loss ?? 0)}", sound.stats()]
        for m in Array(mirrors.values) + (desktop.map { [$0] } ?? []) as [RemoteView] {
            let l = m.latencies.sorted(); m.latencies = []
            let i = (m as? Mirror)?.info
            lines.append("{\"sid\":\(m.sid),\"window\":\(m.window_.windowNumber),\"app\":\"\(i?.appId ?? desktopId)\",\"popup\":\(i?.popup ?? false),\"size\":[\(Int(m.frameSize_.width)),\(Int(m.frameSize_.height))],\"frames\":\(m.frames),\"n\":\(l.count),\"med\":\(l.isEmpty ? 0 : l[l.count / 2]),\"p95\":\(l.isEmpty ? 0 : l[Int(Double(l.count - 1) * 0.95)])}")
        }
        let text = "\(Int(Date().timeIntervalSince1970)) " + lines.joined(separator: " ") + "\n"
        if let h = FileHandle(forWritingAtPath: statsFile) { h.seekToEndOfFile(); h.write(text.data(using: .utf8)!); try? h.close() } else { try? text.write(toFile: statsFile, atomically: true, encoding: .utf8) }
    }
}

extension NSMenuItem {
    /// macOS 27 hides the pictures of menus unless told that they matter.
    func show(_ i: NSImage?) { image = i; if #available(macOS 27, *) { preferredImageVisibility = .visible } }
}
