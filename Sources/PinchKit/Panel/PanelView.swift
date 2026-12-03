import AppKit

/// What a painted window shows: its shapes, where its buttons landed, and its size.
struct Painting<Target: Equatable> {
    var shapes: [Onboarding.Shape]
    var buttons: [(frame: IRect, target: Target)]
    /// In points.
    var size: CGSize
}

/// A window's contents drawn from a list of shapes (see `Onboarding.Layers`), with
/// buttons that light up under the pointer and act on release. The setup and
/// Settings windows are both one of these; each says what to paint and what its
/// keys do.
///
/// Painted when something changes (the owner calls `render`, or the pointer moves
/// onto or off a button), never on a timer. When the painting's size changes the
/// window resizes around it, keeping its top edge where it was.
@MainActor
final class PanelView<Target: Equatable>: NSView {
    /// What to draw at `scale` pixels per point, with `hover` (in pixels) when a button should light up.
    var paint: (_ scale: CGFloat, _ hover: Px?) -> Painting<Target>
    /// A button was clicked.
    var onTarget: (Target) -> Void = { _ in }
    /// A click that landed on no button.
    var onMiss: () -> Void = {}
    /// A key press, repeats left out. True when it was used.
    var onKey: (NSEvent) -> Bool = { _ in false }
    /// A key press with ⌘ (or another key equivalent). True when it was used.
    var onKeyEquivalent: (NSEvent) -> Bool = { _ in false }
    /// The modifier keys changed.
    var onFlags: (NSEvent) -> Void = { _ in }

    private var buttons: [(frame: IRect, target: Target)] = []
    private var cursor: Px?
    /// The button the mouse went down on; it acts on release if the pointer is still over it.
    private var armed: Target?

    init(size: CGSize, paint: @escaping (_ scale: CGFloat, _ hover: Px?) -> Painting<Target>) {
        self.paint = paint
        super.init(frame: NSRect(origin: .zero, size: size))
        wantsLayer = true
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self))
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Painting

    private var scale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    func render() {
        let scale = scale
        let painting = paint(scale, Onboarding.litCursor(buttons, cursor: cursor, armed: armed))
        let changed = painting.buttons.map(\.frame) != buttons.map(\.frame)
        buttons = painting.buttons
        if painting.size != bounds.size { resize(to: painting.size) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.sublayers = [Onboarding.Layers.make(painting.shapes, size: painting.size, scale: scale)]
        CATransaction.commit()
        if changed { window?.invalidateCursorRects(for: self) }
    }

    /// Grows or shrinks the window to fit `size`, pinned at its top edge.
    private func resize(to size: CGSize) {
        guard let window else { return setFrameSize(size) }
        var frame = window.frame
        let fitted = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        frame.origin.y += frame.height - fitted.height
        frame.size = fitted.size
        window.setFrame(frame, display: true)
    }

    /// Paints on joining a window, never on leaving one: a closed window can be freed
    /// after its owner, and the owner's `paint` captures it unowned.
    override func viewDidMoveToWindow() { if window != nil { render() } }
    override func viewDidChangeBackingProperties() { render() }

    // MARK: Pointer

    /// The pointer in pixels from the top-left, as the layout has it.
    private func pixel(_ event: NSEvent) -> Px {
        let point = convert(event.locationInWindow, from: nil)
        return Px(Int(point.x * scale), Int((bounds.height - point.y) * scale))
    }

    override func resetCursorRects() {
        let scale = scale
        for (frame, _) in buttons {
            addCursorRect(
                NSRect(x: CGFloat(frame.x) / scale, y: bounds.height - CGFloat(frame.bottom) / scale,
                       width: CGFloat(frame.w) / scale, height: CGFloat(frame.h) / scale),
                cursor: .pointingHand)
        }
    }

    /// Repaints only when the pointer moved onto or off a button.
    private func track(_ event: NSEvent) {
        let p = pixel(event)
        let moved = Onboarding.buttonAt(buttons, p) != Onboarding.buttonAt(buttons, cursor)
        cursor = p
        if moved { render() }
    }

    override func mouseMoved(with event: NSEvent) { track(event) }
    override func mouseDragged(with event: NSEvent) { track(event) }

    override func mouseExited(with event: NSEvent) {
        cursor = nil
        render()
    }

    override func mouseDown(with event: NSEvent) {
        cursor = pixel(event)
        armed = Onboarding.buttonAt(buttons, cursor)
        render()
    }

    override func mouseUp(with event: NSEvent) {
        cursor = pixel(event)
        let wasArmed = armed != nil
        let target = Onboarding.releasedOn(buttons, cursor: cursor, armed: armed)
        armed = nil
        if let target {
            onTarget(target)
        } else if !wasArmed {
            onMiss()
        }
        render()
    }

    // MARK: Keys

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        onKeyEquivalent(event)
    }

    override func keyDown(with event: NSEvent) {
        // Held keys repeat; act once per press.
        if event.isARepeat { return }
        if !onKey(event) { super.keyDown(with: event) }
    }

    override func flagsChanged(with event: NSEvent) {
        onFlags(event)
    }
}

extension NSWindow {
    /// Horizontally centred on the primary screen, a little above its middle.
    func placeAboveCentre() {
        guard let screen = NSScreen.screens.first else { return center() }
        let frame = screen.frame
        let size = self.frame.size
        let top = frame.maxY - (frame.height - size.height) / 2.5
        setFrameTopLeftPoint(NSPoint(x: frame.minX + (frame.width - size.width) / 2, y: top))
    }
}

extension CGColor {
    var nsColor: NSColor { NSColor(cgColor: self) ?? .black }
}
