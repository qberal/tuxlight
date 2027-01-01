import AppKit
import Network
import ServiceManagement

// MARK: - SSH, as it is called everywhere

enum SSH {
    static let folder = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Tuxlight\(channel)")
    static let config = folder.appendingPathComponent("ssh_config"), key = folder.appendingPathComponent("key")
    /// Our own file, if the welcome had to write one: it reads the user's after it. Theirs is never touched.
    static var base: [String] { FileManager.default.fileExists(atPath: config.path) ? ["-F", config.path] : [] }

    struct Answer { let status: Int32, out: String, err: String; var ok: Bool { status == 0 } }

    /// One command on a machine. input: what it reads there; password: answered once for the user, never written anywhere.
    static func run(_ host: String, _ command: String, input: Data = Data(), password: String? = nil, _ more: [String] = [], progress: (@Sendable (Double) -> Void)? = nil) async -> Answer {
        await withCheckedContinuation { c in DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: go(host, command, input, password, more, progress)) } }
    }
    /// A script, whatever the shell of the user there is.
    static func script(_ host: String, _ text: String, password: String? = nil) async -> Answer { await run(host, "exec sh -s", input: Data(text.utf8), password: password) }

    private static func go(_ host: String, _ command: String, _ input: Data, _ password: String?, _ more: [String], _ progress: ((Double) -> Void)?) -> Answer {
        let p = Process(), i = Pipe(), o = Pipe(), e = Pipe(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        var a = base + ["-T", "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=4", "-o", "StrictHostKeyChecking=accept-new", "-o", "ControlMaster=no", "-S", "none"]
        if let password {
            // ssh asks a program for the password: ourselves, see main.swift. It reads it from a pipe that only this user can open.
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let f = folder.appendingPathComponent("ask-\(UUID().uuidString)").path
            guard mkfifo(f, 0o600) == 0 else { return Answer(status: -1, out: "", err: "mkfifo") }
            let fd = open(f, O_RDWR); defer { close(fd) }
            _ = Data((password + "\n").utf8).withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            p.environment = ProcessInfo.processInfo.environment.merging(["SSH_ASKPASS": Bundle.main.executablePath ?? "", "SSH_ASKPASS_REQUIRE": "force", "TL_ASKPASS": f]) { $1 }
            a += ["-o", "PubkeyAuthentication=no", "-o", "PreferredAuthentications=password,keyboard-interactive", "-o", "NumberOfPasswordPrompts=1"]
            defer { unlink(f) }
            return exchange(p, a + more + [host, command], i, o, e, input, progress)
        }
        a += ["-o", "BatchMode=yes"]
        return exchange(p, a + more + [host, command], i, o, e, input, progress)
    }
    private static func exchange(_ p: Process, _ a: [String], _ i: Pipe, _ o: Pipe, _ e: Pipe, _ input: Data, _ progress: ((Double) -> Void)?) -> Answer {
        p.arguments = a; p.standardInput = i; p.standardOutput = o; p.standardError = e
        do { try p.run() } catch { return Answer(status: -1, out: "", err: error.localizedDescription) }
        var out = Data(), err = Data(); let g = DispatchGroup(), q = DispatchQueue(label: "ssh", attributes: .concurrent)
        q.async(group: g) { out = o.fileHandleForReading.readDataToEndOfFile() }
        q.async(group: g) { err = e.fileHandleForReading.readDataToEndOfFile() }
        let fd = i.fileHandleForWriting.fileDescriptor; _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        var sent = 0
        while sent < input.count {
            let n = input.withUnsafeBytes { write(fd, $0.baseAddress! + sent, min(input.count - sent, 1 << 16)) }
            if n < 0, errno == EINTR { continue }; if n <= 0 { break }
            sent += n; progress?(Double(sent) / Double(input.count))
        }
        try? i.fileHandleForWriting.close(); g.wait(); p.waitUntilExit()
        return Answer(status: p.terminationStatus, out: String(decoding: out, as: UTF8.self), err: String(decoding: err, as: UTF8.self))
    }

    /// What ssh would use for this name: hostname, user, port…
    static func settings(_ host: String) async -> [String: String] {
        await withCheckedContinuation { c in DispatchQueue.global(qos: .userInitiated).async {
            let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh"); p.arguments = base + ["-G", host]; p.standardOutput = o; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return c.resume(returning: [:]) }
            let t = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
            c.resume(returning: Dictionary(t.split(separator: "\n").map { $0.split(separator: " ", maxSplits: 1).map(String.init) }.filter { $0.count == 2 }.map { ($0[0], $0[1]) }) { a, _ in a })
        } }
    }
}

