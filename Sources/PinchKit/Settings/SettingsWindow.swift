import AppKit
import Carbon.HIToolbox

/// The Settings window. It reports what the user picks as `Settings.Choice`s; the
/// app does the work and calls `update` with the new status. Closing it, with Esc,
/// ⌘W or the close button, reports `close` after stopping any recording, so the
/// app only has to let go of it.
@MainActor
public final class SettingsWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let view: PanelView<Settings.Target>
    private let onChoice: (Settings.Choice) -> Void
    private var session: Settings.Session
    private var closed = false

    public init(status: Settings.Status, onChoice: @escaping (Settings.Choice) -> Void) {
        self.onChoice = onChoice
        session = Settings.Session(status: status)
        let size = Settings.Layout.make(session, scale: 1, hover: nil).size
        view = PanelView(size: size) { _, _ in Painting(shapes: [], buttons: [], size: size) }
        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init()

        view.paint = { [unowned self] scale, hover in
            let layout = Settings.Layout.make(session, scale: scale, hover: hover)
            return Painting(shapes: layout.shapes, buttons: layout.buttons, size: layout.size)
        }
        view.onTarget = { [unowned self] in deliver(session.activate($0)) }
        view.onMiss = { [unowned self] in deliver(session.stop()) }
        view.onKey = { [unowned self] in key($0) }
        view.onKeyEquivalent = { [unowned self] in keyEquivalent($0) }
        view.onFlags = { [unowned self] event in
            guard session.recording != nil else { return }
            session.held = Self.modifiers(event)
            view.render()
        }

        // The header says Settings, so the title bar stays empty; the title still names
        // the window in Mission Control and the Window menu.
        window.title = "Pinch Settings"
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Theme.panel.nsColor
        window.contentView = view
        window.delegate = self
        window.makeFirstResponder(view)
        window.placeAboveCentre()
        show()
    }

    /// Brings the window forward.
    public func show() {
        guard !closed else { return }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// Shows what the app now knows.
    public func update(_ status: Settings.Status) {
        session.status = status
        view.render()
    }

    // MARK: NSWindowDelegate

    public func windowWillClose(_ notification: Notification) {
        guard !closed else { return }
        closed = true
        deliver(session.stop() + [.close])
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        onChoice(.refresh)
    }

    /// Recording only lasts while the window has the keys; otherwise Pinch's
    /// shortcuts would stay off.
    public func windowDidResignKey(_ notification: Notification) {
        deliver(session.stop())
    }

    // MARK: Private

    private func deliver(_ choices: [Settings.Choice]) {
        guard !choices.isEmpty else { return }
        view.render()
        for choice in choices {
            if choice == .close, !closed {
                closed = true
                window.delegate = nil
                window.close()
            }
            onChoice(choice)
        }
    }

    private static func modifiers(_ event: NSEvent) -> Shortcut.Modifiers {
        let flags = event.modifierFlags
        var modifiers: Shortcut.Modifiers = []
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.command) }
        return modifiers
    }

    /// While recording every key is the shortcut; otherwise Esc closes.
    private func key(_ event: NSEvent) -> Bool {
        if session.recording != nil {
            let recorded = Settings.recorded(keyCode: UInt32(event.keyCode), modifiers: Self.modifiers(event))
            deliver(session.press(recorded))
            view.render()
            return true
        }
        guard Int(event.keyCode) == kVK_Escape else { return false }
        deliver([.close])
        return true
    }

    /// ⌘ keys reach here before `keyDown`: while recording they are the shortcut,
    /// otherwise ⌘W closes.
    private func keyEquivalent(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        if session.recording != nil {
            if !event.isARepeat { _ = key(event) }
            return true
        }
        // By position, so ⌘W works on other keyboard layouts too.
        guard event.modifierFlags.contains(.command), Int(event.keyCode) == kVK_ANSI_W else { return false }
        deliver([.close])
        return true
    }
}
