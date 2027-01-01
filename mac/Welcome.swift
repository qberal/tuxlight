import AVFoundation
import ServiceManagement
import SwiftUI
import UserNotifications

// MARK: - The welcome: which PC, and Tuxlight put on it from here

@MainActor final class Welcome: ObservableObject {
    enum Page { case hello, pick, password, work, options }
    @Published var page = Page.hello
    // Which one
    @Published var picked: Machine?
    @Published var other = false
    @Published var address = ""
    @Published var user = ""
    // The way in, and the work
    @Published var password = ""
    @Published var admin = ""
    @Published var busy = false
    @Published var trouble: Trouble?
    @Published var steps: [Step] = []
    @Published var progress = 0.0
    @Published var packages: [String] = []
    @Published var note: String?
    // What they share
    @Published var clipboard = true
    @Published var files = true
    @Published var notifications = true
    @Published var microphone = true
    @Published var login = true
    let machines = Machines(), first: Bool
    private(set) var name = "", facts = Facts()
    init(first: Bool) { self.first = first; if !first { page = .pick } }

    struct Step: Identifiable {
        enum State { case waiting, running, done, failed }
        let id: Int, title: String; var detail = "", state = State.waiting
    }
    /// What the user chose, or typed.
    var machine: Machine? {
        guard other else { return picked }
        var a = address.trimmingCharacters(in: .whitespaces), u = user.trimmingCharacters(in: .whitespaces), port = "22"
        if let i = a.lastIndex(of: "@") { u = String(a[..<i]); a = String(a[a.index(after: i)...]) }
        if a.filter({ $0 == ":" }).count == 1, let i = a.firstIndex(of: ":") { port = String(a[a.index(after: i)...]); a = String(a[..<i]) }
        guard !a.isEmpty, !a.hasPrefix("-"), !u.hasPrefix("-"), !a.contains(" "), Int(port) != nil else { return nil }
        return Machine(to: "ssh://" + (u.isEmpty ? "" : u + "@") + (a.contains(":") ? "[\(a)]" : a) + ":\(port)", name: a, address: a, port: port, user: u)
    }

    func go(_ p: Page) { trouble = nil; withAnimation(.smooth(duration: 0.35)) { page = p } }
    func knock() {
        guard let m = machine, !busy else { return }
        busy = true; trouble = nil
        Task {
            let d = await Setup.knock(m.to, called: m.name); busy = false
            switch d {
            case .open where m.known: name = m.to; work()
            case .open: name = ""; await named(m)
            case .password: password = ""; go(.password)
            case .closed(let t): withAnimation { trouble = t }
            }
        }
    }
    /// It let us in with a key that ssh already has: only a short name is missing.
    private func named(_ m: Machine) async {
        busy = true; defer { busy = false }
        do { name = try await Setup.name(m); work() } catch let t as Trouble { withAnimation { trouble = t } } catch { withAnimation { trouble = Trouble(title: loc("Connection failed"), text: error.localizedDescription) } }
    }
    func enter() {
        guard let m = machine, !password.isEmpty, !busy else { return }
        busy = true; trouble = nil; let p = password
        Task {
            defer { busy = false }
            do { name = try await Setup.moveIn(m, password: p); password = ""; work() }
            catch let t as Trouble { withAnimation { trouble = t } } catch { withAnimation { trouble = Trouble(title: loc("Connection failed"), text: error.localizedDescription) } }
        }
    }

