import AppIntents
import AppKit
import UniformTypeIdentifiers

// MARK: - What Spotlight, Shortcuts and Siri can do with the PC

/// Since macOS 26 Spotlight runs actions, with what they need typed in its own window. So everything on the PC is two words
/// away without any of it being among the results of an ordinary search. The compiler describes them in Metadata.appintents, see build.sh.
enum Actions {
    static weak var app: Controller?
    /// Spotlight has them: macOS 26, and an app signed by a team, see build.sh.
    static let here: Bool = { if #available(macOS 26, *) { Bundle.main.url(forResource: "Metadata", withExtension: "appintents") != nil } else { false } }()

    /// macOS starts Tuxlight for an action if it is not running: the connection then takes a moment.
    @MainActor static func pc() async throws -> Controller {
        if homeless { throw Failure.nowhere }
        var enough = Int.max
        for n in 0..<90 {
            if let app {
                app.unseen(); if app.answers { return app }
                // The next try may be 20 s away: it is now. When that one fails as well the PC is off, and Spotlight can say so.
                if enough == .max { enough = app.soon() } else if n > 20, app.missed >= enough { break }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Failure.away
    }
    enum Failure: Error, CustomLocalizedStringResourceConvertible {
        case nowhere, away
        var localizedStringResource: LocalizedStringResource {
            switch self {
            case .nowhere: "Open Tuxlight to choose your Linux PC first."
            case .away: "The Linux PC is not connected."
            }
        }
    }

    @MainActor private static var small: [String: Data] = [:]
    /// The icon of a program, small enough to be sent by the dozen.
    @MainActor static func icon(_ id: String) -> DisplayRepresentation.Image? {
        if let d = small[id] { return .init(data: d) }
        guard let i = app?.catalog.icons[id], let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r); NSGraphicsContext.current?.imageInterpolation = .high
        i.draw(in: NSRect(x: 0, y: 0, width: 64, height: 64))
        guard let d = r.representation(using: .png, properties: [:]) else { return nil }
        small[id] = d; return .init(data: d)
    }

    /// Tests: what Spotlight does once these words are typed and the first answer is taken.
    @MainActor static func play(_ what: String, _ words: String) async {
        let t = Date()
        func first<Q: EntityStringQuery>(_ q: Q, _ name: (Q.Entity) -> String) async throws -> Q.Entity? where Q.Result == [Q.Entity] {
            let l = words.isEmpty ? try await q.suggestedEntities() : try await q.entities(matching: words)
            log("action \(what): \(l.count) in \(Int(-t.timeIntervalSinceNow * 1000)) ms: \(l.prefix(5).map(name))"); return words.isEmpty ? nil : l.first
        }
        do {
            switch what {
            case "app": if let e = try await first(LinuxApp.Apps(), \.name) { let i = OpenLinuxApp(); i.app = e; _ = try await i.perform() }
            case "window": if let e = try await first(LinuxWindow.Windows(), \.title) { let i = ShowLinuxWindow(); i.window = e; _ = try await i.perform() }
            case "file": if let e = try await first(LinuxFile.Files(), \.id) { let i = OpenLinuxFile(); i.file = e; _ = try await i.perform() }
            case "send": let i = OpenOnLinux(); i.files = [IntentFile(fileURL: URL(fileURLWithPath: words))]; _ = try await i.perform()
            case "mode": let i = ShowLinuxAs(); i.mode = LinuxView(rawValue: words) ?? .windows; _ = try await i.perform()
            default: break
            }
            log("action \(what) done in \(Int(-t.timeIntervalSinceNow * 1000)) ms")
        } catch { log("action \(what) failed: \((error as? Failure).map { String(localized: $0.localizedStringResource) } ?? "\(error)")") }
    }
}

// MARK: Programs

struct LinuxApp: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Linux App"
    static let defaultQuery = Apps()
    let id: String
    let name: String
    let image: DisplayRepresentation.Image?
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", image: image) }
    @MainActor init(_ a: RemoteApp) { id = a.id; name = a.name; image = Actions.icon(a.id) }

    struct Apps: EntityStringQuery {
        @MainActor func entities(for ids: [String]) async throws -> [LinuxApp] { let all = try await Actions.pc().catalog.programs; return ids.compactMap { id in all.first { $0.id == id }.map(LinuxApp.init) } }
        @MainActor func entities(matching text: String) async throws -> [LinuxApp] { try await Actions.pc().catalog.programs(text).map(LinuxApp.init) }
        /// Those with a window first.
        @MainActor func suggestedEntities() async throws -> [LinuxApp] {
            let c = try await Actions.pc().catalog, open = Set(c.windows.map(\.appId))
            return (c.programs.filter { open.contains($0.id) } + c.programs.filter { !open.contains($0.id) }).map(LinuxApp.init)
        }
    }
}

struct OpenLinuxApp: AppIntent {
    static let title: LocalizedStringResource = "Open Linux App"
    static let description = IntentDescription("Opens an app of your Linux PC on the Mac.")
    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$app)") }
    @Parameter(title: "App", requestValueDialog: "Which app?") var app: LinuxApp
    @MainActor func perform() async throws -> some IntentResult { try await Actions.pc().openApp(app.id, window: nil); return .result() }
}

// MARK: Windows

