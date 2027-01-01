import AppKit

// MARK: - Windows, desktop, or both

/// The id of the small app that shows the whole desktop; the others have the id of their program.
let desktopId = "@bureau"
let isDesktop = onlyApp == desktopId
/// Settings and messages shared by Tuxlight and the apps it makes.
let shared: UserDefaults = channel.isEmpty && Bundle.main.bundleIdentifier == bundleId ? .standard : UserDefaults(suiteName: bundleId + channel) ?? .standard

/// Sent between our apps.
enum Signal: String {
    case mode    // it changed: its new name
    case bring   // put this program in front on the PC: its id, or "id window"
    case close   // close the windows of this program
    case leave   // this program has no window left: its icon goes away
    case choose  // put this program in Spotlight, or take it out: "1 id", "0 id"
    case copy    // a large one begins: Tuxlight opens the connection for them (Copies.swift)
    case giveWay // somebody types behind a queue of so many ms, where the way takes so many without it: copies slow down

    func send(_ s: String) { DistributedNotificationCenter.default().postNotificationName(name, object: s, deliverImmediately: true) }
    func hear(_ f: @escaping (String) -> Void) { DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { n in if let s = n.object as? String { f(s) } } }
    private var name: Notification.Name { .init("\(bundleId)\(channel).\(rawValue)") }
}

enum Mode: String, CaseIterable {
    case windows, desktop, both

    var name: String { switch self { case .windows: "Fenêtres"; case .desktop: "Bureau"; case .both: "Hybride" } }
    var hint: String {
        switch self {
        case .windows: "Chaque fenêtre de \(host) est une fenêtre du Mac"
        case .desktop: "Tout le bureau de \(host) dans une fenêtre"
        case .both: "Le bureau dans une fenêtre, ses apps dans le Dock"
        }
    }
    var symbol: String { switch self { case .windows: "macwindow.on.rectangle"; case .desktop: "display"; case .both: "dock.rectangle" } }

    private static var saved: Mode { shared.string(forKey: "mode").flatMap(Mode.init) ?? .windows }
    /// Without the desktop there are only windows, whatever was written before a crash or a restart.
    static var current: Mode { Bundles.running(desktopId) == nil && !isDesktop ? .windows : saved }
    static func change(_ m: Mode) { shared.set(m.rawValue, forKey: "mode"); Signal.mode.send(m.rawValue) }
    static func heard(_ f: @escaping (Mode) -> Void) { Signal.mode.hear { if let m = Mode(rawValue: $0) { f(m) } } }

    static func items(_ now: Mode, _ target: AnyObject, _ action: Selector) -> [NSMenuItem] {
        allCases.map { m in
            let i = NSMenuItem(title: "Mode \(m.name)", action: action, keyEquivalent: "")
            i.target = target; i.representedObject = m.rawValue; i.state = m == now ? .on : .off; i.toolTip = m.hint
            i.show(NSImage(systemSymbolName: m.symbol, accessibilityDescription: nil)); return i
        }
    }
}

// MARK: - A program of the PC that is only an icon in the Dock

/// While its windows stay on the desktop: a click on the icon brings them forward there.
final class Stub: NSObject, NSApplicationDelegate {
    private let program: String, name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? appName
    private var leaving = false, last = 0.0
    init(_ p: String) { program = p }

    func applicationDidFinishLaunching(_ n: Notification) {
        let main = NSMenu(), i = NSMenuItem(), m = NSMenu(title: name); i.submenu = m; main.addItem(i); NSApp.mainMenu = main
        m.addItem(withTitle: "Masquer \(name)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        m.addItem(withTitle: "Quitter \(name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        Signal.leave.hear { [unowned self] in if $0 == program { leave() } }
        Mode.heard { [unowned self] in if $0 != .both { leave() } }
        if !CommandLine.arguments.contains("--silent") { bring() }   // opened by hand
        if Mode.current != .both { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [self] in leave() } }
    }
    private func leave() { leaving = true; NSApp.terminate(nil) }
    private func bring(_ window: String? = nil) {
        let now = ProcessInfo.processInfo.systemUptime
        if window == nil, now - last < 0.4 { return }
        last = now; Signal.bring.send(window.map { "\(program) \($0)" } ?? program)
        if let u = Bundles.existing(desktopId) { Bundles.open(u, appId: desktopId, window: nil) }
    }
    func applicationDidBecomeActive(_ n: Notification) {
        // The desktop was just hidden and macOS went on to us: nothing to show either.
        if Bundles.running(desktopId)?.isHidden != false { NSApp.hide(nil) } else { bring() }
    }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { bring(); return false }
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        // Asked by the user, and not because the Mac session ends: the program quits on the PC.
        let why = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(0x7768793F))   // 'why?'
        if !leaving, why == nil { Signal.close.send(program) }
        return .terminateNow
    }
    func applicationDockMenu(_ s: NSApplication) -> NSMenu? {
        let m = NSMenu()
        for w in Stub.windows[program] ?? [] where w.count == 2 { let i = m.addItem(withTitle: w[1].isEmpty ? name : w[1], action: #selector(pick(_:)), keyEquivalent: ""); i.target = self; i.representedObject = w[0] }
        return m
    }
    @objc private func pick(_ i: NSMenuItem) { bring(i.representedObject as? String) }

    /// program -> its windows, [id, title]; written by Tuxlight.
    static var windows: [String: [[String]]] {
        get { shared.dictionary(forKey: "windows") as? [String: [[String]]] ?? [:] }
        set { if newValue.isEmpty { shared.removeObject(forKey: "windows") } else { shared.set(newValue, forKey: "windows") } }
    }
}