// MARK: - The machines one may want

struct Machine: Identifiable, Hashable {
    /// What ssh is given: a name of its settings, or user@address.
    var id: String { to }
    let to: String, name: String, address: String, port: String
    var user = "", known = false   // known: in the ssh settings of the user
    var there: Bool?               // does it answer
    var detail: String { [user, address].filter { !$0.isEmpty }.joined(separator: "@") }
}

/// Those ssh knows already, and those that say on the network that they have it.
@MainActor final class Machines: ObservableObject {
    @Published var all: [Machine] = []
    private var browsers: [NWBrowser] = []

    func look() {
        Task { await mine() }
        for kind in ["_ssh._tcp", "_workstation._tcp"] {
            let b = NWBrowser(for: .bonjour(type: kind, domain: nil), using: .tcp); browsers.append(b)
            b.browseResultsChangedHandler = { r, _ in Task { @MainActor [weak self] in for case .service(let n, _, _, _) in r.map(\.endpoint) { self?.heard(n) } } }
            b.start(queue: .main)
        }
    }
    func stop() { browsers.forEach { $0.cancel() }; browsers = [] }

    private func mine() async {
        let text = (try? String(contentsOfFile: NSHomeDirectory() + "/.ssh/config", encoding: .utf8)) ?? ""
        let names = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.lowercased().hasPrefix("host ") }
            .flatMap { $0.dropFirst(5).split(separator: " ").map(String.init) }.filter { !$0.contains(where: { "*?!".contains($0) }) }
        for n in Setup.ours.map(\.name) + names {
            let s = await SSH.settings(n), h = s["hostname"] ?? n
            guard s["user"] != "git", !["github", "gitlab", "bitbucket"].contains(where: h.contains), !all.contains(where: { $0.to == n }) else { continue }
            // Once each: under the name the user gave it rather than its address, or what the network calls it.
            if all.contains(where: { $0.known && $0.address == h && $0.user == s["user"] ?? "" }), n == h { continue }
            all.removeAll { $0.address.lowercased() == h.lowercased() && (!$0.known || $0.name == h) }
            all.append(Machine(to: n, name: n, address: h, port: s["port"] ?? "22", user: s["user"] ?? "", known: true))
            if s["proxyjump"] == nil, s["proxycommand"] == nil { reach(n, h, s["port"] ?? "22") }
        }
    }
    private func heard(_ service: String) {
        let n = service.replacingOccurrences(of: #" \[[0-9a-f:]+\]$"#, with: "", options: .regularExpression), h = n.replacingOccurrences(of: " ", with: "-") + ".local"
        guard n != Host.current().localizedName, !all.contains(where: { $0.name.lowercased() == n.lowercased() || $0.address.lowercased() == h.lowercased() }) else { return }
        all.append(Machine(to: h, name: n, address: h, port: "22", there: true))
    }
    private func reach(_ id: String, _ h: String, _ port: String) {
        let c = NWConnection(host: .init(h), port: .init(port) ?? 22, using: .tcp); var over = false
        func end(_ ok: Bool) { guard !over else { return }; over = true; c.cancel(); if let i = all.firstIndex(where: { $0.to == id }) { all[i].there = ok } }
        c.stateUpdateHandler = { s in Task { @MainActor in switch s { case .ready: end(true); case .failed: end(false); default: break } } }
        c.start(queue: .main); DispatchQueue.main.asyncAfter(deadline: .now() + 3) { end(false) }
    }
}

