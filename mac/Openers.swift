import AppKit
import UniformTypeIdentifiers

// MARK: - What the PC opens: on the Mac, there, or both

/// Where files open. The user chooses by kind of file, and may choose otherwise for all that one program of the PC opens.
enum Place: String, CaseIterable {
    case mac, pc, both, ask
    var name: String { switch self { case .mac: "Sur le Mac"; case .pc: "Sur \(host)"; case .both: "Sur les deux"; case .ask: "Demander" } }
}

/// The kinds of files, as one thinks of them, with what GNOME calls them and an extension that macOS knows for each.
enum Kind: String, CaseIterable {
    case pdf, images, media, office, text, web, folders
    case other   // only when the user takes « Mac » in « Ouvrir avec… » on the PC
    static let known = allCases.filter { $0 != .other }

    var name: String { switch self { case .pdf: "PDF"; case .images: "Images"; case .media: "Vidéos et musique"; case .office: "Documents Office"; case .text: "Textes et code"; case .web: "Pages et liens web"; case .folders: "Dossiers"; case .other: "Autres" } }
    /// Better on the Mac without a doubt; the rest stays where it is until the user says otherwise.
    var usual: Place { switch self { case .pdf, .images, .media, .office: .mac; default: .pc } }
    /// kind of the PC -> extension; empty: not a file.
    var types: [String: String] {
        switch self {
        case .pdf: ["application/pdf": "pdf"]
        case .images: ["image/png": "png", "image/jpeg": "jpg", "image/gif": "gif", "image/webp": "webp", "image/tiff": "tiff", "image/bmp": "bmp", "image/heif": "heic", "image/heic": "heic", "image/avif": "avif", "image/svg+xml": "svg", "image/vnd.microsoft.icon": "ico", "image/x-icon": "ico", "image/x-icns": "icns", "image/vnd.adobe.photoshop": "psd"]
        case .media: ["video/mp4": "mp4", "video/quicktime": "mov", "video/x-matroska": "mkv", "video/webm": "webm", "video/x-msvideo": "avi", "video/vnd.avi": "avi", "video/mpeg": "mpg", "video/x-m4v": "m4v", "video/x-ms-wmv": "wmv", "video/x-flv": "flv", "video/mp2t": "ts",
                      "audio/mpeg": "mp3", "audio/mp4": "m4a", "audio/aac": "aac", "audio/flac": "flac", "audio/x-wav": "wav", "audio/vnd.wave": "wav", "audio/x-vorbis+ogg": "ogg", "audio/x-opus+ogg": "opus", "audio/ogg": "ogg", "audio/x-aiff": "aiff"]
        case .office: ["application/vnd.openxmlformats-officedocument.wordprocessingml.document": "docx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": "xlsx", "application/vnd.openxmlformats-officedocument.presentationml.presentation": "pptx",
                       "application/msword": "doc", "application/vnd.ms-excel": "xls", "application/vnd.ms-powerpoint": "ppt", "application/vnd.oasis.opendocument.text": "odt", "application/vnd.oasis.opendocument.spreadsheet": "ods", "application/vnd.oasis.opendocument.presentation": "odp", "application/rtf": "rtf"]
        case .text: ["text/plain": "txt", "text/markdown": "md", "text/csv": "csv", "text/x-log": "log", "application/json": "json", "application/xml": "xml", "application/yaml": "yaml", "application/x-yaml": "yaml", "application/toml": "txt", "text/x-python": "py", "text/x-python3": "py",
                     "application/javascript": "js", "text/javascript": "js", "text/css": "css", "text/rust": "txt", "text/x-csrc": "c", "text/x-c++src": "cpp", "text/x-chdr": "h", "text/x-java": "java", "application/x-shellscript": "txt", "application/sql": "txt", "application/x-php": "php"]
        case .web: ["x-scheme-handler/http": "", "x-scheme-handler/https": "", "text/html": "html", "application/xhtml+xml": "html"]
        case .folders: ["inode/directory": ""]
        case .other: [:]
        }
    }
    static func of(_ type: String) -> Kind { allCases.first { $0.types[type] != nil } ?? .other }

