import Foundation

/// What unpacks a copy on the PC.
private let unpack = receiver

// MARK: - The connection of the large copies

/// What is dragged, dropped or pasted and takes a while has an SSH connection of its own. In the shared one a program that opens would wait behind
/// it for seconds; and this one can give way to keys and pictures (`Line`). Tuxlight itself opens it for the first copy worth a login, and closes
/// it some minutes after the last one. Where that does not work, or not soon, a copy takes the shared one.
/// `defaults write io.github.qberal.tuxlight copies -bool false`: always the shared one.
enum Copies {
    /// It is there as soon as the PC has let us in. The same with a "-": on its way, worth waiting for. With a "!": not for now.
    private static let own = NSHomeDirectory() + "/Library/Caches/Tuxlight/\(host)\(channel).cpy"
    static var there: Bool { FileManager.default.fileExists(atPath: own) }
    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    /// For one copy: the connection it takes, and what runs on the PC.
    struct Way {
        private(set) var socket = Link.socket
        private var mark: String?
        init() {}
        /// `large`: is it at least that many bytes? Not on the main thread: the first copy waits for the login, unless the user stops it.
        init(up: Bool, stopped: @autoclosure () -> Bool, _ large: (Int) -> Bool) {
            guard shared.object(forKey: "copies") as? Bool ?? true, let trip = DispatchQueue.main.sync(execute: { Link.trip }) else { return }
            // A login is ten round trips and more: 0.14 s next door, where a line is seldom full, else 0.4 to 1 s. The way up is mostly the slower one.
            guard large(trip < 10_000 ? 64 << 20 : up ? 1 << 20 : 4 << 20) else { return }
            Signal.copy.send("")
            if FileManager.default.fileExists(atPath: own + "!") { return }
            let asked = now
            while !there {
                if stopped() || now - asked > (FileManager.default.fileExists(atPath: own + "-") ? 5 : 0.3) { return }
                usleep(10_000)
            }
            socket = own; mark = "tuxlight." + UUID().uuidString
        }
        func lead(_ ssh: Process) { ssh.arguments = ssh.arguments?.map { $0 == Link.socket ? socket : $0 } }

        /// When the user stops a copy, ssh still has some megabytes of it, and sends them. Only the PC can end that: the archive goes through a `cat`
        /// there, whose number is in a file. Without it the program cleans up what it has, as when the connection drops.
        var receiver: String {
            guard let mark else { return unpack }
            return "exec sh -c 'f=${XDG_RUNTIME_DIR:-/tmp}/\(mark); { read -r p x </proc/self/stat; echo $p >$f; exec cat; } | (\(unpack)); s=$?; rm -f $f; exit $s'"
        }
        func stop() {
            guard let mark else { return }
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh"); p.standardError = FileHandle.nullDevice
            p.arguments = ["-o", "BatchMode=yes", "-o", "ControlMaster=no", "-o", "ProxyCommand=false", "-S", Link.socket, host, "exec sh -c 'kill -s PIPE $(cat ${XDG_RUNTIME_DIR:-/tmp}/\(mark))'"]   // never a login for that
            try? p.run()
        }
    }

    // In Tuxlight itself, on this queue.
    private static let work = DispatchQueue(label: "tuxlight.copies")
    private static var ssh: Process?, ready = false, asked = false, pause = 0.0
    /// The login took long: maybe a key that asked for a finger. Then the connection stays, rather than ask again for the next copy.
    private static var dear = false

    static func hold() {
        work.async { if there { tell("stop") }; forget() }   // left by a run that ended badly
        Signal.copy.hear { _ in work.async { asked = true; connect() } }
        Signal.giveWay.hear { s in let n = s.split(separator: " ").compactMap { Double($0) }; if n.count == 2 { Line.all.forEach { $0.giveWay(n[0], n[1]) } } }
    }
    private static func forget() { ["", "-", "!"].forEach { unlink(own + $0) } }

