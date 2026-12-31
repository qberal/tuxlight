import AppKit

// MARK: - The files of the PC in the Finder

/// The home folder of the PC, as a disk of the Mac: ~/<name of the PC>, and in the sidebar of the Finder. macOS mounts it by itself (NFS)
/// from a socket that only this user can open, which SSH carries to linux/src/share.rs. It has its own connection: copying
/// a large file must not delay the windows.
final class Files {
    static let folder = NSHomeDirectory() + (channel.isEmpty ? "/\(host)" : "/Library/Caches/Tuxlight/files\(channel)")
    private let socket = NSHomeDirectory() + "/Library/Caches/Tuxlight/\(host)\(channel).files"
    private var process: Process?, input: Pipe?, wanted = false, retry = 5.0
    private(set) var ready = false { didSet { if ready != oldValue { onReady?(ready) } } }
    var onReady: ((Bool) -> Void)?
    private let work = DispatchQueue(label: "tuxlight.files", qos: .utility)
    /// Tests: a scratch folder of the PC, never the real one.
    private let command = option("--share") ?? "d=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/tuxlight.files; echo $d; exec ~/.local/bin/tuxlight share $d"
    private let remoteSocket = option("--share-socket")
    /// The socket of that connection, if we opened it. `plain`: ssh opens it itself, after our way led nowhere.
    private var line: Line?, plain = false

