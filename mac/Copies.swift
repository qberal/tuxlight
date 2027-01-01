import Foundation

// MARK: - Copies that give way

/// A copy to the PC gives way to keys and pictures: before each piece it asks here how much may leave (net/src/slow.rs). The other way the
/// PC does the same (linux/src/slow.rs). `defaults write io.github.qberal.tuxlight copies -bool false`: never, on both sides.
final class Slow {
    static var on: Bool { shared.object(forKey: "copies") as? Bool ?? true }
    /// The PC is next door, under 10 ms there and back: nothing changes before a queue has been seen.
    static var near = true
    private static let lock = NSLock()
    /// ms that wait, ms the way takes without it, when that was said, and whether pictures move.
    private static var queue = (late: 0.0, way: 0.0, at: UInt64(0), moves: false)
    private static let hears: Void = Signal.giveWay.hear { s in
        let n = s.split(separator: " ").compactMap { Double($0) }
        if n.count == 3 { lock.lock(); queue = (n[0], n[1], nowMicros(), n[2] > 0); lock.unlock() }
    }
    static func listen() { _ = hears }

    private let own = tuxlight_slow(), ssh: Process
    /// The TCP connection: process and descriptor.
    private var line: (pid: pid_t, fd: Int32)?, tries = 0, left = UInt64(0)

    init?(_ p: Process) { ssh = p; if !Slow.on { return nil } }
    deinit { tuxlight_slow_free(own) }

    /// Writes them, as slowly as it has to.
    func write(_ d: Data, to: FileHandle) throws {
        var d = d
        while !d.isEmpty { let n = next(d.count); try to.write(contentsOf: d.prefix(n)); d = d.dropFirst(n); left = nowMicros() }
    }
    /// How many of `wish` bytes may leave; waits for it.
    private func next(_ wish: Int) -> Int {
        while let away = away(), ssh.isRunning {
            Slow.lock.lock(); var q = Slow.queue; Slow.lock.unlock()
            if nowMicros() > q.at + 2_500_000 { q.at = 0 }
            let n = tuxlight_next(own, Slow.near, away, q.late, q.way, q.at, q.moves, wish)
            if n > 0 { return n }
            usleep(2000)
        }
        return wish
    }

    /// Bytes of that connection that have not arrived, as lsof shows them; -1 while its socket is full or ssh may not have taken
    /// the last ones yet, for then there are more. nil: it has none of its own (ProxyCommand), or macOS does not tell.
    private func away() -> Int64? {
        if line == nil, tries < 100 { tries += 1; line = Slow.find(ssh.processIdentifier) ?? Slow.master.flatMap(Slow.find) }
        return line.flatMap { Slow.look($0.pid, $0.fd) }.map { let s = $0.psi.soi_snd; return nowMicros() > left + 3000 && s.sbi_cc < s.sbi_hiwat / 8 * 7 ? Int64(s.sbi_cc) : -1 }
    }
    private static func look(_ p: pid_t, _ fd: Int32) -> socket_fdinfo? {
        var i = socket_fdinfo(); let n = Int32(MemoryLayout<socket_fdinfo>.size)
        return proc_pidfdinfo(p, fd, PROC_PIDFDSOCKETINFO, &i, n) == n && i.psi.soi_kind == SOCKINFO_TCP && i.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_ESTABLISHED ? i : nil
    }
    /// The first one it opened: later ones belong to the forwarded ports of the user.
    private static func find(_ p: pid_t) -> (pid: pid_t, fd: Int32)? { (3..<32).first { look(p, $0) != nil }.map { (p, $0) } }
    /// Who holds the shared connection.
    private static var master: pid_t? {
        var a = sockaddr_un(), p = pid_t(0), n = socklen_t(4); a.sun_family = sa_family_t(AF_UNIX); let s = socket(AF_UNIX, SOCK_STREAM, 0); defer { close(s) }
        withUnsafeMutableBytes(of: &a.sun_path) { to in _ = Link.socket.withCString { strlcpy(to.baseAddress, $0, to.count) } }
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        return r == 0 && getsockopt(s, SOL_LOCAL, LOCAL_PEERPID, &p, &n) == 0 ? p : nil
    }
}
