import AppKit
import UniformTypeIdentifiers

// MARK: - Drag and drop between the two machines

struct DragSaid: Codable { var started: Bool?, wanted: Bool?, dropped: Bool?, over: Bool? }
/// Something taken in a window of the PC: files (paths from its home folder, whole ones for what is elsewhere), addresses, text.
struct Dragged: Codable { var files: [String]?, urls: [String]?, text: String?, size: Int?; var empty: Bool { files?.isEmpty != false && urls?.isEmpty != false && text?.isEmpty != false } }

/// Marks what comes from the PC, with the path of the file, for when it goes back there.
private let fromPC = NSPasteboard.PasteboardType(bundleId + ".dragged")

/// What the Mac holds.
private struct Load {
    var uploads: [URL] = [], there: [String] = [], promised: [NSFilePromiseReceiver] = [], picture: Data?, uris: [String] = [], text = "", moves = false
    static let types: [NSPasteboard.PasteboardType] = [fromPC, .fileURL, .URL, .string, .png, .tiff] + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) }

    init?(_ b: NSPasteboard) {
        moves = b.types?.contains(fromPC) == true
        let back = b.pasteboardItems?.compactMap { $0.string(forType: fromPC) }.filter { !$0.isEmpty } ?? []
        if !back.isEmpty { there = back }
        else if let u = b.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !u.isEmpty {
            (uploads, there) = Files.split(u)
        } else if let p = b.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver], !p.isEmpty { promised = p }
        else if let u = b.readObjects(forClasses: [NSURL.self]) as? [URL], !u.isEmpty { uris = u.map(\.absoluteString); text = b.string(forType: .string) ?? uris.joined(separator: "\n") }
        else if let t = b.string(forType: .string), !t.isEmpty { text = t }
        else if let p = b.data(forType: .png) ?? b.data(forType: .tiff).flatMap({ NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }) { picture = p }
        else { return nil }
    }
    /// Files the PC does not have yet.
    var toSend: Bool { !uploads.isEmpty || !promised.isEmpty || picture != nil }
    var said: [String: Any] {
        // The names of promised files are only known once they are there.
        let names = uploads.map(\.lastPathComponent) + (picture != nil ? ["Image.png"] : promised.map { "Image." + ($0.fileTypes.first.flatMap { UTType($0)?.preferredFilenameExtension ?? $0 } ?? "png") })
        return ["names": names, "paths": there, "uris": uris, "text": text, "moves": moves || (there.isEmpty && toSend)]
    }
}

/// What is dragged from the Mac over a window of the PC. The app over there really sees it (linux/src/drag.rs): it says whether
/// it wants it, and gets it where it was dropped. Files of the Mac are copied first; those that already are on the PC are not.
final class Drops {
    private unowned let app: Controller
    private var load: Load?, wanted: Bool?, last = NSPoint.zero
    private weak var view: RemoteView?
    /// A drop is being done over there: the pointer of the PC is taken.
    private var landing = false, waiting: [() -> Void] = [], turn = 0, landed: ((Bool) -> Void)?
    private var uploads: [Upload] = []

    init(_ a: Controller) { app = a }
    static var types: [NSPasteboard.PasteboardType] { Load.types }

    var busy: Bool { landing }
    func whenFree(_ f: @escaping () -> Void) { if landing { waiting.append(f) } else { f() } }

    func over(_ v: RemoteView, _ s: NSDraggingInfo) -> NSDragOperation {
        let p = v.convert(s.draggingLocation, from: nil)
        if view !== v {
            guard app.isConnected, v.takesFiles, !landing, let l = Load(s.draggingPasteboard) else { return [] }
            (load, view, wanted, last) = (l, v, nil, p)
            begin(v, p, l.said)
        } else if p != last { last = p; v.sendMove(p) }
        guard wanted != false else { return [] }
        let m = s.draggingSourceOperationMask   // never .move: the original stays
        return m.contains(.copy) ? .copy : m.contains(.generic) ? .generic : m.contains(.link) ? .link : []
    }
    func left() { if let v = view { send(v, 0) }; view = nil; load = nil }

