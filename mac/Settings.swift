import AVFoundation
import ServiceManagement
import SwiftUI
import UserNotifications

// MARK: - The settings, laid out like those of macOS

final class SettingsWindow: NSObject, NSWindowDelegate {
    private static var open: SettingsWindow?
    private let window: NSWindow, model: SettingsModel
    @MainActor private init(_ app: Controller) {
        model = SettingsModel(app)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 600), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.title = loc("Settings"); window.toolbarStyle = .unified; window.isReleasedWhenClosed = false; window.delegate = self; window.contentMinSize = NSSize(width: 700, height: 440)
        window.contentViewController = NSHostingController(rootView: SettingsView(model: model)); window.setContentSize(NSSize(width: 780, height: 600)); window.center(); window.setFrameAutosaveName("settings")
    }
    @MainActor static func show(_ app: Controller, _ page: SettingsModel.Page? = nil) {
        if open == nil { open = SettingsWindow(app) }
        if let page { open!.model.page = page }
        open!.model.watch(true); if quiet { return open!.window.orderBack(nil) }
        NSApp.setActivationPolicy(.regular); open!.window.makeKeyAndOrderFront(nil); NSApp.activate()
    }
    /// In the Dock while one of these windows is open, in the menu bar only the rest of the time.
    static func settle() { DispatchQueue.main.async { if open == nil, WelcomeWindow.open == nil, onlyApp == nil { NSApp.setActivationPolicy(.accessory) } } }
    func windowWillClose(_ n: Notification) { MainActor.assumeIsolated { model.watch(false) }; SettingsWindow.open = nil; SettingsWindow.settle() }
}

@MainActor final class SettingsModel: ObservableObject {
    enum Page: String, CaseIterable, Identifiable {
        case pc, general, windows, apps, files, sharing, connection, about
        var id: String { rawValue }
        var title: String { switch self { case .pc: host; case .general: loc("General"); case .windows: loc("Windows and Desktop"); case .apps: "Apps"; case .files: loc("Files"); case .sharing: loc("Sharing"); case .connection: loc("Connection"); case .about: loc("About") } }
        var symbol: String { switch self { case .pc: "desktopcomputer"; case .general: "gearshape.fill"; case .windows: "macwindow.on.rectangle"; case .apps: "square.grid.3x3.fill"; case .files: "folder.fill"; case .sharing: "arrow.left.arrow.right"; case .connection: "network"; case .about: "info" } }
        var color: Color { switch self { case .pc, .general, .about: .gray; case .windows: .indigo; case .apps: .purple; case .files: .cyan; case .sharing: .green; case .connection: .blue } }
        /// What a search finds it by.
        var words: String { switch self {
            case .pc: loc("pc computer system version reinstall change uninstall remove"); case .general: loc("open login startup shortcut launcher keyboard language"); case .windows: loc("mode desktop hybrid retina sharpness screen")
            case .apps: loc("spotlight applications programs"); case .files: loc("finder disk open pdf images type"); case .sharing: loc("clipboard copy paste notifications microphone sound")
            case .connection: loc("network udp ssh latency speed"); case .about: loc("version license github") } }
    }
    unowned let app: Controller
    @Published var page: Page? = .general
    @Published var facts: Facts?
    @Published var recording = false
    @Published var bell = UNAuthorizationStatus.notDetermined
    @Published var delays: [Double] = []
    private var timer: Timer?, keys: Any?
    init(_ a: Controller) { app = a }

