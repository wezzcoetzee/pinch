import AppKit
import Carbon.HIToolbox

/// The Set Up Pinch window. It shows one step at a time and reports what the user
/// picks; the app does the work behind each `Onboarding.Choice` and calls `update`
/// with the new status. Closing the window, with Esc, ⌘W or the close button, and
/// finishing setup close it here before the choice is reported, so the app only
/// has to let go of it.
///
/// Painted when something changes (a step, the status, the pointer moving onto or
/// off a button), never on a timer.
@MainActor
public final class SetupWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let view: SetupView
    private let onChoice: (Onboarding.Choice) -> Void
    private var closed = false

    /// Opens setup at `step` with `status`, in front. Progress is saved only on
    /// moving between steps, so opening setup on demand never undoes a finished one.
    public init(
        step: Onboarding.Step, status: Onboarding.Status, onChoice: @escaping (Onboarding.Choice) -> Void
    ) {
        self.onChoice = onChoice
        view = SetupView(Onboarding.Session(step: step, status: status))
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Onboarding.width, height: Onboarding.height),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init()

        window.title = "Set Up Pinch"
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Theme.panel.nsColor
        window.contentView = view
        window.delegate = self
        window.makeFirstResponder(view)
        view.onChoice = { [weak self] in self?.deliver($0) }
        place()
        show()
    }

    /// Brings the window forward, optionally jumping to `step`.
    public func show(step: Onboarding.Step? = nil) {
        guard !closed else { return }
        if let step { view.go(step) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// Shows what the app now knows.
    public func update(_ status: Onboarding.Status) {
        view.update(status)
    }

    public var step: Onboarding.Step { view.session.step }

    /// Closes the window without reporting a choice.
    public func close() {
        guard !closed else { return }
        closed = true
        window.delegate = nil
        window.close()
    }

    // MARK: NSWindowDelegate

    public func windowWillClose(_ notification: Notification) {
        guard !closed else { return }
        closed = true
        onChoice(.close)
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        onChoice(.refresh)
    }

    // MARK: Private

    private func deliver(_ choice: Onboarding.Choice) {
        if choice == .close || choice == .finish { close() }
        onChoice(choice)
    }

    /// Horizontally centred on the primary screen, a little above its middle.
    private func place() {
        guard let screen = NSScreen.screens.first else { return window.center() }
        let frame = screen.frame
        let top = frame.maxY - (frame.height - Onboarding.height) / 2.5
        window.setFrameTopLeftPoint(NSPoint(x: frame.minX + (frame.width - Onboarding.width) / 2, y: top))
    }
}

private extension CGColor {
    var nsColor: NSColor { NSColor(cgColor: self) ?? .black }
}

// MARK: - The view

/// Paints the current step and turns the pointer and keys into buttons.
@MainActor
private final class SetupView: NSView {
    private(set) var session: Onboarding.Session
    var onChoice: (Onboarding.Choice) -> Void = { _ in }

    private var buttons: [Onboarding.Placed] = []
    private var cursor: Px?
    /// The button the mouse went down on; it acts on release if the pointer is still over it.
    private var armed: Onboarding.Target?

    init(_ session: Onboarding.Session) {
        self.session = session
        super.init(frame: NSRect(x: 0, y: 0, width: Onboarding.width, height: Onboarding.height))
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

    private func render() {
        let scale = scale
        let layout = Onboarding.Layout.make(
            session.step, session.page, scale: scale,
            hover: Onboarding.litCursor(buttons, cursor: cursor, armed: armed))
        let changed = layout.buttons.map(\.frame) != buttons.map(\.frame)
        buttons = layout.buttons
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.sublayers = [Onboarding.Layers.make(layout, scale: scale)]
        CATransaction.commit()
        if changed { window?.invalidateCursorRects(for: self) }
    }

    override func viewDidMoveToWindow() { render() }
    override func viewDidChangeBackingProperties() { render() }

    func go(_ step: Onboarding.Step) {
        session.go(step)
        render()
    }

    func update(_ status: Onboarding.Status) {
        session.status = status
        render()
    }

    private func activate(_ target: Onboarding.Target) {
        let choice = session.activate(target)
        render()
        if let choice { onChoice(choice) }
    }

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
        let target = Onboarding.releasedOn(buttons, cursor: cursor, armed: armed)
        armed = nil
        if let target { activate(target) } else { render() }
    }

    // MARK: Keys

    private func key(for event: NSEvent) -> Onboarding.Key? {
        switch Int(event.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter: .enter
        case kVK_LeftArrow: .left
        case kVK_RightArrow: .right
        case kVK_Escape: .escape
        // By position, so ⌘W works on other keyboard layouts too.
        case kVK_ANSI_W: .character("w")
        default: nil
        }
    }

    /// Acts on a key; false when it means nothing here.
    private func handle(_ event: NSEvent) -> Bool {
        guard let key = key(for: event) else { return false }
        let command = event.modifierFlags.contains(.command)
        guard let target = Onboarding.keyTarget(session.step, session.page, key: key, command: command) else {
            // Return and the arrows are still ours when a step has no action for them.
            return key != .character("w")
        }
        activate(target)
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        event.modifierFlags.contains(.command) && event.keyCode == UInt16(kVK_ANSI_W) && handle(event)
    }

    override func keyDown(with event: NSEvent) {
        // Held keys repeat; act once per press.
        if event.isARepeat { return }
        if !handle(event) { super.keyDown(with: event) }
    }
}