// MARK: - Tuxlight put on the PC by the Mac

/// What went wrong, for a person; command: what to type on the PC to go on.
struct Trouble: Error, Equatable { let title: String, text: String; var command: String? }

struct Facts {
    var all: [String: String] = [:]
    subscript(_ k: String) -> String { all[k] ?? "" }
    var system: String { self["system"].isEmpty ? "Linux" : self["system"] }
    var gnome: String { self["gnome"].split(separator: " ").last.map(String.init) ?? "" }
}

enum Setup {
    /// The part for the PC travels in the app: its program and the GNOME extension.
    static let payload = Bundle.main.resourceURL!.appendingPathComponent("pc")
    static var complete: Bool { FileManager.default.fileExists(atPath: payload.appendingPathComponent("tuxlight").path) }
    static let version: String = {
        var h = UInt64(14695981039346656037)
        for f in ["tuxlight", "extension.js", "metadata.json"] { (try? Data(contentsOf: payload.appendingPathComponent(f), options: .alwaysMapped))?.withUnsafeBytes { for b in $0 { h = (h ^ UInt64(b)) &* 1099511628211 } } }
        return String(h, radix: 16)
    }()
    /// What this Mac last put on its PC.
    static var placed: String? { get { shared.string(forKey: "pc.version") } set { shared.set(newValue, forKey: "pc.version") } }

    // MARK: The way in

    enum Door: Equatable { case open, password, closed(Trouble) }
    static func knock(_ to: String, called name: String? = nil) async -> Door {
        let a = await SSH.run(to, "true"), to = name ?? to
        if a.ok { return .open }
        return a.err.contains("Permission denied") ? (a.err.contains("password") || a.err.contains("keyboard-interactive") ? .password : .closed(why(a, to))) : .closed(why(a, to))
    }
    static func why(_ a: SSH.Answer, _ to: String) -> Trouble {
        let e = a.err, last = e.split(separator: "\n").last.map(String.init) ?? loc("ssh stopped (\(a.status))")
        if e.contains("Permission denied") { return Trouble(title: loc("\(to) refuses the connection"), text: loc("It accepts neither this Mac's keys nor passwords. Add one of this Mac's keys to ~/.ssh/authorized_keys.")) }
        if e.contains("IDENTIFICATION HAS CHANGED") { return Trouble(title: loc("\(to) is no longer the same computer"), text: loc("Its host key has changed since last time. If you reinstalled it, remove the old key in Terminal, then try again."), command: "ssh-keygen -R \(to.split(separator: "@").last ?? "")") }
        if e.contains("Could not resolve") { return Trouble(title: loc("Computer not found"), text: loc("No computer answers to the name “\(to.split(separator: "@").last ?? "")”. Try its IP address.")) }
        if e.contains("refused") { return Trouble(title: loc("SSH is off on \(to)"), text: loc("The computer answers, but does not accept connections yet. Run this once on the PC, then try again."), command: "sudo apt install -y openssh-server") }
        if e.contains("timed out") || e.contains("No route") || e.contains("unreachable") || e.contains("Host is down") { return Trouble(title: loc("\(to) is not responding"), text: loc("Check that it is turned on and on the same network, and that Tuxlight is allowed to use the local network in System Settings > Privacy & Security.")) }
        return Trouble(title: loc("Connection failed"), text: last)
    }

