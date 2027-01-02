import AppKit
import CoreVideo

// MARK: - Windows

/// Menus, tooltips and dialogs of the PC shown as they are.
final class Panel: NSPanel {
    var isPopup = false
    override var canBecomeKey: Bool { !isPopup }
    override var canBecomeMain: Bool { false }
}

/// A window of the PC as a real titled Mac window: traffic lights, shadow, corners, Rectangle, full screen...
/// The Linux title bar is the title bar; ours is transparent and only lends its buttons.
final class AppWindow: NSWindow {
    weak var mirror: Mirror?
    private var routed = false
    /// The new size first, on the PC, then the window with its new picture.
    override func zoom(_ sender: Any?) { mirror?.toggleZoom() ?? super.zoom(sender) }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    // AppKit keeps the top of the window for itself. There are Linux widgets in there: hand them their clicks.
    override func sendEvent(_ e: NSEvent) {
        guard let m = mirror else { return super.sendEvent(e) }
        switch e.type {
        case .leftMouseDown where m.besideLights(e.locationInWindow):
            routed = false; if styleMask.contains(.fullScreen) { return }
            if !isKeyWindow { if !quiet { NSApp.activate(ignoringOtherApps: true) }; makeKeyAndOrderFront(nil) }
            if e.clickCount == 2 { m.doubleClickOnBar() } else if NSEvent.pressedMouseButtons & 1 != 0 { performDrag(with: e) }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            guard m.ownsTitleBar(at: e.locationInWindow) else { routed = false; return super.sendEvent(e) }
            routed = true
            if !isKeyWindow { if !quiet { NSApp.activate(ignoringOtherApps: true) }; makeKeyAndOrderFront(nil) }
            switch e.type { case .leftMouseDown: m.mouseDown(with: e); case .rightMouseDown: m.rightMouseDown(with: e); default: m.otherMouseDown(with: e) }
        case .leftMouseDragged where routed: m.mouseDragged(with: e)
        case .rightMouseDragged where routed: m.rightMouseDragged(with: e)
        case .leftMouseUp where routed: routed = false; m.mouseUp(with: e)
        case .rightMouseUp where routed: routed = false; m.rightMouseUp(with: e)
        case .otherMouseUp where routed: routed = false; m.otherMouseUp(with: e)
        default: super.sendEvent(e)
        }
    }
}

/// What stands out in the top corner of a picture, from its edge. Sizes in points; `k` pixels of the picture make one.
private struct Glyph {
    var x0: Int, x1: Int, y0 = 99, y1 = 0
    var w: Int { x1 - x0 + 1 }; var h: Int { y1 - y0 + 1 }; var cx: Int { (x0 + x1 + 1) / 2 }; var cy: Int { (y0 + y1 + 1) / 2 }
    // One of the buttons may be lit, because the mouse of the PC is on it: a disc then, instead of its sign.
    var sign: Bool { (6...16).contains(w) && abs(w - h) <= 3 }
    var disc: Bool { (17...32).contains(w) && abs(w - h) <= 3 }
    var dash: Bool { w <= 16 && h <= 4 }

    static func find(_ b: CVPixelBuffer, width: Int, height: Int, k: Int, fromRight: Bool = false) -> [Glyph]? {
        guard width > 160, height > 60, width * k <= CVPixelBufferGetWidth(b), height * k <= CVPixelBufferGetHeight(b), CVPixelBufferLockBaseAddress(b, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(b) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(b)
        func luma(_ x: Int, _ y: Int) -> Int { let p = base.advanced(by: y * k * row + (fromRight ? width - 1 - x : x) * k * 4).assumingMemoryBound(to: UInt8.self); return (Int(p[0]) + 2 * Int(p[1]) + Int(p[2])) / 4 }
        var glyphs: [Glyph] = []
        for x in 5..<150 {   // column 4 is always bare: past the rounded corner, before the first button
            var y0 = 99, y1 = 0
            for y in 5..<41 where abs(luma(x, y) - luma(4, y)) > 24 { y0 = min(y0, y); y1 = max(y1, y) }
            if y1 == 0 { continue }
            if var g = glyphs.last, x - g.x1 <= 3 { g.x1 = x; g.y0 = min(g.y0, y0); g.y1 = max(g.y1, y1); glyphs[glyphs.count - 1] = g }
            else { glyphs.append(Glyph(x0: x, x1: x, y0: y0, y1: y1)) }
        }
        return glyphs
    }
}

/// Where a Linux title bar has its buttons (they are asked to the left while a Mac is connected).
struct Header: Equatable {
    /// As kept from one time to the next.
    init?(_ s: String) {
        let n = s.split(separator: " ").compactMap { Int($0) }; guard n.count == 4, (1...3).contains(n[0]) else { return nil }
        (count, middle, first, end) = (n[0], n[1], n[2], n[3])
    }
    var text: String { "\(count) \(middle) \(first) \(end)" }

    var count = 0        // close; close, minimize; close, minimize, maximize
    var middle = 0       // y of their centre
    var first = 0        // x of the centre of the first one
    var end = 0          // x where the app's own widgets may start
    /// There is nothing else in that bar than an icon, a title and buttons (Qt): ours takes its place.
    var whole: Bool { end == Header.all }
    private static let all = 100_000
    init(whole t: Tail) { (count, middle, first, end) = (3, t.middle, 20, Header.all) }

