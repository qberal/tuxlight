import AppKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - Drawings: the mark, the icons of the small apps

enum Art {
    /// The mark of Tuxlight: a black square that is a penguin, its white face and its beak. Same lines as icon/Tuxlight.icon, on a 1024 grid.
    static let face = path([(512, 520), (482, 400), (422, 300), (298, 300), (98, 300), (96, 472), (96, 644), (96, 820), (60, 860), (60, 1060), (60, 1060), (964, 1060), (964, 1060), (964, 860), (928, 820), (928, 644), (928, 472), (926, 300), (726, 300), (602, 300), (542, 400), (512, 520)])
    static let beak = path([(512, 520), (600, 520), (682, 575), (682, 617), (682, 663), (573, 750), (512, 750), (451, 750), (342, 663), (342, 617), (342, 575), (424, 520), (512, 520)])
    private static func path(_ p: [(CGFloat, CGFloat)]) -> NSBezierPath {
        let q = p.map { NSPoint(x: $0.0, y: 1024 - $0.1) }, b = NSBezierPath(); b.move(to: q[0])
        for i in stride(from: 1, to: q.count, by: 3) { b.curve(to: q[i + 2], controlPoint1: q[i], controlPoint2: q[i + 1]) }
        b.close(); return b
    }
    static let icon = Bundle.main.image(forResource: "Tuxlight") ?? NSApp.applicationIconImage!
    /// Inside a shape: a disc, a screen, a square.
    static func mark(_ shape: NSBezierPath, in r: NSRect) {
        func rgb(_ h: Int) -> NSColor { NSColor(srgbRed: CGFloat(h >> 16) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1) }
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
        shape.addClip(); NSGradient(starting: rgb(0x30323c), ending: rgb(0x08090c))?.draw(in: r, angle: -90)
        let t = NSAffineTransform(); t.translateX(by: r.minX, yBy: r.minY); t.scaleX(by: r.width / 1024, yBy: r.height / 1024); t.concat()
        NSGradient(starting: .white, ending: rgb(0xe9ecf4))?.draw(in: face, angle: -90); NSGradient(starting: rgb(0xffb84a), ending: rgb(0xff6a00))?.draw(in: beak, angle: -90)
    }
    /// The same in one colour, for the menu bar.
    static let glyph: NSImage = {
        let i = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
            let b = r.insetBy(dx: 1.5, dy: 1.5), t = NSAffineTransform(); NSColor.black.setFill(); NSBezierPath(roundedRect: b, xRadius: 4, yRadius: 4).fill()
            t.translateX(by: b.minX, yBy: b.minY); t.scale(by: b.width / 1024); t.concat()
            NSGraphicsContext.current?.compositingOperation = .destinationOut; face.fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver; beak.fill(); return true
        }
        i.isTemplate = true; return i
    }()

    /// "This comes from the PC": the mark, round.
    static func badge(in r: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        let s = NSShadow(); s.shadowColor = NSColor.black.withAlphaComponent(0.35); s.shadowBlurRadius = r.width * 0.07; s.shadowOffset = NSSize(width: 0, height: -r.width * 0.025); s.set()
        NSColor.white.setFill(); NSBezierPath(ovalIn: r).fill()
        NSGraphicsContext.restoreGraphicsState()
        let i = r.insetBy(dx: r.width * 0.045, dy: r.width * 0.045); mark(NSBezierPath(ovalIn: i), in: i)
    }

    private static func tile(_ px: CGFloat) -> NSRect { NSRect(x: 100, y: 100, width: 824, height: 824).applying(CGAffineTransform(scaleX: px / 1024, y: px / 1024)) }

    /// A program of the PC: its picture on the rounded white tile of Mac icons, and the badge over the corner.
    static func program(_ img: NSImage, _ px: CGFloat) {
        let r = tile(px), k = px / 1024
        NSGradient(starting: NSColor(white: 1, alpha: 1), ending: NSColor(white: 0.91, alpha: 1))?.draw(in: NSBezierPath(roundedRect: r, xRadius: 186 * k, yRadius: 186 * k), angle: -90)
        img.draw(in: r.insetBy(dx: 112 * k, dy: 112 * k))
        let d = (px <= 64 ? 440 : 370) * k   // the smaller the icon, the larger the badge
        badge(in: NSRect(x: 984 * k - d, y: 40 * k, width: d, height: d))
    }

    /// The whole desktop: a screen with the mark on it.
    static func desktop(_ px: CGFloat) {
        let r = tile(px), k = px / 1024
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect { NSRect(x: x, y: y, width: w, height: h).applying(CGAffineTransform(scaleX: k, y: k)) }
        NSGradient(starting: NSColor(white: 1, alpha: 1), ending: NSColor(white: 0.88, alpha: 1))?.draw(in: NSBezierPath(roundedRect: r, xRadius: 186 * k, yRadius: 186 * k), angle: -90)
        NSColor(white: 0.70, alpha: 1).setFill(); NSBezierPath(rect: box(452, 230, 120, 110)).fill(); NSBezierPath(roundedRect: box(362, 208, 300, 36), xRadius: 18 * k, yRadius: 18 * k).fill()
        let glass = box(190, 312, 644, 454); mark(NSBezierPath(roundedRect: glass, xRadius: 56 * k, yRadius: 56 * k), in: box(190, 217, 644, 644))
    }

    static func picture(_ px: Int, _ draw: (CGFloat) -> Void) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false); ctx.interpolationQuality = .high
        draw(CGFloat(px)); return ctx.makeImage()
    }
    @discardableResult static func writeIcon(to u: URL, _ draw: (CGFloat) -> Void) -> Bool {
        let sizes = [1024, 512, 256, 128, 32]
        guard let out = CGImageDestinationCreateWithURL(u as CFURL, UTType.icns.identifier as CFString, sizes.count, nil) else { return false }
        for px in sizes { if let i = picture(px, draw) { CGImageDestinationAddImage(out, i, nil) } }
        return CGImageDestinationFinalize(out)
    }
}
