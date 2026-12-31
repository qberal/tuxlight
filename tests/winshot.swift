// Pictures of all the windows of a process, sheets and menus included. usage: winshot <pid> <folder>
import AppKit
let pid = Int(CommandLine.arguments[1])!, dir = CommandLine.arguments[2]
for w in CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as! [[String: Any]] where w["kCGWindowOwnerPID"] as? Int == pid && (w["kCGWindowIsOnscreen"] as? Bool ?? false) {
    let id = w["kCGWindowNumber"] as! Int, p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); p.arguments = ["-x", "-o", "-l\(id)", "\(dir)/win-\(id).png"]; try! p.run(); p.waitUntilExit()
    print(id, w["kCGWindowBounds"]!)
}
