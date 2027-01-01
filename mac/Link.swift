import AppKit

// MARK: - SSH link

final class Link {
    var onMessage: ((UInt8, UInt32, Data) -> Void)?   // called on the reader thread
    var onClose: (() -> Void)?                        // called on the main thread
    var onAway: ((Bool) -> Void)?                     // same; nothing goes through, not even SSH: the session waits for the network
    private var process: Process?
    private var out: Int32 = -1
    static let socket = NSHomeDirectory() + "/Library/Caches/Tuxlight/\(host)\(channel).ssh"
    // ControlPersist in the user's own settings would send the shared connection to the background: it would look gone, and another made every 2 s, for ever.
    private static let options = ["-o", "BatchMode=yes", "-o", "ControlPersist=no", "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=3", "-o", "Compression=no",
                                  "-o", "ForwardAgent=no", "-o", "IPQoS=ef", "-c", "aes128-gcm@openssh.com,aes256-gcm@openssh.com,chacha20-poly1305@openssh.com"]
                                  + (option("--ssh")?.split(separator: " ").map(String.init) ?? [])   // tests: through a bad network
    private static var master: Process?

    /// Tuxlight keeps the shared connection open for the others.
    static func holdMaster() {
        try? FileManager.default.createDirectory(atPath: (socket as NSString).deletingLastPathComponent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard master?.isRunning != true else { return }
        if FileManager.default.fileExists(atPath: socket) {   // left by a previous run: close it properly
            let q = Process(); q.executableURL = URL(fileURLWithPath: "/usr/bin/ssh"); q.arguments = SSH.base + ["-S", socket, "-O", "exit", host]; q.standardError = FileHandle.nullDevice; q.standardOutput = FileHandle.nullDevice
            try? q.run(); q.waitUntilExit(); try? FileManager.default.removeItem(atPath: socket)
        }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = SSH.base + ["-M", "-N", "-T", "-S", socket] + options + [host]; p.standardInput = FileHandle.nullDevice
        p.terminationHandler = { [from = Date()] _ in DispatchQueue.main.asyncAfter(deadline: .now() + (keeps && from.timeIntervalSinceNow < -10 ? 0 : 2)) { holdMaster() } }   // at once if it had worked
        do { try p.run(); master = p } catch { log("ssh: \(error)") }
    }
    /// Its connection is dead and SSH has not noticed: a new one, 2 s sooner than by itself.
    static func renewMaster() { let old = master; old?.terminationHandler = nil; old?.terminate(); master = nil; holdMaster() }
    static func dropMaster() { master?.terminationHandler = nil; master?.terminate() }

    private let writer = DispatchQueue(label: "tuxlight.write", qos: .userInteractive)
    /// The writer may be stuck in a dead SSH: what the others need to know has its own lock.
    private let lock = NSLock()
    private var way: Way?, ended = false, waits = false
    var away: Bool { locked { waits } }
    private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

    /// UDP, once SSH has introduced the two ends (see ../net). SSH stays open beside it, and is what is left when nothing else goes through.
    private final class Way {
        let wire: UnsafeRawPointer, lock = NSLock()
        var open = false, held: [(UInt8, UInt32, Data)] = [], up = false, since = UInt64.max, context: UnsafeMutableRawPointer?
        var alone = false   // something said over UDP was answered there: neither end waits for SSH any more
        init(_ w: UnsafeRawPointer) { wire = w }
        deinit { tuxlight_free(wire) }
        var state: TuxlightState { tuxlight_state(wire) }
        var trouble: String { var b = [UInt8](repeating: 0, count: 1000); tuxlight_trouble(wire, &b, b.count); return String(decoding: b.prefix { $0 != 0 }, as: UTF8.self) }
    }
    private final class Heard { weak var link: Link?; var way: Way?; let ready = DispatchSemaphore(value: 0); init(_ l: Link) { link = l } }
    /// What a network did not let through is not tried again for a while.
    private static var avoid = 0.0, failures = 0
    /// Where the packets of the small apps go: macOS asks once for each program that talks to the local network.
    static let relay = socket + "-udp"
    static func holdRelay() { if !tuxlight_relay(relay) { log("UDP for the apps: no") } }

    private let voice = OpusWriter()   // on the writer's queue

    /// How it goes, for the statistics.
    var state: TuxlightState? { locked { way.flatMap { $0.up ? $0 : nil } }?.state }

    /// The PC says where it listens. `--udp off`, or `address:+1000` for the tests: elsewhere, on ports that much higher.
    private func call(_ d: Data) {
        guard option("--udp") != "off", shared.object(forKey: "udp") as? Bool ?? true, ProcessInfo.processInfo.systemUptime > Link.avoid, let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let port = o["port"] as? Int, let keys = o["keys"] as? String else { return }
        var known: [String]
        if let t = option("--udp")?.components(separatedBy: ":+"), t.count == 2 { known = ["\(t[0]):\(port + (Int(t[1]) ?? 0))"] }
        else {
            known = ((o["addresses"] as? [String]) ?? []).map { $0.contains(":") ? "[\($0)]:\(port)" : "\($0):\(port)" }
            if let n = Link.name { known.insert("\(n):\(port)", at: 0) }
        }
        let h = Heard(self), c = Unmanaged.passRetained(h).toOpaque(), relay = onlyApp != nil && FileManager.default.fileExists(atPath: Link.relay) ? Link.relay : nil
        guard let w = tuxlight_call(known.joined(separator: " "), keys, relay, { c, kind, sid, p, n in
            let h = Unmanaged<Heard>.fromOpaque(c!).takeUnretainedValue()
            if h.way == nil { h.ready.wait() }
            guard let link = h.link, let way = h.way else { return }
            switch kind {
            case 1: link.up(way)
            case 2: link.end("the PC said goodbye", way)
            default:
                let d = n > 0 ? Data(bytes: p!, count: n) : Data()
                if kind == 0x56 || kind == 0x73 { link.locked { link.moved += 1 } }   // V, s
                way.lock.lock()
                if !way.open { way.held.append((kind, sid, d)); return way.lock.unlock() }
                way.lock.unlock()
                if kind == 0x50, !way.alone, d.count > 7 { link.locked { way.alone = d.get(0, as: UInt64.self) > way.since } }
                if link.away { DispatchQueue.main.async { link.wait(false) } }
                link.onMessage?(kind, sid, d)
            }
        }, c) else { return log("UDP: no way to the PC") }
        let v = Way(w); v.context = c; h.way = v
        locked { if !ended { way = v } }
        h.ready.signal()
        if locked({ way !== v }) { return close(v) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 4) { [weak self, weak v] in
            guard let self, let v, self.locked({ self.way === v && !v.up }) else { return }
            log("no answer over UDP yet" + (relay != nil ? ", through the relay" : "") + ", \(known.count) addresses. \(v.trouble)")
        }
    }
    /// Its thread stops, and nobody needs it any more a moment later.
    private func close(_ v: Way) { tuxlight_close(v.wire); DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if let c = v.context { v.context = nil; Unmanaged<Heard>.fromOpaque(c).release() } } }
    /// Packets go through both ways: the last thing said through SSH, and from now on everything over there.
    private func up(_ v: Way) { writer.async { [self] in guard locked({ way === v }) else { return }; write(Data([0, 0, 0, 0, 0x79, 0, 0, 0, 0])); locked { v.up = true; v.since = nowMicros() }; let s = v.state; log("over UDP, \(String(format: "%.1f", s.best_rtt / 1000)) ms") } }
    /// The PC has nothing more to say through SSH: what came over UDP meanwhile, then the rest as it comes.
    private func opened() {
        guard let v = locked({ way }) else { return }
        v.lock.lock(); defer { v.lock.unlock() }
        v.held.forEach { onMessage?($0.0, $0.1, $0.2) }; v.held = []; v.open = true
    }