    /// The program of the Mac for a file of this kind. The name on the PC may lie about what is inside, and some programs
    /// would run the file rather than show it: only what is of this kind is opened, by something that shows it.
    func app(type: String, name: String = "") -> URL? {
        let ws = NSWorkspace.shared, own = UTType(filenameExtension: (name as NSString).pathExtension), sample = types[type].flatMap { UTType(filenameExtension: $0) }
        func fits(_ t: UTType) -> Bool {
            switch self {
            case .pdf: t.conforms(to: .pdf)
            case .images: t.conforms(to: .image)
            case .media: t.conforms(to: .audiovisualContent)
            case .office: Set(types.values).contains { UTType(filenameExtension: $0) == t }
            case .text: t.conforms(to: .text) && !t.conforms(to: .html)
            case .web: t.conforms(to: .html)
            case .folders: false
            case .other: ![.executable, .application, .bundle, .script, .package].contains { t.conforms(to: $0) }
            }
        }
        for t in [own, sample].compactMap({ $0 }) where fits(t) {
            let all = ws.urlsForApplications(toOpen: t), first = ws.urlForApplication(toOpen: t)
            // The one that the Finder would take, unless it can do little with an Office document.
            if let u = ([first].compactMap { $0 } + all).first(where: { u in
                guard let id = Bundle(url: u)?.bundleIdentifier, !id.hasPrefix(bundleId) else { return false }
                return !Kind.runs.contains(id) && !(self == .office && Kind.weak.contains { id.hasPrefix($0) })
            }) { return u }
        }
        return nil
    }
    private static let runs: Set = ["com.apple.Terminal", "com.googlecode.iterm2", "com.apple.ScriptEditor2", "com.apple.installer", "com.apple.archiveutility", "com.apple.DiskImageMounter", "com.apple.Automator", "com.apple.finder", "com.mitchellh.ghostty", "org.python.PythonLauncher"]
    private static let weak = ["com.apple.TextEdit", "com.apple.Preview", "com.gingerlabs.Notability", "com.apple.Safari", "com.google.Chrome", "com.microsoft.edgemac", "org.mozilla."]
    static func title(_ app: URL) -> String { FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "") }
    /// For the menu: "Aperçu".
    var with: String? {
        let one = ["pdf": "application/pdf", "images": "image/png", "media": "video/mp4", "office": "application/vnd.openxmlformats-officedocument.wordprocessingml.document", "text": "text/plain", "web": "text/html"][rawValue]
        return self == .folders ? "Finder" : one.flatMap { app(type: $0) }.map(Kind.title)
    }
    /// Those the Mac can do something with.
    var possible: [String] { types.filter { $0.value.isEmpty || app(type: $0.key) != nil }.map(\.key) }
}

/// What a program of the PC wants to open. `path`: from the PC's home folder, / after a folder; none for one too large to be brought there.
struct Opening: Codable {
    struct File: Codable { let path: String?, type: String }
    let key: Int, files: [File], urls: [String], from: String
}

final class Openers: NSObject {
    private unowned let app: Controller
    /// The disk of the PC is there: without it, nothing opens on the Mac.
    var ready = false { didSet { if ready != oldValue { tell() } } }
    init(_ app: Controller) { self.app = app }

    // What the user wants.
    private func of(_ k: Kind) -> Place { (shared.dictionary(forKey: "open.kinds")?[k.rawValue] as? String).flatMap(Place.init) ?? k.usual }
    private func set(_ k: Kind, _ p: Place) { var d = shared.dictionary(forKey: "open.kinds") ?? [:]; d[k.rawValue] = p.rawValue; shared.set(d, forKey: "open.kinds"); tell() }
    private var programs: [String: Place] { (shared.dictionary(forKey: "open.programs") ?? [:]).compactMapValues { ($0 as? String).flatMap(Place.init) } }
    private func set(_ program: String, _ p: Place?) { var d = shared.dictionary(forKey: "open.programs") ?? [:]; d[program] = p?.rawValue; shared.set(d, forKey: "open.programs"); tell() }