    /// Looks for "x  -  []" in the top left corner of the picture. nil: not there; `bare` says whether anything was.
    init?(_ b: CVPixelBuffer, width: Int, height: Int, k: Int, bare: inout Bool) {
        bare = true
        guard let glyphs = Glyph.find(b, width: width, height: height, k: k) else { return nil }
        bare = glyphs.isEmpty
        guard let a = glyphs.first, a.x0 < 34, a.sign || a.disc && glyphs.count > 1 && glyphs[1].dash else { return nil }
        count = 1; middle = a.cy; first = a.cx; end = a.cx + 15
        if glyphs.count > 1, case let m = glyphs[1], (24...46).contains(m.cx - a.cx), abs(m.cy - a.cy) < 9 {
            let z = glyphs.count > 2 && (glyphs[2].sign || glyphs[2].disc) && abs((glyphs[2].cx - m.cx) - (m.cx - a.cx)) <= 6 ? glyphs[2] : nil
            guard m.dash || m.disc && a.sign && z?.sign == true else { return }
            count = 2; end = m.cx + 15
            if let z { count = 3; end = z.cx + 15 }
        }
    }
}

/// The buttons some programs draw themselves in the top right corner, whatever GNOME says: "-  []  x".
struct Tail: Equatable {
    let width: Int       // from the right edge to where they start
    let middle: Int
    init?(_ b: CVPixelBuffer, width w: Int, height: Int, k: Int) {
        guard let g = Glyph.find(b, width: w, height: height, k: k, fromRight: true), g.count > 1, g[0].sign, g[0].x0 < 34 else { return nil }
        let step = g[1].cx - g[0].cx
        guard (18...50).contains(step), abs(g[1].cy - g[0].cy) < 9 else { return nil }
        if g[1].sign, g.count > 2, g[2].dash, abs(g[2].cx - g[1].cx - step) <= 6 { width = g[2].cx + step / 2 }
        else if g[1].dash { width = g[1].cx + step / 2 } else { return nil }
        middle = g[0].cy
    }
}

// MARK: - One mirrored window

final class Mirror: RemoteView, NSWindowDelegate {
    private(set) var info: RemoteWindow
    private let maskLayer = CALayer(), cover = CALayer(), tailCover = CALayer(), right = CALayer(), below = CALayer(), corners = (0..<4).map { _ in CAShapeLayer() }
    private var shown = false
    private var lastDown: NSEvent?
    private(set) var lastRightDown: (at: NSPoint, time: TimeInterval)?
    private var waitingFocus = false
    private var held: [() -> Void] = []
    /// Not on screen until it is known whether the Mac can draw this menu or dialog itself.
    var onHold: Bool
    let isTop: Bool
    /// Pictures come from the PC. If not, the last one stays there.
    private var live = false
    private var veil: Veil?

