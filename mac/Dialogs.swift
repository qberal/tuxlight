import AppKit
import LocalAuthentication
import Security

// MARK: - Passwords in the Mac keychain

/// Only what the user asked to keep, one entry per kind of question. Reading needs Touch ID or the Mac password.
enum Vault {
    private static func query(_ account: String) -> [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "\(appName) \(host)", kSecAttrAccount as String: account] }
    static func has(_ account: String) -> Bool { SecItemCopyMatching(query(account) as CFDictionary, nil) == errSecSuccess }
    static func save(_ account: String, _ password: String) {
        let data = [kSecValueData as String: Data(password.utf8)]
        if SecItemUpdate(query(account) as CFDictionary, data as CFDictionary) == errSecItemNotFound {
            let s = SecItemAdd(query(account).merging(data) { $1 } as CFDictionary, nil)
            if s != errSecSuccess { log("keychain: \(SecCopyErrorMessageString(s, nil) ?? "error" as CFString)") }
        }
    }
    static func forget(_ account: String) { SecItemDelete(query(account) as CFDictionary) }
    static func read(_ account: String, then: @escaping (String?) -> Void) {
        LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: loc("fill in the password \(host) asks for")) { ok, _ in
            var out: CFTypeRef?
            if ok { SecItemCopyMatching(query(account).merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &out) }
            let s = (out as? Data).map { String(decoding: $0, as: UTF8.self) }
            DispatchQueue.main.async { then(s) }
        }
    }
}

// MARK: - A question of the PC asked by the Mac

struct Answer { var button = 0, buttonKey: Int?, values: [String] = [], keyed: [(Int, String)] = [], toggles: [Int] = [] }

final class NativeDialog: NSObject {
    let form: [Field]
    private let alert = NSAlert()
    private var entries: [NSTextField] = [], checks: [(box: NSButton, field: Field)] = [], order: [Int] = []
    private var keep: NSButton?
    private var done: ((Answer) -> Void)?
    private weak var parent: NSWindow?
    private(set) var open = false
    let account: String

    /// Buttons that throw something away must not be one Return away.
    private static let harsh = ["supprimer", "abandonner", "ne pas enregistrer", "effacer", "delete", "discard", "don't save", "remove", "éteindre", "redémarrer", "power off", "restart", "log out"]

    init(form: [Field], title: String, icon: NSImage?, tried: Bool = false) {
        self.form = form
        let texts = form.filter { $0.kind == "text" }.map(\.text)
        account = String((texts.prefix(2)).joined(separator: " - ").prefix(200))
        super.init()
        alert.messageText = texts.first ?? title
        alert.informativeText = texts.dropFirst().joined(separator: "\n")
        if let icon { alert.icon = icon }
        // Linux puts the main button last, macOS adds it first.
        let buttons = form.filter { $0.kind == "button" }
        let main = buttons.firstIndex { $0.main == true } ?? buttons.count - 1
        order = [main] + buttons.indices.reversed().filter { $0 != main }
        for (n, i) in order.enumerated() {
            let b = alert.addButton(withTitle: buttons[i].text.replacingOccurrences(of: "_", with: "")), l = buttons[i].text.lowercased().replacingOccurrences(of: "_", with: "")
            let harsh = NativeDialog.harsh.contains { l.contains($0) }
            b.keyEquivalent = l == "annuler" || l == "cancel" || ["fermer", "close"].contains(l) && buttons.count > 1 ? "\u{1b}" : n == 0 && !(harsh && buttons[i].main != true) ? "\r" : ""
            b.hasDestructiveAction = harsh; b.isEnabled = buttons[i].enabled ?? true || !form.filter { $0.kind == "entry" }.isEmpty
        }
        let stack = NSStackView(); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        for f in form {
            if f.kind == "entry" {
                let t = f.secret == true ? NSSecureTextField() : NSTextField()
                t.placeholderString = f.text.isEmpty ? (f.secret == true ? loc("Password") : "") : f.text
                if f.secret == true { t.contentType = .password }
                t.translatesAutoresizingMaskIntoConstraints = false; t.widthAnchor.constraint(equalToConstant: 260).isActive = true
                entries.append(t); stack.addArrangedSubview(t)
            } else if f.kind == "check" {
                let b = NSButton(checkboxWithTitle: f.text, target: nil, action: nil); b.state = f.checked == true ? .on : .off
                checks.append((b, f)); stack.addArrangedSubview(b)
            }
        }
        if entries.contains(where: { $0 is NSSecureTextField }) {
            let b = NSButton(checkboxWithTitle: loc("Remember in the Mac's Keychain"), target: nil, action: nil); b.state = Vault.has(account) ? .on : .off
            keep = b; stack.addArrangedSubview(b)
        }
        if !stack.arrangedSubviews.isEmpty { stack.frame = NSRect(origin: .zero, size: stack.fittingSize); alert.accessoryView = stack }
        self.tried = tried
    }
    private var tried = false

