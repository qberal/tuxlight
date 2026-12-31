// For tests/live.sh, on the real session. usage: live mode windows|desktop|both | copy <text> <seconds> | read
import AppKit
let a = CommandLine.arguments, id = "io.github.qberal.tuxlight", b = NSPasteboard.general
switch a[1] {
case "mode":   // what the menu does
    UserDefaults(suiteName: id)!.set(a[2], forKey: "mode")
    DistributedNotificationCenter.default().postNotificationName(.init("\(id).mode"), object: a[2], deliverImmediately: true); RunLoop.main.run(until: Date() + 0.2)
case "copy":   // then puts back what was there; it is never written anywhere
    let old = (b.pasteboardItems ?? []).map { i in i.types.compactMap { t in i.data(forType: t).map { (t, $0) } } }
    b.clearContents(); b.setString(a[2], forType: .string)
    signal(SIGTERM, SIG_IGN); let s = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main); var end = false; s.setEventHandler { end = true }; s.resume()
    let limit = Date() + Double(a[3])!; while !end && Date() < limit { RunLoop.main.run(until: Date() + 0.05) }
    b.clearContents(); b.writeObjects(old.map { l in let i = NSPasteboardItem(); for (t, d) in l { i.setData(d, forType: t) }; return i })
    print("clipboard put back: \(old.count) item(s)")
default: print(b.string(forType: .string) ?? "(rien)")
}