    /// macOS takes the disk away when the PC has not answered for long: a copy on a very slow line is enough. Then it comes back. What the user
    /// ejects stays away: that is announced first.
    private lazy var watches: Void = {
        var asked = 0.0   // one that macOS refuses, for a file in use, says nothing about what comes later
        for n in [NSWorkspace.willUnmountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { [weak self] m in
                guard let self, (m.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path == Files.folder else { return }
                if n == NSWorkspace.willUnmountNotification { asked = ProcessInfo.processInfo.systemUptime; return }
                if ready, ProcessInfo.processInfo.systemUptime - asked > 30, !Files.mounted { log("files: macOS took the disk away"); process?.terminate() }
                asked = 0
            }
        }
    }()

    var on: Bool {
        get { shared.object(forKey: "files") as? Bool ?? true }
        set { shared.set(newValue, forKey: "files"); if newValue { start() } else { stop() } }
    }

    /// Connected to the PC: the disk comes too, and comes back when its own connection drops.
    func start() { wanted = true; _ = watches; if on, process == nil { connect() } }

    /// Asked each time: the settings of ssh may depend on the network.
    private func connect() { DispatchQueue.global(qos: .utility).async { let s = Line.straight; DispatchQueue.main.async { self.connect(straight: s) } } }
    private func connect(straight: Bool) {
        guard wanted, on, process == nil else { return }
        let fm = FileManager.default
        if fm.fileExists(atPath: Files.folder), !Files.mounted, (try? fm.contentsOfDirectory(atPath: Files.folder))?.isEmpty != true { return log("files: \(Files.folder) is not empty, nothing is mounted there") }
        try? fm.removeItem(atPath: socket)
        let p = Process(), i = Pipe(), o = Pipe(); process = p; input = i
        // The path of the PC's socket needs the user's number there, asked first through the connection already open.
        let script = #"""
        S=$1 H=$2 L=$3 C=$4 R=$5; O=(-o BatchMode=yes -o ConnectTimeout=8); [ -n "$R" ] || R=/run/user/$(ssh "${O[@]}" -o ControlMaster=no -S "$S" "$H" id -u)/tuxlight.files
        exec ssh "${O[@]}" -T -o ControlMaster=no -S none -o ServerAliveInterval=5 -o ServerAliveCountMax=3 -o Compression=no -o ForwardAgent=no -o ExitOnForwardFailure=yes -L "$L:$R" "$H" "$C"
        """#
        p.executableURL = URL(fileURLWithPath: "/bin/bash"); p.arguments = ["-c", script, "files", Link.socket, host, socket, command, remoteSocket ?? ""]
        let e = Pipe(); p.standardInput = i; p.standardOutput = o; p.standardError = e
        e.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { log("files: \(String(decoding: d.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))") }
        }
        if straight, !plain { line = Line(p, careful: true); p.arguments![1] = script.replacingOccurrences(of: " -T ", with: " -T " + Line.options.map { "'\($0)' " }.joined()) }
        p.terminationHandler = { [weak self] p in DispatchQueue.main.async { self?.ended(p.terminationStatus) } }
        o.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else if String(decoding: d, as: UTF8.self).contains("ready") { self?.work.async { self?.mount() } }
        }
        do { try p.run(); line?.started() } catch { log("files: \(error)"); process = nil; line = nil }
    }

    /// From the system's own list: a disk whose PC is gone does not answer any question.
    static var mounted: Bool {
        var list: UnsafeMutablePointer<statfs>?
        let n = getmntinfo_r_np(&list, MNT_NOWAIT); defer { free(list) }
        return (0..<Int(max(n, 0))).contains { i in withUnsafePointer(to: &list![i].f_mntonname) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } } == folder }
    }
    private func mount() {
        if Files.mounted { Files.unmount(dead: true) }   // from a run that ended badly
        do { try FileManager.default.createDirectory(atPath: Files.folder, withIntermediateDirectories: true) } catch { return log("files: \(error.localizedDescription)") }
        // soft and deadtimeout: a PC that disappears gives an error, never a frozen Finder.
        let how = "vers=3,proto=ticotsord,port=\(socket),mountport=\(socket),soft,intr,locallocks,rsize=262144,wsize=262144,readahead=16,rdirplus,acregmin=1,acregmax=10,acdirmin=1,acdirmax=5,retrycnt=0,timeo=100,retrans=2,deadtimeout=20"
        let r = Files.run("/sbin/mount_nfs", ["-o", how, "<\(socket)>:/\(host)", Files.folder])
        DispatchQueue.main.async { [self] in
            ready = r == 0; log(r == 0 ? "files: \(host) is in the Finder" : "files: mount failed (\(r))")
            if r == 0 { retry = 5 } else { rmdir(Files.folder); process?.terminate() }
        }
    }
    @discardableResult private static func run(_ tool: String, _ a: [String], within s: Double = 25) -> Int32 {
        let p = Process(), done = DispatchSemaphore(value: 0); p.executableURL = URL(fileURLWithPath: tool); p.arguments = a; p.standardError = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { return -1 }
        if done.wait(timeout: .now() + s) == .timedOut { p.terminate(); return -1 }
        return p.terminationStatus
    }
    /// Properly if possible: what the Mac still holds is written first.
    private static func unmount(dead: Bool = false) {
        guard mounted else { rmdir(folder); return }
        if dead || run("/sbin/umount", [folder], within: 4) != 0 { run("/sbin/umount", ["-f", folder], within: 12) }
        rmdir(folder)   // only if it is empty
    }

    private func ended(_ status: Int32) {
        process = nil; input = nil; ready = false
        plain = wanted && line?.opened == false; line?.close(); line = nil
        work.async { Files.unmount(dead: true) }
        guard wanted, on else { return }
        if plain { return connect() }
        // The Mac is locked, for instance: its key does not answer. Later then, more and more rarely.
        log("files: connection ended (\(status)), again in \(Int(retry)) s")
        DispatchQueue.main.asyncAfter(deadline: .now() + retry) { [self] in connect() }
        retry = min(retry * 2, 120)
    }
    func stop() {
        wanted = false; ready = false
        work.sync { Files.unmount() }
        try? input?.fileHandleForWriting.close(); process?.terminate()
    }
    /// Those of the Mac, and those that are on the PC already, by their path from its home folder.
    static func split(_ urls: [URL]) -> ([URL], [String]) {
        let root = folder + "/"
        return (urls.filter { !$0.path.hasPrefix(root) }, urls.map(\.path).filter { $0.hasPrefix(root) }.map { String($0.dropFirst(root.count)) })
    }
    func show() { if ready { NSWorkspace.shared.open(URL(fileURLWithPath: Files.folder)) } else { NSSound.beep() } }
}