    /// From the start each time: every step can be done twice.
    func work(password admin: String? = nil) {
        packages = []; note = nil; progress = 0; go(.work)
        steps = [loc("Connection to \(name)"), loc("Checking the PC"), loc("Sending Tuxlight"), loc("Libraries"), loc("GNOME extension")].enumerated().map { Step(id: $0.offset, title: $0.element) }
        busy = true
        Task {
            defer { busy = false }; var at = 0
            @MainActor func start(_ i: Int) { at = i; withAnimation(.snappy) { steps[i].state = .running } }
            @MainActor func done(_ s: String) { withAnimation(.snappy) { steps[at].state = .done; steps[at].detail = s } }
            do {
                start(0); facts = try await Setup.look(name); done(facts["user"])
                start(1); try Setup.judge(facts); done("\(facts.system), GNOME \(facts.gnome)")
                start(2); try await Setup.send(name) { [weak self] p in Task { @MainActor in self?.progress = p } }; done("")
                start(3); var l = try await Setup.lacks(name, facts)
                if !l.isEmpty, let admin { steps[3].detail = loc("Installing…"); try await Setup.add(name, l, facts, password: admin); l = try await Setup.lacks(name, facts) }
                if !l.isEmpty { withAnimation { packages = l; steps[3].detail = l.count == 1 ? loc("1 to install") : loc("\(l.count) to install") }; return }
                done(loc("Nothing missing"))
                start(4); steps[4].detail = loc("Waiting for a quiet moment on the PC"); try await Setup.place(name); note = await Setup.start(name); done(note == nil ? loc("Running") : loc("At the next login"))
                Setup.adopt(name); try? await Task.sleep(for: .seconds(0.9)); go(.options)
            } catch {
                let t = error as? Trouble ?? Trouble(title: loc("It did not work"), text: error.localizedDescription)
                withAnimation { steps[at].state = .failed; steps[at].detail = ""; trouble = t }
                log("setup: \(t.title)")
            }
        }
    }
    func finish() {
        busy = true
        for (k, v) in [("clipboard", clipboard), ("files", files), ("notifications", notifications), ("microphone", microphone)] { shared.set(v, forKey: k) }
        shared.set(true, forKey: "login.asked")
        Task {
            if notifications { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
            if microphone { _ = await AVCaptureDevice.requestAccess(for: .audio) }
            if !channel.isEmpty {} else if login { try? SMAppService.mainApp.register() } else { try? await SMAppService.mainApp.unregister() }
            Setup.restart()
        }
    }
}

// MARK: - Its window

final class WelcomeWindow: NSObject, NSWindowDelegate, NSApplicationDelegate {
    static var open: WelcomeWindow?
    private let window: NSWindow, first: Bool
    fileprivate let model: Welcome
    @MainActor init(first: Bool) {
        self.first = first; model = Welcome(first: first)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 560), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.titlebarAppearsTransparent = true; window.titleVisibility = .hidden; window.title = appName; window.isMovableByWindowBackground = true; window.isReleasedWhenClosed = false; window.delegate = self
        window.contentView = NSHostingView(rootView: WelcomeView(model: model, machines: model.machines)); window.center()
    }
    @MainActor static func show(first: Bool = false) {
        if open == nil { open = WelcomeWindow(first: first) }
        open!.appear()
    }
    @MainActor private func appear() { NSApp.setActivationPolicy(.regular); model.machines.look(); window.makeKeyAndOrderFront(nil); NSApp.activate() }
    func windowWillClose(_ n: Notification) { MainActor.assumeIsolated { model.machines.stop() }; WelcomeWindow.open = nil; if first { NSApp.terminate(nil) } else { SettingsWindow.settle() } }

