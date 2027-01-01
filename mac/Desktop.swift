import AppKit
import CoreVideo

/// The whole desktop of the PC in one window, on a screen that GNOME makes at its size: sharp on every display, full screen included.
final class Desktop: RemoteView, NSWindowDelegate {
    private let note = NSTextField(wrappingLabelWithString: ""), veil = CALayer()
    /// What the stream on screen was asked for; nil: there is none.
    private var asked: (size: CGSize, scale: Int)?
    private var later: DispatchWorkItem?, failures = 0
    /// Off: the PC's own screen, as someone in front of it sees it.
    var fits: Bool { didSet { UserDefaults.standard.set(fits, forKey: "desktop.fits"); resized() } }

    init(app: Controller) {
        fits = UserDefaults.standard.object(forKey: "desktop.fits") as? Bool ?? true
        let v = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame, r = NSRect(x: 0, y: 0, width: (v.width * 0.84).rounded(), height: (v.height * 0.86).rounded())
        let w = NSWindow(contentRect: r, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(sid: 0, app: app, window: w, rect: r)
        w.title = loc("\(host) Desktop"); w.contentMinSize = NSSize(width: 800, height: 500); w.backgroundColor = .black
        w.collectionBehavior = [.managed, .fullScreenPrimary]; w.contentView = self; w.delegate = self
        layer!.backgroundColor = .black
        layer!.addSublayer(veil); veil.backgroundColor = CGColor(gray: 0, alpha: 0.6); veil.actions = RemoteView.still; veil.zPosition = 1
        note.alignment = .center; note.font = .systemFont(ofSize: 17, weight: .medium); note.textColor = .white; note.wantsLayer = true; note.layer?.zPosition = 2; addSubview(note)
        w.center(); if inputFile == nil { w.setFrameAutosaveName("bureau") }
        say(loc("Connecting to \(host)…"))
    }
    required init?(coder: NSCoder) { fatalError() }

    override var target: RemoteWindow? { app.windows.first { $0.focus && !$0.popup } }
    override var active: Bool { super.active && asked != nil }
    override var cursorScale: CGFloat { fits || box.width < 1 ? CGFloat(asked?.scale ?? 1) : frameSize_.width / box.width }
    override var box: CGRect { picture.frame }

    func show() { if quiet || inputFile != nil { window_.orderBack(nil) } else { NSApp.activate(ignoringOtherApps: true); window_.makeKeyAndOrderFront(nil) } }

    /// Why there is no live picture; nil: there is one.
    func say(_ s: String?) {
        note.stringValue = s ?? ""; note.isHidden = s == nil; veil.isHidden = s == nil || image == nil
        if s != nil { asked = nil; releaseButtons() }
        needsLayout = true
    }
    /// The same, over a stream that goes on afterwards.
    func pause(_ s: String?) { if let a = asked { say(s); asked = a }; ask() }
    override func layout() {
        super.layout()
        let s = note.sizeThatFits(NSSize(width: min(bounds.width - 60, 520), height: 300))
        note.frame = NSRect(x: ((bounds.width - s.width) / 2).rounded(), y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
    }

    // MARK: The stream

    private var wanted: (size: CGSize, scale: Int) {
        guard fits else { return (.zero, 1) }
        let k = window_.backingScaleFactor > 1 ? 2.0 : 1.0
        return (CGSize(width: (bounds.width * k).rounded(), height: (bounds.height * k).rounded()), Int(k))
    }
    /// Connected, or another size: a new stream. The last picture stays until its first one.
    func ask() {
        let w = wanted
        guard app.isConnected, asked == nil || asked! != w else { return }
        if let a = asked, a.size == .zero || w.size == .zero { app.link.send("X", sid) }   // the PC only replaces the screens it makes
        sid = app.newSid(for: self); asked = w; releaseButtons()
        app.link.send("O", sid) { $0.put(UInt64.max); $0.put(UInt16(w.size.width)); $0.put(UInt16(w.size.height)); $0.put(UInt8(w.scale)) }
        log("desktop: asked \(Int(w.size.width))x\(Int(w.size.height)) scale \(w.scale), stream \(sid)")
    }
    /// The PC could not, or its capture stopped.
    func ended() {
        failures += 1; asked = nil
        if failures > 3 { return say(loc("\(host) cannot show its desktop")) }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(failures)) { [weak self] in self?.ask() }
    }
    override func arrived(_ image: CVPixelBuffer, _ surface: IOSurfaceRef, _ size: CGSize) {
        failures = 0
        if !note.isHidden { note.isHidden = true; veil.isHidden = true }
        if size != frameSize_ { frameSize_ = size; place(); log("desktop: \(Int(size.width))x\(Int(size.height)) shown in \(Int(bounds.width))x\(Int(bounds.height))") }
    }
    /// The whole picture, centred; exactly the window once the PC has its size.
    private func place() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let k = min(bounds.width / max(frameSize_.width, 1), bounds.height / max(frameSize_.height, 1)), s = CGSize(width: frameSize_.width * k, height: frameSize_.height * k)
        picture.frame = abs(s.width - bounds.width) < 1 && abs(s.height - bounds.height) < 1 ? bounds : CGRect(x: ((bounds.width - s.width) / 2).rounded(), y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
        let exact = abs(picture.frame.width * window_.backingScaleFactor - frameSize_.width) < 1
        picture.magnificationFilter = exact ? .nearest : .linear; picture.minificationFilter = exact ? .nearest : .trilinear
        veil.frame = bounds
        CATransaction.commit()
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); place(); resized() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); place(); resized() }
    /// GNOME needs a moment for each size: only the last one counts.
    private func resized() {
        guard asked != nil else { return }
        later?.cancel()
        let w = DispatchWorkItem { [weak self] in guard let self else { return }; if window_.inLiveResize { resized() } else { ask() } }
        later = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
    }

    // MARK: Window

    func windowShouldClose(_ w: NSWindow) -> Bool { NSApp.terminate(nil); return false }
    func windowDidResignKey(_ n: Notification) { app.releaseKeys(); lostFocus() }
    /// GNOME has its own bar at the top of the screen: the Mac's must not slide over it.
    func window(_ w: NSWindow, willUseFullScreenPresentationOptions o: NSApplication.PresentationOptions) -> NSApplication.PresentationOptions { [.fullScreen, .hideMenuBar, .hideDock] }
    func windowDidEnterFullScreen(_ n: Notification) { hint(loc("⌃⌘F to leave full screen")) }

    private func hint(_ s: String) {
        let t = NSTextField(labelWithString: s), b = NSVisualEffectView()
        t.font = .systemFont(ofSize: 15, weight: .medium); t.sizeToFit()
        b.material = .hudWindow; b.state = .active; b.wantsLayer = true; b.layer?.cornerRadius = 14; b.layer?.masksToBounds = true; b.layer?.zPosition = 3
        b.frame = NSRect(x: ((bounds.width - t.frame.width) / 2 - 20).rounded(), y: 60, width: t.frame.width + 40, height: t.frame.height + 22); t.setFrameOrigin(NSPoint(x: 20, y: 11))
        b.addSubview(t); addSubview(b)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { NSAnimationContext.runAnimationGroup({ $0.duration = 0.5; b.animator().alphaValue = 0 }, completionHandler: { b.removeFromSuperview() }) }
    }

    /// The pointer leaves the desktop: the PC's goes to a corner, or its last picture would stay in the middle.
    override func mouseExited(with e: NSEvent) {
        super.mouseExited(with: e)
        if active, !pressed, frameSize_ != .zero { app.link.send("M", sid) { $0.put(Float(frameSize_.width - 1)); $0.put(Float(frameSize_.height * 0.5)) } }
    }
}