struct LinuxWindow: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Linux Window"
    static let defaultQuery = Windows()
    let id: String
    let title: String
    let app: String
    let image: DisplayRepresentation.Image?
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)", subtitle: "\(app)", image: image) }
    @MainActor init(_ w: RemoteWindow) { id = "\(w.id)"; title = w.shortTitle; app = w.app; image = Actions.icon(w.appId) }

    struct Windows: EntityStringQuery {
        @MainActor func entities(for ids: [String]) async throws -> [LinuxWindow] { let all = try await Actions.pc().catalog.windows; return ids.compactMap { id in all.first { "\($0.id)" == id }.map(LinuxWindow.init) } }
        @MainActor func entities(matching text: String) async throws -> [LinuxWindow] { try await Actions.pc().catalog.windows(text).map(LinuxWindow.init) }
        /// The last used first.
        @MainActor func suggestedEntities() async throws -> [LinuxWindow] { try await Actions.pc().catalog.windows.map(LinuxWindow.init) }
    }
}

struct ShowLinuxWindow: AppIntent {
    static let title: LocalizedStringResource = "Go to Linux Window"
    static let description = IntentDescription("Brings a window that is open on your Linux PC to the front.")
    static var parameterSummary: some ParameterSummary { Summary("Go to \(\.$window)") }
    @Parameter(title: "Window", requestValueDialog: "Which window?") var window: LinuxWindow
    @MainActor func perform() async throws -> some IntentResult { let pc = try await Actions.pc(); pc.catalog.windows.first { "\($0.id)" == window.id }.map(pc.open); return .result() }
}

// MARK: Files

/// `id`: its path from the PC's home folder, with / after a folder.
struct LinuxFile: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Linux File"
    static let defaultQuery = Files()
    let id: String
    var isFolder: Bool { id.hasSuffix("/") }
    private var path: NSString { (isFolder ? String(id.dropLast()) : id) as NSString }
    var displayRepresentation: DisplayRepresentation {
        let type = isFolder ? UTType.folder : UTType(filenameExtension: path.pathExtension) ?? .data
        let symbol = isFolder ? "folder" : type.conforms(to: .image) ? "photo" : type.conforms(to: .audiovisualContent) ? "play.rectangle" : type.conforms(to: .pdf) ? "doc.richtext" : type.conforms(to: .text) ? "doc.text" : type.conforms(to: .archive) ? "doc.zipper" : "doc"
        return DisplayRepresentation(title: "\(path.lastPathComponent)", subtitle: "~/\(path.deletingLastPathComponent)", image: .init(systemName: symbol))
    }

    struct Files: EntityStringQuery {
        func entities(for ids: [String]) async throws -> [LinuxFile] { ids.map(LinuxFile.init) }
        @MainActor func entities(matching text: String) async throws -> [LinuxFile] { try await Actions.pc().find(text).map(LinuxFile.init) }
        /// The last ones used on the PC.
        @MainActor func suggestedEntities() async throws -> [LinuxFile] { try await Actions.pc().find("").map(LinuxFile.init) }
    }
}

struct OpenLinuxFile: AppIntent {
    static let title: LocalizedStringResource = "Open Linux File"
    static let description = IntentDescription("Finds a file on your Linux PC by its name and opens it, on the Mac or on the PC as chosen in the settings of Tuxlight.")
    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$file)") }
    @Parameter(title: "File", requestValueDialog: "Which file?") var file: LinuxFile
    @MainActor func perform() async throws -> some IntentResult { try await Actions.pc().openers.open(file: file.id); return .result() }
}

struct OpenOnLinux: AppIntent {
    static let title: LocalizedStringResource = "Open Mac File on Linux"
    static let description = IntentDescription("Sends files of the Mac to your Linux PC and opens them there.")
    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$files) on the Linux PC") }
    @Parameter(title: "Files", supportedContentTypes: [.item], requestValueDialog: "Which files?") var files: [IntentFile]
    @MainActor func perform() async throws -> some IntentResult {
        let pc = try await Actions.pc()
        // What another action made has no place on the disk yet.
        let all = try files.map { f in
            if let u = f.fileURL { return u }
            let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), u = d.appendingPathComponent((f.filename as NSString).lastPathComponent)
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); try f.data.write(to: u); return u
        }
        pc.openers.openThere(all); return .result()
    }
}

// MARK: Windows, desktop, or both

enum LinuxView: String, AppEnum {
    case windows, desktop, both
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mode"
    static let caseDisplayRepresentations: [LinuxView: DisplayRepresentation] = [
        .windows: DisplayRepresentation(title: "Windows", image: .init(systemName: "macwindow.on.rectangle")),
        .desktop: DisplayRepresentation(title: "Desktop", image: .init(systemName: "display")),
        .both: DisplayRepresentation(title: "Hybrid", image: .init(systemName: "dock.rectangle")),
    ]
}

struct ShowLinuxAs: AppIntent {
    static let title: LocalizedStringResource = "Change Linux Mode"
    static let description = IntentDescription("Shows your Linux PC as separate windows, as a whole desktop, or both.")
    static var parameterSummary: some ParameterSummary { Summary("Show Linux as \(\.$mode)") }
    @Parameter(title: "Mode", requestValueDialog: "Which mode?") var mode: LinuxView
    @MainActor func perform() async throws -> some IntentResult { let pc = try await Actions.pc(); if let m = Mode(rawValue: mode.rawValue) { pc.choose(m) }; return .result() }
}
