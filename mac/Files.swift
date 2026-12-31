import AppKit

// MARK: - The files of the PC in the Finder

/// The home folder of the PC, as a disk of the Mac: ~/<name of the PC>, and in the sidebar of the Finder. macOS mounts it by itself (NFS)
/// from a socket that only this user can open, which SSH carries to linux/src/share.rs. It has its own connection: copying
/// a large file must not delay the windows. What is dragged goes through it too (`Copies`).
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
    /// The socket of that connection, if we opened it. `plain`: ssh opens it itself, after our way did not work.
    private var line: Line?, plain = false
    private lazy var hears: Void = Signal.giveWay.hear { [weak self] in self?.line?.giveWay(Double($0) ?? 0) }

    var on: Bool {
        get { shared.object(forKey: "files") as? Bool ?? true }
        set { shared.set(newValue, forKey: "files"); if newValue { start() } else { stop(quitting: false) } }
    }

    /// Connected to the PC: the disk comes too, and comes back when its own connection drops.
    func start() { wanted = true; _ = hears; if on, process == nil { work.async { _ = Line.straight; DispatchQueue.main.async { self.connect() } } } }

    private func connect() {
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
        // The drags share it, and we open its socket.
        Copies.forget()
        var more = #"-M -S "$TL_COPIES" -o ControlPersist=no"#
        if Line.straight, !plain { line = Line(for: p); more += #" -o ProxyUseFdpass=yes -o ProxyCommand='"$TL_SELF" --carry %h %p'"# }
        p.environment = ProcessInfo.processInfo.environment.merging(["TL_COPIES": Copies.own, "TL_SELF": Bundle.main.executablePath ?? ""]) { $1 }
        p.arguments![1] = script.replacingOccurrences(of: "-o ControlMaster=no -S none", with: more)
        p.terminationHandler = { [weak self] p in DispatchQueue.main.async { self?.ended(p.terminationStatus) } }
        o.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else if String(decoding: d, as: UTF8.self).contains("ready") { self?.work.async { self?.mount() } }
        }
        do { try p.run() } catch { log("files: \(error)"); process = nil }
        line?.started()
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
            if r == 0 { retry = 5 } else { rmdir(Files.folder); leave() }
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
        // Our way did not lead to the folder: the next time ssh's own, then ours again.
        let ours = line, spoke = ours?.spoke == true
        plain = !ready && ours != nil; ours?.close(); line = nil
        process = nil; input = nil; ready = false; Copies.forget()
        work.async { Files.unmount(dead: true) }
        guard wanted, on else { return }
        if plain, !spoke { log("files: no connection (\(status)), now as ssh does it alone"); return connect() }   // no key was asked for yet
        // The Mac is locked, for instance: its key does not answer. Later then, more and more rarely.
        log("files: connection ended (\(status)), again in \(Int(retry)) s")
        DispatchQueue.main.asyncAfter(deadline: .now() + retry) { [self] in connect() }
        retry = min(retry * 2, 120)
    }
    func stop(quitting: Bool = true) {
        wanted = false; ready = false
        work.sync { Files.unmount() }
        if quitting { try? input?.fileHandleForWriting.close(); process?.terminate() } else { leave() }
    }
    /// Nothing new goes through the connection; it ends by itself after the last of the copies.
    private func leave() { Files.run("/usr/bin/ssh", ["-S", Copies.own, "-O", "stop", host], within: 2); try? input?.fileHandleForWriting.close() }
    /// The network may have changed, and SSH takes 15 s to notice: until then the drags go through the shared connection, which is new.
    func doubt() {
        guard let p = process else { return }
        let aside = Copies.own + "-"; rename(Copies.own, aside)
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in if self?.process === p { rename(aside, Copies.own) } }
    }
    /// Those of the Mac, and those that are on the PC already, by their path from its home folder.
    static func split(_ urls: [URL]) -> ([URL], [String]) {
        let root = folder + "/"
        return (urls.filter { !$0.path.hasPrefix(root) }, urls.map(\.path).filter { $0.hasPrefix(root) }.map { String($0.dropFirst(root.count)) })
    }
    func show() { if ready { NSWorkspace.shared.open(URL(fileURLWithPath: Files.folder)) } else { NSSound.beep() } }
}

/// The connection for what is dragged: the one of the folder while it is there. In the shared one a large copy makes a program that opens wait for seconds.
enum Copies {
    static let own = NSHomeDirectory() + "/Library/Caches/Tuxlight/\(host)\(channel).cpy"   // not longer than the shared one: there is a limit for sockets
    static var socket: String { FileManager.default.fileExists(atPath: own) ? own : Link.socket }
    static func forget() { unlink(own); unlink(own + "-") }