    func present(on w: NSWindow?, done: @escaping (Answer) -> Void) {
        self.done = done; open = true
        trace("dialog shown: \(alert.messageText) [\(alert.buttons.map(\.title).joined(separator: " | "))] \(entries.count) fields\(w == nil ? "" : " (sheet)")")
        alert.layout()
        if let f = entries.first { alert.window.initialFirstResponder = f }
        if !quiet { NSApp.activate(ignoringOtherApps: true) }
        if let w, w.isVisible, !w.isMiniaturized, w.attachedSheet == nil {
            parent = w; alert.beginSheetModal(for: w) { [self] r in finish(r) }
        } else {
            RunLoop.main.perform(inModes: [.common]) { [self] in if open { finish(alert.runModal()) } }
        }
        // A password kept in the keychain: Touch ID answers the question. Not twice if it was refused.
        if keep != nil, !tried, !quiet, Vault.has(account) {
            Vault.read(account) { [self] p in
                guard open, let p, let f = entries.first(where: { $0 is NSSecureTextField }) else { return }
                f.stringValue = p; alert.buttons.first?.performClick(nil)
            }
        }
    }

    private func finish(_ r: NSApplication.ModalResponse) {
        guard open else { return }
        open = false
        let n = r.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard order.indices.contains(n), let done else { return }
        let buttons = form.filter { $0.kind == "button" }, i = order[n]
        var a = Answer(button: i, buttonKey: buttons[i].key, values: entries.map(\.stringValue))
        for (f, t) in zip(form.filter { $0.kind == "entry" }, entries) { if let k = f.key { a.keyed.append((k, t.stringValue)) } }
        for c in checks where (c.box.state == .on) != (c.field.checked == true) { if let k = c.field.key { a.toggles.append(k) } }
        if n == 0, let keep, let p = entries.first(where: { $0 is NSSecureTextField })?.stringValue, !p.isEmpty {
            if keep.state == .on { Vault.save(account, p) } else if Vault.has(account) { Vault.forget(account) }
        }
        trace("dialog answered: \(buttons[i].text)")
        done(a)
    }

    /// The question is gone on the PC.
    func dismiss() {
        guard open else { return }
        open = false; done = nil
        if let p = parent { p.endSheet(alert.window) } else if NSApp.modalWindow === alert.window { NSApp.abortModal() }
        alert.window.orderOut(nil)
    }

    /// Tests: "text in the first field" then the button whose title contains this.
    func press(_ title: String, _ text: String?) {
        if title == "keep" { keep?.performClick(nil); return }
        if let text { entries.first?.stringValue = text }
        if let b = alert.buttons.first(where: { $0.title.localizedCaseInsensitiveContains(title) }) { b.performClick(nil) } else { log("dialog: no button \(title)") }
    }
}

// MARK: - Filling a login from the Mac's passwords

/// Two ordinary Mac fields, where macOS offers its saved passwords, then typed on the PC.
final class LoginFiller: NSObject {
    private let user = NSTextField(), pass = NSSecureTextField()
    func run(on w: NSWindow, type: @escaping (_ user: String, _ password: String) -> Void) {
        let a = NSAlert(); a.messageText = loc("Fill in a password")
        a.informativeText = loc("Right-click a field, then “AutoFill” to choose from the Passwords app. The text is then typed where the cursor is on the PC.")
        a.addButton(withTitle: loc("Fill In")); a.addButton(withTitle: loc("Cancel")).keyEquivalent = "\u{1b}"
        user.placeholderString = loc("User name (optional)"); user.contentType = .username; pass.placeholderString = loc("Password"); pass.contentType = .password
        let s = NSStackView(views: [user, pass]); s.orientation = .vertical; s.spacing = 8
        for f in [user, pass] as [NSTextField] { f.translatesAutoresizingMaskIntoConstraints = false; f.widthAnchor.constraint(equalToConstant: 280).isActive = true }
        s.frame = NSRect(origin: .zero, size: s.fittingSize); a.accessoryView = s; a.layout(); a.window.initialFirstResponder = user
        a.beginSheetModal(for: w) { [self] r in
            let u = user.stringValue, p = pass.stringValue
            if r == .alertFirstButtonReturn, !(u + p).isEmpty { type(u, p) }
        }
    }
}
