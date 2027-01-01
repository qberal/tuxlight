import AppKit
import CoreVideo

/// Somebody films the screen or a window: a call, a recording. macOS says of a covered window that is being filmed that nobody
/// sees it, and has nothing public to tell. Without this function everything counts as seen.
private let filmed: () -> Bool = {
    guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSIsScreenWatcherPresent") else { return { true } }
    let ask = unsafeBitCast(f, to: (@convention(c) () -> Bool).self); return { ask() }
}()

/// A live picture of the PC that takes the mouse, the keyboard and dropped files: one window (Mirror) or the whole desktop (Desktop).
class RemoteView: NSView, NSTextInputClient {
    /// The stream on screen. The desktop changes it with its size.
    var sid: UInt32
    unowned let app: Controller
    let window_: NSWindow
    let picture = CALayer()
    private(set) var image: CVPixelBuffer?
    private(set) var coded = CGSize.zero
    var frameSize_ = CGSize.zero
    private var decoder = Decoder(), needKey = true, decoding: UInt32 = 0   // on the queue
    let queue: DispatchQueue
    private(set) var cursor = NSCursor.arrow
    /// Pixels of the PC in a point of the Mac (the desktop counts in pixels), and of the picture: half on a Mac screen that has fewer.
    var density: CGFloat = 1
    private(set) var halved = false
    var k: CGFloat { halved ? density / 2 : density }
    /// Pixels of the PC's cursor in a point.
    var cursorScale: CGFloat { density }
    private var buttons = Set<UInt32>()
    /// A new picture (`Controller.prove`).
    var owes = false
    var latencies: [Double] = []
    var frames = 0
    var shots: [(captured: UInt64, shown: UInt64, bytes: Int)] = []   // tests
    static let still: [String: CAAction] = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "contentsRect": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull(), "path": NSNull(), "fillColor": NSNull(), "opacity": NSNull()]

    init(sid: UInt32, app: Controller, window: NSWindow, rect: NSRect) {
        self.sid = sid; self.app = app; window_ = window
        queue = DispatchQueue(label: "tuxlight.decode.\(sid)", qos: .userInteractive)
        super.init(frame: rect)
        window.isReleasedWhenClosed = false; window.colorSpace = .sRGB; window.isMovableByWindowBackground = false
        wantsLayer = true; layerContentsRedrawPolicy = .never
        layer!.addSublayer(picture); picture.contentsGravity = .resize; picture.actions = RemoteView.still
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect], owner: self))
        registerForDraggedTypes(Drops.types)
        NotificationCenter.default.addObserver(self, selector: #selector(look), name: NSWindow.didChangeOcclusionStateNotification, object: window)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: For the two kinds

    /// The window of the PC that gets the keys.
    var target: RemoteWindow? { nil }
    /// Where the picture is.
    var box: CGRect { bounds }
    var active: Bool { quiet || window_.isKeyWindow }
    var takesFiles: Bool { true }
    /// A new picture of that size is there; its layer has it already.
    func arrived(_ image: CVPixelBuffer, _ surface: IOSurfaceRef, _ size: CGSize) {}
    /// The program has not drawn all of it yet: the picture before stays a moment longer.
    func unfinished(_ image: CVPixelBuffer, _ size: CGSize) -> Bool { false }
    private var early = 0
    func pressing(_ code: UInt32, _ e: NSEvent) {}
    /// Clicks and keys wait until the PC is ready for them.
    func afterFocus(_ f: @escaping () -> Void) { app.drops.whenFree(f) }
    var waiting: Bool { false }
    func showCursor() { cursor.set() }

    // MARK: Pictures

    /// Those that wait to be decoded, and when they came.
    private var row: [(d: Data, sid: UInt32, at: Double)] = [], lock = NSLock()
    private var seenAt = 0.0   // on the queue

    func video(_ d: Data, _ sid: UInt32) {   // reader thread
        lock.withLock { row.append((d, sid, ProcessInfo.processInfo.systemUptime)) }
        queue.async { [self] in
            lock.lock(); let (d, sid, at) = row.removeFirst(), next = row.first; lock.unlock()
            if sid != decoding { decoding = sid; decoder = Decoder(); needKey = true }
            let key = d[0] & 1 != 0, half = d[0] & 2 != 0, w = Int(d.get(1, as: UInt16.self)), h = Int(d.get(3, as: UInt16.self))
            let cw = Int(d.get(5, as: UInt16.self)), ch = Int(d.get(7, as: UInt16.self)), seq = d.get(9, as: UInt32.self), captured = d.get(13, as: UInt64.self), made = d.get(21, as: UInt64.self)
            if let dumpDir {
                let path = "\(dumpDir)/\(sid).h265", part = d.subdata(in: 29..<d.count)
                if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
                if let f = FileHandle(forWritingAtPath: path) { f.seekToEndOfFile(); f.write(part); try? f.close() }
                log("video \(sid) seq \(seq) key \(key) \(w)x\(h) in \(cw)x\(ch), \(part.count) bytes, repeat \(captured == 0)")
            }
            defer { app.link.send("a", sid) { $0.put(seq) } }
            if needKey && !key { return }
            // After a silence of the radio many come at once, and only the last one counts. The others are decoded but not converted, which saves
            // 1 to 6 ms each; one every 1/60 s is shown all the same. At their usual pace all are shown, even on a Mac too slow for them.
            let now = ProcessInfo.processInfo.systemUptime; var unseen = false
            if let next, next.sid == sid, next.at - at < 0.008, now - seenAt < 1.0 / 60 { unseen = next.d[0] & 2 == d[0] & 2 && next.d[1..<9] == d[1..<9] }
            let got = decoder.decode(d, from: 29, unseen: unseen)
            if case .unseen = got { needKey = false; return }
            guard case .image(let image) = got, let surface = CVPixelBufferGetIOSurface(image)?.takeUnretainedValue() else {
                needKey = true; app.link.send("I", sid); return
            }
            needKey = false; seenAt = now
            DispatchQueue.main.async { [self] in
                guard sid == self.sid else { return }   // the desktop has another size by now
                if owes, app.isNew(made) { owes = false }
                early += 1; let n = early
                let show = { [self] in
                    CATransaction.begin(); CATransaction.setDisableActions(true)
                    showing = sid; halved = half; picture.contents = surface; self.image = image; coded = CGSize(width: cw, height: ch)
                    picture.contentsRect = CGRect(x: 0, y: 0, width: CGFloat(w) / CGFloat(cw), height: CGFloat(h) / CGFloat(ch))
                    arrived(image, surface, CGSize(width: w, height: h))
                    CATransaction.commit()
                }
                if unfinished(image, CGSize(width: w, height: h)) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in if let self, early == n, sid == self.sid { show() } } } else { show() }
                frames += 1
                if captured != 0, let ms = app.age(captured) { latencies.append(ms); if inputFile != nil { shots.append((app.here(captured), nowMicros(), d.count)) } }
            }
        }
    }

    /// The next picture has nothing to do with this one, which stays on screen until then.
    func forget() { image = nil }

    // MARK: Nobody sees it

    private var showing: UInt32 = 0, told: UInt32 = 0, unseen: TimeInterval?   // the stream of the last picture; the one the PC spares; since when
    /// Five pictures a second are enough when nobody sees it.
    var spares: Bool { showing == sid }
    /// macOS can go on calling a window hidden that is in full view, after a display slept or a full screen: the mouse would hit it.
    private var inSight: Bool {
        let f = window_.frame
        return [0.25, 0.5, 0.75].contains { NSWindow.windowNumber(at: NSPoint(x: f.minX + f.width * $0, y: f.minY + f.height * $0), belowWindowWithWindowNumber: 0) == window_.windowNumber }
    }
    /// Every second, and when macOS says so. Covered, in the Dock, on another Space: after a moment the PC is told. In sight again: at once.
    @objc func look() {
        let now = ProcessInfo.processInfo.systemUptime
        if quiet || window_.occlusionState.contains(.visible) || !(shared.object(forKey: "spare") as? Bool ?? true) || filmed() || inSight {
            unseen = nil; if told == sid { told = 0; app.link.send("n", sid) { $0.put(UInt8(0)) } }
        } else if let t = unseen {
            if told != sid, now - t > 1, spares { told = sid; app.link.send("n", sid) { $0.put(UInt8(1)) } }
        } else { unseen = now }
    }

    // MARK: Mouse

    func remotePoint(_ p: NSPoint) -> NSPoint {
        let b = box
        return NSPoint(x: (p.x - b.minX) * frameSize_.width / max(b.width, 1), y: (p.y - b.minY) * frameSize_.height / max(b.height, 1))
    }
    private func sendMove(_ e: NSEvent) { sendMove(convert(e.locationInWindow, from: nil)) }
    func sendMove(_ v: NSPoint) { let p = remotePoint(v); app.link.send("M", sid) { $0.put(Float(p.x * density)); $0.put(Float(p.y * density)) } }
    private func button(_ code: UInt32, _ down: Bool, _ e: NSEvent) {
        app.dragged = nil
        if down { pressing(code, e); buttons.insert(code); app.lastPress = (ProcessInfo.processInfo.systemUptime, code == 0x111) }
        else if buttons.remove(code) == nil { return }
        afterFocus { [self] in sendMove(e); app.link.send("B") { $0.put(code); $0.put(UInt8(down ? 1 : 0)) } }
    }
    func releaseButtons() { for b in buttons { app.link.send("B") { $0.put(b); $0.put(UInt8(0)) } }; buttons = [] }
    /// Another app came to the front. What the hand still holds goes on, as in any window of the Mac, until it lets go.
    func lostFocus() {
        if buttons == [0x110], NSEvent.pressedMouseButtons & 1 != 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in if let self, !window_.isKeyWindow { lostFocus() } } } else { releaseButtons() }
    }
    var pressed: Bool { !buttons.isEmpty }
    /// Out of the window with something that is about to be there.
    var hand: NSEvent?, takingFiles = false
    func tryAgain() { if buttons.contains(0x110), let hand { _ = takeOut(hand) } }

    /// The Mac goes on with what was being dragged here.
    func handedOver() { buttons = [] }

    override func mouseMoved(with e: NSEvent) { if active && app.isConnected && !waiting && !app.drops.busy { sendMove(e) }; showCursor() }
    override func mouseDragged(with e: NSEvent) { if buttons.contains(0x110), takeOut(e) { return }; if pressed { afterFocus { [self] in sendMove(e) } } }
    override func rightMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
    override func otherMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
    private var asRight = false
    override func mouseDown(with e: NSEvent) {
        asRight = e.modifierFlags.contains(.control)   // Ctrl+click is a right click on a Mac
        if asRight { app.releaseKeys() }
        button(asRight ? 0x111 : 0x110, true, e)
    }
    override func mouseUp(with e: NSEvent) { button(asRight ? 0x111 : 0x110, false, e); asRight = false }
    override func rightMouseDown(with e: NSEvent) { button(0x111, true, e) }
    override func rightMouseUp(with e: NSEvent) { button(0x111, false, e) }
    override func otherMouseDown(with e: NSEvent) { button(e.buttonNumber == 3 ? 0x113 : e.buttonNumber == 4 ? 0x114 : 0x112, true, e) }
    override func otherMouseUp(with e: NSEvent) { button(e.buttonNumber == 3 ? 0x113 : e.buttonNumber == 4 ? 0x114 : 0x112, false, e) }
    override func mouseEntered(with e: NSEvent) { showCursor() }
    override func cursorUpdate(with e: NSEvent) { showCursor() }
    override func mouseExited(with e: NSEvent) { NSCursor.arrow.set() }

    private var endScroll: DispatchWorkItem?
    override func scrollWheel(with e: NSEvent) {
        if !active { return }
        sendMove(e)
        // Pixels; the PC side converts them to what the app under the pointer expects. A wheel notch counts in lines.
        let precise = e.hasPreciseScrollingDeltas, k = precise ? 1.0 : 40.0
        let dx = Float(-e.scrollingDeltaX * k), dy = Float(-e.scrollingDeltaY * k), source: UInt8 = precise ? 4 : 2
        endScroll?.cancel(); endScroll = nil
        if dx != 0 || dy != 0 { app.link.send("A", sid) { $0.put(dx); $0.put(dy); $0.put(source) } }
        guard precise, e.phase == .ended || e.phase == .cancelled || e.momentumPhase == .ended else { return }
        // macOS sends its own momentum after the fingers lift; only tell GNOME once it is really over.
        let end = DispatchWorkItem { [weak self] in if let self { app.link.send("A", sid) { $0.put(Float(0)); $0.put(Float(0)); $0.put(UInt8(5)) } } }   // the view holds it
        endScroll = end; DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: end)
    }
    private var pinch = 0.0
    /// Pinching zooms, one step (Ctrl + wheel) at a time.
    override func magnify(with e: NSEvent) {
        if e.phase == .began { pinch = 0 }
        pinch += e.magnification
        while abs(pinch) > 0.12 { app.zoom(pinch > 0, self); pinch -= pinch > 0 ? 0.12 : -0.12 }
    }
    override func swipe(with e: NSEvent) { if e.deltaX != 0 { app.tap(Combo(mods: [PC.alt], code: e.deltaX > 0 ? PC.left : PC.right)) } }
    override func smartMagnify(with e: NSEvent) {}

    // MARK: Cursor

    func setCursor(name: String) { if let c = macCursor(name) { cursor = c; cursorChanged() } }
    func setCursor(_ d: Data) {
        let w = Int(d.get(4, as: UInt16.self)), h = Int(d.get(6, as: UInt16.self)), bgra = d[8] != 0, k = cursorScale
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard w > 0, h > 0, let provider = CGDataProvider(data: d.subdata(in: 9..<d.count) as CFData),
              let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGBitmapInfo(rawValue: bgra ? info : CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return }
        cursor = NSCursor(image: NSImage(cgImage: img, size: NSSize(width: CGFloat(w) / k, height: CGFloat(h) / k)), hotSpot: NSPoint(x: CGFloat(d.get(0, as: Int16.self)) / k, y: CGFloat(d.get(2, as: Int16.self)) / k))
        cursorChanged()
    }
    private func cursorChanged() {
        let p = window_.mouseLocationOutsideOfEventStream
        if window_.isVisible, NSMouseInRect(convert(p, from: nil), bounds, true), NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window_.windowNumber { showCursor() }
    }

    // MARK: Dropped from the Mac (Drags.swift)

    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { app.drops.over(self, s) }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation { app.drops.over(self, s) }
    override func draggingExited(_ s: NSDraggingInfo?) { app.drops.left() }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool { app.drops.drop(self, s) }

    // MARK: Text without keys: emoji panel, dictation, held accents

    func insertText(_ s: Any, replacementRange: NSRange) { app.type((s as? String) ?? (s as? NSAttributedString)?.string ?? "") }
    func setMarkedText(_ s: Any, selectedRange: NSRange, replacementRange: NSRange) {}
    func unmarkText() {}
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func hasMarkedText() -> Bool { false }
    func attributedSubstring(forProposedRange r: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func firstRect(forCharacterRange r: NSRange, actualRange: NSRangePointer?) -> NSRect { NSRect(origin: NSEvent.mouseLocation, size: NSSize(width: 1, height: 18)) }
    func characterIndex(for p: NSPoint) -> Int { 0 }
    override func doCommand(by s: Selector) {}
}
