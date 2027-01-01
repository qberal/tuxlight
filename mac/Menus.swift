import AppKit
import Vision

// MARK: - Menus of the PC as Mac menus

struct MenuEntry: Codable {
    var key: Int?, text: String?, accel: String?, on: Bool?, sub: Bool?, check: Bool?, checked: Bool?, sep: Bool?, rect: [Int]?
}

/// "Ctrl+Maj+S", "Alt+Flèche gauche"... as a Mac key equivalent.
func macShortcut(_ s: String) -> (key: String, mods: NSEvent.ModifierFlags)? {
    var parts = s.components(separatedBy: "+").map { $0.trimmingCharacters(in: .whitespaces) }
    if s.hasSuffix("++") { parts = parts.filter { !$0.isEmpty } + ["+"] }
    guard let last = parts.popLast(), !last.isEmpty else { return nil }
    var m: NSEvent.ModifierFlags = []
    for p in parts {
        switch p.lowercased() {
        case "ctrl", "control", "strg": m.insert(.command)
        case "maj", "shift", "umschalt": m.insert(.shift)
        case "alt": m.insert(.option)
        case "super", "meta": m.insert(.control)
        default: return nil
        }
    }
    func fn(_ i: Int) -> String { String(UnicodeScalar(UInt32(i))!) }
    let l = last.lowercased()
    let named: [String: String] = ["flèche gauche": fn(NSLeftArrowFunctionKey), "left": fn(NSLeftArrowFunctionKey), "gauche": fn(NSLeftArrowFunctionKey), "left arrow": fn(NSLeftArrowFunctionKey),
        "flèche droite": fn(NSRightArrowFunctionKey), "right": fn(NSRightArrowFunctionKey), "droite": fn(NSRightArrowFunctionKey), "right arrow": fn(NSRightArrowFunctionKey),
        "flèche haut": fn(NSUpArrowFunctionKey), "up": fn(NSUpArrowFunctionKey), "haut": fn(NSUpArrowFunctionKey), "flèche bas": fn(NSDownArrowFunctionKey), "down": fn(NSDownArrowFunctionKey), "bas": fn(NSDownArrowFunctionKey),
        "suppr": fn(NSDeleteFunctionKey), "delete": fn(NSDeleteFunctionKey), "supprimer": fn(NSDeleteFunctionKey), "return": "\r", "entrée": "\r", "enter": "\r", "échap": "\u{1b}", "esc": "\u{1b}", "escape": "\u{1b}",
        "tab": "\t", "espace": " ", "space": " ", "origine": fn(NSHomeFunctionKey), "home": fn(NSHomeFunctionKey), "fin": fn(NSEndFunctionKey), "end": fn(NSEndFunctionKey),
        "page précédente": fn(NSPageUpFunctionKey), "page_up": fn(NSPageUpFunctionKey), "page up": fn(NSPageUpFunctionKey), "page suivante": fn(NSPageDownFunctionKey), "page_down": fn(NSPageDownFunctionKey), "page down": fn(NSPageDownFunctionKey), "backspace": "\u{8}", "retour arrière": "\u{8}"]
    if let k = named[l] { return (k, m) }
    if l.first == "f", let n = Int(l.dropFirst()), (1...20).contains(n) { return (fn(NSF1FunctionKey + n - 1), m) }
    return last.count == 1 ? (l, m) : nil
}

/// Reads the text of a menu in its picture, for apps (GTK 4) that describe everything but the labels.
enum MenuText {
    struct Line { let text: String, rect: CGRect }
    private static let queue = DispatchQueue(label: "tuxlight.read", qos: .userInteractive)

