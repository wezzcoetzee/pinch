import AppKit

/// A borderless window that can take the keyboard, and may cover the menu bar.
private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    // AppKit would otherwise push a window that reaches over the menu bar back below it.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Why the capture could not open, in words for the HUD.
struct OverlayFailure: Error, LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// The capture overlay: a window per monitor showing the frozen screen, with a `Scene`
/// deciding what is on it. Input reaches the scene
/// through the views; whatever ends the capture goes to `onFinish`, which closes the
/// overlay (see `AppController`).
@MainActor
final class Overlay: NSObject, NSWindowDelegate {
    /// Said when the capture is dropped because another app took the keyboard with markup drawn.
    static let focusLost = "Capture closed: another app took focus"

    private let scene: Scene
    private var windows: [OverlayPanel] = []
    private var views: [OverlayView] = []
    private let onFinish: (Outcome) -> Void
    private var closed = false
    /// Where the input method was last told the text starts, to notice when it changes.
    private var typed: ScreenPoint?
    /// Whether a coalesced paint is already queued for this runloop turn.
    private var flushScheduled = false

    /// Freezes `shots` into one window each, and shows them. `frames` are the windows
    /// the pointer can snap to, in global points.
    init(
        shots: [Shot], frames: [Frame], cursor: CGPoint?, lastArea: Frame?, onFinish: @escaping (Outcome) -> Void
    ) throws {
        guard !shots.isEmpty else {
            throw OverlayFailure(message: "nothing was captured; check the Screen Recording permission")
        }
        let screens = try shots.map { shot in
            guard let screen = Screen(shot: shot, frames: frames, visible: Capture.visibleFrame(of: shot.monitor)) else {
                throw OverlayFailure(message: "empty capture")
            }
            return screen
        }
        scene = Scene(screens: screens, cursor: cursor, lastArea: lastArea)
        scene.mods = Modifiers(NSEvent.modifierFlags)
        self.onFinish = onFinish
        super.init()

        let primaryHeight = NSScreen.screens.first?.frame.height ?? shots.map(\.monitor.maxY).max() ?? 0
        for (index, shot) in shots.enumerated() {
            let view = OverlayView(overlay: self, index: index, screen: screens[index])
            let panel = Self.makePanel(frame: Self.appKitFrame(of: shot.monitor, primaryHeight: primaryHeight))
            panel.contentView = view
            views.append(view)
            windows.append(panel)
        }
        // Paint before showing so the freeze is seamless.
        views.forEach { $0.layers.update(scene) }
        syncCursor()
        CATransaction.flush()

        NSApp.activate(ignoringOtherApps: true)
        windows.forEach { $0.orderFrontRegardless() }
        let focused = scene.cursor?.screen ?? 0
        windows[focused].makeKeyAndOrderFront(nil)
        windows[focused].makeFirstResponder(views[focused])
        // Last, so a resize or scale event during the setup above can't finish a capture
        // that `AppController` has not yet been handed.
        windows.forEach { $0.delegate = self }
    }

    /// A monitor's frame in AppKit's global space (points, origin at the primary
    /// screen's bottom-left, y up) from the capture's (origin at its top-left, y down).
    static func appKitFrame(of monitor: Frame, primaryHeight: CGFloat) -> NSRect {
        NSRect(x: monitor.minX, y: primaryHeight - monitor.maxY, width: monitor.width, height: monitor.height)
    }

