import AppKit
import Carbon.HIToolbox

/// The Set Up Pinch window. It shows one step at a time and reports what the user
/// picks; the app does the work behind each `Onboarding.Choice` and calls `update`
/// with the new status. Closing the window, with Esc, ⌘W or the close button, and
/// finishing setup close it here before the choice is reported, so the app only
/// has to let go of it.
@MainActor
public final class SetupWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let view: PanelView<Onboarding.Target>
    private let onChoice: (Onboarding.Choice) -> Void
    private var closed = false
    private var session: Onboarding.Session

    /// Opens setup at `step` with `status`, in front. Progress is saved only on
    /// moving between steps, so opening setup on demand never undoes a finished one.
    public init(
        step: Onboarding.Step, status: Onboarding.Status, onChoice: @escaping (Onboarding.Choice) -> Void
    ) {
        self.onChoice = onChoice
        let session = Onboarding.Session(step: step, status: status)
        self.session = session
        let size = CGSize(width: Onboarding.width, height: Onboarding.height)
        view = PanelView(size: size) { _, _ in Painting(shapes: [], buttons: [], size: size) }
        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init()

        view.paint = { [unowned self] scale, hover in
            let layout = Onboarding.Layout.make(self.session.step, self.session.page, scale: scale, hover: hover)
            return Painting(shapes: layout.shapes, buttons: layout.buttons, size: size)
        }
        view.onTarget = { [unowned self] in activate($0) }
        view.onKey = { [unowned self] in handle($0) }
        view.onKeyEquivalent = { [unowned self] event in
            event.modifierFlags.contains(.command) && event.keyCode == UInt16(kVK_ANSI_W) && handle(event)
        }

        window.title = "Set Up Pinch"
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Theme.panel.nsColor
        window.contentView = view
        window.delegate = self
        window.makeFirstResponder(view)
        window.placeAboveCentre()
        show()
    }

    /// Brings the window forward, optionally jumping to `step`.
    public func show(step: Onboarding.Step? = nil) {
        guard !closed else { return }
        if let step {
            session.go(step)
            view.render()
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// Shows what the app now knows.
    public func update(_ status: Onboarding.Status) {
        session.status = status
        view.render()
    }

    public var step: Onboarding.Step { session.step }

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

    private func activate(_ target: Onboarding.Target) {
        let choice = session.activate(target)
        view.render()
        if let choice { deliver(choice) }
    }

    private func deliver(_ choice: Onboarding.Choice) {
        if choice == .close || choice == .finish { close() }
        onChoice(choice)
    }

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
}
