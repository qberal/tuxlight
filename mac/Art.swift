import AppKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - Drawings: the penguin, the icons

enum Art {
    /// A small penguin, drawn on a 100 x 100 grid. bare: without its outline.
    static func penguin(in r: NSRect) {
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
        let t = NSAffineTransform(); t.translateX(by: r.minX, yBy: r.minY); t.scaleX(by: r.width / 100, yBy: r.height / 100); t.concat()
        func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ c: NSColor, turn: CGFloat = 0) {
            let p = NSBezierPath(ovalIn: NSRect(x: -rx, y: -ry, width: 2 * rx, height: 2 * ry)), m = NSAffineTransform()
            m.translateX(by: x, yBy: y); m.rotate(byDegrees: turn); p.transform(using: m as AffineTransform); c.setFill(); p.fill()
        }
        let ink = NSColor(srgbRed: 0.09, green: 0.10, blue: 0.13, alpha: 1), orange = NSColor(srgbRed: 1, green: 0.62, blue: 0.10, alpha: 1), white = NSColor.white
        oval(20, 40, 8, 23, ink, turn: -20); oval(80, 40, 8, 23, ink, turn: 20)   // wings
        oval(50, 37, 29, 34, ink); oval(50, 76, 21, 21, ink)                      // body, head
        oval(50, 33, 20, 26, white)
        oval(34, 6, 16, 7, orange, turn: 8); oval(66, 6, 16, 7, orange, turn: -8) // feet
        oval(42, 79, 7.5, 9, white); oval(58, 79, 7.5, 9, white)
        oval(44, 78, 3.4, 4.4, ink); oval(56, 78, 3.4, 4.4, ink)
        let beak = NSBezierPath(); beak.move(to: NSPoint(x: 38, y: 68)); beak.curve(to: NSPoint(x: 62, y: 68), controlPoint1: NSPoint(x: 45, y: 74), controlPoint2: NSPoint(x: 55, y: 74))
        beak.curve(to: NSPoint(x: 38, y: 68), controlPoint1: NSPoint(x: 56, y: 57), controlPoint2: NSPoint(x: 44, y: 57)); orange.setFill(); beak.fill()
    }

    /// "This comes from Linux": the penguin in a yellow disc.
    static func badge(in r: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        let s = NSShadow(); s.shadowColor = NSColor.black.withAlphaComponent(0.35); s.shadowBlurRadius = r.width * 0.07; s.shadowOffset = NSSize(width: 0, height: -r.width * 0.025); s.set()
        NSColor.white.setFill(); NSBezierPath(ovalIn: r).fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(starting: NSColor(srgbRed: 1, green: 0.86, blue: 0.30, alpha: 1), ending: NSColor(srgbRed: 1, green: 0.74, blue: 0.08, alpha: 1))?.draw(in: NSBezierPath(ovalIn: r.insetBy(dx: r.width * 0.045, dy: r.width * 0.045)), angle: -90)
        penguin(in: r.insetBy(dx: r.width * 0.12, dy: r.width * 0.12))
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

    /// The app itself: the penguin looking out of a Mac window.
    static func app(_ px: CGFloat) {
        let r = tile(px), k = px / 1024, shape = NSBezierPath(roundedRect: r, xRadius: 186 * k, yRadius: 186 * k)
        NSGradient(starting: NSColor(srgbRed: 0.36, green: 0.62, blue: 1, alpha: 1), ending: NSColor(srgbRed: 0.16, green: 0.30, blue: 0.86, alpha: 1))?.draw(in: shape, angle: -90)
        let w = NSRect(x: 210, y: 235, width: 604, height: 540).applying(CGAffineTransform(scaleX: k, y: k)), win = NSBezierPath(roundedRect: w, xRadius: 56 * k, yRadius: 56 * k)
        NSGraphicsContext.saveGraphicsState()
        let s = NSShadow(); s.shadowColor = NSColor.black.withAlphaComponent(0.35); s.shadowBlurRadius = 40 * k; s.shadowOffset = NSSize(width: 0, height: -14 * k); s.set()
        NSColor.white.setFill(); win.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState(); win.addClip()
        NSColor(srgbRed: 0.90, green: 0.93, blue: 0.98, alpha: 1).setFill(); NSRect(x: w.minX, y: w.maxY - 104 * k, width: w.width, height: 104 * k).fill()
        for (i, c) in [NSColor(srgbRed: 1, green: 0.37, blue: 0.34, alpha: 1), NSColor(srgbRed: 1, green: 0.74, blue: 0.18, alpha: 1), NSColor(srgbRed: 0.16, green: 0.79, blue: 0.25, alpha: 1)].enumerated() {
            c.setFill(); NSBezierPath(ovalIn: NSRect(x: w.minX + (44 + CGFloat(i) * 66) * k, y: w.maxY - 74 * k, width: 44 * k, height: 44 * k)).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        penguin(in: NSRect(x: 322, y: 200, width: 380, height: 440).applying(CGAffineTransform(scaleX: k, y: k)))
    }

    /// The whole desktop: the penguin on a screen.
    static func desktop(_ px: CGFloat) {
        let r = tile(px), k = px / 1024
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect { NSRect(x: x, y: y, width: w, height: h).applying(CGAffineTransform(scaleX: k, y: k)) }
        NSGradient(starting: NSColor(white: 1, alpha: 1), ending: NSColor(white: 0.88, alpha: 1))?.draw(in: NSBezierPath(roundedRect: r, xRadius: 186 * k, yRadius: 186 * k), angle: -90)
        let dark = NSColor(srgbRed: 0.13, green: 0.15, blue: 0.20, alpha: 1)
        dark.setFill(); NSBezierPath(rect: box(452, 230, 120, 110)).fill(); NSBezierPath(roundedRect: box(362, 208, 300, 40), xRadius: 20 * k, yRadius: 20 * k).fill()
        NSBezierPath(roundedRect: box(190, 312, 644, 454), xRadius: 50 * k, yRadius: 50 * k).fill()
        let glass = NSBezierPath(roundedRect: box(218, 340, 588, 398), xRadius: 28 * k, yRadius: 28 * k)
        NSGradient(starting: NSColor(srgbRed: 1, green: 0.62, blue: 0.22, alpha: 1), ending: NSColor(srgbRed: 0.72, green: 0.16, blue: 0.42, alpha: 1))?.draw(in: glass, angle: -60)
        penguin(in: box(362, 356, 300, 348))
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
