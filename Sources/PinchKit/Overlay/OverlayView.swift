import AppKit

extension Modifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        var mods: Modifiers = []
        if flags.contains(.shift) { mods.insert(.shift) }
        if flags.contains(.command) { mods.insert(.command) }
        if flags.contains(.option) { mods.insert(.option) }
        if flags.contains(.control) { mods.insert(.control) }
        self = mods
    }
}

extension CursorKind {
    /// What the pointer looks like. The two diagonal resize cursors have no public
    /// `NSCursor`, so they come by their AppKit names, with the crosshair if those go.
    var cursor: NSCursor {
        switch self {
        case .crosshair: .crosshair
        case .arrow: .arrow
        case .pointingHand: .pointingHand
        case .move: .openHand
        case .text: .iBeam
        case .resizeLeftRight: .resizeLeftRight
        case .resizeUpDown: .resizeUpDown
        case .resizeNWSE: Self.private("_windowResizeNorthWestSouthEastCursor")
        case .resizeNESW: Self.private("_windowResizeNorthEastSouthWestCursor")
        }
    }

    private static func `private`(_ name: String) -> NSCursor {
        let selector = NSSelectorFromString(name)
        guard NSCursor.responds(to: selector),
              let cursor = NSCursor.perform(selector)?.takeUnretainedValue() as? NSCursor
        else { return .crosshair }
        return cursor
    }
}

/// One monitor's overlay content: shows the screen's layer tree, turns mouse and key
/// events into `Scene` input, and takes input-method text while a label is being typed.
@MainActor
final class OverlayView: NSView, @preconcurrency NSTextInputClient {
    private unowned let overlay: Overlay
    let index: Int
    let layers: OverlayLayers
    private var scale: CGFloat { layers.screen.scale }

    private var cursorKind = CursorKind.crosshair {
        didSet { if cursorKind != oldValue { window?.invalidateCursorRects(for: self) } }
    }
    /// Text the input method is composing. Only tracked so it can report having some:
    /// the label shows what is committed.
    private var composing = ""
    /// What the input method committed while handling the key being processed.
    private var committed: [String] = []