    func drop(_ v: RemoteView, _ s: NSDraggingInfo) -> Bool {
        guard view === v, let l = load else { return false }
        let p = v.convert(s.draggingLocation, from: nil)
        if p != last { v.sendMove(p) }
        view = nil; load = nil
        if !l.toSend { land { _ in }; send(v, 2); return true }
        // A small file is there before anyone notices: the app still sees it held over it. A larger one is dropped again once it is.
        var held = true
        land { _ in }
        let u = Upload(on: v); uploads.append(u)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in if held, u.running { held = false; send(v, 0); free(); u.show() } }
        u.done = { [self, weak v] paths in
            uploads.removeAll { $0 === u }
            guard let v, app.isConnected else { return free() }
            guard let paths else { if held { send(v, 0); free() }; return }
            let all = l.there + paths
            let end: (Bool) -> Void = { [self] ok in if !ok { app.keepForPaste(paths); u.tell(loc("Copied to \(URL(fileURLWithPath: paths.first ?? "").deletingLastPathComponent().pathComponents.suffix(2).joined(separator: "/"))")) } else { u.hide() } }
            if held { held = false; landed = end; send(v, 2) { $0.append((try? JSONSerialization.data(withJSONObject: all)) ?? Data()) } }
            else { whenFree { [self] in land(end); begin(v, p, ["paths": all, "moves": true, "lands": true]) } }
        }
        u.start(l.uploads, promised: l.promised, picture: l.picture)
        return true
    }

    /// The PC answered.
    func told(_ d: DragSaid) {
        if let w = d.wanted { wanted = w }
        if d.dropped == true, landing { giveUp(after: 2.5) }   // the app has it; some never say that they are done
        if let o = d.over, landing { log("dropped on the PC: \(o ? "taken" : "nobody took it")"); let f = landed; free(); f?(o) }
    }
    func bye() { view = nil; load = nil; free() }

    private func begin(_ v: RemoteView, _ p: NSPoint, _ o: [String: Any]) {
        v.sendMove(p)
        send(v, 1) { $0.append((try? JSONSerialization.data(withJSONObject: o)) ?? Data()) }
    }
    private func send(_ v: RemoteView, _ what: UInt8, _ more: (inout Data) -> Void = { _ in }) { app.link.send("d", v.sid) { $0.put(what); more(&$0) } }
    private func land(_ f: @escaping (Bool) -> Void) { landing = true; landed = f; turn += 1; giveUp(after: 11) }   // more than the PC ever takes: a slow app is waited for over there
    private func giveUp(after s: Double) {
        let n = turn
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in if let self, landing, turn == n { log("dropped on the PC: no answer"); free() } }
    }
    private func free() { landing = false; landed = nil; let w = waiting; waiting = []; w.forEach { $0() } }
}

/// Files on their way to the PC, with a word in the window when it takes time.
final class Upload {
    var done: (([String]?) -> Void)?
    private(set) var running = false
    private weak var view: RemoteView?
    private var pill: Pill?, part: Process?, sent = 0, total = 0, what = "", scratch: URL?, stopped = false
    private let queue = DispatchQueue(label: "tuxlight.upload", qos: .userInitiated)

    init(on v: RemoteView?) { view = v }

    func start(_ urls: [URL], promised: [NSFilePromiseReceiver] = [], picture: Data? = nil) {
        running = true
        let fm = FileManager.default
        func aside() -> URL { let u = scratch ?? fm.temporaryDirectory.appendingPathComponent("tuxlight-\(UUID().uuidString)"); scratch = u; try? fm.createDirectory(at: u, withIntermediateDirectories: true); return u }
        var all = urls
        if let picture { let u = aside().appendingPathComponent("Image.png"); try? picture.write(to: u); all.append(u) }
        // Two files with one name, from different folders.
        var names = Set<String>()
        all = all.map { u in
            if names.insert(u.lastPathComponent).inserted { return u }
            let to = (2...).lazy.map { aside().appendingPathComponent(u.deletingPathExtension().lastPathComponent + " \($0)" + (u.pathExtension.isEmpty ? "" : "." + u.pathExtension)) }.first { !names.contains($0.lastPathComponent) }!
            names.insert(to.lastPathComponent); try? fm.copyItem(at: u, to: to); return to
        }
        guard !promised.isEmpty else { return send(all) }
        let to = aside(), wait = DispatchGroup(), line = OperationQueue(), lock = NSLock()
        for p in promised {
            for _ in 0..<max(p.fileTypes.count, 1) { wait.enter() }
            var left = max(p.fileTypes.count, 1)
            p.receivePromisedFiles(atDestination: to, operationQueue: line) { u, e in
                lock.lock(); defer { lock.unlock() }
                if let e { log("promised file: \(e.localizedDescription)") } else { all.append(u) }
                if left > 0 { left -= 1; wait.leave() }
            }
        }
        wait.notify(queue: .main) { [self] in all.isEmpty ? end(nil) : send(all) }
    }

