import AppKit
import Carbon.HIToolbox
import SwiftUI

// MARK: - The launcher: open windows and programs of the PC, one shortcut away

/// Apart from the catalog: they come one by one from the PC, and each would have the whole launcher drawn again.
@Observable final class Pictures {
    var previews: [UInt64: NSImage] = [:]
    var icons: [String: NSImage] = [:]
}

/// What the launcher and the menu bar show; kept up to date by the controller.
final class Catalog: ObservableObject {
    @Published var windows: [RemoteWindow] = []
    @Published var programs: [RemoteApp] = []
    let pictures = Pictures()
    var previews: [UInt64: NSImage] { get { pictures.previews } set { pictures.previews = newValue } }
    var icons: [String: NSImage] { get { pictures.icons } set { pictures.icons = newValue } }
    @Published var status: String?   // why there is nothing to show
    @Published var query = "" { didSet { if query != oldValue { selected = 0 } } }
    @Published var selected = 0
    @Published var recording = false
    @Published var shortcut = HotKey.text
    @Published var mode = Mode.windows
    var onMode: ((Mode) -> Void)?
    /// The programs that Spotlight shows, and whether the launcher is being used to choose them.
    @Published var chosen = Set<String>()
    @Published var choosing = false { didSet { if choosing != oldValue { query = ""; selected = 0 } } }
    var onChoose: ((String, Bool) -> Void)?
    func toggle(_ a: RemoteApp) { let on = !chosen.contains(a.id); if on { chosen.insert(a.id) } else { chosen.remove(a.id) }; onChoose?(a.id, on) }

    static let appColumns = 7
    private var lastWindow = 0

    private static func words(_ s: String) -> [Substring] { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).split { !$0.isLetter && !$0.isNumber } }
    /// 0 is best; nil: not this one. Every word typed must be found.
    private func rank(_ query: String, _ texts: String...) -> Int? {
        let asked = Catalog.words(query)
        if asked.isEmpty { return 0 }
        var worst = 0
        for q in asked {
            var best = 9
            for (n, t) in texts.enumerated() { for (i, w) in Catalog.words(t).enumerated() { best = min(best, w.hasPrefix(q) ? (i == 0 ? 0 : 1) + 2 * n : q.count > 1 && w.contains(q) ? 6 : 9) } }
            if best == 9 { return nil }
            worst = max(worst, best)
        }
        return worst
    }
    private func pick<T>(_ all: [T], _ r: (T) -> Int?) -> [T] { all.enumerated().compactMap { i, x in r(x).map { ($0, i, x) } }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2) }
    func windows(_ query: String) -> [RemoteWindow] { pick(windows) { rank(query, $0.app, $0.title, $0.wmClass ?? "") } }
    func programs(_ query: String) -> [RemoteApp] { pick(programs) { rank(query, $0.name) } }
    var shownWindows: [RemoteWindow] { choosing ? [] : windows(query) }
    var shownPrograms: [RemoteApp] { programs(query) }

    func fresh() { lastWindow = 0 }

    enum Way { case left, right, up, down }
    /// The windows are one row, the programs a grid below it.
    func move(_ w: Way) {
        let a = shownWindows.count, n = a + shownPrograms.count
        guard n > 0 else { return }
        let cols = Catalog.appColumns, i = selected - a
        if i < 0 { lastWindow = selected }
        switch w {
        case .left: selected = max(0, selected - 1)
        case .right: selected = min(n - 1, selected + 1)
        case .down:
            if i < 0 { if n > a { selected = a } }
            else if i / cols < (n - a - 1) / cols { selected = min(n - 1, selected + cols) }
        case .up:
            if i >= cols { selected -= cols } else if i >= 0, a > 0 { selected = min(a - 1, lastWindow) }
        }
    }
}

final class Launcher: NSObject, NSWindowDelegate {
    let catalog: Catalog
    /// newWindow: Option was held.
    var onOpen: ((RemoteWindow) -> Void)?, onLaunch: ((RemoteApp, _ newWindow: Bool) -> Void)?, onShow: (() -> Void)?
    private(set) var panel: LauncherPanel?
    var visible: Bool { panel?.isVisible == true }

    init(_ c: Catalog) { catalog = c }