    /// Shown as it changes: the connection, and what macOS allows.
    func watch(_ on: Bool) {
        timer?.invalidate(); timer = nil; record(false)
        guard on else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }; RunLoop.main.add(t, forMode: .common); timer = t; look()
        if facts == nil { Task { facts = try? await Setup.look(host) } }
    }
    private func look() {
        if let d = app.delay { delays = (delays + [d]).suffix(60) }
        objectWillChange.send()
        UNUserNotificationCenter.current().getNotificationSettings { s in let v = s.authorizationStatus; DispatchQueue.main.async { [weak self] in if self?.bell != v { self?.bell = v } } }
    }
    func bind<T>(_ get: @escaping () -> T, _ set: @escaping (T) -> Void) -> Binding<T> { Binding(get: get) { [weak self] v in set(v); self?.objectWillChange.send() } }

    /// The next keys are the shortcut of the launcher.
    func record(_ on: Bool) {
        recording = on; if let keys { NSEvent.removeMonitor(keys) }; keys = nil
        guard on else { return }
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if e.keyCode != 53, !HotKey.set(e) { NSSound.beep(); return nil }
            self?.app.catalog.shortcut = HotKey.text; self?.record(false); return nil
        }
    }
    /// Nothing of Tuxlight stays on the PC; the app can then go to the bin.
    func leave() {
        let a = NSAlert(); a.messageText = loc("Remove Tuxlight from \(host)?"); a.informativeText = loc("This removes the program, the GNOME extension and this Mac's key from the PC, and its apps from the Dock. Your files are not touched.")
        a.addButton(withTitle: loc("Remove")).hasDestructiveAction = true; a.addButton(withTitle: loc("Cancel"))
        guard a.runModal() == .alertFirstButtonReturn else { return }
        again = loc("Removing…"); app.quiesce()
        Task {
            let ok = await Setup.leave(host), b = NSAlert()
            b.messageText = ok ? loc("Tuxlight has been removed from \(host)") : loc("\(host) is not responding"); b.informativeText = ok ? loc("You can move the app to the Trash, or open it again to choose another PC.") : loc("Everything is gone from the Mac, but the Linux part is still on the PC.")
            b.runModal(); NSApp.terminate(nil)
        }
    }
    /// Apps read their language when they start: this one and those of the PC start again.
    func speak(_ l: String?, sure: Bool = false) {
        guard l != Language.chosen else { return }
        Language.chosen = l
        let a = NSAlert(); a.messageText = loc("Restart Tuxlight to change its language?"); a.informativeText = loc("Windows from \(host) come back in a few seconds. Nothing is closed on the PC.")
        a.addButton(withTitle: loc("Restart")); a.addButton(withTitle: loc("Later")).keyEquivalent = "\u{1b}"
        guard sure || a.runModal() == .alertFirstButtonReturn else { return }
        let open = Bundles.programs(); app.quiesce(); Setup.restart(["--background"] + (open.isEmpty ? [] : ["--reopen", open.joined(separator: "|")]))
    }
    /// The PC side again, from this app.
    @Published var again: String?
    func reinstall() {
        guard again == nil else { return }
        again = loc("Installing…")
        Task {
            do {
                let f = try await Setup.look(host); try Setup.judge(f); try await Setup.send(host) { _ in }
                let l = try await Setup.lacks(host, f); if !l.isEmpty { throw Trouble(title: loc("Missing libraries"), text: l.joined(separator: ", "), command: "sudo apt install \(l.joined(separator: " "))") }
                again = loc("Waiting for a quiet moment on the PC…"); try await Setup.place(host); _ = await Setup.start(host); Setup.adopt(host); Setup.restart(["--background"])
            } catch { again = nil; let t = error as? Trouble, a = NSAlert(); a.messageText = t?.title ?? loc("It did not work"); a.informativeText = (t?.text ?? error.localizedDescription) + (t?.command.map { "\n\n\($0)" } ?? ""); a.runModal() }
        }
    }
}

// MARK: - The view

private struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @State private var query = ""
    @State private var apps = ""
    private var app: Controller { model.app }

    var body: some View {
        NavigationSplitView {
            List(selection: $model.page) {
                if query.isEmpty { machine.tag(SettingsModel.Page.pc).padding(.vertical, 4) }
                ForEach(groups, id: \.self) { g in Section { ForEach(g) { p in Label { Text(p.title) } icon: { Tile(p.symbol, p.color) }.tag(p) } } }
            }
            .listStyle(.sidebar).searchable(text: $query, placement: .sidebar, prompt: loc("Search")).toolbar(removing: .sidebarToggle)
            .frame(minWidth: 225).navigationSplitViewColumnWidth(230)
        } detail: {
            Group {
                switch model.page ?? .general {
                case .pc: pc
                case .general: general
                case .windows: windows
                case .apps: programs
                case .files: files
                case .sharing: sharing
                case .connection: connection
                case .about: about
                }
            }.formStyle(.grouped).navigationTitle((model.page ?? .general).title)
        }.frame(minWidth: 700, minHeight: 440)
    }
    private var groups: [[SettingsModel.Page]] {
        if query.isEmpty { return [[.general, .windows, .apps], [.files, .sharing, .connection], [.about]] }
        func plain(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }
        return [SettingsModel.Page.allCases.filter { p in plain(query).split(separator: " ").allSatisfy { plain(p.title + " " + p.words).contains($0) } }]
    }
    /// Where macOS shows the account.
    private var machine: some View {
        HStack(spacing: 10) {
            Image(nsImage: Art.icon).resizable().frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 1) {
                Text(host).fontWeight(.semibold).lineLimit(1)
                HStack(spacing: 5) { Circle().fill(app.isConnected ? .green : .orange).frame(width: 7, height: 7); Text(app.isConnected ? loc("Connected") : loc("Connecting…")).font(.callout).foregroundStyle(.secondary) }
            }
        }
    }

    // MARK: Pages

    private var pc: some View {
        Form {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: "desktopcomputer").font(.system(size: 54, weight: .thin)).foregroundStyle(.secondary).padding(.top, 6)
                    Text(host).font(.title2.weight(.semibold))
                    Text(app.trouble ?? loc("Connected")).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity).padding(.vertical, 8)
            }
            Section {
                LabeledContent(loc("System"), value: model.facts?.system ?? "…")
                LabeledContent(loc("Desktop"), value: model.facts.map { "GNOME \($0.gnome)" } ?? "…")
                LabeledContent(loc("Memory"), value: (model.facts.flatMap { Double($0["memory"]) }).map { loc("\(Int(($0 / 1_048_576).rounded())) GB") } ?? "…")
                LabeledContent(loc("User"), value: model.facts?["user"] ?? "…")
            }
            Section {
                row(loc("Linux part of Tuxlight"), model.again ?? (Setup.complete ? loc("Installed from this Mac, in the home folder") : loc("This app was built without it"))) { if model.again != nil { ProgressView().controlSize(.small) } else { Button(loc("Reinstall")) { model.reinstall() }.disabled(!Setup.complete) } }
                row(loc("Another PC"), loc("Opens the welcome screen and installs it from here")) { Button(loc("Change…")) { WelcomeWindow.show() } }
            }
            Section {
                row(loc("Remove Tuxlight from the PC"), loc("Puts it back the way it was")) { Button(loc("Remove…"), role: .destructive) { model.leave() }.disabled(model.again != nil) }
            }
        }
    }

    private var general: some View {
        Form {
            Section {
                VStack(spacing: 8) {
                    Tile("gearshape.fill", .gray, 52)
                    Text(loc("General")).font(.title2.weight(.bold))
                    Text(loc("How Tuxlight starts, and how to open the apps on \(host).")).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity).padding(.vertical, 8)
            }
            Section {
                Picker(loc("Language"), selection: model.bind({ Language.chosen }) { model.speak($0) }) { Text(loc("Same as the Mac")).tag(String?.none); Divider(); ForEach(Language.all.sorted { $0.key < $1.key }, id: \.key) { Text($0.value).tag(String?.some($0.key)) } }
                Toggle(loc("Open at login"), isOn: model.bind({ SMAppService.mainApp.status == .enabled }) { on in do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { log("login item: \(error)"); NSSound.beep() } })
            }
            Section {
                row(loc("Launcher shortcut"), loc("Windows and apps on \(host), from anywhere")) {
                    Button { model.record(!model.recording) } label: { Text(model.recording ? loc("Type the keys…") : HotKey.text).font(.system(.body, design: .rounded).weight(.medium)).frame(minWidth: 70) }.foregroundStyle(model.recording ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                }
                LabeledContent(loc("Launcher")) { Button(loc("Open")) { app.showLauncher() } }
            }
        }
    }

    private var windows: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 14) { ForEach(Mode.allCases, id: \.self) { m in ModeCard(mode: m, on: app.mode == m) { app.choose(m); model.objectWillChange.send() } } }.padding(.vertical, 6)
            } header: { Text(loc("Display")) } footer: { Text(app.mode.hint + ".").foregroundStyle(.secondary) }
            Section {
                toggle(loc("Retina sharpness"), loc("The PC draws its windows at the Mac's resolution"), { app.sharp }) { shared.set($0, forKey: "sharp"); app.askScreen() }
            }
        }
    }

    private var programs: some View {
        Form {
            Section {
                TextField(loc("Search"), text: $apps, prompt: Text(loc("Search for an app"))).labelsHidden().textFieldStyle(.roundedBorder)
                ForEach(list, id: \.id) { a in
                    Toggle(isOn: Binding(get: { app.catalog.chosen.contains(a.id) }) { _ in app.catalog.toggle(a); model.objectWillChange.send() }) {
                        HStack(spacing: 10) {
                            if let i = app.catalog.icons[a.id] { Image(nsImage: i).resizable().interpolation(.high).frame(width: 26, height: 26) } else { Tile("macwindow", .gray, 24).frame(width: 26, height: 26) }
                            Text(a.name)
                        }
                    }.toggleStyle(.switch).controlSize(.small)
                }
                if list.isEmpty { Text(app.catalog.programs.isEmpty ? loc("The list appears once connected.") : loc("No app matches.")).foregroundStyle(.secondary) }
            } header: { Text(loc("In Spotlight")) } footer: { Text(Actions.here ? loc("Spotlight opens the others too: type “Open Linux App”, then a few letters. The launcher has them all as well, \(HotKey.text).") : loc("The others open from the launcher, \(HotKey.text).")).foregroundStyle(.secondary) }
        }.onAppear { app.showChosen(); app.askIcons(app.catalog.programs.map(\.id)) }
    }
    private var list: [RemoteApp] { apps.isEmpty ? app.catalog.programs : app.catalog.programs.filter { $0.name.localizedCaseInsensitiveContains(apps) } }

    private var files: some View {
        Form {
            Section {
                toggle(loc("Files in the Finder"), loc("The home folder on \(host), as a disk on the Mac"), { app.files.on }) { app.files.on = $0; if $0, app.isConnected { app.files.start() } }
                if app.files.ready { LabeledContent(loc("Location")) { Button(loc("Show in Finder")) { app.files.show() } } }
            }
            Section {
                ForEach(Kind.known, id: \.self) { k in place(k.name, k.with.map { loc("On the Mac, with \($0)") }, model.bind({ app.openers.of(k) }) { app.openers.set(k, $0) }) }
            } header: { Text(loc("When an app on \(host) opens a file")) } footer: { Text(loc("“Ask” lets you choose every time.")).foregroundStyle(.secondary) }.disabled(!app.files.on)
            let own = app.programsNow(and: Array(app.openers.programs.keys))
            if !own.isEmpty {
                Section {
                    ForEach(own, id: \.0) { id, name in
                        Picker(name, selection: model.bind({ app.openers.programs[id] }) { app.openers.set(id, $0) }) { Text(loc("By Type")).tag(Place?.none); Divider(); ForEach(Place.allCases, id: \.self) { Text($0.name).tag(Place?.some($0)) } }
                    }
                } header: { Text(loc("Except for these apps")) }.disabled(!app.files.on)
            }
        }
    }
    private func place(_ t: String, _ d: String?, _ b: Binding<Place>) -> some View {
        Picker(selection: b) { ForEach(Place.allCases, id: \.self) { Text($0.name).tag($0) } } label: { Text(t); if b.wrappedValue == .mac, let d { Text(d) } }
    }

    private var sharing: some View {
        Form {
            Section { toggle(loc("Clipboard"), loc("Text, pictures and files copied on one side can be pasted on the other"), { app.clipboard.on }) { app.clipboard.on = $0 } }
            Section {
                toggle(loc("Notifications from \(host)"), loc("A click opens the window they come from"), { app.notes.on }) { app.notes.on = $0; if $0 { app.notes.start() } }
                if app.notes.on, model.bell == .denied { blocked(loc("macOS is blocking notifications from Tuxlight"), "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(bundleId)") }
            }
            Section {
                toggle(loc("Mac microphone for \(host)"), loc("Opens only while an app on the PC is recording"), { app.microphone.on }) { app.microphone.on = $0 }
                if app.microphone.on, [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio)) { blocked(loc("macOS is blocking the microphone for Tuxlight"), "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone") }
            }
            Section { Text(loc("Sound from the PC's apps plays on the Mac. To keep it on the PC, turn off “Sound on the Mac” in the app's menu.")).foregroundStyle(.secondary) }
        }
    }
    private func blocked(_ t: String, _ url: String) -> some View {
        LabeledContent { Button(loc("Allow…")) { if let u = URL(string: url) { NSWorkspace.shared.open(u) } } } label: { Label { Text(t) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) } }
    }

    private var connection: some View {
        Form {
            let s = app.link.state
            Section {
                LabeledContent(loc("Status")) { HStack(spacing: 6) { Circle().fill(app.isConnected ? .green : .orange).frame(width: 8, height: 8); Text(app.isConnected ? loc("Connected") : loc("Connecting…")) } }
                LabeledContent(loc("Path"), value: !app.isConnected ? "…" : s == nil ? "SSH" : loc("Direct (encrypted UDP)"))
                LabeledContent(loc("Round trip")) {
                    HStack(spacing: 12) { Spark(values: model.delays).frame(width: 140, height: 22); Text(app.delay.map { "\(Int($0.rounded())) ms" } ?? "…").monospacedDigit().frame(minWidth: 44, alignment: .trailing) }
                }
                if let s { LabeledContent(loc("Packet loss"), value: s.loss.formatted(.percent.precision(.fractionLength(1)))) }
            }
            Section {
                toggle(loc("Direct connection"), loc("Much smoother over Wi-Fi and from afar. Without it, everything goes through SSH."), { shared.object(forKey: "udp") as? Bool ?? true }) { shared.set($0, forKey: "udp"); app.link.stop() }
            }
        }
    }

    private var about: some View {
        Form {
            Section {
                VStack(spacing: 6) {
                    Image(nsImage: Art.icon).resizable().frame(width: 112, height: 112)
                    Text(appName).font(.title.weight(.bold))
                    Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity).padding(.vertical, 10)
            }
            Section {
                LabeledContent(loc("Source code")) { SwiftUI.Link("github.com/qberal/tuxlight", destination: URL(string: "https://github.com/qberal/tuxlight")!) }
                LabeledContent(loc("License"), value: "MIT")
                LabeledContent(loc("Log")) { Button(loc("Show")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/Tuxlight.log")]) } }
            }
        }
    }

    // MARK: Pieces

    private func row(_ t: String, _ d: String, @ViewBuilder _ c: () -> some View) -> some View { LabeledContent { c() } label: { Text(t); Text(d) } }
    private func toggle(_ t: String, _ d: String, _ get: @escaping () -> Bool, _ set: @escaping (Bool) -> Void) -> some View { Toggle(isOn: model.bind(get, set)) { Text(t); Text(d) } }
}

/// One way to show the PC, drawn small, as macOS does for light and dark.
private struct ModeCard: View {
    let mode: Mode, on: Bool, pick: () -> Void
    var body: some View {
        Button(action: pick) {
            VStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(LinearGradient(colors: [.blue.opacity(0.75), .indigo], startPoint: .top, endPoint: .bottom))
                    switch mode {
                    case .windows: pane(58, 40, .white).offset(x: -16, y: -10); pane(58, 40, Color(white: 0.16)).offset(x: 14, y: 6)
                    case .desktop: screen
                    case .both: screen.offset(y: -6); HStack(spacing: 3) { ForEach(0..<5) { i in RoundedRectangle(cornerRadius: 2.5).fill([Color.orange, .green, .white, .pink, .cyan][i]).frame(width: 9, height: 9) } }.padding(3).background(RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.35))).offset(y: 34)
                    }
                }
                .frame(height: 96).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous)).padding(3)
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 3))
                Text(mode.name).fontWeight(on ? .semibold : .regular)
            }.frame(maxWidth: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
    private var screen: some View { ZStack(alignment: .top) { pane(104, 62, Color(white: 0.16)); Rectangle().fill(.black).frame(width: 104, height: 6).offset(y: 9); pane(40, 26, .orange.opacity(0.9)).offset(x: 14, y: 26) } }
    private func pane(_ w: CGFloat, _ h: CGFloat, _ c: Color) -> some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(c).frame(width: w, height: h).shadow(color: .black.opacity(0.3), radius: 4, y: 2)
            .overlay(alignment: .topLeading) { HStack(spacing: 2) { ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0).frame(width: 3.5, height: 3.5) } }.padding(4) }
    }
}

/// The last minute, as a line.
private struct Spark: View {
    let values: [Double]
    var body: some View {
        Canvas { c, s in
            guard values.count > 1 else { return }
            let top = max(20, (values.max() ?? 1) * 1.15), step = s.width / 59, x0 = s.width - CGFloat(values.count - 1) * step
            var p = Path(); for (i, v) in values.enumerated() { let q = CGPoint(x: x0 + CGFloat(i) * step, y: s.height - 2 - (s.height - 4) * v / top); if i == 0 { p.move(to: q) } else { p.addLine(to: q) } }
            c.stroke(p, with: .color(.accentColor), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }.accessibilityHidden(true)
    }
}