    private func send(_ urls: [URL]) {
        guard !stopped else { return end(nil) }
        what = urls.count == 1 ? loc("“\(urls[0].lastPathComponent)”") : loc("\(urls.count) files")
        queue.async { [self] in
            let size = urls.reduce(0) { $0 + Upload.size($1) }, ssh = Process(), into = Pipe(), out = Pipe()
            ssh.executableURL = URL(fileURLWithPath: "/usr/bin/ssh"); ssh.arguments = SSH.base + ["-o", "BatchMode=yes", "-o", "ControlMaster=no"] + (FileManager.default.fileExists(atPath: Link.socket) ? ["-S", Link.socket] : []) + [host, receiver]
            ssh.standardInput = into; ssh.standardOutput = out
            _ = fcntl(into.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            do { try ssh.run() } catch { log("files: \(error)"); return end(nil) }
            DispatchQueue.main.async { [self] in total = size; part = ssh; if stopped { cancel() }; tick() }
            let tar = Archive(to: into.fileHandleForWriting, slow: Slow(ssh)) { n in DispatchQueue.main.async { [self] in sent += n } }
            var whole = true
            // Half an archive must not look like all of it.
            do { for u in urls { try tar.add(u) }; try tar.finish() } catch { whole = false; if !stopped { log("files: \(error.localizedDescription)") }; ssh.terminate() }
            try? into.fileHandleForWriting.close()
            let paths = try? JSONDecoder().decode([String].self, from: out.fileHandleForReading.readDataToEndOfFile())
            ssh.waitUntilExit()
            let ok = whole && ssh.terminationStatus == 0
            if !ok { log("files: copy failed (\(ssh.terminationStatus))") } else { log("files: \(urls.count) copied to the PC, \(size >> 10) KB") }
            end(ok ? paths : nil)
        }
    }
    static func size(_ u: URL) -> Int {
        let k: Set<URLResourceKey> = [.fileSizeKey, .isDirectoryKey], v = try? u.resourceValues(forKeys: k)
        guard v?.isDirectory == true else { return v?.fileSize ?? 0 }
        return FileManager.default.enumerator(at: u, includingPropertiesForKeys: Array(k))?.reduce(0) { $0 + (((try? ($1 as? URL)?.resourceValues(forKeys: k))??.fileSize) ?? 0) } ?? 0
    }
    private func end(_ paths: [String]?) {
        DispatchQueue.main.async { [self] in
            running = false; part = nil; if let scratch { try? FileManager.default.removeItem(at: scratch) }
            let f = done; done = nil
            if paths == nil { if stopped { hide() } else { NSSound.beep(); if pill == nil { show() }; tell(loc("The copy to \(host) failed")) } }
            f?(paths)
        }
    }
    func cancel() { stopped = true; part?.terminate() }

    func show() { guard pill == nil, let view else { return }; pill = Pill(in: view) { [weak self] in self?.cancel() }; tick() }
    private func tick() {
        guard let pill, running else { return }
        pill.say(loc("Sending \(what)"), total > 0 ? min(Double(sent) / Double(total), 1) : 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.tick() }
    }
    func hide() { pill?.leave(); pill = nil }
    func tell(_ s: String) { if pill == nil { show() }; pill?.say(s, nil); let p = pill; pill = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { p?.leave() } }
}

/// A tar of files and folders. macOS opens what the user drops or pastes to this process only: the tar of the system, started from
/// here, would make it ask « Fichiers souhaite accéder au dossier Téléchargements ».
private struct Archive {
    let to: FileHandle, slow: Slow?, wrote: (Int) -> Void
    init(to h: FileHandle, slow s: Slow?, wrote f: @escaping (Int) -> Void) { to = h; slow = s; wrote = f }