    // Nothing else runs before there is a PC.
    func applicationDidFinishLaunching(_ n: Notification) {
        let main = NSMenu(), i = NSMenuItem(), m = NSMenu(title: appName), e = NSMenuItem(), c = NSMenu(title: loc("Edit")); i.submenu = m; e.submenu = c; main.addItem(i); main.addItem(e); NSApp.mainMenu = main
        m.addItem(withTitle: loc("Quit \(appName)"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for (t, a, k) in [(loc("Cut"), #selector(NSText.cut(_:)), "x"), (loc("Copy"), #selector(NSText.copy(_:)), "c"), (loc("Paste"), #selector(NSText.paste(_:)), "v"), (loc("Select All"), #selector(NSText.selectAll(_:)), "a")] { c.addItem(withTitle: t, action: a, keyEquivalent: k) }
        MainActor.assumeIsolated { WelcomeWindow.open = self; appear() }
        if let inputFile { var done = 0; let t = Timer(timeInterval: 0.1, repeats: true) { [unowned self] _ in MainActor.assumeIsolated {   // tests
            let l = ((try? String(contentsOfFile: inputFile, encoding: .utf8)) ?? "").split(separator: "\n"); l.dropFirst(done).forEach { play($0.split(separator: " ").map(String.init)) }; done = l.count } }; RunLoop.main.add(t, forMode: .common) }
    }
}

extension WelcomeWindow {
    /// page hello|pick…, other <address> <user>, next, password <p>, admin <p>, finish, state
    @MainActor private func play(_ a: [String]) {
        switch a[0] {
        case "page": model.go(["hello": .hello, "pick": .pick, "password": .password, "work": .work, "options": .options][a[1]]!)
        case "other": model.other = true; model.address = a[1]; model.user = a.count > 2 ? a[2] : ""
        case "next": model.knock()
        case "password": model.password = a[1]; model.enter()
        case "admin": model.work(password: a[1])
        case "finish": model.finish()
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: log("welcome \(model.page) \(model.steps.map { "\($0.title): \($0.state) \($0.detail)" }) \(model.packages) \(model.trouble.map { "\($0.title) | \($0.text) | \($0.command ?? "")" } ?? "-") \(model.name)")
        }
    }
}

private struct WelcomeView: View {
    @ObservedObject var model: Welcome
    @ObservedObject var machines: Machines
    @FocusState private var typing: Bool

    var body: some View {
        ZStack {
            switch model.page {
            case .hello: hello.transition(.blurReplace)
            case .pick: pick.transition(.blurReplace)
            case .password: password.transition(.blurReplace)
            case .work: work.transition(.blurReplace)
            case .options: options.transition(.blurReplace)
            }
        }
        .frame(width: 720, height: 560).background(Aura(strong: model.page == .hello))
    }

    // MARK: Pages

    private var hello: some View {
        VStack(spacing: 0) {
            Spacer()
            Image(nsImage: Art.icon).resizable().frame(width: 144, height: 144)
            Text(loc("Welcome to Tuxlight")).font(.system(size: 34, weight: .bold)).padding(.top, 14)
            Text(loc("Your Linux PC, without leaving your Mac.")).font(.title3).foregroundStyle(.secondary).padding(.top, 6)
            HStack(alignment: .top, spacing: 28) {
                feature("macwindow.on.rectangle", loc("Its apps in the Dock"), loc("Every window of the PC is a real Mac window."))
                feature("folder", loc("Its files in the Finder"), loc("Drag, copy and open, both ways."))
                feature("bolt.horizontal", loc("Nothing to install there"), loc("The Mac takes care of it, over SSH."))
            }.padding(.top, 40).padding(.horizontal, 56)
            Spacer()
            Button(loc("Get Started")) { model.go(.pick) }.modifier(Onward()).keyboardShortcut(.defaultAction).padding(.bottom, 34)
        }
    }
    private func feature(_ s: String, _ t: String, _ d: String) -> some View {
        VStack(spacing: 7) {
            Image(systemName: s).font(.system(size: 24, weight: .regular)).foregroundStyle(.tint).frame(height: 32)
            Text(t).font(.headline).multilineTextAlignment(.center)
            Text(d).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity)
    }

    private var pick: some View {
        page(loc("Choose Your Linux PC"), loc("It must be on, with SSH enabled and a user logged in."), back: model.first ? .hello : nil) {
            Form {
                Section {
                    ForEach(machines.all.sorted { ($0.there == true ? 0 : 1, $0.name) < ($1.there == true ? 0 : 1, $1.name) }) { m in row(m) }
                    if machines.all.isEmpty { HStack(spacing: 10) { ProgressView().controlSize(.small); Text(loc("Searching the network…")).foregroundStyle(.secondary) } }
                }
                Section {
                    Button { withAnimation(.snappy) { model.other = true; model.trouble = nil }; typing = true } label: { choice(loc("Another computer"), loc("By its name or its IP address"), "plus", model.other, nil) }.buttonStyle(.plain)
                    if model.other {
                        TextField(loc("Address"), text: $model.address, prompt: Text("192.168.1.20")).focused($typing)
                        TextField(loc("User"), text: $model.user, prompt: Text(NSUserName()))
                    }
                }
                trouble
            }.formStyle(.grouped).scrollContentBackground(.hidden)
        } action: {
            Button { model.knock() } label: { label(loc("Continue")) }.modifier(Onward()).keyboardShortcut(.defaultAction).disabled(model.machine == nil || model.busy)
        }
    }
    private func row(_ m: Machine) -> some View {
        Button { withAnimation(.snappy) { model.picked = m; model.other = false; model.trouble = nil } } label: { choice(m.name, m.detail, "desktopcomputer", !model.other && model.picked?.to == m.to, m.there) }.buttonStyle(.plain)
    }
    private func choice(_ t: String, _ d: String, _ symbol: String, _ on: Bool, _ there: Bool?) -> some View {
        HStack(spacing: 12) {
            Tile(symbol, on ? .accentColor : .gray, 30)
            VStack(alignment: .leading, spacing: 1) { Text(t); if !d.isEmpty { Text(d).font(.callout).foregroundStyle(.secondary) } }
            Spacer()
            if let there { Text(there ? loc("Online") : loc("Offline")).font(.callout).foregroundStyle(.secondary); Circle().fill(there ? .green : .gray.opacity(0.4)).frame(width: 8, height: 8) }
            Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 18)).foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
        }.contentShape(Rectangle()).padding(.vertical, 2)
    }

    private var password: some View {
        page(loc("Password for \(model.machine?.name ?? "")"), loc("Used once, to add this Mac's key. Tuxlight does not keep it."), back: .pick) {
            Form {
                Section { SecureField(model.machine.map { $0.user.isEmpty ? NSUserName() : $0.user } ?? "", text: $model.password, prompt: Text(loc("Password"))).focused($typing).onSubmit { model.enter() } }
                trouble
            }.formStyle(.grouped).scrollContentBackground(.hidden).onAppear { typing = true }
        } action: {
            Button { model.enter() } label: { label(loc("Connect")) }.modifier(Onward()).keyboardShortcut(.defaultAction).disabled(model.password.isEmpty || model.busy)
        }
    }

    private var work: some View {
        page(loc("Installing on \(model.name)"), loc("Tuxlight is installed in the home folder. Nothing else on the PC changes."), back: model.busy ? nil : .pick) {
            Form {
                Section {
                    ForEach(model.steps) { s in
                        HStack(spacing: 12) {
                            mark(s.state).frame(width: 20, height: 20)
                            Text(s.title).foregroundStyle(s.state == .waiting ? .secondary : .primary)
                            Spacer()
                            if s.id == 2, s.state == .running { ProgressView(value: model.progress).frame(width: 130) } else { Text(s.detail).foregroundStyle(.secondary).lineLimit(1) }
                        }.padding(.vertical, 3)
                    }
                }
                if !model.packages.isEmpty {
                    Section {
                        SecureField(loc("Administrator password"), text: $model.admin, prompt: Text(loc("The one for sudo"))).focused($typing).onSubmit { add() }.onAppear { typing = true }
                    } header: { Text(loc("\(model.packages.count) libraries are missing")) } footer: { Text(loc("Ubuntu will install \(model.packages.joined(separator: ", ")). The password is not kept.")).foregroundStyle(.secondary) }
                }
                trouble
            }.formStyle(.grouped).scrollContentBackground(.hidden)
        } action: {
            if !model.packages.isEmpty { Button(loc("Install")) { add() }.modifier(Onward()).keyboardShortcut(.defaultAction).disabled(model.admin.isEmpty) }
            else if model.trouble != nil { Button(loc("Try Again")) { model.work() }.modifier(Onward()).keyboardShortcut(.defaultAction) }
        }
    }
    private func add() { let p = model.admin; model.admin = ""; model.work(password: p) }
    @ViewBuilder private func mark(_ s: Welcome.Step.State) -> some View {
        switch s {
        case .waiting: Image(systemName: "circle").font(.system(size: 17)).foregroundStyle(.quaternary)
        case .running: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark.circle.fill").font(.system(size: 17)).foregroundStyle(.green).transition(.scale.combined(with: .opacity))
        case .failed: Image(systemName: "exclamationmark.circle.fill").font(.system(size: 17)).foregroundStyle(.orange)
        }
    }

    private var options: some View {
        page(loc("\(model.name) Is Ready"), model.note ?? loc("Choose what the Mac and the PC share. All of it can be changed later in the settings."), back: nil) {
            Form {
                Section {
                    option(loc("Clipboard"), loc("Copy on one side, paste on the other"), "doc.on.clipboard", .blue, $model.clipboard)
                    option(loc("Files in the Finder"), loc("The home folder on \(model.name), as a disk"), "folder.fill", .cyan, $model.files)
                    option("Notifications", loc("Notifications from the PC appear on the Mac"), "bell.badge.fill", .red, $model.notifications)
                    option(loc("Microphone"), loc("For calls made on the PC"), "mic.fill", .orange, $model.microphone)
                }
                Section { option(loc("Open at login"), loc("The PC is there as soon as the Mac starts"), "power", .gray, $model.login) }
            }.formStyle(.grouped).scrollContentBackground(.hidden)
        } action: {
            Button { model.finish() } label: { label(loc("Finish")) }.modifier(Onward()).keyboardShortcut(.defaultAction).disabled(model.busy)
        }
    }
    private func option(_ t: String, _ d: String, _ s: String, _ c: Color, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) { HStack(spacing: 12) { Tile(s, c, 28); VStack(alignment: .leading, spacing: 1) { Text(t); Text(d).font(.callout).foregroundStyle(.secondary) } } }.padding(.vertical, 1)
    }

    // MARK: Pieces

    @ViewBuilder private var trouble: some View {
        if let t = model.trouble {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 18)).foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(t.title).font(.headline); Text(t.text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if let c = t.command { Command(c).padding(.top, 4) }
                    }
                }.padding(.vertical, 3)
            }
        }
    }
    private func label(_ t: String) -> some View { ZStack { Text(t).opacity(model.busy ? 0 : 1); if model.busy { ProgressView().controlSize(.small) } } }
    private func page(_ t: String, _ d: String, back: Welcome.Page?, @ViewBuilder _ c: () -> some View, @ViewBuilder action: () -> some View) -> some View {
        VStack(spacing: 0) {
            Text(t).font(.system(size: 26, weight: .bold)).padding(.top, 44)
            Text(d).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.top, 5).padding(.horizontal, 80)
            c().padding(.horizontal, 64).frame(maxHeight: .infinity)
            HStack { if let back { Button(loc("Back")) { model.go(back) }.controlSize(.large).disabled(model.busy) }; Spacer(); action() }.padding(.horizontal, 28).frame(height: 76)
        }
    }
}