    /// The name SSH uses for the PC, if it goes straight there.
    private static let name: String? = {
        let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh"); p.arguments = SSH.base + ["-G", host]; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let t = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").map { $0.split(separator: " ", maxSplits: 1).map(String.init) }
        func of(_ k: String) -> String? { t.first { $0.count == 2 && $0[0] == k }?[1] }
        return of("proxyjump") ?? of("proxycommand") == nil ? of("hostname") : nil
    }()

    func connect() {
        let p = Process(), i = Pipe(), o = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        // One shared connection for every app of the PC, held by Tuxlight itself: one login, one Local Network permission.
        let shared = FileManager.default.fileExists(atPath: Link.socket)
        p.arguments = SSH.base + ["-T", "-S", shared ? Link.socket : "none", "-o", "ControlMaster=no"] + Link.options + [host, remoteCommand]
        p.standardInput = i; p.standardOutput = o
        if let e = pcJournal() { p.standardError = e }
        do { try p.run() } catch { log("ssh: \(error)"); DispatchQueue.main.async { self.onClose?() }; return }
        process = p
        let fd = i.fileHandleForWriting.fileDescriptor, rfd = o.fileHandleForReading.fileDescriptor
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        writer.sync { out = fd }
        locked { way = nil; ended = false }; elsewhere(); Slow.listen()
        DispatchQueue.global(qos: .userInitiated).async { _ = Link.name }
        let t = Thread { [self] in
            while let h = Link.read(rfd, 9) {
                guard let body = Link.read(rfd, Int(h.get(0, as: UInt32.self))) else { break }
                switch h[4] {
                case 0x59: DispatchQueue.global(qos: .userInteractive).async { [self] in call(body) }   // Y
                case 0x79: opened()        // y
                default: onMessage?(h[4], h.get(5, as: UInt32.self), body)
                }
            }
            writer.sync { if out == fd { out = -1 } }
            withExtendedLifetime((i, o)) {}
            p.terminate(); p.waitUntilExit()
            guard p === process else { return }   // another one has started since
            if locked({ way?.up == true && way!.alone && !ended }) { return log("SSH is gone (\(p.terminationStatus)), UDP goes on") }
            end("link closed (\(p.terminationStatus))", nil)
        }
        t.qualityOfService = .userInteractive; t.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.watch(p) }
    }

    private func end(_ why: String, _ v: Way?) {
        guard leave(v) else { return }
        log(why); process?.terminate()
        DispatchQueue.main.async { self.onClose?() }
    }
    /// true: it was still on.
    private func leave(_ v: Way?) -> Bool {
        lock.lock()
        guard !ended, v == nil || way === v else { lock.unlock(); return false }
        ended = true; waits = false; let w = way; way = nil
        lock.unlock()
        if let w { close(w) }
        return true
    }
    /// SSH notices by itself that nothing comes any more; for UDP we do.
    private func watch(_ p: Process) {
        if p === process, let s = state, s.silent < 1e6 { Slow.near = s.best_rtt < 10_000; crowd() }
        guard p === process, !locked({ ended }) else { return }
        var soon = false
        if let v = locked({ way?.up == true ? way : nil }) {
            let s = v.state.silent / 1e6, keep = s > 1 && locked({ v.alone }) && Link.shares, yes = keep ? Link.answered : .infinity, asked = yes < min(s - 1, 5)   // SSH, a second after the last word through UDP
            if s < 1 { wait(false); if Link.failures > 0 { Link.failures = 0 } }
            // Without SSH beside it the other end may be gone as well: it says something every second.
            let most = p.isRunning ? 5 : 3.5
            if s > most || away {
                // Another session only once SSH gets through where UDP does not, tried again for a second since. When both are dead it would not get through
                // either, and it needs a login that a locked Mac refuses: this one goes on by itself when the network is back. Whatever happens, for a minute.
                if asked && yes > 1 || s > 60 || !keep {
                    // Where it stops working again and again, SSH alone.
                    if p.isRunning { Link.failures += 1; if Link.failures > 2 { Link.avoid = ProcessInfo.processInfo.systemUptime + 600; Link.failures = 0 } }
                    return end("nothing from the PC for \(Int(s)) s", v)
                }
                wait(true)
            }
            if asked { send("P") { $0.put(nowMicros()) } } else if s > most - 2 || away { Link.ask() }
            soon = keep
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (soon ? 0.25 : 1)) { [weak self] in self?.watch(p) }
    }
    private func wait(_ on: Bool) {
        guard locked({ let new = waits != on && !ended; if new { waits = on }; return new }) else { return }
        // What was pressed just before and did not get there must not come much later, in another window. It is lost, as with another session.
        if on, let v = locked({ way }) { tuxlight_forget(v.wire) }
        log(on ? "nothing goes through, the session waits for the network" : "the network is back"); onAway?(on)
    }
    /// The PC did not answer when it was called `since` s ago, after a sleep or on another network. SSH was asked then too. `old`: how long ago it last did, the sleep included.
    /// A night or a lunch is as good a moment as any for a new session.
    func doubt(_ old: Duration, since: Double, online: Bool) {
        let yes = Link.answered, new = !locked({ way?.up == true && way!.alone }) || !Link.shares, over = new || old > .seconds(600)
        // Without a network the shared connection may still be good once there is one, and another needs a login.
        if Link.master != nil, new || yes > since && (over || online) { Link.renewMaster() }
        if over || yes > 1 && yes < since { stop() } else { wait(true); Link.ask() }
    }

    /// `defaults write io.github.qberal.tuxlight keep -bool false`: another session after every cut.
    private static var keeps: Bool { shared.object(forKey: "keep") == nil || shared.bool(forKey: "keep") }
    /// A session can be kept: somebody holds the shared connection, and makes it again when it breaks.
    private static var shares: Bool { keeps && (master != nil || onlyApp != nil && !quiet && !NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).isEmpty) }
    /// How long ago SSH got through, for every app: the age of this file, or of the shared connection.
    private static let answer = socket + "-answer"
    static var answered: Double { min(age(answer), age(socket)) }
    private static func age(_ f: String) -> Double {
        var s = stat(); guard lstat(f, &s) == 0, f == socket || s.st_size > 0 else { return .infinity }
        return abs(Date().timeIntervalSince1970 - Double(s.st_mtimespec.tv_sec) - Double(s.st_mtimespec.tv_nsec) / 1e9)   // below 0: the clock was put back
    }
    /// Does SSH get through? Only through the shared connection (no way of its own: ProxyCommand), so without a login: nothing to sign or to touch, not a line in
    /// the journal of the PC. One app asks for all of them.
    static func ask() {
        guard shares, FileManager.default.fileExists(atPath: socket) else { return }
        let f = Darwin.open(answer, O_RDWR | O_CREAT | O_EXLOCK | O_NONBLOCK | O_CLOEXEC, 0o600); guard f >= 0 else { return }
        let q = Process(), e = Pipe(); q.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        q.arguments = SSH.base + ["-T", "-n", "-S", socket, "-o", "ControlMaster=no", "-o", "ProxyCommand=false", "-o", "LogLevel=ERROR"] + options + [host, "true"]; q.standardOutput = FileHandle.nullDevice; q.standardError = e
        q.terminationHandler = { q in
            // 255 is SSH itself, anything else what the PC made of it. Refused: more programs than one connection takes, but the PC said so.
            if q.terminationReason == .exit && q.terminationStatus != 255 || String(decoding: e.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).contains("refused by peer") { pwrite(f, "1", 1, 0) }
            Darwin.close(f)
        }
        do { try q.run() } catch { Darwin.close(f) }
    }

    /// The last key or click here, or picture of something that moves; pictures and sounds of this second; the last key; when something moved though nobody typed.
    private var used = 0.0, moved = 0, typed = 0.0, moving = 0.0
    /// The shortest round trip on this network, and since when we are on it: the transport forgets its own after 20 s, a copy may last for hours.
    private var best = Double.infinity, since = 0.0
    /// The queue of the line in ms, four times a second; when it was last said.
    private var queues: [Double] = [], looks = false, said: Double?, told: Bool?
    func elsewhere() { best = .infinity; since = ProcessInfo.processInfo.systemUptime; queues = []; said = nil; told = nil }
    /// Copies fill the queue of the router, and keys and pictures wait in it. While this app is in use they are asked to give way, every second.
    private func crowd() {
        let now = ProcessInfo.processInfo.systemUptime
        locked { if moved > 9 { used = now; if now - typed > 2 { moving = now } }; moved = 0 }   // a cursor that blinks does not count
        if told != Slow.on { told = Slow.on; send("g") { [on = Slow.on] in if on { $0.append(Data("0 0 0".utf8)) } } }   // may the PC hold copies back?
        if !looks { looks = true; look() }
    }
    private func look() {
        let now = ProcessInfo.processInfo.systemUptime
        guard Slow.on, let s = state, locked({ now - used < 8 }) else { looks = false; queues = []; said = nil; return }
        if now - since > 21 { best = min(best, s.best_rtt) }
        // The shortest of a whole second: a network that trembles, or a radio that was away for a moment, is no queue.
        queues = queues.suffix(3) + [(s.waiting + s.best_rtt - min(best, s.best_rtt)) / 1000]
        if queues.count == 4, let late = queues.min(), said.map({ now - $0 > 0.95 }) ?? (late > 30) { said = now
            let t = "\(Int(late)) \(Int(min(best, s.best_rtt) / 1000) + 1) \(locked { now - moving < 2 } ? 1 : 0)"; Signal.giveWay.send(t); send("g") { $0.append(Data(t.utf8)) }   // to our own copies, and to those of the PC
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.look() }
    }

    func stop() {
        guard process != nil else { return }
        writer.async { [self] in write(Data([0, 0, 0, 0, 0x7a, 0, 0, 0, 0])) }
        let on = leave(nil); process?.terminate()
        if on { DispatchQueue.main.async { self.onClose?() } }
    }

    private static func read(_ fd: Int32, _ n: Int) -> Data? {
        if n == 0 { return Data() }
        var d = Data(count: n), got = 0
        while got < n {
            let r = d.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + got, n - got) }
            if r < 0 && errno == EINTR { continue }
            if r <= 0 { return nil }
            got += r
        }
        return d
    }

    /// A message for reader.rs on the PC.
    func tell(_ o: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: o) else { return }
        if dumpDir != nil { log("tell \(String(decoding: d, as: UTF8.self))") }
        send("J", hand: o["type"] != nil || o["launch"] != nil) { $0.append(d) }
    }

    func send(_ type: Character, _ sid: UInt32 = 0, hand: Bool = false, _ build: (inout Data) -> Void = { _ in }) {
        var body = Data(); build(&body)
        if "MBKA".contains(type) { locked { used = ProcessInfo.processInfo.systemUptime; if type == "K" { typed = used } } }
        if dumpDir != nil, "MBKAFR".contains(type) { log("send \(type) \(sid) \(body.map { String(format: "%02x", $0) }.joined())") }
        // What a hand does in a window that says it is away is lost, as without a connection; except letting go of a key or a button, and where.
        let hand = hand || type == "A" || "KB".contains(type) && body.last != 0
        if hand, away { return }
        writer.async { [self] in
            let small = type == "U" ? voice.write(body) : nil   // v
            guard let v = locked({ way?.up == true ? way : nil }) else {
                var m = Data()
                for b in small ?? [body] { m.put(UInt32(b.count)); m.put(small == nil ? type.asciiValue! : 0x76); m.put(sid); m.append(b) }
                return write(m)
            }
            // Pasting what was just copied: after it has arrived. Nothing else waits for a large copy.
            if type == "K", body.count == 5, body.get(0, as: UInt32.self) == 47, body[4] == 1 { tuxlight_after_all(v.wire) }
            if let small {
                for p in small { p.withUnsafeBytes { tuxlight_say(v.wire, 2, 0x76, sid, $0.bindMemory(to: UInt8.self).baseAddress, p.count) } }
                return
            }
            let how: UInt8 = type == "U" ? 2 : type == "T" && body.count > 4096 ? 1 : hand ? 3 : 0
            body.withUnsafeBytes { tuxlight_say(v.wire, how, type.asciiValue!, sid, $0.bindMemory(to: UInt8.self).baseAddress, body.count) }
        }
    }
    /// Through SSH; on the writer's queue.
    private func write(_ m: Data) {
        guard out >= 0 else { return }
        var off = 0
        while off < m.count {
            let r = m.withUnsafeBytes { Darwin.write(out, $0.baseAddress! + off, m.count - off) }
            if r < 0 && errno == EINTR { continue }
            if r <= 0 { return }
            off += r
        }
    }
}