    func add(_ u: URL) throws {
        let root = u.resolvingSymlinksInPath().path, name = u.lastPathComponent, fm = FileManager.default
        guard try entry(root, name) else { return }
        for case let p as String in fm.enumerator(atPath: root) ?? .init() where (p as NSString).lastPathComponent != ".DS_Store" { _ = try entry(root + "/" + p, name + "/" + p) }
    }
    func finish() throws { try write(Data(count: 1024)) }

    /// true: a folder.
    private func entry(_ path: String, _ name: String) throws -> Bool {
        var s = stat()
        guard lstat(path, &s) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let folder = s.st_mode & S_IFMT == S_IFDIR
        guard folder || s.st_mode & S_IFMT == S_IFREG else { return false }   // links and the like stay here
        let size = folder ? 0 : Int(s.st_size), label = folder ? name + "/" : name
        guard !folder else { try write(header(label, 0, s, "5")); return true }
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        try write(header(label, size, s, "0"))
        var left = size, room = [UInt8](repeating: 0, count: 1 << 18)
        while left > 0 {
            let n = read(fd, &room, min(room.count, left))
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { throw POSIXError(n < 0 ? .init(rawValue: errno) ?? .EIO : .EIO) }   // it got shorter meanwhile
            try write(Data(room[..<n])); wrote(n); left -= n
        }
        try write(Data(count: (512 - size % 512) % 512))
        return false
    }
    private func write(_ d: Data) throws { try slow?.write(d, to: to) ?? to.write(contentsOf: d) }

    private func header(_ name: String, _ size: Int, _ s: stat, _ kind: Character) -> Data {
        var d = Data()
        // Accents, long names and very large files do not fit in the old header.
        if name.utf8.count > 99 || !name.allSatisfy(\.isASCII) || size >= 1 << 33 {
            let more = record("path", name) + record("size", "\(size)")
            d = block("pax", more.count, 0o644, 0, "x") + more + Data(count: (512 - more.count % 512) % 512)
        }
        return d + block(String(name.unicodeScalars.filter(\.isASCII).prefix(99).map(Character.init)), size >= 1 << 33 ? 0 : size, Int(s.st_mode & 0o777), s.st_mtimespec.tv_sec, kind)
    }
    /// « 25 path=… »: the number counts itself.
    private func record(_ k: String, _ v: String) -> Data {
        let rest = " \(k)=\(v)\n".utf8.count
        var n = rest + 1; while "\(n)".utf8.count + rest != n { n = "\(n)".utf8.count + rest }
        return Data("\(n) \(k)=\(v)\n".utf8)
    }
    private func block(_ name: String, _ size: Int, _ mode: Int, _ time: Int, _ kind: Character) -> Data {
        var b = [UInt8](repeating: 0, count: 512)
        func put(_ t: String, _ at: Int) { for (i, c) in t.utf8.enumerated() { b[at + i] = c } }
        func octal(_ n: Int, _ w: Int) -> String { let o = String(max(n, 0), radix: 8); return String(repeating: "0", count: max(w - o.count, 0)) + o }
        put(name, 0); put(octal(mode, 7), 100); put(octal(0, 7), 108); put(octal(0, 7), 116); put(octal(size, 11), 124); put(octal(time, 11), 136); put("        ", 148); put(String(kind), 156); put("ustar", 257); put("00", 263)
        put(octal(b.reduce(0) { $0 + Int($1) }, 6), 148); b[154] = 0; b[155] = 32
        return Data(b)
    }
}

/// At the bottom of the window: what is being sent, how far it is, and a cross to stop.
private final class Pill: NSVisualEffectView {
    private let label = NSTextField(labelWithString: ""), bar = NSProgressIndicator(), cross = NSButton()
    private let onStop: () -> Void

