import AppKit

/// A command of a GNOME program, or a submenu: see burger.rs. `std`: the Mac knows it under this name, see hig.rs.
struct BurgerLine: Codable {
    var text: String?, std: String?, action: String?, target: String?, press: String?, on: Bool?, check: Bool?, checked: Bool?, sep: Bool?, items: [BurgerLine]?
    /// Without its state.
    var shape: String { "\(text ?? "")\t\(std ?? "")\t\(action ?? "")\t\(target ?? "")\t\(press ?? "")\t\(sep == true)[\((items ?? []).map(\.shape).joined(separator: "\n"))]" }
}
/// The menus of a Mac, filled by the PC. `whole`: it knows all the program can do, what is not there does not exist.
struct BurgerBar: Codable {
    struct Own: Codable { var text: String, items: [BurgerLine] }
    var whole = false, app: [BurgerLine]?, file: [BurgerLine]?, edit: [BurgerLine]?, view: [BurgerLine]?, go: [BurgerLine]?, window: [BurgerLine]?, help: [BurgerLine]?, own: [Own] = []
    var all: [BurgerLine] { [app, file, edit, view, go, window, help].flatMap { $0 ?? [] } + own.flatMap(\.items) }
    var shape: String { "\(whole)" + [app, file, edit, view, go, window, help, own.flatMap { [BurgerLine(text: $0.text)] + $0.items }].map { ($0 ?? []).map(\.shape).joined(separator: "\n") }.joined(separator: "\n\n") }
}

/// What a GNOME program has behind its "burger" button and in its window of shortcuts, in the menu bar. The Mac puts the commands it knows
/// at their usual place, with their usual title; the PC says where the others go. The button stays in the window and does what it did.
final class Burger: NSObject, NSMenuDelegate, NSMenuItemValidation {
    private unowned let app: Controller
    private let changed: () -> Void
    /// The window the menus are about, and the last one asked about: one without a menu, a dialog, leaves those of before.
    private var window: UInt64 = 0, asked: UInt64 = 0, bar = BurgerBar(), lines: [String: BurgerLine] = [:], open = 0, late = false

    init(_ app: Controller, changed: @escaping () -> Void) { self.app = app; self.changed = changed }

    // MARK: From the PC

    /// This window is in front now.
    func ask(_ id: UInt64?) { if let id { asked = id; app.link.tell(["burger": id]) } }
    func told(_ id: UInt64, _ b: BurgerBar) {
        guard id == asked || id == window else { return }
        window = id
        let same = b.shape == bar.shape
        bar = b; lines = [:]; keep(b.all)
        if !same { if open > 0 { late = true } else { changed() } }   // never under the pointer
        for (i, l) in shown { refresh(i, l) }
    }
    private func keep(_ all: [BurgerLine]) { for l in all { if l.items == nil, l.sep != true { lines[l.shape] = l }; keep(l.items ?? []) } }

    // MARK: In the menu bar

    private var shown: [(NSMenuItem, String)] = [], used: Set<String> = []
    /// The bar is about to be made again. What the Mac presses itself is not for anything else.
    func begin() { shown = []; used = ["q", "h", "m", "w", "`", ",", "⇧z", "⇧v"] }

    var whole: Bool { bar.whole }
    /// The command of the program that the Mac knows under this name.
    func standard(_ name: String) -> BurgerLine? { bar.all.first { $0.std == name } }
    /// Those that only make sense in a program of its own kind: no place is kept for them.
    private static let placed: Set<String> = ["about", "settings", "new", "new-window", "new-tab", "open", "close", "save", "save-as", "rename", "properties", "trash", "print", "undo", "redo", "cut", "copy", "paste", "select-all",
        "find", "find-next", "find-previous", "replace", "zoom-in", "zoom-out", "zoom-reset", "sidebar", "reload", "back", "forward", "up", "home", "previous-tab", "next-tab", "help", "shortcuts"]

    /// A command both know, if the program has it. Without a title: that of the program.
    @discardableResult func add(_ m: NSMenu, _ name: String, _ title: String? = nil, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command) -> Bool {
        guard let l = standard(name) else { return false }
        let i = item(l); if let title { i.title = title }
        // The keys of the program are the true ones: those of the Mac are for what has none of its own.
        if l.press == nil, !key.isEmpty { i.keyEquivalent = key; i.keyEquivalentModifierMask = mods }
        m.addItem(i); return true
    }
    /// The commands of its own that go in this menu. true: there are some.
    @discardableResult func own(_ m: NSMenu, _ all: [BurgerLine]?) -> Bool {
        var out: [BurgerLine] = []
        for l in all ?? [] where l.std.map(Burger.placed.contains) != true { if l.sep != true || (out.last.map { $0.sep != true } ?? false) { out.append(l) } }
        if out.last?.sep == true { out.removeLast() }
        if out.isEmpty { return false }
        Burger.line(m); fill(m, out); return true
    }
    /// A line, if there is something above it to separate.
    static func line(_ m: NSMenu) { if let l = m.items.last, !l.isSeparatorItem { m.addItem(.separator()) } }

