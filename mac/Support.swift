// Tuxlight: shows windows of a Linux PC (GNOME Wayland) as native Mac windows.
// Runs tuxlight on the PC through SSH; see linux/src/proto.rs for the protocol.

import AppKit

/// The name people see, and the one the system uses.
let appName = "Tuxlight", bundleId = "io.github.qberal.tuxlight"

// MARK: - Options

func option(_ name: String) -> String? {
    guard let i = CommandLine.arguments.firstIndex(of: name), i + 1 < CommandLine.arguments.count else { return nil }
    return CommandLine.arguments[i + 1]
}
/// A text people read: written in English here, in the other languages in *.lproj.
func loc(_ s: String.LocalizationValue) -> String { String(localized: s) }
/// The language of Tuxlight: that of macOS, or the one chosen in its settings or in those of macOS. nil: that of macOS.
enum Language {
    static let all = ["en": "English", "fr": "Français"]
    static var chosen: String? {
        get { (UserDefaults.standard.persistentDomain(forName: bundleId + channel)?["AppleLanguages"] as? [String])?.first.map { String($0.prefix(2)) } }
        set { if let newValue { shared.set([newValue], forKey: "AppleLanguages") } else { shared.removeObject(forKey: "AppleLanguages") } }
    }
    /// The small apps have no choice of their own. Before any text is read: `object(forInfoDictionaryKey:)` already settles the language, `infoDictionary` does not.
    static func follow() {
        guard onlyApp != nil || !channel.isEmpty, let chosen else { return }
        UserDefaults.standard.setVolatileDomain(UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain).merging(["AppleLanguages": [chosen]]) { a, _ in a }, forName: UserDefaults.argumentDomain)
    }
}
/// The welcome or install.sh says which PC, in the settings. The small apps have it with them.
private let known = option("--host") ?? Bundle.main.infoDictionary?["TuxlightHost"] as? String ?? shared.string(forKey: "host")
let host = known ?? "", homeless = known == nil
/// Set in the small apps made for each program of the PC (see Bundles.swift): show only its windows.
let onlyApp = option("--app") ?? Bundle.main.infoDictionary?["TuxlightApp"] as? String
let remoteCommand = option("--remote-command") ?? "exec ~/.local/bin/tuxlight host"
let receiver = option("--receiver") ?? "exec ~/.local/bin/tuxlight receive"
let sender = option("--sender") ?? "exec ~/.local/bin/tuxlight send"
let autoOpen = option("--open")
let statsFile = option("--stats")
let dumpDir = option("--dump")   // tests: keep every received stream as sid.h265
let inputFile = option("--input")   // tests: lines appended here are replayed as mouse and keyboard events, see Controller.replay
let channel = option("--channel").map { "." + $0 } ?? Bundle.main.infoDictionary?["TuxlightChannel"] as? String ?? ""   // tests: own settings, small apps and connection, apart from the real ones; the small apps keep it
let quiet = CommandLine.arguments.contains("--quiet")   // tests: never take the focus, accept input anyway

/// What Tuxlight itself does goes to ~/Library/Logs/Tuxlight.log: sizes and names of programs, never contents. The small
/// apps write there too, each line at the end of the file whoever wrote last, with their name.
private let journal: FileHandle? = {
    guard inputFile == nil, !quiet, isatty(2) == 0 else { return nil }
    let p = NSHomeDirectory() + "/Library/Logs/Tuxlight.log", fm = FileManager.default
    if onlyApp == nil, let n = (try? fm.attributesOfItem(atPath: p))?[.size] as? Int, n > 2 << 20 { try? fm.removeItem(atPath: p) }
    let f = open(p, O_WRONLY | O_APPEND | O_CREAT, 0o600); return f < 0 ? nil : FileHandle(fileDescriptor: f)
}()
private let who = onlyApp == nil ? "" : "[\(Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "")] "
func log(_ s: String) {
    if let journal { journal.write("\(Date().formatted(.iso8601)) \(who)\(s)\n".data(using: .utf8)!) } else { FileHandle.standardError.write("[mac] \(s)\n".data(using: .utf8)!) }
}
/// What the PC and ssh complain about, for that same file. Not what is said each time a window changes size.
func pcJournal() -> Pipe? {
    guard journal != nil else { return nil }
    let p = Pipe(); var rest = Data(), left = 2000
    p.fileHandleForReading.readabilityHandler = { h in
        let d = h.availableData
        guard !d.isEmpty else { h.readabilityHandler = nil; return }
        rest += d
        while let n = rest.firstIndex(of: 10) {
            let l = String(decoding: rest[rest.startIndex..<n], as: UTF8.self); rest = Data(rest[(n + 1)...])
            if left > 0, l.firstMatch(of: #/^\[pc\] stream \d+: (capture|encoder|window) /#) == nil { left -= 1; log(String(l.prefix(300))) }
        }
        if rest.count > 1 << 16 { rest = Data() }
    }
    return p
}
/// Titles, texts of menus and dialogs: for the tests only, never in the file.
func trace(_ s: @autoclosure () -> String) { if journal == nil { log(s()) } }
/// Started again without the user asking: its windows come back behind the others.
let behind = CommandLine.arguments.contains("--behind")
func nowMicros() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000 }

extension Data {
    mutating func put<T>(_ v: T) { Swift.withUnsafeBytes(of: v) { append(contentsOf: $0) } }
    func get<T>(_ at: Int, as: T.Type) -> T { withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: T.self) } }
}

/// One piece of a dialog: a text, a field, a check box or a button.
struct Field: Codable, Equatable {
    let kind: String, text: String
    var key: Int?, secret: Bool?, main: Bool?, enabled: Bool?, checked: Bool?
}

struct RemoteWindow: Codable, Equatable {
    /// The PC counts in its own pixels, `k` of them in a point.
    func scaled(_ k: Double) -> RemoteWindow {
        var w = self; w.x /= k; w.y /= k; w.w /= k; w.h /= k; w.radius = radius.map { $0 / k }; return w
    }
    /// The title without the name of the app, which is shown next to it.
    var shortTitle: String {
        var t = title.replacingOccurrences(of: "\u{200b}", with: "").trimmingCharacters(in: .whitespaces)
        for end in [app, "Profile? \\d+"] { if let r = t.range(of: "\\s+[-–—|]\\s+\(end == app ? NSRegularExpression.escapedPattern(for: app) : end)$", options: [.regularExpression, .caseInsensitive]) { t.removeSubrange(r) } }
        return t.isEmpty ? app : t
    }
    let id: UInt64, title: String, app: String, appId: String
    let popup: Bool, parent: UInt64
    var x: Double, y: Double, w: Double, h: Double   // in points once `scaled`
    let resizable: Bool, minimized: Bool, maximized: Bool, focus: Bool
    let kind: String?   // normal, dialog, modal, utility, tooltip
    let pid: Int?, wmClass: String?
    let form: [Field]?  // content of a system dialog
    var radius: Double? // rounded corners of a system dialog
    let big: Bool?      // as large as the PC's screen, at the Mac's request
    let full: Bool?     // full screen: a video, a presentation, F11
    let dialog: Bool?   // a system dialog of the PC (password, permission): it takes all input while open
}