    init(in v: NSView, onStop f: @escaping () -> Void) {
        onStop = f
        super.init(frame: .zero)
        material = .hudWindow; state = .active; wantsLayer = true; layer?.zPosition = 6; layer?.cornerRadius = 12; layer?.masksToBounds = true
        label.font = .systemFont(ofSize: 12, weight: .medium); label.lineBreakMode = .byTruncatingMiddle
        bar.style = .bar; bar.isIndeterminate = false; bar.controlSize = .small; bar.maxValue = 1
        cross.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: loc("Stop sending")); cross.isBordered = false; cross.imagePosition = .imageOnly; cross.contentTintColor = .secondaryLabelColor; cross.target = self; cross.action = #selector(stop)
        for s in [label, bar, cross] as [NSView] { addSubview(s) }
        let w = min(300, v.bounds.width - 20); autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]   // the view is flipped: it stays at the bottom
        frame = NSRect(x: ((v.bounds.width - w) / 2).rounded(), y: v.isFlipped ? v.bounds.height - 70 : 18, width: w, height: 52)
        alphaValue = 0; v.addSubview(self); NSAnimationContext.runAnimationGroup { $0.duration = 0.15; animator().alphaValue = 1 }
        say("", 0)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func stop() { onStop() }
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    func say(_ s: String, _ part: Double?) {
        label.stringValue = s; bar.isHidden = part == nil; cross.isHidden = part == nil; bar.doubleValue = part ?? 0
        let w = bounds.width, h = label.fittingSize.height
        label.frame = NSRect(x: 14, y: part == nil ? (52 - h) / 2 : 27, width: w - (part == nil ? 28 : 54), height: h); label.alignment = part == nil ? .center : .left
        bar.frame = NSRect(x: 14, y: 9, width: w - 54, height: 12); cross.frame = NSRect(x: w - 34, y: 16, width: 20, height: 20)
    }
    func leave() { NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; animator().alphaValue = 0 }, completionHandler: { [self] in removeFromSuperview() }) }
}

// MARK: - Out of a window of the PC

/// Files of the PC on their way here. macOS lets an app give others the address of a file on a network disk only if the user has
/// opened that disk to it, and there is one app per program of the PC: so what is dragged out is a file of this Mac.
final class Fetch {
    static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Tuxlight/glisser")
    let paths: [String], size: Int?
    /// Where they are, in the order of the paths.
    private(set) var urls: [URL]?
    private(set) var over = false
    var left: TimeInterval?
    private let to = Fetch.folder.appendingPathComponent(UUID().uuidString)
    private var ssh: Process?, after: [([URL]?) -> Void] = [], pill: Pill?, stopped = false

    init(_ p: [String], size n: Int?) { paths = p; size = n }
    /// Thousands of files take a while to go: the windows do not wait for it.
    private static func aside(_ f: @escaping () -> Void) { DispatchQueue.global(qos: .utility).async(execute: f) }