    func toggle() { visible ? hide() : show() }
    func show(choosing: Bool = false) {
        catalog.choosing = choosing; catalog.query = ""; catalog.selected = 0; catalog.fresh(); catalog.recording = false
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0], v = screen.visibleFrame
        let size = NSSize(width: min(800, v.width - 40), height: min(600, v.height - 40))
        let p = LauncherPanel(contentRect: NSRect(x: v.midX - size.width / 2, y: v.minY + (v.height - size.height) * 0.62, width: size.width, height: size.height),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .modalPanel; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true; p.isMovableByWindowBackground = true; p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]; p.animationBehavior = .utilityWindow
        p.isReleasedWhenClosed = false; p.delegate = self; p.launcher = self; p.title = loc("Launcher")
        p.contentView = NSHostingView(rootView: LauncherView(catalog: catalog, open: { [unowned self] in open($0) }))
        panel?.orderOut(nil); panel = p
        if quiet || inputFile != nil { p.orderFrontRegardless() } else { p.makeKeyAndOrderFront(nil) }
        onShow?()
    }
    func hide() {
        let p = panel; panel = nil; catalog.recording = false; p?.orderOut(nil)
        DispatchQueue.main.async { withExtendedLifetime(p) {} }   // it may be handling the very key that closes it
    }
    func windowDidResignKey(_ n: Notification) { if n.object as? NSWindow === panel, inputFile == nil { hide() } }

    func open(_ i: Int) {
        let w = catalog.shownWindows, a = catalog.shownPrograms, new = NSEvent.modifierFlags.contains(.option)
        guard i < w.count + a.count else { return NSSound.beep() }
        if catalog.choosing { catalog.selected = i; return catalog.toggle(a[i]) }
        hide()
        if i < w.count { onOpen?(w[i]) } else { onLaunch?(a[i - w.count], new) }
    }
    /// true: used here, not text for the search field.
    func key(_ e: NSEvent) -> Bool {
        if catalog.recording {
            if Int(e.keyCode) != kVK_Escape, !HotKey.set(e) { NSSound.beep(); return true }
            catalog.recording = false; catalog.shortcut = HotKey.text; return true
        }
        switch Int(e.keyCode) {
        case kVK_Escape: if !catalog.query.isEmpty { catalog.query = "" } else if catalog.choosing { catalog.choosing = false } else { hide() }
        case kVK_Return, kVK_ANSI_KeypadEnter: open(catalog.selected)
        case kVK_LeftArrow: catalog.move(.left)
        case kVK_RightArrow: catalog.move(.right)
        case kVK_UpArrow: catalog.move(.up)
        case kVK_DownArrow: catalog.move(.down)
        case kVK_Tab: catalog.move(e.modifierFlags.contains(.shift) ? .left : .right)
        default: return false
        }
        return true
    }
}

final class LauncherPanel: NSPanel {
    weak var launcher: Launcher?
    override var canBecomeKey: Bool { true }
    override func sendEvent(_ e: NSEvent) { if e.type == .keyDown, launcher?.key(e) == true { return }; super.sendEvent(e) }
    override func performKeyEquivalent(with e: NSEvent) -> Bool { launcher?.catalog.recording == true ? launcher!.key(e) : super.performKeyEquivalent(with: e) }
}

private struct LauncherView: View {
    @ObservedObject var catalog: Catalog
    let open: (Int) -> Void
    @FocusState private var typing: Bool
    @State private var over: Int?

