// A private pasteboard for the tests. usage: pb <name> text|html|png|tiff|secret|file|read [values]
import AppKit
let a = CommandLine.arguments, b = NSPasteboard(name: .init(a[1]))
func picture() -> NSBitmapImageRep {
    let c = CGContext(data: nil, width: 320, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 160, height: 200)); return NSBitmapImageRep(cgImage: c.makeImage()!)
}
if a[2] != "read" { b.clearContents() }
switch a[2] {
case "text": b.setString(a[3], forType: .string)
case "html": b.setString(a[3], forType: .string); b.setData(Data(a[4].utf8), forType: .html)
case "png": b.setData(picture().representation(using: .png, properties: [:])!, forType: .png)
case "tiff": b.setData(picture().tiffRepresentation!, forType: .tiff)
case "secret": b.setString(a[3], forType: .string); b.setString("", forType: .init("org.nspasteboard.ConcealedType"))
case "file": b.writeObjects([URL(fileURLWithPath: a[3]) as NSURL])
default: print((b.types ?? []).map { "\($0.rawValue) \(b.data(forType: $0)?.count ?? 0)" }.joined(separator: ", "), "|", b.string(forType: .string) ?? "(rien)")
}