    func start() {
        guard ssh == nil, !over else { return }
        let fm = FileManager.default, ssh = Process(), tar = Process(), ask = Pipe(), archive = Pipe()
        // Those of the day before have been used, or never will be.
        Fetch.aside { for u in (try? fm.contentsOfDirectory(at: Fetch.folder, includingPropertiesForKeys: [.creationDateKey])) ?? [] where (try? u.resourceValues(forKeys: [.creationDateKey]).creationDate).map({ $0.timeIntervalSinceNow < -86400 }) == true { try? fm.removeItem(at: u) } }
        ssh.executableURL = URL(fileURLWithPath: "/usr/bin/ssh"); ssh.arguments = SSH.base + ["-o", "BatchMode=yes", "-o", "ControlMaster=no"] + (fm.fileExists(atPath: Link.socket) ? ["-S", Link.socket] : []) + [host, sender]
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar"); tar.arguments = ["-xf", "-", "-C", to.path]
        ssh.standardInput = ask; ssh.standardOutput = archive; tar.standardInput = archive
        self.ssh = ssh
        let told = Pipe(); tar.standardError = told; tar.arguments? += ["--options", "!mac-ext"]   // see join
        let began = Date()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var found: [URL] = []
            do {
                try fm.createDirectory(at: to, withIntermediateDirectories: true); try ssh.run(); try tar.run()
                try ask.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(paths)); try ask.fileHandleForWriting.close()
                var heard = Data(); let all = DispatchGroup()   // read beside the waiting: waitUntilExit after the end costs 70 ms
                DispatchQueue.global(qos: .userInitiated).async(group: all) { heard = told.fileHandleForReading.readDataToEndOfFile() }
                ssh.waitUntilExit(); tar.waitUntilExit(); all.wait()
                let said = String(decoding: heard, as: UTF8.self)
                if ssh.terminationStatus == 0, tar.terminationStatus == 0 || Fetch.onlyMetadata(said) {
                    Fetch.join(to.path)
                    // FileManager never lists a ._name, not even one that was dragged by itself.
                    found = zip(paths.indices, paths).compactMap { n, p in let d = to.appendingPathComponent("\(n)"), f = d.appendingPathComponent((p as NSString).lastPathComponent); return (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: nil))?.first ?? (fm.fileExists(atPath: f.path) ? f : nil) }
                }
                if !said.isEmpty { trace("files: \(said.prefix(300))") }
            } catch { log("files: \(error.localizedDescription)"); if ssh.isRunning { ssh.terminate() } }
            let ok = !stopped && found.count == paths.count   // the cross still counts while the ._ are joined
            DispatchQueue.main.async { [self] in
                over = true; if ok { urls = found } else { Fetch.aside { [to] in try? fm.removeItem(at: to) } }
                if ok || !stopped { log("files: \(ok ? "\(paths.count) from the PC" : "copy from the PC failed") in \(Int(-began.timeIntervalSinceNow * 1000)) ms") }
                pill?.leave(); pill = nil
                let a = after; after = []; a.forEach { $0(urls) }
            }
        }
    }
    /// What a Mac knew of a file besides its content is in ._name on a disk that cannot hold it. Left alone, the tar of macOS gives that to
    /// whichever file comes next, and fails when none does. Now each comes like any file; tar joins those that come after their file, the
    /// others are joined here. One that is something else, or damaged, stays beside.
    private static func join(_ folder: String) {
        var root = [strdup(folder), nil]; defer { free(root[0]) }
        guard let all = fts_open(&root, FTS_PHYSICAL | FTS_NOCHDIR | FTS_NOSTAT, nil) else { return }
        defer { fts_close(all) }
        while let e = fts_read(all) {
            guard strstr(e.pointee.fts_path, "/._") != nil else { continue }
            let side = String(cString: e.pointee.fts_path), name = (side as NSString).lastPathComponent, up = (side as NSString).deletingLastPathComponent, file = up + "/" + name.dropFirst(2)
            var a = stat(), b = stat(), c = stat()
            guard name.hasPrefix("._"), name != "._", lstat(side, &a) == 0, a.st_mode & S_IFMT == S_IFREG, lstat(file, &b) == 0, b.st_mode & S_IFMT == S_IFREG || b.st_mode & S_IFMT == S_IFDIR, lstat(up, &c) == 0,
                  copyfile(side, file, nil, copyfile_flags_t(COPYFILE_UNPACK | COPYFILE_XATTR | COPYFILE_ACL | COPYFILE_NOFOLLOW)) == 0 else { continue }
            if unlink(side) != 0 { chmod(up, c.st_mode | S_IRWXU); unlink(side); chmod(up, c.st_mode) }   // a read-only folder
            for (p, s) in [(file, b), (up, c)] { utimensat(AT_FDCWD, p, [s.st_atimespec, s.st_mtimespec], 0) }
        }
    }
    /// A damaged ._name after its file: tar says so, but everything is there. Nothing else may pass for it: not another complaint about a file
    /// with such a name, nor a tar that was killed (it does not say its last line).
    private static func onlyMetadata(_ said: String) -> Bool {
        let l = said.split(separator: "\n")
        return l.last == "tar: Error exit delayed from previous errors." && l.dropLast().allSatisfy { $0.wholeMatch(of: #/.*\/\._[^\/]*: Failed to restore metadata(: [^:\/]*)?/#) != nil }
    }
    /// Main thread.
    func then(_ f: @escaping ([URL]?) -> Void) { if over { f(urls) } else { after.append(f); start() } }
    func cancel() { stopped = true; if over { Fetch.aside { [to] in try? FileManager.default.removeItem(at: to) } } else if ssh?.isRunning == true { ssh?.terminate() } }

    /// How far it is, in the window it comes from, when it takes time.
    func show(in v: NSView?) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self, weak v] in if let self, let v, !over, pill == nil { pill = Pill(in: v) { [weak self] in self?.cancel() }; tick() } }
    }
    private func tick() {
        guard let pill, !over else { return }
        pill.say(loc("Copying \(paths.count == 1 ? loc("“\((paths[0] as NSString).lastPathComponent)”") : loc("\(paths.count) files"))"), size.map { min(Double(Upload.size(to)) / Double(max($0, 1)), 1) } ?? 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.tick() }
    }
}

