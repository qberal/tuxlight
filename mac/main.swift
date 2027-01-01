import AppKit
import ServiceManagement

Language.follow()
// ssh wants the password the user just typed in the welcome: see SSH.run.
if let p = ProcessInfo.processInfo.environment["TL_ASKPASS"] { if let f = fopen(p, "r"), let l = readLine(from: f) { print(l) }; exit(0) }
if let to = option("--install") { Task { exit(await Setup.terminal(to)) }; dispatchMain() }   // install.sh: the PC side, from here
// install.sh, once: the clipboard is shared from the start of the session. Afterwards the menu bar item decides.
if CommandLine.arguments.contains("--help") { print("The options are for install.sh and the tests: README.md"); exit(0) }   // a second copy would fight with the first
if CommandLine.arguments.contains("--at-login") {
    if !shared.bool(forKey: "login.asked") {
        shared.set(true, forKey: "login.asked")
        do { try SMAppService.mainApp.register(); print("opens at login") } catch { print("login item: \(error.localizedDescription)") }
    }
    exit(0)
}
if CommandLine.arguments.contains("--leave") { Task { exit(host.isEmpty ? 0 : await Setup.leave(host) ? 0 : 1) }; dispatchMain() }   // install.sh --uninstall

/// One line of a file, without its end.
func readLine(from f: UnsafeMutablePointer<FILE>) -> String? { var b = [CChar](repeating: 0, count: 4096); guard fgets(&b, 4096, f) != nil else { return nil }; let s = String(cString: b); return s.hasSuffix("\n") ? String(s.dropLast()) : s }

let app = NSApplication.shared
if homeless || CommandLine.arguments.contains("--welcome") {   // no PC yet
    let welcome = MainActor.assumeIsolated { WelcomeWindow(first: true) }
    app.delegate = welcome; app.setActivationPolicy(.regular); app.run()
}
if let onlyApp, !isDesktop, Mode.current != .windows || CommandLine.arguments.contains("--silent") {
    let stub = Stub(onlyApp)
    app.delegate = stub; app.setActivationPolicy(.regular); app.run()
} else {
    let controller = Controller()
    if !controller.separate { Decoder.warmUp() }   // the windows will be in this process
    app.delegate = controller
    // Tuxlight itself lives in the menu bar; the programs of the PC are the ones in the Dock.
    app.setActivationPolicy(quiet || controller.separate ? .accessory : .regular)
    app.run()
}
