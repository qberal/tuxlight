if CommandLine.arguments.dropFirst().first == "--carry" { Line.carry() }   // started by ssh, see Copies.swift. Before anything else: it is no app
import AppKit
import ServiceManagement

if let p = option("--write-icon") { Art.writeIcon(to: URL(fileURLWithPath: p), Art.app); exit(0) }   // build.sh
// install.sh, once: the clipboard is shared from the start of the session. Afterwards the menu bar item decides.
if CommandLine.arguments.contains("--help") { print("The options are for install.sh and the tests: README.md"); exit(0) }   // a second copy would fight with the first
if CommandLine.arguments.contains("--at-login") {
    if !shared.bool(forKey: "login.asked") {
        shared.set(true, forKey: "login.asked")
        do { try SMAppService.mainApp.register(); print("opens at login") } catch { print("login item: \(error.localizedDescription)") }
    }
    exit(0)
}
if CommandLine.arguments.contains("--not-at-login") { try? SMAppService.mainApp.unregister(); exit(0) }   // --uninstall

let app = NSApplication.shared
if homeless {   // opened by hand, without install.sh
    app.setActivationPolicy(.regular); app.activate()
    let a = NSAlert(); a.messageText = "Tuxlight ne connaît pas encore ton PC"
    a.informativeText = "Dans le Terminal, depuis le dossier téléchargé :\n\n./install.sh <nom du PC pour ssh>"; a.runModal(); exit(1)
}
if let onlyApp, !isDesktop, Mode.current != .windows || CommandLine.arguments.contains("--silent") {
    let stub = Stub(onlyApp)
    app.delegate = stub; app.setActivationPolicy(.regular); app.run()
} else {
    let controller = Controller()
    app.delegate = controller
    // Tuxlight itself lives in the menu bar; the programs of the PC are the ones in the Dock.
    app.setActivationPolicy(quiet || controller.separate ? .accessory : .regular)
    app.run()
}