    init(overlay: Overlay, index: Int, screen: Screen) {
        self.overlay = overlay
        self.index = index
        layers = OverlayLayers(index: index, screen: screen)
        let size = layers.root.bounds.size
        super.init(frame: NSRect(origin: .zero, size: size))
        // A layer-hosting view: the layer tree is ours, though AppKit sets
        // `isGeometryFlipped` on it to match `isFlipped` (OverlayLayers expects that).
        layer = layers.root
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    required init?(coder: NSCoder) { fatalError("OverlayView is made in code") }

    // Top-left origin, like the scene's pixels.
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self))
    }

    // MARK: Cursor

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursorKind.cursor)
    }

    /// Shows `kind` over this screen.
    func setCursor(_ kind: CursorKind) { cursorKind = kind }

    // MARK: Mouse

    /// The event's position in this screen's pixels.
    private func pixel(_ event: NSEvent) -> Px {
        let point = convert(event.locationInWindow, from: nil)
        return Px(Int(point.x * scale), Int(point.y * scale))
    }

    override func mouseMoved(with event: NSEvent) { moved(event) }
    override func mouseDragged(with event: NSEvent) { moved(event) }
    override func rightMouseDragged(with event: NSEvent) { moved(event) }
    override func otherMouseDragged(with event: NSEvent) { moved(event) }

    private func moved(_ event: NSEvent) {
        let (index, p) = (index, pixel(event))
        overlay.input(event.modifierFlags, coalesce: true) { $0.onMove(index, p); return .continue }
    }

    override func mouseExited(with event: NSEvent) {
        let index = index
        overlay.input(event.modifierFlags) { $0.onLeave(index); return .continue }
    }

    override func mouseDown(with event: NSEvent) {
        let index = index
        overlay.input(event.modifierFlags) { $0.onPress(index) }
    }

    override func mouseUp(with event: NSEvent) {
        overlay.input(event.modifierFlags) { $0.onRelease() }
    }

    override func rightMouseDown(with event: NSEvent) {
        overlay.input(event.modifierFlags) { $0.onRightClick() }
    }

    override func scrollWheel(with event: NSEvent) {
        // A wheel reports lines; a trackpad pixels, 20 to a line.
        let lines = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 20 : event.deltaY
        overlay.input(event.modifierFlags) { $0.onScroll(lines); return .continue }
    }

    // MARK: Keys

    override func flagsChanged(with event: NSEvent) {
        overlay.input(event.modifierFlags) { _ in .continue }
    }

    /// A key as the scene takes it: the key, and the text it types (none for ⌘ chords,
    /// control characters and function keys).
    static func translate(
        keyCode: UInt16, characters: String?, ignoringModifiers: String?, flags: NSEvent.ModifierFlags
    ) -> (key: Key, text: String?) {
        let key: Key
        switch keyCode {
        case 53: key = .escape
        case 36, 76: key = .enter
        case 51: key = .backspace
        case 123: key = .arrow(.left)
        case 124: key = .arrow(.right)
        case 125: key = .arrow(.down)
        case 126: key = .arrow(.up)
        default:
            let base = ignoringModifiers ?? ""
            key = Self.isPrintable(base) ? .character(Key.latin(characters: base, keyCode: keyCode)) : .other
        }
        guard case .character = key, !flags.contains(.command),
              let characters, Self.isPrintable(characters)
        else { return (key, nil) }
        return (key, characters)
    }

    /// Whether `text` is typed text, not a control character or a function key's private-use code.
    private static func isPrintable(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy {
            $0.properties.generalCategory != .control && $0.properties.generalCategory != .privateUse
        }
    }

    override func keyDown(with event: NSEvent) {
        if overlay.isTyping, offersToInputMethod(event), let context = inputContext {
            committed = []
            let consumed = context.handleEvent(event)
            let typed = committed
            committed = []
            if consumed || !typed.isEmpty || hasMarkedText() {
                for text in typed {
                    // A plain key the input method just passed on is an ordinary key press.
                    if text == event.characters { forward(event) } else { overlay.commit(text) }
                }
                return
            }
        }
        forward(event)
    }

    private func forward(_ event: NSEvent) {
        let (key, text) = Self.translate(
            keyCode: event.keyCode, characters: event.characters,
            ignoringModifiers: event.charactersIgnoringModifiers, flags: event.modifierFlags)
        let repeating = event.isARepeat
        overlay.input(event.modifierFlags) { $0.onKey(key, text: text, repeat: repeating) }
    }

    /// Keys that may compose text: everything while composing, else typed characters.
    private func offersToInputMethod(_ event: NSEvent) -> Bool {
        if hasMarkedText() { return true }
        let (key, text) = Self.translate(
            keyCode: event.keyCode, characters: event.characters,
            ignoringModifiers: event.charactersIgnoringModifiers, flags: event.modifierFlags)
        return text != nil && !event.modifierFlags.contains(.control) && key != .other
    }

    // MARK: Input method

    /// Input methods are on only while a label is being typed.
    override var inputContext: NSTextInputContext? {
        overlay.isTyping ? super.inputContext : nil
    }

    /// Called when typing ends or moves, so a half-composed word doesn't carry over.
    func resetInputMethod() {
        composing = ""
        super.inputContext?.discardMarkedText()
        super.inputContext?.invalidateCharacterCoordinates()
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        composing = ""
        let text = Self.string(from: string)
        // While a key is handled `keyDown` decides what the text is; otherwise (a
        // dictation, the emoji picker) it is typed as it comes.
        if NSApp.currentEvent?.type == .keyDown {
            committed.append(text)
        } else {
            overlay.commit(text)
        }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        composing = Self.string(from: string)
    }

    func unmarkText() { composing = "" }
    func hasMarkedText() -> Bool { !composing.isEmpty }
    func markedRange() -> NSRange {
        composing.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: composing.utf16.count)
    }
    func selectedRange() -> NSRange { NSRange(location: composing.utf16.count, length: 0) }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { 0 }

    /// Where the candidate window opens: at the start of the text being typed.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let typing = overlay.typing, typing.screen == index else { return .zero }
        let local = NSRect(
            x: CGFloat(typing.at.x) / scale, y: CGFloat(typing.at.y) / scale, width: 1, height: 20)
        return window?.convertToScreen(convert(local, to: nil)) ?? .zero
    }

    /// Editing commands (Return, arrows) reach the scene as keys, not through here.
    override func doCommand(by selector: Selector) {}

    private static func string(from value: Any) -> String {
        (value as? NSAttributedString)?.string ?? (value as? String) ?? ""
    }
}
