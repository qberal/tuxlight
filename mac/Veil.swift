import AppKit

/// What a window says while the PC has nothing to show in it: its program is starting, or the connection was lost.
final class Veil: NSView {
    enum Look { case opening, away }   // instead of the picture; over the last one, which stays
    private let icon = NSImageView(), wheel = NSProgressIndicator(), label = NSTextField(labelWithString: ""), pill = NSVisualEffectView()
    private let button = NSButton(title: loc("Try Again"), target: nil, action: nil)
    private(set) var look = Look.opening
    var onRetry: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true; layer?.zPosition = 5; autoresizingMask = [.width, .height]
        icon.imageScaling = .scaleProportionallyUpOrDown
        wheel.style = .spinning; wheel.controlSize = .small; wheel.isIndeterminate = true
        label.font = .systemFont(ofSize: 13); label.textColor = .secondaryLabelColor; label.alignment = .center; label.lineBreakMode = .byTruncatingTail
        pill.material = .hudWindow; pill.state = .active; pill.wantsLayer = true; pill.layer?.masksToBounds = true
        button.bezelStyle = .rounded; button.target = self; button.action = #selector(retry); button.isHidden = true
        for v in [pill, icon, wheel, label, button] as [NSView] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func retry() { onRetry?() }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var mouseDownCanMoveWindow: Bool { look == .opening }
    /// The window under it stays in use, except for our own button.
    override func hitTest(_ p: NSPoint) -> NSView? { look == .away ? nil : super.hitTest(p) }

    func say(_ look: Look, _ text: String?, icon image: NSImage? = nil, retry: Bool = false) {
        self.look = look; label.stringValue = text ?? ""; label.isHidden = text == nil
        icon.image = image ?? icon.image; icon.isHidden = look == .away; pill.isHidden = look == .opening
        button.isHidden = !retry; wheel.isHidden = retry; retry ? wheel.stopAnimation(nil) : wheel.startAnimation(nil)
        needsLayout = true; updateLayer()
    }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = look == .opening ? NSColor.windowBackgroundColor.cgColor : nil } }
    override func layout() {
        super.layout()
        let t = label.isHidden ? .zero : label.fittingSize, w = min(t.width, max(bounds.width - 70, 40)), mid = (bounds.width / 2).rounded()
        if look == .away {
            let b = NSRect(x: (mid - (w + 50) / 2).rounded(), y: 46, width: (w + 50).rounded(), height: 32)
            pill.frame = b; pill.layer?.cornerRadius = 16
            wheel.frame = NSRect(x: b.minX + 13, y: b.minY + 8, width: 16, height: 16); label.frame = NSRect(x: b.minX + 36, y: b.minY + 8, width: w + 4, height: t.height)
        } else {
            let s = min(88, max(32, bounds.height / 4)), y = (bounds.height / 2 - s * 0.75).rounded()
            icon.frame = NSRect(x: mid - s / 2, y: y, width: s, height: s)
            label.frame = NSRect(x: mid - w / 2 - 2, y: y + s + 12, width: w + 4, height: t.height)
            wheel.frame = NSRect(x: mid - 8, y: y + s + (label.isHidden ? 14 : 38), width: 16, height: 16)
            button.sizeToFit(); button.setFrameOrigin(NSPoint(x: (mid - button.frame.width / 2).rounded(), y: y + s + 38))
        }
    }
    func leave() {
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.12; animator().alphaValue = 0 }, completionHandler: { [self] in wheel.stopAnimation(nil); removeFromSuperview() })
    }
}

/// The window of a program that has none yet: something answers the click in the Dock while the PC starts it.
final class Waiting: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let veil: Veil
    private(set) var open = true
    private let onClose: () -> Void

    init(frame: NSRect, title: String, retry: @escaping () -> Void, close: @escaping () -> Void) {
        window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        veil = Veil(frame: NSRect(origin: .zero, size: frame.size)); onClose = close
        super.init()
        window.titlebarAppearsTransparent = true; window.titleVisibility = .hidden; window.title = title; window.isReleasedWhenClosed = false
        window.setFrame(frame, display: false)
        let under = NSView(frame: veil.frame); under.wantsLayer = true; under.addSubview(veil); window.contentView = under   // as the content itself it would be above the traffic lights
        window.delegate = self; window.isExcludedFromWindowsMenu = true
        veil.onRetry = retry
    }
    func say(_ text: String?, retry: Bool = false) { veil.say(.opening, text, icon: NSApp.applicationIconImage, retry: retry) }
    func windowWillClose(_ n: Notification) { if open { open = false; onClose() } }
    func dismiss() { open = false; window.orderOut(nil); window.close() }
}