    private static func request() -> VNRecognizeTextRequest {
        let r = VNRecognizeTextRequest(); r.recognitionLevel = .accurate; r.recognitionLanguages = ["fr-FR", "en-US"]; r.usesLanguageCorrection = true
        return r
    }
    /// macOS prepares its model for each app: 20 to 60 s of work the first time, 0.2 s and 15 MB at every start. So only
    /// for a program whose menus have needed it once, and no menu waits for it.
    private(set) static var ready = false
    private static var asked = false
    static func warmUp() {
        if asked { return }; asked = true
        queue.async {
            let t = Date(), i = NSImage(size: NSSize(width: 240, height: 60), flipped: false) { r in NSColor.white.set(); r.fill(); "Nouvelle fenêtre".draw(at: NSPoint(x: 20, y: 20), withAttributes: [.font: NSFont.systemFont(ofSize: 15)]); return true }
            if let c = i.cgImage(forProposedRect: nil, context: nil, hints: nil) { try? VNImageRequestHandler(cgImage: c).perform([request()]) }
            log("text reading ready in \(Int(Date().timeIntervalSince(t) * 1000)) ms")
            DispatchQueue.main.async { ready = true }
        }
    }
    static func read(_ b: CVPixelBuffer, size: CGSize, k px: CGFloat, then: @escaping ([Line]) -> Void) {
        queue.async {
            let t = Date(), k = max(1, 2 / px), full = CIImage(cvPixelBuffer: b), h = CGFloat(CVPixelBufferGetHeight(b))
            let img = full.cropped(to: CGRect(x: 0, y: h - size.height * px, width: size.width * px, height: size.height * px))
                .transformed(by: CGAffineTransform(translationX: 0, y: size.height * px - h)).transformed(by: CGAffineTransform(scaleX: k, y: k))
            let r = request(); try? VNImageRequestHandler(ciImage: img).perform([r])
            let lines = (r.results ?? []).compactMap { o -> Line? in
                guard let s = o.topCandidates(1).first?.string else { return nil }
                let q = o.boundingBox; return Line(text: s, rect: CGRect(x: q.minX * size.width, y: (1 - q.maxY) * size.height, width: q.width * size.width, height: q.height * size.height))
            }
            log("read \(lines.count) lines in \(Int(Date().timeIntervalSince(t) * 1000)) ms")
            DispatchQueue.main.async { then(lines) }
        }
    }