    /// When the user stops a copy, ssh still has up to 4 MB of it, and sends them. Only the PC can end that: the archive goes through a `cat` there,
    /// whose number is in a file. Without it the program cleans up what it has, as when the connection drops.
    static func stoppable(_ mark: String) -> String { "exec sh -c 'f=${XDG_RUNTIME_DIR:-/tmp}/\(mark); { read -r p x </proc/self/stat; echo $p >$f; exec cat; } | (\(receiver)); s=$?; rm -f $f; exit $s'" }
    static func stop(_ mark: String) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh"); p.standardError = FileHandle.nullDevice
        p.arguments = ["-o", "BatchMode=yes", "-o", "ControlMaster=no", "-o", "ProxyCommand=false", "-S", Link.socket, host, "exec sh -c 'kill -s PIPE $(cat ${XDG_RUNTIME_DIR:-/tmp}/\(mark))'"]   // never a new login for that
        try? p.run()
    }
}

// MARK: - A connection that gives way

/// The TCP socket of the folder's connection. ssh has it, nobody stands between the two; we only keep a copy, and that is enough to change its
/// class. In the background class of macOS a copy slows down as soon as a queue grows somewhere (LEDBAT), in both directions, and the keys do
/// not wait behind it. It is slower for it: only while somebody is there and the line is full (`Link.crowd`).
final class Line {
    private var fd: Int32 = -1, over = false
    private let ours: Int32, theirs: FileHandle
    /// In the background class. What went through and when, as last seen; bytes per second before.
    private var behind = false, seen = (at: 0.0, out: UInt64(0), in: UInt64(0)), before = (out: 0.0, in: 0.0)
    private var asked = 0.0, crawls = 0, began = (at: 0.0, bytes: UInt64(0))
    /// Until then the background class is of no use.
    private static var useless = 0.0

    /// Would ssh go straight to that name? Where the settings of the user say more than that, the connection stays the business of ssh alone.
    static let straight: Bool = {
        let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh"); p.arguments = ["-v", "-G", host]; p.standardInput = FileHandle.nullDevice; p.standardOutput = o; p.standardError = o
        guard (try? p.run()) != nil else { return false }
        let t = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(whereSeparator: \.isNewline).map { $0.lowercased() }
        let must = ["hostname " + (host.split(separator: "@").last ?? "").lowercased(), "port 22", "addressfamily any", "canonicalizehostname false"]
        let never = ["proxyjump ", "proxycommand ", "controlpath ", "bindaddress ", "bindinterface ", "debug1: executing command"]   // the last one: Match exec
        let yes = must.allSatisfy(t.contains) && !never.contains { n in t.contains { $0.hasPrefix(n) } }
        if !yes { log("files: the settings of ssh choose the way, copies cannot give way") }
        return yes
    }()