    var body: some View {
        let windows = catalog.shownWindows, programs = catalog.shownPrograms
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.system(size: 20, weight: .medium)).foregroundStyle(.secondary)
                TextField(catalog.choosing ? loc("Which apps on \(host) should Spotlight show?") : loc("Search windows and apps on \(host)"), text: $catalog.query).textFieldStyle(.plain).font(.system(size: 21)).focused($typing)
                if !catalog.choosing { HStack(spacing: 2) { ForEach(Mode.allCases, id: \.self, content: way) }.padding(3).background(Capsule().fill(.primary.opacity(0.07))) }
            }.padding(.horizontal, 22).frame(height: 62)
            Divider()
            if let s = catalog.status { message(s) }
            else if windows.isEmpty && programs.isEmpty { message(catalog.query.isEmpty ? loc("Nothing to show yet") : loc("Nothing matches “\(catalog.query)”")) }
            else {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            if !windows.isEmpty {
                                title(loc("Open Windows"))
                                ScrollView(.horizontal) {
                                    LazyHStack(spacing: 4) { ForEach(Array(windows.enumerated()), id: \.element.id) { i, w in card(i, "\(w.id)") { window(w).frame(width: 164) } } }.frame(height: 160)
                                }.scrollIndicators(.never)
                            }
                            if !programs.isEmpty {
                                title(catalog.choosing ? loc("Select the ones Spotlight should find. The others still open from this launcher.") : "Apps").padding(.top, windows.isEmpty ? 0 : 10)
                                grid(Catalog.appColumns, 4) { ForEach(Array(programs.enumerated()), id: \.element.id) { i, a in card(windows.count + i, a.id) { program(a) } } }
                            }
                        }.padding(18)
                    }
                    .scrollIndicators(.never)
                    .onChange(of: catalog.selected) { _, i in withAnimation(.easeOut(duration: 0.12)) { scroll.scrollTo(i < windows.count ? "\(windows[i].id)" : i - windows.count < programs.count ? programs[i - windows.count].id : "") } }
                    .id(catalog.choosing)
                }
            }
            Divider()
            HStack(spacing: 16) {
                if catalog.choosing {
                    hint("↩", loc("select or deselect")); hint("esc", loc("done"))
                    Spacer()
                    Text(catalog.chosen.isEmpty ? loc("No app") : catalog.chosen.count == 1 ? "1 app" : "\(catalog.chosen.count) apps").foregroundStyle(.secondary)
                    Button(loc("Done")) { catalog.choosing = false }.buttonStyle(.plain).fontWeight(.semibold).focusable(false)
                } else {
                    hint("↩", loc("open")); hint("⌥↩", loc("new window")); hint("esc", loc("close"))
                    Spacer()
                    Button { catalog.choosing = true } label: { Label(loc("Apps in Spotlight…"), systemImage: "checklist").foregroundStyle(.secondary) }.buttonStyle(.plain).focusable(false)
                    Button { catalog.recording.toggle() } label: {
                        if catalog.recording { Text(loc("Type the new shortcut…")).foregroundStyle(.orange) } else { hint(catalog.shortcut, loc("change the shortcut")) }
                    }.buttonStyle(.plain).focusable(false)
                }
            }.font(.system(size: 11)).padding(.horizontal, 22).frame(height: 34)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(Glass())
        .onAppear { typing = true }
    }

    private func way(_ m: Mode) -> some View {
        let on = m == catalog.mode
        return Button { catalog.onMode?(m) } label: {
            Label(m.name, systemImage: m.symbol).font(.system(size: 12, weight: on ? .semibold : .regular)).padding(.horizontal, 10).frame(height: 26)
                .foregroundStyle(on ? Color.white : .primary).background(Capsule().fill(on ? Color.accentColor : .clear)).contentShape(Capsule())
        }.buttonStyle(.plain).focusable(false).help(m.hint).accessibilityAddTraits(on ? .isSelected : [])
    }
    private func message(_ s: String) -> some View { Text(s).font(.system(size: 15)).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(40).frame(maxWidth: .infinity, maxHeight: .infinity) }
    private func title(_ s: String) -> some View { Text(s).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 6) }
    private func hint(_ k: String, _ t: String) -> some View { HStack(spacing: 5) { Text(k).fontWeight(.semibold); Text(t).foregroundStyle(.secondary) } }
    private func grid(_ n: Int, _ gap: CGFloat, @ViewBuilder _ c: () -> some View) -> some View { LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: gap, alignment: .top), count: n), spacing: gap, content: c) }

    /// what: its window or program; a view that kept the place of another would show the old picture.
    private func card(_ i: Int, _ what: String, @ViewBuilder _ c: @escaping () -> some View) -> some View {
        Button { open(i) } label: {
            Inside(content: c).frame(maxWidth: .infinity).padding(8)
                .background(RoundedRectangle(cornerRadius: 12).fill(i == catalog.selected ? Color.accentColor.opacity(0.28) : i == over ? Color.primary.opacity(0.07) : .clear))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(i == catalog.selected ? Color.accentColor.opacity(0.75) : .clear, lineWidth: 1.5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false).id(what).onHover { over = $0 ? i : over == i ? nil : over }
        .accessibilityAddTraits(i == catalog.selected ? .isSelected : [])
    }
    private func window(_ w: RemoteWindow) -> some View {
        VStack(spacing: 7) {
            ZStack {
                if let p = catalog.previews[w.id] { Image(nsImage: p).resizable().interpolation(.high).aspectRatio(contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 5)).shadow(color: .black.opacity(0.3), radius: 4, y: 2) }
                else { RoundedRectangle(cornerRadius: 6).fill(.quaternary).frame(width: 150).overlay { icon(w.appId, 48) } }
            }.frame(height: 98)
            .overlay(alignment: .bottomTrailing) { if catalog.previews[w.id] != nil { icon(w.appId, 30).offset(x: 4, y: 6) } }
            VStack(spacing: 1) {
                Text(w.shortTitle).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Text(w.minimized ? loc("\(w.app), minimized") : w.app).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
        }.help(w.title)
    }
    private func program(_ a: RemoteApp) -> some View {
        let on = catalog.chosen.contains(a.id)
        return VStack(spacing: 6) {
            icon(a.id, 52).overlay(alignment: .topTrailing) {
                if catalog.choosing { Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 18, weight: .medium)).foregroundStyle(on ? Color.white : .secondary, on ? Color.accentColor : .clear).background(Circle().fill(.background).padding(1)).offset(x: 9, y: -4) }
            }
            Text(a.name).font(.system(size: 11.5)).lineLimit(2).multilineTextAlignment(.center).frame(height: 30, alignment: .top)
        }
        .help(a.name).accessibilityAddTraits(catalog.choosing && on ? .isSelected : [])
        .contextMenu { Button(on ? loc("Remove from Spotlight") : loc("Add to Spotlight")) { catalog.toggle(a) } }
    }
    @ViewBuilder private func icon(_ id: String, _ s: CGFloat) -> some View {
        if let i = catalog.icons[id] { Image(nsImage: i).resizable().interpolation(.high).frame(width: s, height: s) }
        else {   // no icon on the PC either
            RoundedRectangle(cornerRadius: s * 0.22).fill(.gray.gradient).overlay { Image(systemName: "macwindow").resizable().aspectRatio(contentMode: .fit).foregroundStyle(.white).padding(s * 0.22) }.padding(s * 0.05).frame(width: s, height: s)
        }
    }
}