/// A file that is not here yet when the mouse leaves the window: the Finder gets it where it is dropped.
final class Promise: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
    private var path = "", place = 0, fetch: Fetch?
    private weak var from: NSView?
    convenience init(_ f: Fetch, _ n: Int, from v: NSView) {
        self.init(); fetch = f; place = n; path = f.paths[n]; from = v; delegate = self
        fileType = (path.hasSuffix("/") ? UTType.folder : UTType(filenameExtension: (path as NSString).pathExtension) ?? .data).identifier
    }
    private var name: String { (path as NSString).lastPathComponent }
    override func writableTypes(for b: NSPasteboard) -> [NSPasteboard.PasteboardType] { super.writableTypes(for: b) + [fromPC] }
    override func pasteboardPropertyList(forType t: NSPasteboard.PasteboardType) -> Any? { t == fromPC ? path : super.pasteboardPropertyList(forType: t) }
    override func writingOptions(forType t: NSPasteboard.PasteboardType, pasteboard b: NSPasteboard) -> NSPasteboard.WritingOptions { t == fromPC ? [] : super.writingOptions(forType: t, pasteboard: b) }
    func filePromiseProvider(_ p: NSFilePromiseProvider, fileNameForType t: String) -> String { name }
    func filePromiseProvider(_ p: NSFilePromiseProvider, writePromiseTo u: URL, completionHandler done: @escaping (Error?) -> Void) {
        DispatchQueue.main.async { [self] in
            guard let fetch else { return done(CocoaError(.fileNoSuchFile)) }
            fetch.show(in: from)
            fetch.then { [self] urls in
                guard let urls else { NSSound.beep(); return done(CocoaError(.userCancelled)) }
                DispatchQueue.global(qos: .userInitiated).async { [self] in do { try FileManager.default.copyItem(at: urls[place], to: u); done(nil) } catch { log("files: \(error.localizedDescription)"); done(error) } }
            }
        }
    }
    /// Tests: what the Finder does.
    func write(in folder: URL) { filePromiseProvider(self, writePromiseTo: folder.appendingPathComponent(name)) { log("promise kept: \($0?.localizedDescription ?? "yes")") } }
}

extension Controller {
    /// The PC says what is being dragged there. What is small starts coming at once: it is here when the mouse leaves the window.
    func dragging(_ d: Dragged) {
        dragged = d; coming?.cancel(); coming = nil
        if let f = d.files, !f.isEmpty { coming = Fetch(f, size: d.size); if let n = d.size, n <= 64 << 20 { coming?.start() } }
    }
}