    private static func connect() {
        guard ssh == nil, now > pause else { return }
        unlink(own + "!"); FileManager.default.createFile(atPath: own + "-", contents: nil)
        guard Line.straight else { return refused("the settings of ssh choose the way") }
        let p = Process(), line = Line(p), began = now
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh"); p.standardInput = FileHandle.nullDevice
        // As the shared one (its ciphers cost a quarter of the others), but these packets are in no hurry, and the forwarded ports of the user are taken.
        p.arguments = ["-M", "-N", "-T", "-S", own, "-o", "ControlPersist=no", "-o", "ClearAllForwardings=yes"] + Link.options.map { $0 == "IPQoS=ef" ? "IPQoS=none" : $0 } + Line.options + [host]
        p.terminationHandler = { p in work.async { ended(p, line) } }
        do { try p.run() } catch { return refused("\(error)") }
        line.started(); ssh = p; ready = false
        look(p, began); rest(p, line, 0)
    }
    private static func look(_ p: Process, _ began: Double) {
        guard ssh === p else { return }
        if there { ready = true; dear = now - began > 2.5; unlink(own + "-"); return log("copies: a connection of their own after \(Int((now - began) * 1000)) ms") }
        // The key asks for a finger, or the line is full: the copy does not wait any longer. This is for the next one.
        let late = now - began > 4; if late { unlink(own + "-") }
        work.asyncAfter(deadline: .now() + (late ? 0.5 : 0.02)) { look(p, began) }
    }
    /// Not the next copies either, for a while: nobody wants to be asked for the same key again and again.
    private static func refused(_ why: String) { forget(); FileManager.default.createFile(atPath: own + "!", contents: nil); pause = now + 600; log("copies: \(why), they take the shared connection") }

    private static func ended(_ p: Process, _ line: Line) {
        line.close()
        guard ssh === p else { return }
        ssh = nil; if ready { forget() } else { refused("no connection of their own (\(p.terminationStatus))") }
    }
    /// Nobody asked for it in the last five minutes, and nothing goes through any more.
    private static func rest(_ p: Process, _ line: Line, _ before: UInt64) {
        asked = false
        work.asyncAfter(deadline: .now() + 300) { if ssh === p { let n = line.passed; asked || ready && dear || n > before + 1 << 20 ? rest(p, line, n) : leave() } }
    }
    /// Nothing new goes through it, and it ends with the last of its copies.
    private static func leave() {
        guard let p = ssh else { return }
        ssh = nil
        if !ready || !tell("stop") { p.terminate() }
        forget()
    }
    @discardableResult private static func tell(_ what: String) -> Bool {
        let q = Process(), done = DispatchSemaphore(value: 0); q.executableURL = URL(fileURLWithPath: "/usr/bin/ssh"); q.arguments = ["-S", own, "-O", what, host]
        q.standardError = FileHandle.nullDevice; q.standardOutput = FileHandle.nullDevice; q.terminationHandler = { _ in done.signal() }
        guard (try? q.run()) != nil else { return false }
        if done.wait(timeout: .now() + 2) == .timedOut { q.terminate(); return false }
        return q.terminationStatus == 0
    }
    /// The PC does not answer, or the Mac is on another network.
    static func renew() { work.async { pause = 0; unlink(own + "!"); leave() } }
    static func drop() { Line.all.forEach { $0.ssh.terminate() } }
}

// MARK: - A connection that gives way

/// The TCP socket of an ssh. ssh has it, nobody stands between the two; we only keep a copy, and that is enough to change its class. In the
/// background class of macOS a copy slows down as soon as a queue grows somewhere (LEDBAT), in both directions, and the keys do not wait behind
/// it. It is slower for it: only while somebody is there and the line is full (`Link.crowd`). On the main thread.
final class Line {
    static private(set) var all: [Line] = []
    let ssh: Process
    private var fd: Int32 = -1, over = false
    /// Did our own program get through to the PC?
    private(set) var opened = false
    /// The folder: macOS takes a disk away that answers too late. Under 90 KB/s it does not give way, and what fills an empty queue looks faster at first.
    private let careful: Bool
    private let ours: Int32, theirs: FileHandle
    /// In the background class. What went through and when, as last seen; bytes per second before.
    private var behind = false, seen = (at: 0.0, out: UInt64(0), in: UInt64(0)), before = (out: 0.0, in: 0.0)
    /// When all that was first seen, and the bytes on their way then. What leaves the Mac at first fills an empty queue, faster than the line is.
    private var first: (at: Double, out: UInt64, way: Double)?
    /// On a radio that trembles the class takes nearly everything. Then a limit on the bytes on their way instead. 0: none.
    private var room = 0.0, meagre = 0
    private var asked = 0.0, crawls = 0, began = (at: 0.0, bytes: UInt64(0))
    /// Until then the background class is of no use.
    private static var useless = 0.0

