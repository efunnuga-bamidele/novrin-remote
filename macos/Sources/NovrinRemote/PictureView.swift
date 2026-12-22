import AppKit
import RemoteCore
import SwiftUI

struct PictureArea: NSViewRepresentable {
    let model: SessionModel
    let isFitted, isGrey, isLive: Bool
    func makeNSView(context: Context) -> PictureScroll { PictureScroll(model) }
    func updateNSView(_ v: PictureScroll, context: Context) { v.isFitted = isFitted; v.sheet.isGrey = isGrey }
}

/// Holds the picture, and scrolls it in its real size.
final class PictureScroll: NSScrollView {
    let sheet: PictureView
    var isFitted = true { didSet { if isFitted != oldValue { arrange() } } }
    init(_ model: SessionModel) {
        sheet = PictureView(model)
        super.init(frame: .zero)
        (drawsBackground, scrollerStyle, autohidesScrollers, documentView) = (false, .legacy, false, sheet)
        (horizontalScrollElasticity, verticalScrollElasticity) = (.none, .none)
        sheet.resized = { [weak self] in self?.arrange() }
    }
    required init?(coder: NSCoder) { nil }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); arrange() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); arrange() }
    func arrange() {
        let p = Placement(pixels: sheet.pixels, room: bounds.size, density: Double(window?.backingScaleFactor ?? 2), isFitted: isFitted, bar: NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy))
        (hasHorizontalScroller, hasVerticalScroller) = (p.bars.below, p.bars.side)
        sheet.setFrameSize(p.sheet)
        sheet.placement = p
    }
}

/// The picture of the other screen. While it has the focus, mouse and keys go there and nowhere else.
final class PictureView: NSView {
    private let model: SessionModel, image = CALayer()
    private var shot: CGImage?, pressed: Set<MouseButton> = [], monitor: Any?
    var resized: () -> Void = {}
    var pixels: CGSize { shot.map { CGSize(width: $0.width, height: $0.height) } ?? .zero }
    var placement = Placement(pixels: .zero, room: .zero, density: 1, isFitted: true, bar: 0) { didSet { calmly { image.frame = placement.picture } } }
    /// The line is gone: the last picture stays, without its colours.
    var isGrey = false { didSet { if isGrey != oldValue { draw() } } }

    init(_ model: SessionModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(image)
        model.view = self
        if let i = model.picture { show(i) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseMoved, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("The screen of \(model.name)")
    }
    required init?(coder: NSCoder) { nil }

    // MARK: the picture

    func show(_ i: CGImage) {
        let isOther = shot?.width != i.width || shot?.height != i.height
        shot = i
        if isOther { resized() }
        draw()
    }
    /// Returns when the last picture was handed to the screen.
    func shown() async {
        await withCheckedContinuation { c in
            CATransaction.begin()
            CATransaction.setCompletionBlock { c.resume() }
            CATransaction.commit()
        }
    }
    private func draw() { calmly { image.contents = isGrey ? shot.flatMap(Self.grey) : shot; image.opacity = isGrey ? 0.45 : 1 } }
    private func calmly(_ change: () -> Void) { CATransaction.begin(); CATransaction.setDisableActions(true); change(); CATransaction.commit() }
    private static func grey(_ i: CGImage) -> CGImage? {
        let c = CGContext(data: nil, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        c?.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
        return c?.makeImage()
    }

    // MARK: the focus

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { model.mayAct }
    override func becomeFirstResponder() -> Bool { model.hasFocus = true; return true }
    override func resignFirstResponder() -> Bool { pressed = []; model.hasFocus = false; return true }
    override func viewWillMove(toWindow new: NSWindow?) {
        super.viewWillMove(toWindow: new)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        NotificationCenter.default.removeObserver(self)
        guard new != nil else { return model.hasFocus = false }
        // Before the menus and the buttons of the window; and only here a key that comes up while Command is down is heard of
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] e in MainActor.assumeIsolated { self?.take(e) == true } ? nil : e }
        // An open menu hears the keys alone, also when they come up
        NotificationCenter.default.addObserver(self, selector: #selector(menuOpened), name: NSMenu.didBeginTrackingNotification, object: nil)
    }
    @objc private func menuOpened() { model.letGo() }

    // MARK: keys

    /// Whether the key went to the other computer.
    func take(_ e: NSEvent) -> Bool {
        guard model.isLive, e.window === window else { return false }
        let isISO = e.cgEvent.map { KeyNames.isISO(keyboardType: $0.getIntegerValueField(.keyboardEventKeyboardType)) } ?? false
        switch e.type {
        case .flagsChanged:
            if e.modifierFlags.isSuperset(of: [.control, .option, .command]) { model.leave(); return true }
            if e.keyCode == 57 { model.press(SpecialKey("", "CapsLock")) } else if let name = KeyNames.name(e.keyCode, isISO: isISO), let down = KeyNames.isDown(e.keyCode, flags: e.modifierFlags.rawValue) { model.act(.key(name, down: down)) }
        case .keyDown, .keyUp: if let name = KeyNames.name(e.keyCode, isISO: isISO) { model.act(.key(name, down: e.type == .keyDown)) }
        default: return false
        }
        return true
    }

    // MARK: the mouse

    private func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
    private func press(_ b: MouseButton, _ e: NSEvent) {
        // The click that takes the focus does nothing there
        guard window?.firstResponder === self else { window?.makeFirstResponder(self); return }
        guard model.isLive, let p = placement.place(point(e)) else { return }
        pressed.insert(b)
        model.act(.button(b, down: true, x: p.x, y: p.y, clicks: min(max(e.clickCount, 1), 3)))
    }
    private func lift(_ b: MouseButton, _ e: NSEvent) {
        guard pressed.remove(b) != nil else { return }
        let p = placement.nearest(point(e))
        model.session.send(.button(b, down: false, x: p.x, y: p.y, clicks: min(max(e.clickCount, 1), 3)))
    }
    private func move(_ e: NSEvent) {
        guard model.isLive, let p = pressed.isEmpty ? placement.place(point(e)) : placement.nearest(point(e)) else { return }
        model.act(.move(x: p.x, y: p.y))
    }
    override func mouseDown(with e: NSEvent) { press(.left, e) }
    override func mouseUp(with e: NSEvent) { lift(.left, e) }
    override func rightMouseDown(with e: NSEvent) { press(.right, e) }
    override func rightMouseUp(with e: NSEvent) { lift(.right, e) }
    override func otherMouseDown(with e: NSEvent) { if e.buttonNumber == 2 { press(.middle, e) } }
    override func otherMouseUp(with e: NSEvent) { if e.buttonNumber == 2 { lift(.middle, e) } }
    override func mouseMoved(with e: NSEvent) { move(e) }
    override func mouseDragged(with e: NSEvent) { move(e) }
    override func rightMouseDragged(with e: NSEvent) { move(e) }
    override func otherMouseDragged(with e: NSEvent) { move(e) }
    override func menu(for event: NSEvent) -> NSMenu? { nil }
    /// Without the focus it moves the picture here.
    override func scrollWheel(with e: NSEvent) {
        guard model.isLive else { return super.scrollWheel(with: e) }
        // A trackpad counts in points: about ten make a line
        let by = e.hasPreciseScrollingDeltas ? 0.1 : 1
        if e.scrollingDeltaX != 0 || e.scrollingDeltaY != 0 { model.act(.scroll(dx: e.scrollingDeltaX * by, dy: e.scrollingDeltaY * by)) }
    }
}