    init(sid: UInt32, info: RemoteWindow, app: Controller, hold: Bool, density: CGFloat) {
        self.info = info; onHold = hold
        let w: NSWindow, modal = info.kind == "modal" || info.kind == "dialog", rect = NSRect(x: 0, y: 0, width: info.w, height: info.h)
        isTop = !info.popup && info.dialog != true && !(modal && app.mirror(info.parent) != nil)
        if isTop {
            var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            if info.resizable { style.insert(.resizable) }
            w = AppWindow(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden; w.titlebarSeparatorStyle = .none
        } else {
            let p = Panel(contentRect: rect, styleMask: info.popup ? [.borderless, .nonactivatingPanel] : [.borderless], backing: .buffered, defer: false)
            p.isPopup = info.popup; p.isFloatingPanel = false; p.hidesOnDeactivate = false; p.isOpaque = false; p.backgroundColor = .clear
            w = p
        }
        super.init(sid: sid, app: app, window: w, rect: rect)
        self.density = density; (w as? AppWindow)?.mirror = self
        w.hasShadow = true
        w.animationBehavior = info.popup ? .none : .documentWindow
        w.collectionBehavior = info.popup ? [.transient, .ignoresCycle] : [.managed, .participatesInCycle, .fullScreenPrimary]
        w.minSize = NSSize(width: 160, height: 90)
        w.isExcludedFromWindowsMenu = !isTop; w.title = title(info); w.contentView = self; w.delegate = self
        for l in [right, below, cover, tailCover] + corners {
            layer!.addSublayer(l); l.contentsGravity = .resize; l.actions = RemoteView.still
            l.isHidden = true; l.magnificationFilter = .nearest; l.minificationFilter = .nearest
        }
        if let r = info.radius { picture.cornerRadius = r; picture.masksToBounds = true }
        maskLayer.contentsGravity = .resize; maskLayer.actions = RemoteView.still
        sharpen()
        if isTop {   // as the last window of this program was; the picture will tell
            if let known = Bars[info] { if let h = Header(known) { header = h; w.titleVisibility = h.whole ? .visible : .hidden } else { ownBar = true } }
            watchBar()
        }
        layoutLayers()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var target: RemoteWindow? { info }
    override var takesFiles: Bool { !info.popup }
    override var active: Bool { super.active || (info.popup && NSApp.isActive) }
    private func title(_ i: RemoteWindow) -> String { i.title.isEmpty ? i.app : i.title }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private func later(_ s: Double, _ f: @escaping (Mirror) -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in if let self, !gone { f(self) } } }
    private var gone = false

    func update(_ i: RemoteWindow) {
        let old = info
        info = i; if window_.title != title(i) { window_.title = title(i) }
        if i.focus { releaseHeld() }
        if i.popup { place() }
        if dumpDir != nil, isTop, i.maximized != old.maximized || i.big != old.big || i.full != old.full { log("state of \(i.app): maximized \(i.maximized) big \(i.big ?? false) full \(i.full ?? false) \(i.w)x\(i.h), here \(window_.frame)") }
        guard isTop, shown, live else { return }
        if i.full != old.full, i.full == true || old.full == true { fullOnThePC(i.full == true) }
        // Double click on the title bar, or the PC's own shortcut: the window fills this screen instead of the PC's.
        // The same on a window that fills the screen: back to its own size.
        else if i.full != true, i.maximized && !old.maximized || old.big == true && i.big != true && wanted == nil && !window_.inLiveResize { adopting = nil; toggleZoom() }
        else if adopting == size { adopt() }
    }
    private var size: CGSize { CGSize(width: info.w, height: info.h) }

    func release() { if onHold { onHold = false; if frameSize_ != .zero { show() } } }

    // MARK: On screen

    /// Films it, and shows it at the latest in a moment: with its picture if it is there, else with the icon of its program.
    func start() { film(); if isTop { later(0.25) { $0.show() } } }

    private func show() {
        guard !shown, !onHold else { return }
        shown = true
        if info.popup {
            place()
            if let p = app.mirror(info.parent) { p.window_.addChildWindow(window_, ordered: .above) } else { window_.orderFront(nil) }
        } else if !isTop, info.dialog != true, let p = app.mirror(info.parent)?.window_, p.isVisible, p.attachedSheet == nil {
            p.beginSheet(window_)   // a dialog of its window
        } else {
            if isTop {
                if ownBar { ownBar = false; useOwnBar() }
                let vis = app.screen(for: self).visibleFrame, wish = outer(size)
                var f = app.firstFrame(self, wish)
                if info.maximized, info.resizable { unzoomed = f.width < vis.width || f.height < vis.height ? f : nil; f = vis }
                // The PC's screen may be taller than this one.
                else if info.resizable { let top = f.maxY; f.size = NSSize(width: min(f.width, vis.width), height: min(f.height, vis.height)); f.origin.y = top - f.height }
                f.origin.x = max(vis.minX, min(f.minX, vis.maxX - f.width)); f.origin.y = min(vis.maxY - f.height, max(f.minY, vis.minY))
                move(f)
                if inner(f) != size, info.resizable, info.full != true { ask(inner(f)) }
                if !bared || frameSize_ == .zero { cloak(.opening, nil) }
            } else { window_.center() }
            app.bringOut(self)
            if info.full == true { fullOnThePC(true) }
        }
        app.appeared(self)
        log("window \(info.app) shown \(Int(size.width))x\(Int(size.height))\(info.popup ? " (popup)" : window_.isSheet ? " (sheet)" : "")\(frameSize_ == .zero ? " before its picture" : "")")
    }

    private func cloak(_ look: Veil.Look, _ text: String?) {
        let v = veil ?? Veil(frame: bounds); if veil == nil { veil = v; addSubview(v) }
        v.say(look, text, icon: app.icon(info))
    }
    private func uncloak() { veil?.leave(); veil = nil }

    /// The connection is gone: the window stays with its last picture, and says so if that lasts.
    func suspend() {
        live = false; releaseButtons(); wanted = nil; goal = nil; held = []; waitingFocus = false; adopting = nil
        later(1.5) { $0.explain() }
    }
    /// Nothing goes through for now, or again: the same stream goes on.
    func away(_ on: Bool) { if on { later(1.5) { $0.explain() } } else if live, veil?.look == .away { uncloak() } }
    func explain() { if !live || !app.isConnected, shown { cloak(frameSize_ == .zero ? .opening : .away, app.trouble ?? loc("Reconnecting to \(host)…")) } }
    /// Another stream: the connection is back, or the PC's screen has another density. The window keeps its size, the PC follows.
    func revive(_ i: RemoteWindow, _ sid: UInt32, density: CGFloat) {
        releaseButtons(); forget(); self.sid = sid; self.density = density; info = i; live = false; asked = 0; passed = 0; adopting = nil
        film()
        if shown, isTop, info.resizable, info.full != true { wanted = nil; if size != bounds.size { sent = .zero; ask(bounds.size) } }
        later(1.5) { $0.explain() }
    }
    private var failures = 0
    /// The PC stopped filming it although it is still there.
    func ended() { live = false; failures += 1; let n = failures; later(min(0.3 * Double(n * n), 5)) { m in m.app.again(m) } }

    func close() {
        gone = true; releaseButtons(); checking?.cancel(); wanted = nil
        if let p = window_.sheetParent { p.endSheet(window_) }
        NotificationCenter.default.removeObserver(self); window_.parent?.removeChildWindow(window_); window_.delegate = nil; window_.orderOut(nil); window_.close()
        // The window holds its view and the view its window, with the last pictures and the decoder: apart, once it has faded out and nothing is left to decode.
        let last = DispatchWorkItem {}; held = []; queue.asyncAfter(deadline: .now() + 3, execute: last)
        last.notify(queue: .main) { [window_] in window_.contentView = nil }
    }

    // MARK: Pictures

    override func arrived(_ image: CVPixelBuffer, _ surface: IOSurfaceRef, _ pixels: CGSize) {
        if k != shown_ { shown_ = k; sharpen() }
        live = true; failures = 0; if veil?.look == .away { uncloak() }
        let s = CGSize(width: pixels.width / k, height: pixels.height / k)
        if !info.popup, info.dialog != true, info.full != true { lookAtHeader(image, Int(s.width), Int(s.height)) }
        size(s)
        if header != nil || tail != nil || !right.isHidden || !below.isHidden { paint() }   // the PC changes the size of the encoded picture while the window is being resized
        if !isTop { show() } else if bared { show(); if veil != nil { uncloak() } }
    }

    /// When the Mac changes the size, the window has it at once, the PC is asked for it, and the picture is continued
    /// meanwhile. When the PC changes it, the window follows its picture.
    private func size(_ s: CGSize) {
        let changed = s != frameSize_
        frameSize_ = s
        if changed { changedAt = now; if dumpDir != nil, sentAt > 0 { log("picture \(Int(s.width))x\(Int(s.height)) after \(Int((now - sentAt) * 1000)) ms") } }
        guard isTop else { if changed { fit(s) }; return }
        if s.width < least.width || s.height < least.height { least = .zero }
        if changed { came(s) }
        if let want = wanted {
            if s == want, sent == want {
                wanted = nil; checking?.cancel()
                if let g = goal { goal = nil; move(g) } else { fit(s) }
            } else {
                send()
            }
        } else if changed, shown, info.full != true {
            sent = .zero
            // The PC decides. Its list tells whether the window was maximized; it comes just before or just after.
            if s == size || window_.inLiveResize { adopting = s; adopt() } else { adopting = s; later(0.1) { if $0.adopting == s { $0.adopt() } } }
        }
        if changed { layoutLayers() }
    }
    private var adopting: CGSize?
    private func adopt() { if adopting == frameSize_, wanted == nil, info.full != true { fit(frameSize_) }; adopting = nil; layoutLayers() }

    // MARK: Size

    /// What the Mac wants and has not got yet; where the window goes once it has it.
    private var wanted: CGSize?, goal: NSRect?
    private var sent = CGSize.zero, sentAt = 0.0, asked = 0, passed = 0, passedAt = 0.0, changedAt = 0.0, checking: DispatchWorkItem?
    /// The edges the user is dragging: the others stay where they are.
    private var pulled: (left: Bool, top: Bool)?
    private var fullScreen: Bool { window_.styleMask.contains(.fullScreen) }

    func outer(_ s: CGSize) -> NSSize { window_.frameRect(forContentRect: NSRect(origin: .zero, size: s)).size }
    func inner(_ f: NSRect) -> CGSize { let s = window_.contentRect(forFrameRect: f).size; return CGSize(width: max(s.width, 1).rounded(), height: max(s.height, 1).rounded()) }

    /// Our own changes: nothing to ask the PC.
    private var moving = false
    private func move(_ f: NSRect) { guard window_.frame != f, !fullScreen else { return }; moving = true; window_.setFrame(f, display: false); moving = false; app.remember(self) }
    /// The window as large as this picture.
    private func fit(_ s: CGSize) {
        let o = outer(s); var f = window_.frame
        if f.size == o { return }
        if pulled?.left == true { f.origin.x = f.maxX - o.width }
        if pulled?.top != true { f.origin.y = f.maxY - o.height }
        f.size = o; move(f)
    }

    private func ask(_ s: CGSize) {
        if s == frameSize_, sent == s || sent == .zero, live { wanted = nil; return }
        wanted = s; send(); check()
    }
    /// One request at a time on its way to the app, which draws several at once: waiting for each picture would double the delay.
    private func send() {
        guard let want = wanted, want != sent, onWay.count < 3 || now - sentAt > 0.3 else { return }
        if dumpDir != nil { log("ask \(Int(want.width))x\(Int(want.height))") }
        sent = want; sentAt = now; asked += 1; onWay.append(want); if onWay.count > 8 { onWay.removeFirst() }
        app.link.send("R", sid) { $0.put(UInt16((want.width * density).rounded())); $0.put(UInt16((want.height * density).rounded())) }
    }
    private var onWay: [CGSize] = []
    private func came(_ s: CGSize) { if let i = onWay.lastIndex(of: s) { onWay.removeSubrange(...i) } else { onWay = [] } }
    /// Edge makes its window larger first and draws in it afterwards: until then the new part is transparent, black here.
    override func unfinished(_ b: CVPixelBuffer, _ s: CGSize) -> Bool {
        guard isTop, frameSize_ != .zero, let old = image, s.width > frameSize_.width * k || s.height > frameSize_.height * k || holding else { return false }
        func black(_ b: CVPixelBuffer, _ s: CGSize, right: Bool) -> Bool {
            let w = Int(s.width), h = Int(s.height)
            guard w > 40, h > 40, w <= CVPixelBufferGetWidth(b), h <= CVPixelBufferGetHeight(b), CVPixelBufferLockBaseAddress(b, .readOnly) == kCVReturnSuccess else { return false }
            defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(b) else { return false }
            return [1, 3, 5, 7, 9].allSatisfy { i in
                let p = base.advanced(by: (right ? h * i / 10 : h - 3) * CVPixelBufferGetBytesPerRow(b) + (right ? w - 3 : w * i / 10) * 4).assumingMemoryBound(to: UInt8.self)
                return p[0] < 6 && p[1] < 6 && p[2] < 6
            }
        }
        let was = CGSize(width: frameSize_.width * k, height: frameSize_.height * k)
        holding = [true, false].contains { black(b, s, right: $0) && !black(old, was, right: $0) }
        if holding { changedAt = now; if dumpDir != nil { log("unfinished \(Int(s.width))x\(Int(s.height))") }; came(CGSize(width: s.width / k, height: s.height / k)); if wanted != nil { send() } }
        return holding
    }
    private var holding = false
    /// GNOME passed it on to the app.
    func resized() { passed = min(passed + 1, asked); passedAt = now }
    private func check() {
        checking?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, wanted != nil, live || frameSize_ == .zero else { return }
            send()
            if goal != nil, now - sentAt > 0.4 { land() }   // slow: the window does not wait any longer
            // The app refuses that size: often when it is too small, hardly ever when it is large, which takes it longer to draw.
            if let want = wanted, sent == want, passed == asked, frameSize_ != .zero, now - passedAt > (want.width >= frameSize_.width && want.height >= frameSize_.height ? 1.2 : 0.4), now - changedAt > 0.3 {
                if frameSize_.width > want.width { least.width = frameSize_.width }; if frameSize_.height > want.height { least.height = frameSize_.height }
                log("\(info.app) stays \(Int(frameSize_.width))x\(Int(frameSize_.height))"); land(); wanted = nil; sent = .zero; fit(frameSize_); return layoutLayers()
            }
            if now - sentAt > 3 { sent = .zero }   // lost, or a PC that was frozen: again
            check()
        }
        checking = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: w)
    }
    private func land() { if let g = goal { goal = nil; move(g); layoutLayers() } }