    /// Tells the PC which kinds of files to ask about. The others open there without us.
    func tell() {
        guard app.isConnected else { return }
        guard ready, app.mode != .desktop else { app.link.tell(["openers": [], "offers": false]); return }
        let any = programs.values.contains { $0 != .pc }
        DispatchQueue.global(qos: .utility).async { [self] in   // macOS takes its time to list its programs
            let types = Kind.known.filter { any || of($0) != .pc }.flatMap { $0.possible.sorted() }
            DispatchQueue.main.async { [self] in app.link.tell(["openers": types, "offers": true]) }
        }
    }

    // MARK: A request

    private struct Item { let index: Int, kind: Kind, type: String, path: String?, url: String?; var name: String { path.map { ($0 as NSString).lastPathComponent } ?? url ?? "" } }

    func open(_ o: Opening) {
        let items = o.files.enumerated().map { i, f in Item(index: i, kind: .of(f.type), type: f.type, path: f.path, url: nil) }
            + o.urls.enumerated().map { i, u in Item(index: o.files.count + i, kind: .web, type: "x-scheme-handler/" + (u.split(separator: ":").first.map(String.init) ?? ""), path: nil, url: u) }
        var here: [Item] = [], there = Set<Int>(), doubt: [Item] = []
        for i in items {
            // Never what GNOME would do by itself: the user took « Mac » in the list of the PC.
            switch i.kind == .other ? .mac : programs[o.from] ?? (of(i.kind) == .pc ? .mac : of(i.kind)) {
            case .mac: here.append(i)
            case .pc: there.insert(i.index)
            case .both: here.append(i); there.insert(i.index)
            case .ask: doubt.append(i)
            }
        }
        log("open: \(here.count) on the Mac, \(there.count) on the PC, \(doubt.count) to ask, for \(o.from)")
        // The PC gives up on a Mac that says nothing; a program may take its time to start here.
        if !here.isEmpty || !doubt.isEmpty { app.link.tell(["opened": o.key, "wait": true]) }
        guard !doubt.isEmpty else { return go(o, here, there) }
        RunLoop.main.perform { [self] in
            switch ask(doubt, from: o.from) {
            case .mac: here += doubt
            case .pc: there.formUnion(doubt.map(\.index))
            case .both: here += doubt; there.formUnion(doubt.map(\.index))
            default: break
            }
            go(o, here, there)
        }
    }

    /// nil: neither.
    private func ask(_ items: [Item], from: String) -> Place? {
        let a = NSAlert(), kinds = Set(items.map(\.kind)), with = items[0].kind == .folders ? "Finder" : items[0].kind.app(type: items[0].type, name: items[0].name).map(Kind.title)
        a.messageText = items.count == 1 ? "Où ouvrir « \(items[0].name) » ?" : "Où ouvrir ces \(items.count) fichiers ?"
        a.informativeText = with.map { "Sur le Mac, ce sera dans \($0)." } ?? ""
        for t in [Place.mac, .pc, .both].map(\.name) + ["Annuler"] { a.addButton(withTitle: t) }
        a.buttons[3].keyEquivalent = "\u{1b}"
        a.showsSuppressionButton = kinds.count == 1; a.suppressionButton?.title = "Toujours pour « \(items[0].kind.name) »"
        if quiet { log("ask \(a.messageText) \(a.buttons.map(\.title)) \(a.suppressionButton?.title ?? "")"); return Place(rawValue: option("--answer") ?? "") }
        NSApp.activate()
        let r = a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard (0..<3).contains(r) else { return nil }
        let p = [Place.mac, .pc, .both][r]
        if a.suppressionButton?.state == .on, programs[from] != .ask { set(items[0].kind, p) }
        return p
    }