    /// Gives every entry its label. nil when one cannot be found: better show the real menu than a wrong one.
    static func label(_ entries: [MenuEntry], with lines: [Line], width: CGFloat) -> [MenuEntry]? {
        let rows = entries.indices.filter { entries[$0].key != nil && entries[$0].rect != nil }
        guard !rows.isEmpty else { return entries }
        func mid(_ i: Int) -> CGFloat { CGFloat(entries[i].rect![1]) + CGFloat(entries[i].rect![3]) / 2 }
        // Both sides agree on distances, not on the origin: slide until the texts fall on the rows.
        let first = mid(rows[0])
        var best = (score: CGFloat.infinity, shift: CGFloat(0))
        for l in lines {
            let shift = l.rect.midY - first
            let score = rows.reduce(CGFloat(0)) { t, i in t + min(lines.map { abs($0.rect.midY - mid(i) - shift) }.min() ?? 40, 40) }
            if score < best.score { best = (score, shift) }
        }
        var out = entries
        for i in rows where entries[i].text == nil {
            let y = mid(i) + best.shift
            let row = lines.filter { abs($0.rect.midY - y) < 11 }.sorted { $0.rect.minX < $1.rect.minX }
            var words = row.filter { $0.rect.minX < width * 0.6 }.map(\.text).joined(separator: " ")
            // A shortcut read together with its label.
            if let a = entries[i].accel, !a.isEmpty, let r = words.range(of: #"\s+((Ctr[lI|]|Shift|Alt|Maj)\+\S*)+$|\s+F\d+$"#, options: .regularExpression) { _ = a; words.removeSubrange(r) }
            words = words.replacingOccurrences(of: #"\.{2,3}$"#, with: "…", options: .regularExpression).replacingOccurrences(of: #"\s*[›>]$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: " •✓√·"))
            if words.count < 2 { return nil }
            out[i].text = words
        }
        return out
    }
}

/// One menu open on the PC, shown by macOS.
final class NativeMenu: NSObject, NSMenuDelegate {
    let popup: UInt64
    private unowned let app: Controller
    private let menu = NSMenu()
    private(set) var chosen: Int?
    private var subs: [(key: Int, menu: NSMenu, up: Int?)] = []
    private var expanded: Int?, late: (sub: Int, index: Int)?

    init(popup: UInt64, entries: [MenuEntry], app: Controller) {
        self.popup = popup; self.app = app
        super.init()
        fill(menu, entries, up: nil)
    }

    private func fill(_ m: NSMenu, _ entries: [MenuEntry], up: Int?) {
        m.autoenablesItems = false
        // The same submenu opened again: only its keys are new.
        let same = m.items.count == entries.count && zip(m.items, entries).allSatisfy { $0.isSeparatorItem == ($1.key == nil) && ($1.key == nil || $0.representedObject as? String == $1.text) }
        if same { for (i, e) in zip(m.items, entries) { if let k = e.key { if let n = subs.firstIndex(where: { $0.key == i.tag }) { subs[n].key = k }; i.tag = k; i.isEnabled = e.on ?? true } }; return }
        m.removeAllItems()
        for e in entries {
            guard let key = e.key else { m.addItem(.separator()); continue }
            let i = NSMenuItem(title: e.text ?? "", action: #selector(choose(_:)), keyEquivalent: "")
            i.target = self; i.tag = key; i.isEnabled = e.on ?? true; i.state = e.checked == true ? .on : .off; i.representedObject = e.text
            if let a = e.accel, !a.isEmpty { if let s = macShortcut(a) { i.keyEquivalent = s.key; i.keyEquivalentModifierMask = s.mods } else { i.title += "\t" + a } }
            if e.sub == true, e.on ?? true {
                let s = NSMenu(); s.delegate = self; s.autoenablesItems = false
                s.addItem(withTitle: "…", action: nil, keyEquivalent: "").isEnabled = false
                i.submenu = s; subs.append((key, s, up))
            }
            m.addItem(i)
        }
    }
    @objc private func choose(_ i: NSMenuItem) { pickItem(i) }
    private func pickItem(_ i: NSMenuItem) {
        chosen = i.tag
        // Its submenu may have closed on the PC since: open it again first.
        if let s = subs.first(where: { $0.menu === i.menu }), s.key != expanded { late = (s.key, i.menu!.index(of: i)) }
    }

    func menuWillOpen(_ m: NSMenu) {
        guard let s = subs.first(where: { $0.menu === m }), s.key != expanded else { return }
        expanded = s.key; app.link.tell(["expand": s.key, "menu": popup])
    }
    /// true: the choice waits for its submenu to open again on the PC.
    var waits: Bool { late != nil }
    func fillSub(_ key: Int, _ all: [MenuEntry]) {
        var entries = all
        // GTK 4 puts a "back" line on top of a submenu, named like it.
        if let f = entries.first, f.sub == true, let t = f.text, subs.contains(where: { $0.key == key && title(of: $0.menu) == t }) { entries.removeFirst(); if entries.first?.sep == true { entries.removeFirst() } }
        guard let s = subs.first(where: { $0.key == key }), entries.contains(where: { $0.key != nil }) else { return }
        fill(s.menu, entries, up: key)
        trace("submenu: \(s.menu.items.map { $0.isSeparatorItem ? "---" : $0.title }.joined(separator: " | "))")
        if let l = late, l.sub == key, s.menu.items.indices.contains(l.index) { late = nil; app.link.tell(["choose": s.menu.items[l.index].tag]) }
    }
    private func title(of m: NSMenu) -> String? { m.supermenu?.items.first { $0.submenu === m }?.representedObject as? String }
    /// After the menu closed on the Mac.
    func commit(_ k: Int) {
        guard let l = late else { return app.link.tell(["choose": k]) }
        app.link.tell(["expand": l.sub, "menu": popup])
    }

    /// Returns once the menu is closed.
    func run(at screen: NSPoint) {
        trace("menu shown: \(menu.items.map { $0.isSeparatorItem ? "---" : $0.title + ($0.isEnabled ? "" : " (grey)") + ($0.hasSubmenu ? " >" : "") + ($0.state == .on ? " (ticked)" : "") + ($0.keyEquivalent.isEmpty ? "" : " [\($0.keyEquivalent)]") }.joined(separator: " | "))")
        menu.popUp(positioning: nil, at: screen, in: nil)
    }
    func cancel() { menu.cancelTrackingWithoutAnimation() }

    /// Tests: choose by title, in the submenus already loaded too.
    func pick(_ title: String) {
        func find(_ m: NSMenu) -> NSMenuItem? { for i in m.items { if i.title.localizedCaseInsensitiveContains(title) { return i }; if let s = i.submenu, let f = find(s) { return f } }; return nil }
        guard let i = find(menu) else { return trace("menu: nothing called \(title)") }
        if let s = i.submenu { menuWillOpen(s) } else if i.isEnabled { pickItem(i); cancel() } else { trace("menu: \(i.title) is grey") }
    }
}