    /// To the size of this frame, then there.
    private func go(_ f: NSRect) {
        if inner(f) == bounds.size { return move(f) }
        goal = f; ask(inner(f)); if wanted == nil { land() }
    }
    private var unzoomed: NSRect?
    /// The whole screen without the menu bar and the Dock, or back.
    func toggleZoom() {
        guard info.resizable, !fullScreen, let vis = (window_.screen ?? NSScreen.main)?.visibleFrame else { return }
        let f = goal ?? window_.frame, full = abs(f.width - vis.width) < 3 && abs(f.height - vis.height) < 3
        if !full { unzoomed = f; go(vis); sync(vis) }
        else { let b = unzoomed ?? vis.insetBy(dx: vis.width / 8, dy: vis.height / 8).integral; unzoomed = nil; go(b); sync(b) }
    }
    /// The PC may have maximized it by itself: the size it had before is asked again even if the Mac still has it.
    private func sync(_ f: NSRect) { if size != inner(f), wanted == nil { sent = .zero; wanted = inner(f); send(); check() } }

    func windowWillStartLiveResize(_ n: Notification) {
        guard isTop else { return }
        let e = NSApp.currentEvent, p = e.flatMap { $0.window == window_ ? window_.convertPoint(toScreen: $0.locationInWindow) : nil } ?? NSEvent.mouseLocation, f = window_.frame
        pulled = (abs(p.x - f.minX) < 14, abs(p.y - f.maxY) < 14); goal = nil; unzoomed = nil
        app.link.send("r", sid)   // the PC gets ready for many sizes
    }
    /// The app does not go below that: its edges stop there, as those of a Mac app.
    private var least = CGSize.zero
    func windowWillResize(_ w: NSWindow, to s: NSSize) -> NSSize { let o = outer(least); return least == .zero ? s : NSSize(width: max(s.width, o.width), height: max(s.height, o.height)) }
    func windowDidEndLiveResize(_ n: Notification) {
        guard isTop, let p = pulled else { return }
        later(1) { if !$0.window_.inLiveResize, let q = $0.pulled, q == p { $0.pulled = nil } }   // the last size is still on its way
        app.remember(self)
    }
    func windowDidResize(_ n: Notification) {
        placeLights()
        guard !moving, shown, isTop, info.full != true else { return }
        goal = nil; if !window_.inLiveResize { pulled = nil }   // Rectangle, tiles, full screen
        ask(bounds.size); layoutLayers()
    }