/// What is in a card, a view of its own: the only one that looks at the pictures, so the only one drawn again when they change.
private struct Inside<Content: View>: View {
    let content: () -> Content
    var body: some View { content() }
}

private struct Glass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) { content.glassEffect(.regular, in: .rect(cornerRadius: 24)) }
        else { content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18)).overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.15))) }
    }
}

// MARK: - The global shortcut

enum HotKey {
    private static var ref: EventHotKeyRef?, action: (() -> Void)?
    private static var code: UInt32 { UInt32(UserDefaults.standard.object(forKey: "launcher.key") as? Int ?? kVK_ANSI_L) }
    private static var mods: UInt32 { UInt32(UserDefaults.standard.object(forKey: "launcher.mods") as? Int ?? controlKey | optionKey) }

    static func start(_ f: @escaping () -> Void) {
        action = f
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in DispatchQueue.main.async { HotKey.action?() }; return noErr }, 1, &kind, nil, nil)
        if !register(code, mods) { log("launcher: \(text) is taken") }
    }
    private static func register(_ c: UInt32, _ m: UInt32) -> Bool {
        var new: EventHotKeyRef?
        guard RegisterEventHotKey(c, m, EventHotKeyID(signature: 0x464C_4E58, id: 1), GetApplicationEventTarget(), 0, &new) == noErr else { return false }
        if let ref { UnregisterEventHotKey(ref) }
        ref = new; return true
    }
    /// The keys just pressed become the shortcut, if there is at least one modifier other than Shift.
    static func set(_ e: NSEvent) -> Bool {
        let f = e.modifierFlags, table: [(NSEvent.ModifierFlags, Int)] = [(.command, cmdKey), (.option, optionKey), (.control, controlKey), (.shift, shiftKey)]
        guard !f.isDisjoint(with: [.command, .option, .control]) else { return false }
        let m = UInt32(table.reduce(0) { f.contains($1.0) ? $0 | $1.1 : $0 }), c = UInt32(e.keyCode)
        if c == code, m == mods { return true }
        guard register(c, m) else { return false }
        UserDefaults.standard.set(Int(c), forKey: "launcher.key"); UserDefaults.standard.set(Int(m), forKey: "launcher.mods"); return true
    }
    static var text: String {
        let named = [kVK_Space: loc("Space"), kVK_Return: "↩", kVK_Tab: "⇥", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
        return [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")].filter { mods & UInt32($0.0) != 0 }.map(\.1).joined() + (named[Int(code)] ?? UCKey.char(UInt16(code))?.uppercased() ?? "?")
    }
}