/// Inside its window, what is dragged belongs to its app. Once the mouse leaves the window, it is a drag of the Mac.
extension RemoteView: NSDraggingSource {
    /// true: the Mac took over.
    func takeOut(_ e: NSEvent) -> Bool {
        guard let d = app.dragged, !d.empty, !bounds.contains(convert(e.locationInWindow, from: nil)) else { return false }
        // A real file suits every app, a promise only some: worth a moment.
        if let c = app.coming, let n = c.size, n <= 64 << 20, !c.over {
            hand = e
            let now = ProcessInfo.processInfo.systemUptime
            if c.left == nil { c.left = now; c.then { [weak self] _ in self?.tryAgain() }; DispatchQueue.main.asyncAfter(deadline: .now() + 0.41) { [weak self] in self?.tryAgain() } }
            if now - c.left! < 0.4 { return false }
        }
        let c = app.coming; app.dragged = nil; app.coming = nil; hand = nil
        var items: [NSDraggingItem] = []
        let at = convert(e.locationInWindow, from: nil)
        func add(_ w: NSPasteboardWriting, _ image: NSImage) {
            let x = NSDraggingItem(pasteboardWriter: w), n = CGFloat(items.count), s = image.size
            x.setDraggingFrame(NSRect(x: at.x - s.width / 2 + min(n, 4) * 4, y: at.y - s.height / 2 + min(n, 4) * 4, width: s.width, height: s.height), contents: image); items.append(x)
        }
        if let c {
            for (n, p) in c.paths.enumerated() {
                let icon = NSWorkspace.shared.icon(for: p.hasSuffix("/") ? .folder : UTType(filenameExtension: (p as NSString).pathExtension) ?? .data); icon.size = NSSize(width: 56, height: 56)
                if let u = c.urls?[n] { let i = NSPasteboardItem(); i.setString(u.absoluteString, forType: .fileURL); i.setString(p, forType: fromPC); add(i, icon) } else { add(Promise(c, n, from: self), icon) }
            }
        } else {
            let i = NSPasteboardItem(), link = d.urls?.first, text = d.text ?? ""
            if let link { i.setString(link, forType: .URL) }
            i.setString(text.isEmpty ? link ?? "" : text, forType: .string); i.setString("", forType: fromPC)
            add(i, RemoteView.label(text.isEmpty ? link ?? "" : text))
        }
        app.link.send("d", sid) { $0.put(UInt8(3)) }; handedOver()
        log("dragged out: \(c.map { "\($0.paths.count) files\($0.urls == nil ? " to come" : "")" } ?? "\(d.urls?.count ?? 0) links, \(d.text?.count ?? 0) characters")")
        takingFiles = c != nil
        if quiet { app.tookOut = items.compactMap { $0.item as? NSPasteboardWriting }; return true }   // tests: the real mouse is not in it
        RemoteView.dragging = self   // until it ends, even if the PC closes this window meanwhile
        let s = beginDraggingSession(with: items, event: e, source: self); s.animatesToStartingPositionsOnCancelOrFail = true; s.draggingFormation = .pile
        return true
    }
    private static var dragging: RemoteView?
    private static func label(_ t: String) -> NSImage {
        let s = NSAttributedString(string: String(t.replacingOccurrences(of: "\n", with: " ").prefix(60)), attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor]), z = s.size()
        return NSImage(size: NSSize(width: z.width + 20, height: z.height + 10), flipped: false) { r in
            NSColor.windowBackgroundColor.withAlphaComponent(0.9).setFill(); NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill(); s.draw(at: NSPoint(x: 10, y: 5)); return true
        }
    }
    /// Offered a link, the Finder makes an alias of the file instead of a copy.
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { takingFiles ? .copy : [.copy, .link, .generic] }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation o: NSDragOperation) { RemoteView.dragging = nil; log("dragged out: \(o.isEmpty ? "nobody took it" : "taken (\(o.rawValue))")") }
}

// MARK: - Tests

/// A drag of the Mac without its mouse (Controller.replay).
final class TestDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard(name: .init("tuxlight-essai-\(getpid())"))
    var draggingLocation = NSPoint.zero
    weak var draggingDestinationWindow: NSWindow?
    init(_ v: RemoteView, files: [String], text: String?) {
        super.init(); draggingDestinationWindow = v.window_; draggingPasteboard.clearContents()
        if let text { draggingPasteboard.setString(text, forType: .string) } else { draggingPasteboard.writeObjects(files.map { URL(fileURLWithPath: $0) as NSURL }) }
    }
    var draggingSourceOperationMask: NSDragOperation { [.copy, .generic, .move] }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to p: NSPoint) {}
    var draggingFormation = NSDraggingFormation.none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions = [], for v: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:], using f: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}

    /// Comes from the left, stays a moment, and lets go there, or leaves.
    func play(_ v: RemoteView, _ p: NSPoint, steps: Int, drop: Bool) {
        var i = 0, op: NSDragOperation = []
        Timer.scheduledTimer(withTimeInterval: 0.025, repeats: true) { [self] t in
            draggingLocation = v.convert(NSPoint(x: p.x - CGFloat(max(steps - i, 0)) * 4, y: p.y), to: nil)
            let o = i == 0 ? v.draggingEntered(self) : v.draggingUpdated(self)
            if o != op || i == 0 { op = o; log("test drag: \(o.rawValue) at step \(i)") }
            i += 1
            guard i > steps else { return }
            t.invalidate()
            if drop, !op.isEmpty { log("test drag: dropped \(v.performDragOperation(self))") } else { v.draggingExited(self); log("test drag: left") }
        }
    }
}