    /// Would ssh go straight to the PC, from here and now (`Match`)? Its name, its address and its port are for ssh to say (%h %p); where the
    /// settings of the user say more than that, the connection stays the business of ssh alone. Nor where a forwarded port that is taken ends an ssh.
    static var straight: Bool {
        let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh"); p.arguments = ["-G", host]; p.standardInput = FileHandle.nullDevice; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        let t = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(whereSeparator: \.isNewline).map { $0.lowercased() }
        try? o.fileHandleForReading.close()   // nobody else does soon, on a queue
        return ["addressfamily any", "canonicalizehostname false"].allSatisfy(t.contains) && !["proxyjump ", "proxycommand ", "bindaddress ", "bindinterface ", "exitonforwardfailure yes"].contains { n in t.contains { $0.hasPrefix(n) } }
    }
    static let options = ["-o", "ProxyUseFdpass=yes", "-o", #"ProxyCommand="$TL_SELF" --carry %h %p"#]

    /// Before it runs. Its errors come through a socket instead of a pipe: `carry` sends us the other one that way.
    init(_ p: Process, careful: Bool = false) {
        self.careful = careful
        var s: [Int32] = [-1, -1]; socketpair(AF_UNIX, SOCK_STREAM, 0, &s); s.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
        ssh = p; ours = s[0]; theirs = FileHandle(fileDescriptor: s[1], closeOnDealloc: true); p.standardError = theirs
        p.environment = (p.environment ?? ProcessInfo.processInfo.environment).merging(["TL_SELF": Bundle.main.executablePath ?? ""]) { $1 }
    }
    deinit { if fd >= 0 { Darwin.close(fd) } }
    /// It runs.
    func started() {
        try? theirs.close()
        Thread { [self] in while hear() {}; Darwin.close(ours) }.start()
        DispatchQueue.main.async { [self] in if !over { Line.all.append(self) } }
    }
    /// It is gone: the connection ends with our copy.
    func close() { DispatchQueue.main.async { [self] in over = true; Line.all.removeAll { $0 === self }; if fd >= 0 { Darwin.close(fd) }; fd = -1 } }

    private func hear() -> Bool {
        var b = [UInt8](repeating: 0, count: 300), c: [Int32] = [0, 0, 0, 0]
        let n = Line.message(&b, &c) { recvmsg(ours, &$0, 0) }
        if c[0] == 16, c[2] == SCM_RIGHTS {
            // What waits in the socket (up to 2 MB otherwise) cannot be taken back when a copy is stopped. 256 KB are as fast, also far away.
            let f = c[3]; var most: Int32 = 256 << 10; _ = fcntl(f, F_SETFD, FD_CLOEXEC); setsockopt(f, IPPROTO_TCP, TCP_NOTSENT_LOWAT, &most, 4)
            DispatchQueue.main.async { [self] in opened = true; if over { Darwin.close(f) } else { fd = f } }
        }
        let t = String(decoding: b.prefix(max(n, 0)), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { log("ssh: \(t)") }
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
        want.ai_socktype = SOCK_STREAM; alarm(60)
        guard a.count > 3, getaddrinfo(a[2], a[3], &want, &l) == 0 else { exit(1) }
        while let i = l?.pointee {
            let s = socket(i.ai_family, i.ai_socktype, i.ai_protocol); var on: Int32 = 1, most: Int32 = 8
            setsockopt(s, IPPROTO_TCP, TCP_CONNECTIONTIMEOUT, &most, 4)   // for each address, as ssh does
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
    /// Bytes that have not arrived yet.
    private static func way(_ i: tcp_connection_info) -> Double { Double(min(i.tcpi_snd_cwnd, i.tcpi_snd_sbbytes)) }
    /// Bytes, both ways. Not from the main thread.
    var passed: UInt64 { DispatchQueue.main.sync { numbers.map { $0.tcpi_txbytes + $0.tcpi_rxbytes } ?? 0 } }

    /// Somebody types or looks at something that moves, and a queue of that many ms stands before them, where the way takes `trip` without it. Said every second.
    func giveWay(_ late: Double, _ trip: Double) {
        let now = ProcessInfo.processInfo.systemUptime; asked = now
        if behind { look(now, late, trip) } else if late > 30, now > Line.useless, let a = numbers {
            // Is it us, and how fast? A line of 80 Mbit/s and more has no queue that lasts: a radio that was away for a moment. On a slow one 0.2 s
            // may well be between two bursts: from the second time on it is more than a second.
            let from = now - seen.at < 1.5 ? seen : (at: now, out: a.tcpi_txbytes, in: a.tcpi_rxbytes), way = Line.way(a); seen = (now, a.tcpi_txbytes, a.tcpi_rxbytes)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [self] in
                guard !behind, let b = numbers else { return }
                let now = ProcessInfo.processInfo.systemUptime, s = now - from.at
                first = (from.at, from.out, way)
                before = (Double(b.tcpi_txbytes - from.out) / s, Double(b.tcpi_rxbytes - from.in) / s)
                guard case (careful ? 90_000 : 20_000)..<10_000_000 = max(before.out, before.in), s > 1 || !careful else { return }
                (behind, crawls, seen) = (set(100), 0, (now, b.tcpi_txbytes, b.tcpi_rxbytes)); began = (now, b.tcpi_txbytes + b.tcpi_rxbytes)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [self] in if behind, ProcessInfo.processInfo.systemUptime - asked > 2.4 { full() } }
    }
    /// macOS remembers the shortest round trip of the last ten minutes. On a way that has become longer (a VPN) it sees a queue that is not there,
    /// and lets two packets through at a time, for minutes.
    private func look(_ now: Double, _ late: Double, _ trip: Double) {
        guard now - seen.at > 0.9, let i = numbers else { return }
        let s = now - seen.at, out = Double(i.tcpi_txbytes - seen.out) / s, into = Double(i.tcpi_rxbytes - seen.in) / s, least = 3 * i.tcpi_maxseg
        seen = (now, i.tcpi_txbytes, i.tcpi_rxbytes)
        // What has arrived since is at least half of what the line takes: the class may have cost the rest.
        if let f = first { first = nil; before.out = min(before.out, 2 * max(Double(i.tcpi_txbytes - f.out) - Line.way(i) + f.way, 0) / (now - f.at)) }
        if out == 0, i.tcpi_snd_sbbytes > 30_000 { return }   // nothing at all: TCP gets over its losses
        let up = before.out > before.in, most = max(before.out, before.in), got = up ? out : into
        if room > 0 {
            // What fills the line and no queue. A queue that stays although we take less than a third is not ours.
            let fits = most * trip / 1000, few = max(fits / 3, Double(4 * i.tcpi_maxseg))
            crawls = late > 40 && got < most / 3 ? crawls + 1 : 0
            return crawls == 4 ? useless() : limit(min(max(room * (late > 40 ? 0.8 : late < 20 ? 1.15 : 1), few), max(fits * 3, few)))
        }
        meagre = most > 90_000 && got > 0 && got < most / 3 && (!up || i.tcpi_snd_sbbytes > 30_000) ? meagre + 1 : 0
        if meagre == 3 { _ = set(0); crawls = 0; return limit(max(most * trip / 1000, Double(4 * i.tcpi_maxseg))) }
        func poor(_ rate: Double, _ was: Double) -> Bool { rate < was / 10 || rate < 50_000 && rate < was / 4 && late < 15 }
        crawls = i.tcpi_snd_sbbytes > 30_000 && poor(out, before.out) && i.tcpi_snd_cwnd <= least || i.tcpi_rcv_wnd <= least && into > 0 && poor(into, before.in) ? crawls + 1 : 0
        if crawls == 4 { useless() }
    }
    private func useless() { full(); Line.useless = ProcessInfo.processInfo.systemUptime + 600; log("copies: giving way is of no use on this way, not again for 10 minutes") }
    private func limit(_ n: Double) { room = n; var n = Int32(n); setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &n, 4); setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &n, 4) }
    private func full() {
        _ = set(0); behind = false; meagre = 0; if room > 0 { limit(4_000_000); room = 0 }
        if let i = numbers { log("copies: gave way for \(Int(ProcessInfo.processInfo.systemUptime - began.at)) s, \((i.tcpi_txbytes + i.tcpi_rxbytes - began.bytes) >> 10) KB went through meanwhile") }
    }
    /// 100: BK_SYS, the only one that gives way. 0: as any connection.
    private func set(_ c: Int32) -> Bool { var c = c; return setsockopt(fd, SOL_SOCKET, 0x1086 /* SO_TRAFFIC_CLASS */, &c, 4) == 0 }
}