/// A command to type on the PC, one click to copy it.
struct Command: View {
    let text: String
    @State private var copied = false
    init(_ t: String) { text = t }
    var body: some View {
        HStack(spacing: 10) {
            Text(text).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string); copied = true } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc").contentTransition(.symbolEffect(.replace)) }.buttonStyle(.borderless).help(loc("Copy"))
        }.padding(.horizontal, 10).padding(.vertical, 7).background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.6)))
    }
}

/// The white symbol on a coloured square of the macOS settings.
struct Tile: View {
    let symbol: String, color: Color, size: CGFloat
    init(_ s: String, _ c: Color, _ z: CGFloat = 20) { symbol = s; color = c; size = z }
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.25, style: .continuous).fill(color.gradient).frame(width: size, height: size)
            .overlay { Image(systemName: symbol).font(.system(size: size * 0.52, weight: .medium)).foregroundStyle(.white) }
    }
}
/// The button that goes on.
struct Onward: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) { content.buttonStyle(.glassProminent).controlSize(.extraLarge) } else { content.buttonStyle(.borderedProminent).controlSize(.extraLarge) }
    }
}
/// A light behind the icon, that breathes; almost nothing on the pages where one reads.
private struct Aura: View {
    let strong: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var wide = false
    var body: some View {
        RadialGradient(colors: [Color(red: 1, green: 0.62, blue: 0.16).opacity(scheme == .dark ? 0.34 : 0.42), Color(red: 1, green: 0.55, blue: 0.10).opacity(0.10), .clear], center: UnitPoint(x: 0.5, y: 0.30), startRadius: 0, endRadius: 330)
            .scaleEffect(wide ? 1.12 : 0.94, anchor: UnitPoint(x: 0.5, y: 0.30)).opacity(strong ? 1 : 0)
            .background(Color(nsColor: .windowBackgroundColor)).ignoresSafeArea().animation(.smooth(duration: 0.6), value: strong)
            .onAppear { if !still { withAnimation(.easeInOut(duration: 4).repeatForever(autoreverses: true)) { wide = true } } }
    }
}