    private static func makePanel(frame: NSRect) -> OverlayPanel {
        let panel = OverlayPanel(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.setFrame(frame, display: false)
        // Above the menu bar and Dock, one below the HUD so a message about a screen
        // the capture failed to cover can't hide behind it.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.isOpaque = true
        panel.backgroundColor = .black
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.animationBehavior = .none
        panel.acceptsMouseMovedEvents = true
        return panel
    }

    // MARK: What the app asks

    /// The selection in global points.
    var area: Frame? { scene.area }
    /// Whether annotations are drawn or text is being typed.
    var hasMarkup: Bool { scene.hasMarkup }

    /// What Esc does: finishes text, leaves the tool, then warns before discarding
    /// markup, and finally cancels. The capture shortcut pressed during a capture does this.
    func stepBack() -> Outcome { act { $0.stepBack() } }

    /// Pins the selection, or the colour under the cursor when nothing is selected.
    func pin() -> Outcome { act { $0.pin() } }

    /// Selects the whole screen under the cursor.
    func selectScreen() { _ = act { $0.selectScreen(); return .continue } }

    /// Takes the windows down. The scene's pictures go with them.
    func close() {
        guard !closed else { return }
        closed = true
        for window in windows {
            window.delegate = nil
            window.orderOut(nil)
            window.contentView = nil
        }
        windows = []
        views = []
    }

    private func act(_ body: (Scene) -> Outcome) -> Outcome {
        guard !closed else { return .continue }
        let outcome = body(scene)
        flush()
        return outcome
    }

    // MARK: What the views report

    var isTyping: Bool { scene.typing != nil }
    var typing: ScreenPoint? { scene.typing }

    /// Runs one input event through the scene, repaints what it changed and passes on
    /// what ends the capture. Pointer moves coalesce to one paint per runloop turn so
    /// high-polling mice don't redraw redundantly before WindowServer composites.
    func input(_ flags: NSEvent.ModifierFlags, coalesce: Bool = false, _ body: (Scene) -> Outcome) {
        guard !closed else { return }
        scene.mods = Modifiers(flags)
        let outcome = body(scene)
        if case .continue = outcome {
            if coalesce { scheduleFlush() } else { flush() }
        } else {
            onFinish(outcome)
        }
    }

    /// Text an input method committed.
    func commit(_ text: String) {
        guard !closed else { return }
        scene.onCommit(text)
        flush()
    }

    private func deliver(_ outcome: Outcome) {
        if case .continue = outcome { flush() } else { onFinish(outcome) }
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.closed else { return }
            self.flushScheduled = false
            self.flush()
        }
    }

    /// Repaints the screens the scene changed, and keeps the pointer and the input
    /// method in step with it.
    private func flush() {
        flushScheduled = false
        for index in scene.takeDirty() { views[index].layers.update(scene) }
        syncCursor()
        if scene.typing != typed {
            typed = scene.typing
            views.forEach { $0.resetInputMethod() }
        }
    }

    /// A key or a click can change what is under a still pointer.
    private func syncCursor() {
        guard let cursor = scene.cursor else { return }
        views[cursor.screen].setCursor(scene.cursorIcon(screen: cursor.screen, at: cursor.at))
    }

    // MARK: Windows

    private func index(of notification: Notification) -> Int? {
        windows.firstIndex { $0 === notification.object as? NSWindow }
    }

    /// Clicking away, ⌘Tab or a Space switch leaves the overlay unreachable, so it
    /// cancels like Esc. A focus move to another of our own windows is not that.
    func windowDidResignKey(_ notification: Notification) {
        Task { [weak self] in
            guard let self, !closed, !windows.contains(where: \.isKeyWindow) else { return }
            deliver(hasMarkup ? .closed(Self.focusLost) : .cancel)
        }
    }

    // The frozen picture is sized for the display as it was. macOS also reports the
    // scale a window starts at, which is no change.
    func windowDidChangeBackingProperties(_ notification: Notification) {
        guard !closed, let index = index(of: notification) else { return }
        if Scene.scaleDiffers(reported: windows[index].backingScaleFactor, captured: scene.screens[index].scale) {
            deliver(.closed(Scene.displayChanged))
        }
    }

    func windowDidResize(_ notification: Notification) {
        guard !closed, let index = index(of: notification) else { return }
        let window = windows[index]
        let (w, h) = (window.frame.width * window.backingScaleFactor, window.frame.height * window.backingScaleFactor)
        if scene.sizeDiffers(screen: index, width: Int(w), height: Int(h)) {
            deliver(.closed(Scene.displayChanged))
        }
    }
}