    /// A password, once: a key made for this Mac goes over there, and a name for the PC into our own ssh settings.
    static func moveIn(_ m: Machine, password: String) async throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(at: SSH.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if !fm.fileExists(atPath: SSH.key.path) {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen"); p.arguments = ["-q", "-t", "ed25519", "-N", "", "-C", "Tuxlight", "-f", SSH.key.path]; p.standardOutput = FileHandle.nullDevice; try p.run(); p.waitUntilExit()
        }
        guard let pub = try? String(contentsOf: SSH.key.appendingPathExtension("pub"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !pub.isEmpty else { throw Trouble(title: loc("The key could not be created"), text: SSH.key.path) }
        let a = await SSH.script(m.to, """
            umask 077; mkdir -p ~/.ssh; f=~/.ssh/authorized_keys; touch $f; [ -z "$(tail -c1 $f)" ] || echo >> $f
            grep -qxF '\(pub)' $f || echo '\(pub)' >> $f; hostname
            """, password: password)
        guard a.ok else { throw a.err.contains("Permission denied") ? Trouble(title: loc("Wrong password"), text: loc("This is not the password of \(m.user.isEmpty ? NSUserName() : m.user) on \(m.name).")) : why(a, m.name) }
        let name = try await settings(m, said: a.out, key: true)
        guard await SSH.run(name, "true").ok else { forget(name); throw Trouble(title: loc("The key is not accepted"), text: loc("\(m.name) saved this Mac's key but does not accept it. Its SSH server may not allow keys.")) }
        return name
    }
    /// A machine that lets us in already, without a name in the ssh settings of the user.
    static func name(_ m: Machine) async throws -> String {
        let a = await SSH.script(m.to, "hostname"); guard a.ok else { throw why(a, m.name) }
        return try await settings(m, said: a.out, key: false)
    }
    /// The machines of our own ssh settings: a name, and its lines. One that is tried and does not suit takes nothing from the others.
    static var ours: [(name: String, lines: String)] {
        ((try? String(contentsOf: SSH.config, encoding: .utf8)) ?? "").components(separatedBy: "\nHost ").dropFirst().map {
            let l = $0.components(separatedBy: "\nMatch all")[0].components(separatedBy: "\n"); return (l[0], l.dropFirst().filter { !$0.isEmpty }.joined(separator: "\n"))
        }
    }
    private static func write(_ all: [(name: String, lines: String)]) throws {
        if all.isEmpty { for f in [SSH.config, SSH.key, SSH.key.appendingPathExtension("pub")] { try? FileManager.default.removeItem(at: f) }; rmdir(SSH.folder.path); return }
        let t = all.map { "Host \($0.name)\n" + ($0.lines.isEmpty ? "" : $0.lines + "\n") }.joined()
        try Data("# Written by Tuxlight. Your own settings are read after these.\n\(t)Match all\n  Include ~/.ssh/config\n  Include /etc/ssh/ssh_config\n".utf8).write(to: SSH.config, options: .atomic)
    }
    static func forget(_ name: String) { try? write(ours.filter { $0.name != name }) }
    /// Adds a machine to them, under the name it has for itself when the user's settings have none for it.
    private static func settings(_ m: Machine, said: String, key: Bool) async throws -> String {
        try FileManager.default.createDirectory(at: SSH.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let s = await SSH.settings(m.to), own = (said.split(separator: "\n").last?.split(separator: ".").first).map { $0.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } } ?? ""
        let there = "  HostName \(s["hostname"] ?? m.address)", others = ours
        var name = m.known ? m.to : own.isEmpty || own.hasPrefix("-") ? "pc" : own
        // Two machines may give themselves the same name.
        if !m.known { let n = name; var i = 2; while others.contains(where: { $0.name == name && !$0.lines.contains(there + "\n") }) { name = "\(n)-\(i)"; i += 1 } }
        var l = m.known && !others.contains { $0.name == name } ? [] : [there, "  User \(s["user"] ?? m.user)", "  Port \(s["port"] ?? m.port)"]
        if key { l += ["  IdentityFile \"\(SSH.key.path)\"", "  IdentitiesOnly yes", "  IdentityAgent none"] }
        try write(others.filter { $0.name != name } + [(name, l.joined(separator: "\n"))])
        return name
    }

    // MARK: What it is

    static func look(_ host: String) async throws -> Facts {
        let a = await SSH.script(host, #"""
            [ -r /etc/os-release ] && . /etc/os-release
            r=/run/user/$(id -u); s=$(pgrep -u "$(id -u)" -x gnome-shell | head -1)
            echo "name=$(hostname)"; echo "user=$(id -un)"; echo "kernel=$(uname -s)"; echo "arch=$(uname -m)"; echo "system=$PRETTY_NAME"; echo "family=$ID $ID_LIKE"
            echo "gnome=$(gnome-shell --version 2>/dev/null)"; echo "session=${s:+yes}"; [ -n "$s" ] && [ -r "/proc/$s/environ" ] && echo "display=$(tr '\0' '\n' < "/proc/$s/environ" | sed -n 's/^XDG_SESSION_TYPE=//p')"
            echo "bus=$([ -S "$r/bus" ] && echo yes)"; echo "gpu=$(ls /dev/dri 2>/dev/null | grep -c renderD)"; echo "admin=$(id -Gn | grep -qwE 'sudo|wheel|root' && echo yes)"
            echo "memory=$(sed -n 's/^MemTotal: *\([0-9]*\).*/\1/p' /proc/meminfo 2>/dev/null)"
            """#)
        guard a.ok else { throw why(a, host) }
        var f = Facts(); for l in a.out.split(separator: "\n") { if let i = l.firstIndex(of: "=") { f.all[String(l[..<i])] = String(l[l.index(after: i)...]) } }
        return f
    }
    /// Whether Tuxlight can live there.
    static func judge(_ f: Facts) throws {
        if f["kernel"] != "Linux" { throw Trouble(title: loc("This is not Linux"), text: loc("\(f["name"]) runs \(f["kernel"]). Tuxlight shows the windows of a Linux PC.")) }
        if f["arch"] != "x86_64" { throw Trouble(title: loc("Processor not supported"), text: loc("\(f["name"]) is \(f["arch"]); the program that comes with the app is for x86_64. For the others, build it from the sources.")) }
        if f.gnome.isEmpty { throw Trouble(title: loc("No GNOME desktop"), text: loc("\(f["name"]) (\(f.system)) does not have GNOME, which Tuxlight needs."), command: f["family"].contains("debian") || f["family"].contains("ubuntu") ? "sudo apt install -y ubuntu-desktop-minimal" : nil) }
        if (Int(f.gnome.prefix { $0.isNumber }) ?? 0) < 46 { throw Trouble(title: loc("GNOME \(f.gnome) is too old"), text: loc("Tuxlight needs GNOME 46 or later, as in Ubuntu 24.04.")) }
        if f["session"] != "yes" { throw Trouble(title: loc("No open session"), text: loc("Log in to GNOME on \(f["name"]) as “\(f["user"])”. You can then lock the session or turn the screen off.")) }
        if f["display"] == "x11" { throw Trouble(title: loc("The session is using Xorg"), text: loc("On the PC's login screen, choose “Ubuntu” or “GNOME” (Wayland) from the gear menu, then log in again.")) }
        if f["gpu"] == "0" { throw Trouble(title: loc("No usable graphics card"), text: loc("The PC's graphics card encodes the video, and \(f["name"]) has none that can be used.")) }
    }

    // MARK: Putting it there

    static func send(_ host: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard complete else { throw Trouble(title: loc("The Linux part is missing"), text: loc("This app was built without the program for the PC: see README.md.")) }
        let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/usr/bin/tar"); p.environment = ["COPYFILE_DISABLE": "1"]
        p.arguments = ["--no-xattrs", "--no-mac-metadata", "--uid", "0", "--gid", "0", "-C", payload.path, "-czf", "-", "tuxlight", "extension.js", "metadata.json"]; p.standardOutput = o; try p.run()
        let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        let a = await SSH.run(host, "sh -c 'umask 022; d=~/.local/share/tuxlight/new; mkdir -p $d && tar xzf - --no-same-owner -C $d && chmod 755 $d/tuxlight'", input: d, progress: progress)
        guard a.ok else { throw why(a, host) }
    }
    /// The libraries it lacks there, as the system names their packages; empty: none.
    static func lacks(_ host: String, _ f: Facts) async throws -> [String] {
        let a = await SSH.script(host, "ldd ~/.local/share/tuxlight/new/tuxlight 2>&1 | grep 'not found' | sed 's/^[[:space:]]*//;s/ =>.*//;s/^.*version .\\(.*\\). not found.*/\\1/' | sort -u")
        guard a.ok else { throw why(a, host) }
        let l = a.out.split(separator: "\n").map(String.init); guard !l.isEmpty else { return [] }
        let of = ["libpipewire-0.3.so.0": "libpipewire-0.3-0t64", "libavcodec.so.60": "libavcodec60", "libavutil.so.58": "libavutil58", "libva.so.2": "libva2", "libva-drm.so.2": "libva-drm2", "libgbm.so.1": "libgbm1", "libEGL.so.1": "libegl1", "libGLESv2.so.2": "libgles2", "libopus.so.0": "libopus0", "libsystemd.so.0": "libsystemd0"]
        let p = l.compactMap { of[$0] }
        guard f["family"].contains("ubuntu") || f["family"].contains("debian"), p.count == l.count else {
            throw Trouble(title: loc("Missing libraries"), text: loc("\(f.system) does not have \(l.joined(separator: ", ")). The program that comes with the app is made for Ubuntu 24.04 and its derivatives; elsewhere, build it from the sources."))
        }
        return p
    }
    /// With the administrator's password of the PC, used once.
    static func add(_ host: String, _ packages: [String], _ f: Facts, password: String) async throws {
        let c = "export DEBIAN_FRONTEND=noninteractive; apt-get update -q && apt-get install -qy --no-install-recommends \(packages.joined(separator: " "))"
        let a = await SSH.run(host, f["user"] == "root" ? "sh -c '\(c)'" : "sudo -S -p '' sh -c '\(c)'", input: Data((password + "\n").utf8))
        guard a.ok else {
            throw a.err.contains("incorrect password") || a.err.contains("no password was provided") || a.err.contains("Sorry") ? Trouble(title: loc("Wrong password"), text: loc("This is not the password of an administrator on \(f["name"])."))
                : Trouble(title: loc("The libraries could not be installed"), text: a.err.split(separator: "\n").last.map(String.init) ?? "", command: "sudo apt install \(packages.joined(separator: " "))")
        }
    }
    /// In its place, and what goes with it.
    static func place(_ host: String) async throws {
        let a = await SSH.script(host, #"""
            set -e; n=~/.local/share/tuxlight/new; e=~/.local/share/gnome-shell/extensions/tuxlight@qberal.github.io; mkdir -p ~/.local/bin "$e"
            mv "$n/tuxlight" ~/.local/bin/tuxlight; mv "$n/extension.js" "$n/metadata.json" "$e/"; rmdir "$n"
            export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}; export DBUS_SESSION_BUS_ADDRESS=${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}
            ~/.local/bin/tuxlight launchers add; ~/.local/bin/tuxlight extension on
            """#)
        guard a.ok else { throw Trouble(title: loc("Tuxlight does not start on the PC"), text: (a.err + a.out).split(separator: "\n").last.map(String.init) ?? "") }
    }
    /// The extension, started in the session already open if the PC lets us; otherwise, what to tell the user.
    static func start(_ host: String) async -> String? {
        let a = await SSH.script(host, "export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}; export DBUS_SESSION_BUS_ADDRESS=${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}; ~/.local/bin/tuxlight load")
        if !a.ok { log("setup: extension: \((a.err + a.out).split(separator: "\n").last ?? "")") }
        return a.ok ? nil : loc("The GNOME extension will start at the next login on the PC.")
    }
    /// The app is newer than what it had put on the PC: that side follows, before the connection. The extension takes its time after it.
    static func follow() async {
        guard complete, placed != version, !host.isEmpty else { return }
        do {
            let f = try await look(host); try await send(host) { _ in }
            guard try await lacks(host, f).isEmpty else { return log("setup: libraries are missing on the PC") }
            try await place(host); placed = version; log("setup: the PC follows this version"); Task { _ = await start(host) }
        } catch { log("setup: \((error as? Trouble)?.title ?? error.localizedDescription)") }
    }

    // MARK: Away

    /// Everything Tuxlight put on the PC and on this Mac, except the app itself and the choices of the user. false: the PC does not answer.
    static func leave(_ host: String) async -> Bool {
        let key = (try? String(contentsOf: SSH.key.appendingPathExtension("pub"), encoding: .utf8))?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let a = await SSH.script(host, #"""
            export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}; export DBUS_SESSION_BUS_ADDRESS=${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}; t=~/.local/bin/tuxlight
            pkill -f '^[^ ]*/[.]local/bin/tuxlight screen$'; $t extension off; $t launchers remove; rm -f ~/.local/share/applications/tuxlight-open.desktop
            grep -qs '^# Tuxlight' ~/.config/ubuntu-mimeapps.list && rm ~/.config/ubuntu-mimeapps.list
            rm -rf ~/.local/share/gnome-shell/extensions/tuxlight@qberal.github.io ~/.local/share/tuxlight $t
            systemctl --user set-property --runtime org.gnome.Shell@wayland.service MemorySwapMax=infinity 2>/dev/null
            for u in pipewire pipewire-pulse wireplumber; do systemctl --user set-property --runtime $u.service MemorySwapMax=infinity 2>/dev/null; done
            """# + (key.isEmpty ? "" : "\nsed -i '\\|\(key)|d' ~/.ssh/authorized_keys") + "\ntrue")
        for (_, u) in Bundles.all { try? FileManager.default.removeItem(at: u) }
        for f in [Bundles.shown, Bundles.hidden] { rmdir(f.path) }
        for k in ["programs", "host", "pc.version", "login.asked"] { shared.removeObject(forKey: k) }
        if channel.isEmpty { try? await SMAppService.mainApp.unregister() }
        if a.ok { forget(host) } else { print(a.err) }
        return a.ok
    }

    // MARK: From the Terminal, for install.sh

    static func terminal(_ to: String) async -> Int32 {
        do {
            switch await knock(to) {
            case .open: break
            case .password: throw Trouble(title: loc("\(to) asks for a password"), text: loc("Open Tuxlight: the welcome screen takes care of it. Or run: ssh-copy-id \(to)"))
            case .closed(let t): throw t
            }
            let f = try await look(to); print("\(f["name"]): \(f.system), GNOME \(f.gnome)"); try judge(f)
            try await send(to) { _ in }
            let l = try await lacks(to, f); if !l.isEmpty { throw Trouble(title: loc("Missing libraries on \(to)"), text: loc("Run this on the PC, then try again."), command: "sudo apt install \(l.joined(separator: " "))") }
            try await place(to); print(await start(to) ?? "extension running"); placed = version; shared.set(to, forKey: "host"); return 0
        } catch let t as Trouble { print("\(t.title). \(t.text)" + (t.command.map { "\n    \($0)" } ?? "")); return 1 } catch { print(error.localizedDescription); return 1 }
    }

    // MARK: Another PC

    /// From now on this one. The small apps of the previous PC go away with it.
    @MainActor static func adopt(_ name: String) {
        if name != shared.string(forKey: "host") { for (_, u) in Bundles.all { try? FileManager.default.removeItem(at: u) }; shared.removeObject(forKey: "programs") }
        shared.set(name, forKey: "host"); placed = version
    }
    /// Tuxlight again, with what it now knows.
    @MainActor static func restart(_ arguments: [String] = []) {
        let c = NSWorkspace.OpenConfiguration(); c.createsNewApplicationInstance = true; c.arguments = arguments + (channel.isEmpty ? [] : ["--channel", String(channel.dropFirst())])
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: c) { _, _ in DispatchQueue.main.async { NSApp.terminate(nil) } }
    }
}