    func app(_ m: NSMenu) { add(m, "about"); Burger.line(m) }
    func file(_ m: NSMenu) { own(m, bar.file) }
    func edit(_ m: NSMenu) { own(m, bar.edit) }
    func view(_ m: NSMenu) { own(m, bar.view); Burger.line(m) }
    func window(_ m: NSMenu) {
        Burger.line(m); add(m, "previous-tab", loc("Show Previous Tab")); add(m, "next-tab", loc("Show Next Tab")); own(m, bar.window)
    }
    /// Menus that not every program has, between View and Window.
    func others(_ new: (String) -> NSMenu) {
        if let go = bar.go, !go.isEmpty {
            let m = new(loc("Go"))
            add(m, "back", loc("Go Back"), "["); add(m, "forward", loc("Go Forward"), "]"); add(m, "up", loc("Enclosing Folder")); add(m, "home", loc("Home")); own(m, go)
        }
        for o in bar.own.sorted(by: { !$0.text.isEmpty && $1.text.isEmpty }) { fill(new(o.text.isEmpty ? loc("Options") : o.text), o.items) }
    }
    var helps: Bool { bar.help?.isEmpty == false }
    func help(_ m: NSMenu) { add(m, "help"); add(m, "shortcuts"); own(m, bar.help) }

    private func fill(_ m: NSMenu, _ all: [BurgerLine]) { for l in all { m.addItem(l.sep == true ? .separator() : item(l)) } }
    private func item(_ l: BurgerLine) -> NSMenuItem {
        let i = NSMenuItem(title: l.text ?? "", action: #selector(choose(_:)), keyEquivalent: "")
        if let all = l.items { i.action = nil; i.submenu = NSMenu(title: i.title); fill(i.submenu!, all); return i }
        if let (key, mods) = Burger.keys(l.press) {
            let name = (mods.contains(.shift) ? "⇧" : "") + key
            if mods.contains(.control) || l.std != nil || used.insert(name).inserted { i.keyEquivalent = key; i.keyEquivalentModifierMask = mods }
        }
        i.target = self; i.representedObject = l.shape; shown.append((i, l.shape)); refresh(i, l.shape); return i
    }
    /// "ctrl+shift+n" is typed as ⇧⌘N: see `PC.natural`. Those the Mac keeps, or takes for something else (`PC.remap`), go with ⌃;
    /// nothing for what cannot be typed as it is written.
    static func keys(_ press: String?) -> (String, NSEvent.ModifierFlags)? {
        guard var parts = press?.split(separator: "+").map(String.init), let last = parts.popLast(), parts.contains("ctrl"), !parts.contains("alt") else { return nil }
        // Other signs are not on the same keys on every keyboard: macOS would write another one.
        let signs = ["comma": ",", "plus": "+", "minus": "-"], shift = parts.contains("shift")
        guard let key = last.count == 1 ? last : signs[last] else { return nil }
        let with: NSEvent.ModifierFlags = ["q", "h", "m"].contains(key) ? .control : .command
        return (key, shift ? with.union(.shift) : with)
    }
    private func refresh(_ i: NSMenuItem, _ shape: String) {
        guard let l = lines[shape] else { return }
        i.state = l.checked == true ? .on : .off; i.isEnabled = l.on ?? true
        // A Mac says what the command will do, not what there is.
        if l.std == "sidebar", l.check == true { i.state = .off; i.title = loc(l.checked == true ? "Hide Sidebar" : "Show Sidebar") }
    }

    func validateMenuItem(_ i: NSMenuItem) -> Bool { (i.representedObject as? String).flatMap { lines[$0] }.map { $0.on ?? true } ?? false }
    @objc private func choose(_ i: NSMenuItem) {
        guard let l = (i.representedObject as? String).flatMap({ lines[$0] }) else { return }
        trace("bar: \(l.action ?? l.press ?? "") \(l.target ?? "")")
        if let a = l.action {
            var o: [String: Any] = ["burger": window, "do": a]; o["target"] = l.target
            app.link.tell(o)
        } else if let p = l.press { app.shortcut(p) }
        // What it did, for the shortcuts: a menu asks again when it opens.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in if let self { app.link.tell(["burger": window]) } }
    }

    /// The ticks may have changed in the window meanwhile.
    func menuWillOpen(_ m: NSMenu) { open += 1; if asked != 0 { app.link.tell(["burger": window != 0 ? window : asked]) } }
    func menuDidClose(_ m: NSMenu) { open = max(0, open - 1); if open == 0, late { late = false; DispatchQueue.main.async { [self] in changed() } } }

    /// Tests: the whole bar, or an entry of it chosen by its title.
    func play(_ title: String) {
        guard let bar = NSApp.mainMenu else { return }
        func all(_ m: NSMenu) -> [NSMenuItem] { m.items.flatMap { [$0] + ($0.submenu.map(all) ?? []) } }
        func key(_ i: NSMenuItem) -> String { let m = i.keyEquivalentModifierMask; return i.keyEquivalent.isEmpty ? "" : " " + (m.contains(.control) ? "⌃" : "") + (m.contains(.option) ? "⌥" : "") + (m.contains(.shift) ? "⇧" : "") + (m.contains(.command) ? "⌘" : "") + i.keyEquivalent.uppercased() }
        func say(_ m: NSMenu) -> String { m.items.map { $0.isSeparatorItem ? "---" : $0.title + key($0) + ($0.state == .on ? " (ticked)" : "") + ($0.target === self && !validateMenuItem($0) ? " (grey)" : "") + ($0.target === self ? " <" : "") + ($0.submenu.map { $0.items.isEmpty ? "" : " [" + say($0) + "]" } ?? "") }.joined(separator: " | ") }
        if title.isEmpty { for m in bar.items.compactMap(\.submenu) { log("bar \(m.title): " + say(m)) }; return }
        guard let i = all(bar).first(where: { $0.title == title }), let m = i.menu else { return log("bar: nothing called \(title)") }
        m.performActionForItem(at: m.index(of: i))
    }
}