    /// Where the picture is: at its size, in the top left corner of a window that is ahead of it.
    override var box: CGRect {
        guard frameSize_ != .zero, frameSize_ != bounds.size, isTop else { return bounds }
        guard info.full == true || fullScreen && wanted == nil else { return CGRect(origin: .zero, size: frameSize_) }
        let most = info.full == true ? CGFloat.infinity : 1, z = min(bounds.width / frameSize_.width, bounds.height / frameSize_.height, most)
        let s = CGSize(width: (frameSize_.width * z).rounded(), height: (frameSize_.height * z).rounded())
        return CGRect(x: ((bounds.width - s.width) / 2).rounded(), y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
    }

    private func layoutLayers() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let b = box
        picture.frame = b; maskLayer.frame = CGRect(origin: .zero, size: bounds.size)
        let ahead = isTop && b.origin == .zero && frameSize_ != .zero
        right.isHidden = !ahead || bounds.width <= b.width; below.isHidden = !ahead || bounds.height <= b.height
        right.frame = CGRect(x: b.width, y: 0, width: max(bounds.width - b.width, 0), height: b.height)
        below.frame = CGRect(x: 0, y: b.height, width: b.width, height: max(bounds.height - b.height, 0))
        if isTop, b != bounds { layer?.backgroundColor = info.full == true ? .black : edgeColor() ?? layer?.backgroundColor }
        if dumpDir != nil, shown, !right.isHidden || !below.isHidden { log("gap \(Int(bounds.width - b.width))x\(Int(bounds.height - b.height))") }
        paint()
        CATransaction.commit()
        placeLights()
    }
    /// The last column and the last row go on where there is no picture yet; the bar's own colours over the Linux buttons.
    private func paint() {
        guard coded.width > 0, frameSize_ != .zero else { cover.isHidden = true; return }
        let w = frameSize_.width * k, h = frameSize_.height * k
        for (l, r) in [(right, CGRect(x: max(w - 2, 0) / coded.width, y: 0, width: 1 / coded.width, height: h / coded.height)),
                       (below, CGRect(x: 0, y: max(h - 2, 0) / coded.height, width: w / coded.width, height: 1 / coded.height))] where !l.isHidden { l.contents = picture.contents; l.contentsRect = r }
        paintCorners()
        cover.isHidden = header == nil || ownBar || info.full == true
        if !cover.isHidden, let h = header {   // below the rounded corner, that macOS does not cut off a dialog
            if h.whole { hide(cover, CGRect(x: isTop ? 0 : 6, y: 0, width: frameSize_.width - (isTop ? 0 : 12), height: CGFloat(2 * h.middle)), like: 7) }
            else { let x = isTop ? 0 : 8; hide(cover, CGRect(x: x, y: 5, width: h.end - x, height: 2 * h.middle - 7), like: 4) }
        }
        tailCover.isHidden = tail == nil || header != nil || info.full == true
        if !tailCover.isHidden, let t = tail { let x = Int(frameSize_.width) - t.width; hide(tailCover, CGRect(x: x, y: 0, width: t.width, height: 2 * t.middle), like: CGFloat(x - 2)) }
    }
    /// Every line of that place gets the colour it has in one column of the picture.
    private func hide(_ l: CALayer, _ r: CGRect, like x: CGFloat) {
        l.frame = r; l.contents = picture.contents
        l.contentsRect = CGRect(x: x * k / coded.width, y: r.minY * k / coded.height, width: 1 / coded.width, height: r.height * k / coded.height)
    }
    /// Its rounded corners are black in the picture. macOS cuts them off a window, but not in full screen, nor while it is
    /// larger than its picture: there they get the colour next to them.
    private func paintCorners() {
        let w = frameSize_.width, h = frameSize_.height, more = CGSize(width: max(bounds.width - w, 0), height: max(bounds.height - h, 0)), r: CGFloat = 14
        for (i, l) in corners.enumerated() {
            let x = i & 1 == 1, y = i & 2 == 2, whole = fullScreen && info.full != true || ownBar && !y   // under our own bar too
            l.isHidden = !isTop || right.isHidden && below.isHidden && !whole || !x && !y && !whole || (colour(x ? w - 1 : 0, y ? h - 1 : 0)?.components ?? [1]).prefix(3).reduce(0, +) > 0.1
            if l.isHidden { continue }
            // From the end of the arc, around where there is no picture, to its other end.
            let c = CGPoint(x: x ? w : 0, y: y ? h : 0), dx: CGFloat = x ? -r : r, dy: CGFloat = y ? -r : r, ex = x ? more.width : 0, ey = y ? more.height : 0
            let p = CGMutablePath()
            p.addLines(between: [CGPoint(x: c.x + dx, y: c.y), CGPoint(x: c.x + dx, y: c.y + ey), CGPoint(x: c.x + ex, y: c.y + ey), CGPoint(x: c.x + ex, y: c.y + dy), CGPoint(x: c.x, y: c.y + dy)])
            p.addArc(tangent1End: c, tangent2End: CGPoint(x: c.x + dx, y: c.y), radius: r); p.closeSubpath()
            l.path = p; l.fillColor = colour(x ? w - 3 : 2, y ? h - r - 2 : r + 2)
        }
    }
    private func colour(_ x: CGFloat, _ y: CGFloat) -> CGColor? {
        guard let b = image, frameSize_.width > 30, frameSize_.height > 30, Int(frameSize_.width * k) <= CVPixelBufferGetWidth(b), Int(frameSize_.height * k) <= CVPixelBufferGetHeight(b), CVPixelBufferLockBaseAddress(b, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        guard let p = CVPixelBufferGetBaseAddress(b)?.advanced(by: Int(y * k) * CVPixelBufferGetBytesPerRow(b) + Int(x * k) * 4).assumingMemoryBound(to: UInt8.self) else { return nil }
        return CGColor(srgbRed: CGFloat(p[2]) / 255, green: CGFloat(p[1]) / 255, blue: CGFloat(p[0]) / 255, alpha: 1)
    }
    private func edgeColor() -> CGColor? { colour(frameSize_.width - 4, frameSize_.height - 4) }

    func mask(_ d: Data) {
        if isTop { return }   // macOS cuts the corners
        let w = Int(d.get(0, as: UInt16.self)), h = Int(d.get(2, as: UInt16.self))
        var px = [UInt8](); px.reserveCapacity(w * h)
        var i = 4
        while i + 2 < d.count { px.append(contentsOf: repeatElement(d[i + 2], count: Int(d.get(i, as: UInt16.self)))); i += 3 }
        guard px.count == w * h, w > 0 else { return }
        let ctx = px.withUnsafeMutableBytes { b in
            CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)?.makeImage()
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        maskLayer.contents = ctx
        picture.mask = px.allSatisfy({ $0 == 255 }) ? nil : maskLayer
        CATransaction.commit()
        DispatchQueue.main.async { self.window_.invalidateShadow() }
    }

    /// Pixel for pixel when both screens have the same density, else as smooth as can be.
    private func sharpen() {
        let same = abs(window_.backingScaleFactor - k) < 0.01 && !(info.full == true && fullScreen)
        picture.magnificationFilter = same ? .nearest : .linear; picture.minificationFilter = picture.magnificationFilter
    }
    private var shown_: CGFloat = 0, halfAsked = false
    /// This Mac screen has fewer pixels than the PC draws: it sends smaller pictures, which come faster.
    private var half: Bool {
        let s = window_.isVisible ? window_ : app.mirror(info.parent)?.window_ ?? window_
        return density >= 2 && (s.screen ?? NSScreen.main)?.backingScaleFactor ?? 2 < 1.5
    }
    /// Starts filming it on the PC.
    private func film() { halfAsked = half; app.link.send("O", sid) { [self] in $0.put(info.id); $0.put(UInt8(halfAsked ? 1 : 0)) } }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); layoutLayers() }
    override func viewDidChangeBackingProperties() {
        sharpen(); if halfAsked != half { app.link.send("h", sid) { [self] in halfAsked = half; $0.put(UInt8(halfAsked ? 1 : 0)) } }
    }
    override var spares: Bool { super.spares && isTop && shown && sure }   // a menu or a dialog may be read before it is shown
    /// Every second: the picture is not that of the window as it is now. GNOME sometimes films just before the new content.
    override func look() {
        super.look()
        guard live, wanted == nil, adopting == nil, frameSize_ != .zero, info.full != true, abs(frameSize_.width - size.width) > 1 || abs(frameSize_.height - size.height) > 1, now - changedAt > 1 else { return }
        if dumpDir != nil { log("old picture of \(info.app): \(frameSize_), the window is \(size)") }
        app.link.send("w", sid)
    }

    // MARK: Full screen

    private var turning = false, byThePC = false, before = NSRect.zero
    /// A video, a presentation, F11: full screen on the Mac as well, with the whole picture in it.
    private func fullOnThePC(_ on: Bool) {
        wanted = nil; goal = nil; sharpen(); layoutLayers()
        if quiet { return log("\(on ? "enters" : "leaves") full screen") }
        if on { if !fullScreen { byThePC = true; turn(true) } }
        else if byThePC { byThePC = false; turn(false) }
        else { sent = .zero; ask(bounds.size) }   // it was already full screen here
    }
    private func turn(_ on: Bool) { if !turning, fullScreen != on { window_.toggleFullScreen(nil) } }   // else once macOS has finished
    func windowWillEnterFullScreen(_ n: Notification) {
        turning = true; before = window_.frame; goal = nil
        // The size it is going to have, so that its picture is there when macOS has finished.
        if info.full != true, info.resizable, let s = window_.screen { ask(Mirror.fulls[s.frame.size.debugDescription] ?? CGSize(width: s.frame.width, height: s.frame.height - s.safeAreaInsets.top)) }
    }
    /// What macOS gives a window in full screen on a screen of that size: the menu bar beside a camera is higher than the camera.
    private static var fulls: [String: CGSize] = [:]
    func windowDidEnterFullScreen(_ n: Notification) { turning = false; if let s = window_.screen, !ownBar { Mirror.fulls[s.frame.size.debugDescription] = bounds.size }; sharpen(); layoutLayers(); if info.full != true { ask(bounds.size); if byThePC { byThePC = false; turn(false) } } }
    func windowWillExitFullScreen(_ n: Notification) {
        turning = true
        if info.full == true { byThePC = false; app.link.send("u", sid) { $0.put(UInt8(0)) } } else if info.resizable, before != .zero { ask(inner(before)) }
    }
    func windowDidExitFullScreen(_ n: Notification) {
        turning = false; sharpen(); if info.full != true { sent = .zero; ask(bounds.size) }; layoutLayers()
        if info.full == true, byThePC { turn(true) }
    }
    func windowDidFailToEnterFullScreen(_ w: NSWindow) { turning = false; ask(bounds.size) }
    func windowDidFailToExitFullScreen(_ w: NSWindow) { turning = false; ask(bounds.size) }

    // MARK: Traffic lights

    /// Where the Linux buttons are, if that is known: ours go over them. Once found in a window they stay: a button that
    /// looks different for a moment must not make ours go away.
    private var header: Header?, sure = false
    /// There are none (Qt, some Electron apps draw their own): the window gets a title bar of macOS above the Linux one.
    private var ownBar = false
    /// It is known what kind of title bar this window has.
    private var bared: Bool { ownBar || header != nil }
    private var doubt: (header: Header?, since: TimeInterval, looks: Int)?, lastLook = 0.0, looking = false

    /// The Linux buttons of a bar that has more than buttons: hidden below our own.
    private var tail: Tail?

    private func lookAtHeader(_ b: CVPixelBuffer, _ w: Int, _ h: Int) {
        guard !sure || now - lastLook > 0.2 else { return }
        lastLook = now
        let k = max(1, Int(k.rounded()))
        var bare = true, found = Header(b, width: w, height: h, k: k, bare: &bare)
        if found == nil, header == nil || header!.whole {
            let t = Tail(b, width: w, height: h, k: k)
            if let t, app.isQt(info) { found = Header(whole: t) } else if t != tail, t != nil || !sure { tail = t; paint() }
        }
        if let f = found, let h = header, f.count == h.count, f.whole == h.whole, abs(f.middle - h.middle) < 2, abs(f.first - h.first) < 3 { doubt = nil; sure = true; return }
        // The first ones, or more than were known: right now.
        if let f = found, header == nil || !sure && f.count > header!.count { doubt = nil; return settle(f) }
        if sure, found?.count ?? 0 < header?.count ?? 1 { return }
        // Something else than expected: believed when it lasts. A window that has drawn nothing yet proves nothing.
        if let d = doubt, d.header == found { doubt!.looks += 1 } else { doubt = (found, now, 1) }
        if let d = doubt, d.looks > 2, now - d.since > (sure ? 0.4 : header != nil || bare ? 4 : 1) { doubt = nil; d.header.map(settle) ?? settleOwn() } else if let d = doubt, now - d.since > 1 { reveal() }
        if !sure || doubt != nil, !looking { looking = true; later(0.3) { $0.looking = false; if !$0.sure || $0.doubt != nil, let i = $0.image, $0.live, $0.info.full != true { $0.lookAtHeader(i, Int($0.frameSize_.width), Int($0.frameSize_.height)) } } }
    }
    private func settle(_ h: Header) {
        header = h; sure = true; tail = nil; if isTop { Bars[info] = h.text }
        log("title bar of \(info.app): \(h.whole ? "ours instead of the whole bar, at \(h.middle)" : "\(h.count) buttons at \(h.first),\(h.middle)")")
        if ownBar { useOwnBar(false) }
        if isTop { window_.titleVisibility = h.whole ? .visible : .hidden }
        layoutLayers(); reveal()
    }
    private func settleOwn() {
        sure = true; if ownBar || !isTop { return }
        header = nil; Bars[info] = "none"; log("title bar of \(info.app): no buttons found, the Mac adds its own\(tail != nil ? " and hides those on the right" : "")")
        useOwnBar(); layoutLayers(); reveal()
    }
    private func reveal() { if frameSize_ != .zero { show(); if live, veil != nil { uncloak() } } }

    private func useOwnBar(_ on: Bool = true) {
        guard isTop, ownBar != on else { return }
        let s = bounds.size, top = window_.frame.maxY, x = window_.frame.minX
        ownBar = on; if fullScreen { return }
        moving = true
        if on { window_.styleMask.remove(.fullSizeContentView) } else { window_.styleMask.insert(.fullSizeContentView) }
        window_.titleVisibility = on ? .visible : .hidden
        let o = outer(s); window_.setFrame(NSRect(x: x, y: top - o.height, width: o.width, height: o.height), display: false); moving = false
        watchBar()
    }

    private var lightButtons: [NSButton] { [.closeButton, .miniaturizeButton, .zoomButton].compactMap { window_.standardWindowButton($0) } }
    /// AppKit lays its title bar out whenever it likes.
    private func watchBar() {
        guard let bar = lightButtons.first?.superview, let box = bar.superview else { return }
        for v in lightButtons + [box, bar] as [NSView] {
            NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: v)
            v.postsFrameChangedNotifications = true; NotificationCenter.default.addObserver(self, selector: #selector(barMoved), name: NSView.frameDidChangeNotification, object: v)
        }
    }
    @objc private func barMoved() {
        guard placing else { return placeLights() }
        if !recheck { recheck = true; DispatchQueue.main.async { [weak self] in self?.recheck = false; self?.placeLights() } }   // AppKit answered while we were moving them
    }
    private var placing = false, recheck = false
    /// AppKit puts them back in its own thin bar at every layout; ours is as high as the Linux one.
    private func placeLights() {
        guard isTop, !gone else { return placeClose() }
        for (i, b) in lightButtons.enumerated() { let hide = !ownBar && i >= header?.count ?? 3; if b.isHidden != hide { b.isHidden = hide } }
        if ownBar || header?.whole == true, let c = colour(ownBar ? frameSize_.width / 2 : 5, ownBar ? 1 : 6) {
            if ownBar, window_.backgroundColor.cgColor != c { window_.backgroundColor = NSColor(cgColor: c) }
            suit(c)
        }
        if ownBar { return }
        guard let h = header, !fullScreen, let bar = lightButtons.first?.superview, let box = bar.superview else { return }
        placing = true; defer { placing = false }
        let height = CGFloat(2 * h.middle)
        let f = NSRect(x: 0, y: window_.frame.height - height, width: window_.frame.width, height: height)
        if box.frame != f { box.frame = f }
        if bar.frame.size != f.size { bar.frame = NSRect(origin: .zero, size: f.size) }
        for (i, b) in lightButtons.enumerated() {
            let p = NSPoint(x: max(CGFloat(h.first), 20) + CGFloat(i) * 23 - b.frame.width / 2, y: height / 2 - b.frame.height / 2)
            if abs(b.frame.minX - p.x) > 0.1 || abs(b.frame.minY - p.y) > 0.1 { b.setFrameOrigin(p) }
        }
    }
    /// Our title is readable on the colour of that bar.
    private func suit(_ c: CGColor) {
        let name: NSAppearance.Name = (c.components ?? [1]).prefix(3).reduce(0, +) < 1.4 ? .darkAqua : .aqua
        if window_.appearance?.name != name { window_.appearance = NSAppearance(named: name) }
    }
    private(set) var closer: NSButton?
    private var caption: NSTextField?
    /// A dialog on its window has no title bar of macOS: only the button that closes it, instead of the Linux ones.
    private func placeClose() {
        guard !info.popup, !gone, let h = header, info.full != true else { closer?.isHidden = true; caption?.isHidden = true; return }
        if closer == nil, let b = NSWindow.standardWindowButton(.closeButton, for: [.titled, .closable]) {
            b.target = self; b.action = #selector(closeDialog); b.wantsLayer = true; b.layer?.zPosition = 2; addSubview(b); closer = b
        }
        closer?.isHidden = false; closer?.setFrameOrigin(NSPoint(x: CGFloat(max(h.first, 20)) - (closer?.frame.width ?? 14) / 2, y: CGFloat(h.middle) - (closer?.frame.height ?? 14) / 2))
        guard h.whole else { caption?.isHidden = true; return }
        let t = caption ?? NSTextField(labelWithString: ""); if caption == nil { t.font = .titleBarFont(ofSize: 0); t.alignment = .center; t.lineBreakMode = .byTruncatingTail; t.wantsLayer = true; t.layer?.zPosition = 2; addSubview(t); caption = t }
        if let c = colour(5, 6) { suit(c) }
        t.isHidden = false; t.stringValue = info.title; let y = t.fittingSize.height; t.frame = NSRect(x: 44, y: CGFloat(h.middle) - y / 2, width: max(bounds.width - 88, 0), height: y)
    }
    @objc private func closeDialog() { app.link.send("Q", sid) }
    func describeLights() -> String { lightButtons.map { "\($0.isHidden ? "hidden" : "shown") \($0.convert($0.bounds, to: nil).integral)" }.joined(separator: ", ") + " header \(header?.text ?? (ownBar ? "own" : "?")) tail \(tail.map { "\($0.width) \($0.middle)" } ?? "-") cover \(!cover.isHidden) frame \(window_.frame) picture \(frameSize_)" }

    /// The corner with the lights: the buttons of the Linux window are still there, under the cover. The PC never sees the
    /// mouse in it, or they would light up.
    private func inCorner(_ p: NSPoint) -> Bool {
        guard info.full != true else { return false }
        let q = convert(p, from: nil)
        if let h = header, !ownBar { return q.x < CGFloat(h.end) && q.y < CGFloat(2 * h.middle) }
        return tail.map { q.x > bounds.width - CGFloat($0.width) && q.y < CGFloat(2 * $0.middle) } == true
    }
    private func onLight(_ p: NSPoint) -> Bool { lightButtons.contains { !$0.isHidden && $0.convert($0.bounds, to: nil).insetBy(dx: -4, dy: -4).contains(p) } }
    /// Between the lights and the first Linux widget: on a Mac this place moves the window.
    func besideLights(_ p: NSPoint) -> Bool { veil?.look != .opening && inCorner(p) && (fullScreen || p.x >= 4 && window_.frame.height - p.y >= 4 && !onLight(p)) }
    func doubleClickOnBar() {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "None": break
        case "Minimize": window_.miniaturize(nil)
        default: toggleZoom()
        }
    }
    /// true: this point belongs to a Linux widget although AppKit sees its title bar there.
    func ownsTitleBar(at p: NSPoint) -> Bool {
        let y = window_.frame.height - p.y, bar = max(CGFloat(2 * (header?.middle ?? 16)), 32)
        guard y < bar, !ownBar, !fullScreen, veil?.look != .opening else { return false }
        if y < 4 || p.x < 4 || p.x > window_.frame.width - 4 { return false }   // resizing edges
        return !onLight(p)
    }

    // MARK: Window events

    func windowShouldClose(_ w: NSWindow) -> Bool {
        if app.isConnected { app.link.send("Q", sid) } else { app.forget(self) }   // the PC's app decides (unsaved work...)
        return false
    }
    func windowDidBecomeKey(_ n: Notification) {
        placeLights(); app.inFront(self)
        if !info.focus || info.minimized { focusRemote() }
    }
    func windowDidResignKey(_ n: Notification) { app.releaseKeys(); lostFocus(); placeLights() }
    func windowDidMove(_ n: Notification) { if shown && isTop { app.remember(self) } }
    func windowDidChangeOcclusionState(_ n: Notification) { placeLights() }

    private func focusRemote() {
        guard live else { return }
        waitingFocus = true
        app.link.send("F", sid)
        // Clicks wait until GNOME has raised the window, else they could land on whatever covers it.
        later(0.3) { $0.releaseHeld() }
    }
    private func releaseHeld() {
        guard waitingFocus else { return }
        waitingFocus = false
        let h = held; held = []; h.forEach { $0() }
    }
    override var waiting: Bool { waitingFocus }
    override func afterFocus(_ f: @escaping () -> Void) { if waitingFocus { held.append(f) } else { super.afterFocus(f) } }

    /// Where a popup belongs, in screen coordinates (top left corner).
    func corner() -> NSPoint? {
        guard let p = app.mirror(info.parent) else { return nil }
        let f = p.window_.contentRect(forFrameRect: p.window_.frame)
        return NSPoint(x: f.minX + CGFloat(info.x - p.info.x), y: f.maxY - CGFloat(info.y - p.info.y))
    }
    private func place() { if let c = corner() { window_.setFrameOrigin(NSPoint(x: c.x, y: c.y - CGFloat(info.h))) } }

    // MARK: Mouse

    private var cornered = false
    override func mouseMoved(with e: NSEvent) {
        let c = inCorner(e.locationInWindow)
        if c, !cornered, active { app.link.send("l") }   // whatever was lit next to it goes out
        cornered = c
        if c { showCursor() } else { super.mouseMoved(with: e) }
    }
    override func mouseDown(with e: NSEvent) { if isTop && tail == nil || !inCorner(e.locationInWindow) { super.mouseDown(with: e) } else if isTop { e.clickCount == 2 ? doubleClickOnBar() : window_.performDrag(with: e) } }
    override func scrollWheel(with e: NSEvent) { if !inCorner(e.locationInWindow) { super.scrollWheel(with: e) } }
    override func mouseExited(with e: NSEvent) { super.mouseExited(with: e); if active { later(0.05) { $0.app.pointerLeft() } } }

    override func pressing(_ code: UInt32, _ e: NSEvent) {
        if quiet, !info.focus, !info.popup { focusRemote() }   // tests never make a window key
        lastDown = e
        if code == 0x111 { lastRightDown = (quiet ? window_.convertPoint(toScreen: e.locationInWindow) : NSEvent.mouseLocation, e.timestamp) }
    }

    /// GNOME started moving the window because its title bar was dragged: move the Mac window instead.
    func remoteGrab(moving: Bool) {
        releaseButtons()
        if moving, let e = lastDown, NSEvent.pressedMouseButtons & 1 != 0 { window_.performDrag(with: e) }
    }

    override func showCursor() {
        // Over the traffic lights the arrow is ours.
        if inCorner(window_.mouseLocationOutsideOfEventStream) { NSCursor.arrow.set() } else { super.showCursor() }
    }
}

/// What kind of title bar the windows of each program have, from one time to the next: the lights are right at once.
enum Bars {
    private static var seen: [String: String] = [:]
    private static func key(_ i: RemoteWindow) -> String { "\(i.appId) \(i.kind ?? "") \(i.wmClass ?? "")" }
    static subscript(_ i: RemoteWindow) -> String? {
        get { seen[key(i)] ?? (inputFile == nil ? UserDefaults.standard.dictionary(forKey: "bars")?[key(i)] as? String : nil) }
        set {
            guard seen[key(i)] != newValue else { return }
            seen[key(i)] = newValue; if inputFile != nil { return }   // tests
            var all = UserDefaults.standard.dictionary(forKey: "bars") ?? [:]; all[key(i)] = newValue; UserDefaults.standard.set(all, forKey: "bars")
        }
    }
}