    /// Its errors come through a socket instead of a pipe: `carry` sends us the other one that way.
    init(for p: Process) {
        var s: [Int32] = [-1, -1]; socketpair(AF_UNIX, SOCK_STREAM, 0, &s); s.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
        ours = s[0]; theirs = FileHandle(fileDescriptor: s[1], closeOnDealloc: true); p.standardError = theirs
    }
    func started() {
        try? theirs.close()
        Thread { [self] in while hear() {}; Darwin.close(ours) }.start()
    }
    private func hear() -> Bool {
        var b = [UInt8](repeating: 0, count: 300), c: [Int32] = [0, 0, 0, 0]
        let n = Line.message(&b, &c) { recvmsg(ours, &$0, 0) }
        if c[0] == 16, c[2] == SCM_RIGHTS {
            // What waits in the socket (up to 2 MB otherwise) cannot be taken back when a copy is stopped. 256 KB are as fast, also far away.
            let f = c[3]; var most: Int32 = 256 << 10; _ = fcntl(f, F_SETFD, FD_CLOEXEC); setsockopt(f, IPPROTO_TCP, TCP_NOTSENT_LOWAT, &most, 4)
            DispatchQueue.main.async { [self] in if over { Darwin.close(f) } else { fd = f } }
        }
        let t = String(decoding: b.prefix(max(n, 0)), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { log("files: \(t)") }
        return n > 0 || n < 0 && errno == EINTR
    }
    /// The bytes, and a cmsghdr with one descriptor.
    private static func message(_ b: inout [UInt8], _ c: inout [Int32], _ f: (inout msghdr) -> Int) -> Int {
        b.withUnsafeMutableBytes { b in c.withUnsafeMutableBytes { c in
            var v = iovec(iov_base: b.baseAddress, iov_len: b.count)
            return withUnsafeMutablePointer(to: &v) { var m = msghdr(msg_name: nil, msg_namelen: 0, msg_iov: $0, msg_iovlen: 1, msg_control: c.baseAddress, msg_controllen: 16, msg_flags: 0); return f(&m) }
        } }
    }
    /// Our own program, started by ssh as its ProxyCommand with a name and a port: it connects, gives the socket to Tuxlight and to ssh, and is gone.
    static func carry() -> Never {
        let a = CommandLine.arguments; var want = addrinfo(), l: UnsafeMutablePointer<addrinfo>?
        want.ai_socktype = SOCK_STREAM; alarm(8)   // ssh does not wait longer either
        guard a.count > 3, getaddrinfo(a[2], a[3], &want, &l) == 0 else { exit(1) }
        while let i = l?.pointee {
            let s = socket(i.ai_family, i.ai_socktype, i.ai_protocol); var on: Int32 = 1
            if s >= 0, connect(s, i.ai_addr, i.ai_addrlen) == 0 {
                setsockopt(s, SOL_SOCKET, SO_KEEPALIVE, &on, 4)
                for to: Int32 in [2, 1] { var b: [UInt8] = [10], c = [16, SOL_SOCKET, SCM_RIGHTS, s]; if message(&b, &c, { sendmsg(to, &$0, 0) }) != 1 { exit(1) } }
                exit(0)
            }
            Darwin.close(s); l = i.ai_next
        }
        exit(1)
    }

    private var numbers: tcp_connection_info? {
        var i = tcp_connection_info(), n = socklen_t(MemoryLayout<tcp_connection_info>.size)
        return fd >= 0 && getsockopt(fd, IPPROTO_TCP, TCP_CONNECTION_INFO, &i, &n) == 0 ? i : nil
    }
    /// ssh did talk through it.
    var spoke: Bool { numbers.map { $0.tcpi_txbytes > 0 } == true }
    /// ssh is gone: the connection ends with our copy.
    func close() { over = true; if fd >= 0 { Darwin.close(fd) }; fd = -1 }

    /// Somebody types or looks at something that moves, and the round trips are that many ms longer than they could be. Said every second as long as it lasts.
    func giveWay(_ late: Double) {
        let now = ProcessInfo.processInfo.systemUptime; asked = now
        if behind { look(now, late) } else if late > 30, now > Line.useless, let a = numbers {
            // Is it us, and how fast?
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [self] in
                guard !behind, let b = numbers else { return }
                before = (Double(b.tcpi_txbytes - a.tcpi_txbytes) * 5, Double(b.tcpi_rxbytes - a.tcpi_rxbytes) * 5)
                guard max(before.out, before.in) > 40_000 else { return }
                (behind, crawls, seen) = (set(100), 0, (now + 0.2, b.tcpi_txbytes, b.tcpi_rxbytes)); began = (now, b.tcpi_txbytes + b.tcpi_rxbytes)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [self] in if behind, ProcessInfo.processInfo.systemUptime - asked > 2.4 { full() } }
    }
    /// macOS remembers the shortest round trip of the last ten minutes. On a way that has become longer (a VPN) it sees a queue that is not there,
    /// and lets two packets through at a time, for minutes.
    private func look(_ now: Double, _ late: Double) {
        guard now - seen.at > 0.9, let i = numbers else { return }
        let s = now - seen.at, out = Double(i.tcpi_txbytes - seen.out) / s, into = Double(i.tcpi_rxbytes - seen.in) / s, least = 3 * i.tcpi_maxseg
        seen = (now, i.tcpi_txbytes, i.tcpi_rxbytes)
        func poor(_ rate: Double, _ was: Double) -> Bool { rate < was / 10 || rate < 50_000 && late < 15 }
        crawls = i.tcpi_snd_sbbytes > 30_000 && poor(out, before.out) && i.tcpi_snd_cwnd <= least || i.tcpi_rcv_wnd <= least && into > 0 && poor(into, before.in) ? crawls + 1 : 0
        if crawls == 4 { full(); Line.useless = now + 600; log("files: the background class is of no use on this way, not again for 10 minutes") }
    }
    private func full() {
        _ = set(0); behind = false
        if let i = numbers { log("files: gave way for \(Int(ProcessInfo.processInfo.systemUptime - began.at)) s, \((i.tcpi_txbytes + i.tcpi_rxbytes - began.bytes) >> 10) KB went through meanwhile") }
    }
    /// 100: BK_SYS, the only one that gives way. 0: as any connection.
    private func set(_ c: Int32) -> Bool { var c = c; return setsockopt(fd, SOL_SOCKET, 0x1086 /* SO_TRAFFIC_CLASS */, &c, 4) == 0 }
}