    private func go(_ o: Opening, _ here: [Item], _ there: Set<Int>) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let group = DispatchGroup(), lock = NSLock(); var left = there
            func back(_ i: Item, _ why: String) { log("open: \(i.type) stays on the PC: \(why)"); lock.lock(); left.insert(i.index); lock.unlock() }
            for i in here {
                if let u = i.url {
                    guard let url = URL(string: u), ["http", "https"].contains(url.scheme?.lowercased()) else { back(i, "not a web address"); continue }
                    if quiet { log("would open \(u)") } else { NSWorkspace.shared.open(url) }
                    continue
                }
                guard let p = i.path else { back(i, "too large"); continue }
                let path = Files.folder + "/" + p
                guard Openers.wait(for: path) else { back(i, "not on the disk of the Mac"); continue }
                if i.kind == .folders { if quiet { log("would show \(path)") } else { DispatchQueue.main.async { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path) } }; continue }
                guard let a = i.kind.app(type: i.type, name: i.name) else {
                    if i.kind != .other { back(i, "no program for it") } else if quiet { log("would show \(path)") } else { DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } }
                    continue
                }
                if quiet { log("would open \(path) with \(a.lastPathComponent)"); continue }
                group.enter()
                let c = NSWorkspace.OpenConfiguration(); c.activates = true; let from = Date()
                NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: a, configuration: c) { _, e in
                    if let e { back(i, e.localizedDescription) } else { log("open: \(i.type) with \(a.lastPathComponent) after \(Int(-from.timeIntervalSinceNow * 1000)) ms") }
                    group.leave()
                }
            }
            _ = group.wait(timeout: .now() + 20)   // a program of the Mac that starts slowly is not a failure
            lock.lock(); let pc = left.sorted(); lock.unlock()
            DispatchQueue.main.async { [self] in if !pc.isEmpty { app.expectWindow() }; app.link.tell(["opened": o.key, "pc": pc]) }
        }
    }
    /// A file just written on the PC may take a moment to be seen from here.
    private static func wait(for path: String) -> Bool {
        for i in 0..<30 { if access(path, R_OK) == 0 { return true }; if i == 0 { _ = try? FileManager.default.contentsOfDirectory(atPath: (path as NSString).deletingLastPathComponent) }; usleep(100_000) }
        return false
    }

    // MARK: The menu

    func menu() -> NSMenu {
        let m = NSMenu()
        func choices(_ now: Place?, _ first: [(String, Place?)], _ f: @escaping (Place?) -> Void) -> NSMenu {
            let s = NSMenu()
            for (t, p) in first { let i = Choice(t, f, p); i.state = now == p ? .on : .off; s.addItem(i) }
            return s
        }
        let places = Place.allCases.map { ($0.name, Optional($0)) }
        for k in Kind.known {
            let now = of(k), i = m.addItem(withTitle: k.name, action: nil, keyEquivalent: ""); i.subtitle = now == .mac ? k.with.map { "\(now.name), avec \($0)" } ?? now.name : now.name
            i.submenu = choices(now, places) { [unowned self] in set(k, $0!) }
        }
        let known = app.programsNow(and: Array(programs.keys))
        guard !known.isEmpty else { return m }
        m.addItem(.separator()); m.addItem(.sectionHeader(title: "Selon l'app"))
        for (id, name) in known {
            let i = m.addItem(withTitle: name, action: nil, keyEquivalent: ""); if let p = programs[id] { i.subtitle = "Toujours : \(p.name.prefix(1).lowercased() + p.name.dropFirst())" }
            i.submenu = choices(programs[id], [("Selon le type", nil)] + places) { [unowned self] in set(id, $0) }
        }
        return m
    }
    private final class Choice: NSMenuItem {
        private let f: (Place?) -> Void, p: Place?
        init(_ t: String, _ f: @escaping (Place?) -> Void, _ p: Place?) { self.f = f; self.p = p; super.init(title: t, action: #selector(go), keyEquivalent: ""); target = self }
        required init(coder: NSCoder) { fatalError() }
        @objc private func go() { f(p) }
    }

    // MARK: From the Finder: « Ouvrir sur le PC Linux »

    /// The service of the Finder's menu, see Info.plist.
    @objc func openThere(_ p: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard app.isConnected else { error.pointee = "\(host) n'est pas connecté" as NSString; return }
        openThere(p.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
    }
    /// Files of the PC open where they are; the others are sent there first.
    func openThere(_ urls: [URL]) {
        let (mine, there) = Files.split(urls)
        guard !mine.isEmpty else { app.expectWindow(); return app.link.tell(["openThere": there]) }
        let u = Upload(on: nil); sending.append(u)
        u.done = { [self] p in sending.removeAll { $0 === u }; if let p { u.hide(); app.expectWindow(); app.link.tell(["openThere": there + p]) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { if u.running { u.show() } }
        u.start(mine)
    }
    private var sending: [Upload] = []
}
