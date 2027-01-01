import AppKit

// MARK: - One Mac app per program of the PC

/// Small apps: same program, but with the name and the icon of the Linux one, so it has its own place in the Dock and in Cmd+Tab.
/// Each is made when it is first opened.
enum Bundles {
    /// Those the user chose for Spotlight and the Apps view of macOS: being in this folder is the choice.
    static let shown = URL(fileURLWithPath: NSHomeDirectory() + (channel.isEmpty ? "/Applications/\(appName)" : "/Library/Caches/Tuxlight/apps\(channel)"))
    /// All the others: Spotlight does not read a folder with this name.
    static let hidden = URL(fileURLWithPath: NSHomeDirectory() + (channel.isEmpty ? "/Library/Application Support/Tuxlight/apps.noindex" : "/Library/Caches/Tuxlight/apps\(channel).noindex"))
    /// One change at a time, away from the windows.
    static let work = DispatchQueue(label: "apps", qos: .userInitiated)
    static let prefix = bundleId + channel + ".app."
    static let openWindow = Notification.Name(bundleId + channel + ".open")

    static func identifier(_ appId: String) -> String { prefix + String(appId.replacingOccurrences(of: ".desktop", with: "").map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }).lowercased() }
    static func running(_ appId: String) -> NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: identifier(appId)).first { !$0.isTerminated } }
    /// The programs of the PC that have their app or their icon in the Dock now; not the desktop. An app may have moved since it started.
    static func programs() -> [String] {
        let on = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier).filter { $0.hasPrefix(prefix) })
        return on.isEmpty ? [] : all.keys.filter { $0 != desktopId && on.contains(identifier($0)) }
    }
    static var anyRunning: Bool { NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier?.hasPrefix(prefix) == true } }

    /// The apps of a folder: program -> app.
    private static func inside(_ folder: URL) -> [String: URL] {
        let l = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return Dictionary(l.compactMap { u in (NSDictionary(contentsOf: u.appendingPathComponent("Contents/Info.plist"))?["TuxlightApp"] as? String).map { ($0, u) } }, uniquingKeysWith: { a, _ in a })
    }
    /// The apps already made.
    static var all: [String: URL] { inside(shown).merging(inside(hidden)) { a, _ in a } }
    static var chosen: Set<String> { Set(inside(shown).keys) }
    static func existing(_ appId: String) -> URL? { all[appId] }
    /// Puts an app where Spotlight sees it, or takes it out of there. It may be running.
    static func choose(_ appId: String, _ on: Bool) throws {
        guard let u = existing(appId), chosen.contains(appId) != on else { return }
        let fm = FileManager.default, folder = on ? shown : hidden, place = folder.appendingPathComponent(u.lastPathComponent)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true); try fm.moveItem(at: u, to: place)
        LSRegisterURL(place as CFURL, true); log("\(place.path): \(on ? "in" : "out of") Spotlight")
        if !on { rmdir(shown.path) }   // only if it is empty
    }
    private static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0" }
    static func fresh(_ u: URL) -> Bool { NSDictionary(contentsOf: u.appendingPathComponent("Contents/Info.plist"))?["CFBundleVersion"] as? String == version }

    /// After an update of Tuxlight: the apps already made follow, so that they can be started from the Dock or Spotlight.
    static func refresh() {
        for (id, u) in all where !fresh(u) && running(id) == nil {
            do { _ = try make(id, name: u.deletingPathExtension().lastPathComponent, icon: nil) } catch { log("refresh \(u.path): \(error)") }
        }
    }

    static func make(_ appId: String, name: String, icon: Data?) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: hidden, withIntermediateDirectories: true)
        // The same name as a real Mac app would be confusing in Spotlight.
        var clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        if ["/Applications", "/System/Applications", "/Applications/Utilities", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"].contains(where: { fm.fileExists(atPath: "\($0)/\(clean).app") }), !clean.hasSuffix(" (PC)") { clean += " (PC)" }
        let old = existing(appId), one = clean; var n = 1
        while old == nil, [shown, hidden].contains(where: { fm.fileExists(atPath: $0.appendingPathComponent("\(clean).app").path) }) { n += 1; clean = "\(one) \(n)" }   // two programs of the PC with one name
        let place = old ?? hidden.appendingPathComponent("\(clean).app")
        // A new one is made aside and appears complete; one that exists stays where the Dock knows it.
        let aside = old == nil ? try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: hidden, create: true) : nil
        defer { if let aside { try? fm.removeItem(at: aside) } }
        let a = aside?.appendingPathComponent("\(clean).app") ?? place, c = a.appendingPathComponent("Contents")
        try fm.createDirectory(at: c.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: c.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        let exe = c.appendingPathComponent("MacOS/Tuxlight")
        if fm.fileExists(atPath: exe.path) { try fm.removeItem(at: exe) }
        try fm.copyItem(at: Bundle.main.executableURL!, to: exe)
        var info: [String: Any] = ["CFBundleIdentifier": identifier(appId), "CFBundleName": clean, "CFBundleDisplayName": clean, "CFBundleExecutable": "Tuxlight", "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "1.0",
                                   "CFBundleVersion": version, "LSMinimumSystemVersion": "15.0", "NSHighResolutionCapable": true, "TuxlightApp": appId, "TuxlightHost": host, "CFBundleDevelopmentRegion": "en",
                                   "NSLocalNetworkUsageDescription": Bundle.main.infoDictionary?["NSLocalNetworkUsageDescription"] ?? ""]
        if !channel.isEmpty { info["TuxlightChannel"] = channel }
        for l in Language.all.keys {
            let to = c.appendingPathComponent("Resources/\(l).lproj"); try? fm.removeItem(at: to)
            if let from = Bundle.main.url(forResource: l, withExtension: "lproj") { try fm.copyItem(at: from, to: to) }
        }
        // The original picture is kept, so an update can draw the icon again.
        let png = c.appendingPathComponent("Resources/linux.png")
        try icon?.write(to: png)
        let img = NSImage(contentsOf: png), draw: ((CGFloat) -> Void)? = appId == desktopId ? Art.desktop : img.map { i in { Art.program(i, $0) } }
        if let draw, Art.writeIcon(to: c.appendingPathComponent("Resources/icon.icns"), draw) { info["CFBundleIconFile"] = "icon" }
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: c.appendingPathComponent("Info.plist"))
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign"); p.arguments = ["--force", "--sign", "-", "--identifier", identifier(appId), a.path]; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        if p.terminationStatus != 0 { throw NSError(domain: appName, code: 2, userInfo: [NSLocalizedDescriptionKey: loc("codesign failed for \(a.path)")]) }
        if aside != nil { try fm.moveItem(at: a, to: place) }
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: place.path)   // the Dock looks at the icon again
        log("made \(place.path)")
        return place
    }

    /// front: asked by the user; behind: its windows come back behind the others; silent: its icon in the Dock, nothing more.
    enum Way: String { case front = "", behind = "--behind", silent = "--silent" }
    /// Shows the app; window: the one to bring forward.
    static func open(_ u: URL, appId: String, window: UInt64?, _ way: Way = .front) {
        if quiet { return log("would open \(u.path)") }
        if running(appId) != nil, let window { DistributedNotificationCenter.default().postNotificationName(openWindow, object: "\(window)", deliverImmediately: true) }
        let c = NSWorkspace.OpenConfiguration(); c.activates = way == .front; c.addsToRecentItems = false
        if let window { c.arguments = ["--window", "\(window)"] }
        if way != .front { c.arguments.append(way.rawValue) }
        if inputFile != nil, let r = option("--remote-command") { c.activates = false; c.arguments += ["--quiet", "--remote-command", r] + ["--channel", "--ssh", "--udp"].flatMap { k in option(k).map { [k, $0] } ?? [] } }   // tests
        NSWorkspace.shared.openApplication(at: u, configuration: c) { _, e in if let e { log("open \(u.path): \(e.localizedDescription)") } }
    }
}
