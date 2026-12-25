import AppKit
import QuartzCore

/// The pin's look as a layer tree, from the bottom: the picture (scaled by Core Animation,
/// so zooming never re-renders it), up to three edge rings, the lock badge and the readout
/// chip. The window and the headless previews draw through the same code.
@MainActor
final class PinLayers {
    /// The readout chip's text and its shorter form for narrow pins.
    struct Texts: Equatable {
        var full: String
        var short: String
    }

    /// What a pin shows besides its picture.
    struct Look: Equatable {
        var isCard = false
        var locked = false
        var focused = false
        /// Whether a locked pin shows its badge (the pointer is over it, or it was just toggled).
        var badge = false
        /// A chip along the bottom; skipped when neither text fits.
        var readout: Texts?
    }

    static let locked = Theme.rgb(255, 159, 10)
    /// Gap between the readout chip and the pin's edge, in points.
    static let chipMargin: CGFloat = 8
    /// The lock badge's size, in points.
    static let badgeSize: CGFloat = 20
    static let badgeRadius: CGFloat = 6
    static let badgeMargin: CGFloat = 6
    /// Pins smaller than this, in points, skip the badge: the edge colour still says they are locked.
    static let badgeMin = CGSize(width: 60, height: 36)
    /// How much of black the unfocused edge's outer line takes from the image.
    static let outerLine: CGFloat = 64.0 / 255

    let root = CALayer()
    private let picture = CALayer()
    /// Ring `i` is drawn `i` hairlines in from the window's edge.
    private let rings = (0..<3).map { _ in CALayer() }
    private let badge = CALayer()
    private let chip = CALayer()

    private var badgeScale: CGFloat?
    private var chipKey: (text: String, scale: CGFloat)?

    init() {
        root.anchorPoint = .zero
        root.position = .zero
        for layer in [picture] + rings + [badge, chip] {
            layer.anchorPoint = .zero
            layer.magnificationFilter = .linear
            root.addSublayer(layer)
        }
        // Zooming out averages pixels instead of dropping them.
        picture.minificationFilter = .trilinear
        picture.contentsGravity = .resize
        for ring in rings {
            ring.isHidden = true
        }
        // The small bitmaps are 1:1 with the backing pixels.
        for layer in [badge, chip] {
            layer.magnificationFilter = .nearest
            layer.minificationFilter = .nearest
            layer.isHidden = true
        }
    }

    func setImage(_ image: CGImage?) {
        picture.contents = image
    }

    /// Lays the layers out for a pin of `size` points on a display of `scale` pixels per point.
    func update(size: CGSize, scale: CGFloat, look: Look) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let bounds = CGRect(origin: .zero, size: size)
        root.bounds = bounds
        picture.frame = bounds
        picture.cornerRadius = look.isCard ? min(9, min(size.width, size.height) / 2) : 0
        picture.masksToBounds = look.isCard
        picture.contentsScale = scale
        updateRings(bounds, scale: scale, look: look)
        let pixels = (w: Int((size.width * scale).rounded()), h: Int((size.height * scale).rounded()))
        updateBadge(pixels: pixels, scale: scale, look: look)
        updateChip(pixels: pixels, scale: scale, look: look)
    }

    // MARK: Edge

    /// A 1 pt edge that shows whether the pin is focused (accent) or locked (orange; with focus,
    /// an accent line inside it and a dark hairline inside that). The unfocused ink edge has a
    /// faint dark line outside it, so it still reads on grey content.
    private func updateRings(_ bounds: CGRect, scale: CGFloat, look: Look) {
        let colours: [CGColor]
        if look.locked {
            colours = look.focused ? [Self.locked, Theme.accent, Theme.panelEdge] : [Self.locked]
        } else if look.focused {
            colours = [Theme.accent]
        } else {
            colours = [look.isCard ? Theme.panelEdge : CGColor(gray: 0, alpha: Self.outerLine), Theme.panelEdge]
        }
        let t = CGFloat(Chrome.hairline(scale: scale)) / scale
        for (i, ring) in rings.enumerated() {
            ring.isHidden = i >= colours.count
            guard i < colours.count else { continue }
            ring.frame = bounds.insetBy(dx: CGFloat(i) * t, dy: CGFloat(i) * t)
            ring.cornerRadius = max(0, picture.cornerRadius - CGFloat(i) * t)
            ring.borderWidth = t
            ring.borderColor = colours[i]
        }
    }

    // MARK: Badge

    /// A small chip with a padlock in the top right corner. It needs some room, so pins
    /// under `badgeMin` skip it.
    private func updateBadge(pixels: (w: Int, h: Int), scale k: CGFloat, look: Look) {
        let fits = CGFloat(pixels.w) >= Self.badgeMin.width * k && CGFloat(pixels.h) >= Self.badgeMin.height * k
        badge.isHidden = !(look.locked && look.badge && fits)
        guard !badge.isHidden else { return }
        let size = Int((Self.badgeSize * k).rounded())
        let margin = Int((Self.badgeMargin * k).rounded())
        if badgeScale != k {
            badge.contents = Self.badgeImage(size: size, scale: k)
            badgeScale = k
        }
        badge.contentsScale = k
        // The badge sits `margin` pixels from the top right; layer space is y up.
        badge.frame = CGRect(
            x: CGFloat(pixels.w - margin - size) / k, y: CGFloat(pixels.h - margin - size) / k,
            width: CGFloat(size) / k, height: CGFloat(size) / k)
    }

    /// The badge's bitmap: a panel with a padlock, a shackle over a rounded body, on
    /// the toolbar's 24-point grid.
    private static func badgeImage(size: Int, scale k: CGFloat) -> CGImage? {
        guard let context = PixelContext.make(width: size, height: size) else { return nil }
        Chrome.drawPanel(context, IRect(0, 0, size, size), radius: Self.badgeRadius * k, edge: Chrome.hairline(scale: k), fill: Chrome.accent)

        let shackle = CGMutablePath()
        shackle.move(to: CGPoint(x: 8.5, y: 11))
        shackle.addLine(to: CGPoint(x: 8.5, y: 8.5))
        shackle.addCurve(to: CGPoint(x: 15.5, y: 8.5), control1: CGPoint(x: 8.5, y: 4.5), control2: CGPoint(x: 15.5, y: 4.5))
        shackle.addLine(to: CGPoint(x: 15.5, y: 11))
        let body = CGPath(
            roundedRect: CGRect(x: 5.5, y: 11, width: 13, height: 9.5), cornerWidth: 2, cornerHeight: 2, transform: nil)
        let glyph = Int((14 * k).rounded())
        let mask = Toolbar.rasterise(line: shackle, solid: body, size: glyph)
        let inset = (size - glyph) / 2
        Chrome.mask(context, mask, maskWidth: glyph, at: Px(inset, inset), color: Chrome.panelEdge)
        return context.makeImage()
    }

    // MARK: Readout

    /// The first of the chip's texts that fits a `width` x `height` pixel pin with a margin
    /// all round, with its chip size in pixels.
    static func fitting(
        _ texts: Texts, width: Int, height: Int, scale k: CGFloat
    ) -> (text: String, size: (w: Int, h: Int))? {
        let margin = 2 * Int(chipMargin * k)
        return [texts.full, texts.short]
            .map { (text: $0, size: Chrome.chipSize($0, scale: k)) }
            .first { $0.size.w + margin <= width && $0.size.h + margin <= height }
    }

    private func updateChip(pixels: (w: Int, h: Int), scale k: CGFloat, look: Look) {
        guard let texts = look.readout,
              let (text, size) = Self.fitting(texts, width: pixels.w, height: pixels.h, scale: k)
        else {
            chip.isHidden = true
            return
        }
        chip.isHidden = false
        if chipKey?.text != text || chipKey?.scale != k {
            chip.contents = Self.chipImage(text, size: size, scale: k)
            chipKey = (text, k)
        }
        chip.contentsScale = k
        chip.frame = CGRect(
            x: CGFloat((pixels.w - size.w) / 2) / k, y: CGFloat(Int(Self.chipMargin * k)) / k,
            width: CGFloat(size.w) / k, height: CGFloat(size.h) / k)
    }

    private static func chipImage(_ text: String, size: (w: Int, h: Int), scale k: CGFloat) -> CGImage? {
        guard let context = PixelContext.make(width: size.w, height: size.h) else { return nil }
        Chrome.chip(context, at: Px(0, 0), text: text, scale: k)
        return context.makeImage()
    }
}

/// Borderless; takes the keyboard when clicked, but never makes the app active or
/// main, so a new pin leaves the user's next keys with the app they were in.
private final class PinPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    // A pin may be dragged anywhere, even off screen: `recover` brings it back.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Reports what happens to the pin's content: the pointer, keys, scrolls and pinches.
private final class PinView: NSView {
    weak var pin: Pin?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { pin?.setHovered(true) }
    override func mouseExited(with event: NSEvent) { pin?.setHovered(false) }
    override func mouseDown(with event: NSEvent) { pin?.mouseDown(event) }
    override func mouseDragged(with event: NSEvent) { pin?.mouseDragged(event) }
    override func mouseUp(with event: NSEvent) { pin?.mouseUp() }
    override func rightMouseDown(with event: NSEvent) { pin?.showMenu(with: event, in: self) }
    override func scrollWheel(with event: NSEvent) { pin?.scroll(event, in: self) }
    override func magnify(with event: NSEvent) { pin?.magnify(event, in: self) }
    override func keyDown(with event: NSEvent) { _ = pin?.key(event) }
    // ⌘ chords come here first; with no main menu nobody else wants them.
    override func performKeyEquivalent(with event: NSEvent) -> Bool { pin?.key(event) ?? false }
}

/// An always-on-top borderless window showing an image, on every Space. Drag to move,
/// scroll or pinch to zoom, ⌘/⌥-scroll for opacity, right-click for the menu; see the
/// README for the keys. A locked pin ignores the close keys, double-click and drags, and
/// says so in its chip. A pin opens without taking focus and takes it on the first click.
///
/// The pin does its own commands (rotate, lock, actual size, zoom, opacity). Copy, Copy
/// Text, Save and Close go to `onCommand`: the app runs them, and closes the pin itself.
@MainActor
public final class Pin: NSObject, NSWindowDelegate {
    /// Called for the commands the app runs: copy, copy text, save and close.
    public var onCommand: ((PinCommand) -> Void)?

    private let panel: PinPanel
    private let view = PinView()
    private let layers = PinLayers()
    private var model: PinModel
    private var focused = false
    private var hovered = false
    private var clicks = ClickTracker()
    /// Where a press on a locked pin is still held (window points), to tell a drag from a click.
    private var heldAt: CGPoint?
    /// The readout's text and its window while the pin is faded: the pin's opacity would
    /// fade the chip with it, so the HUD's window shows it instead, repainted in place.
    private var floating: (text: String, hud: HUD)?
    private var expiry: Task<Void, Never>?

    /// The picture, quarter-turned by Rotate.
    public private(set) var image: CGImage

    private let isCard: Bool

    /// Opens a pin from `seed`, without taking the keyboard.
    public init(seed: PinSeed) {
        isCard = seed.isCard
        image = seed.image
        model = PinModel(
            pixels: CGSize(width: seed.image.width, height: seed.image.height), scale: seed.scale,
            zoom: seed.zoom, opacity: seed.opacity, locked: seed.locked)
        panel = PinPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()

        panel.title = "Pin"
        panel.isReleasedWhenClosed = false
        panel.isOpaque = !isCard && !model.dimmed
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self

        view.pin = self
        view.layer = layers.root
        view.wantsLayer = true
        panel.contentView = view
        layers.setImage(image)

        let size = windowSize()
        panel.setFrame(Self.appKit(CGRect(origin: seed.at, size: size)), display: false)
        refresh()
        // Stay out of the way: the user's next keys belong to the app they were in.
        panel.orderFrontRegardless()
    }

    // MARK: What the app asks

    /// Whether the pin is locked.
    public var locked: Bool { model.locked }

    /// Whether the pin is faded, so Actual Size has an opacity to restore.
    public var dimmed: Bool { model.dimmed }

    /// Where the pin is, in global points.
    public var frame: Frame { Self.appKit(panel.frame) }

    /// Whether the pin is out of sight (Hide Pins) while still open.
    public var isHidden = false {
        didSet {
            guard isHidden != oldValue else { return }
            if isHidden {
                floating?.hud.close()
                floating = nil
                panel.orderOut(nil)
                // Drop the GPU texture reference while the pin is hidden.
                layers.setImage(nil)
            } else {
                layers.setImage(image)
                panel.orderFrontRegardless()
            }
        }
    }

    /// The pin as it is now, to restore it after it closes.
    public func seed() -> PinSeed {
        PinSeed(
            image: image, at: frame.origin, scale: model.scale,
            isCard: isCard, zoom: model.zoom, locked: model.locked, opacity: model.opacity)
    }

    /// Brings the pin back to `home` (global points) if none of `areas`, the screens' free
    /// parts, shows any of it, for a pin left off-screen by a drag or an unplugged display.
    public func recover(areas: [Frame], home: Frame) {
        guard let placed = PinGeometry.recovery(
            of: frame, areas: areas, home: home, natural: model.naturalSize, zoom: model.zoom)
        else { return }
        model.setZoom(placed.zoom, windowScale: panel.backingScaleFactor)
        place(origin: placed.at)
    }

    /// Takes the window away. The pin is not usable afterwards.
    public func close() {
        expiry?.cancel()
        expiry = nil
        floating?.hud.close()
        floating = nil
        layers.setImage(nil)
        panel.delegate = nil
        panel.orderOut(nil)
        panel.contentView = nil
    }

    /// Runs `command` as if it were chosen from the menu.
    public func perform(_ command: PinCommand) {
        switch command {
        case .rotate: rotate()
        case .toggleLock: toggleLock()
        case .actualSize: actualSize()
        case .copy, .copyText, .save, .close: onCommand?(command)
        }
    }

    // MARK: Commands

    /// A quarter turn clockwise.
    private func rotate() {
        guard let turned = PinImage.rotatedClockwise(image) else { return }
        image = turned
        layers.setImage(turned)
        model.rotate()
        // The window takes the new shape (and the zoom limits of it) around its top-left corner.
        model.setZoom(model.zoom, windowScale: panel.backingScaleFactor)
        place(origin: frame.origin)
    }

    /// 100% zoom and full opacity.
    private func actualSize() {
        let ratio = model.actualSize(windowScale: panel.backingScaleFactor, now: Date())
        resize(by: ratio, around: nil)
    }

    private func toggleLock() {
        model.toggleLock(now: Date())
        refresh()
    }

    /// Closes from the keyboard, unless locked. The menu's Close still works then.
    private func closeUnlessLocked() {
        if model.locked {
            model.explainLock(now: Date())
            refresh()
        } else {
            onCommand?(.close)
        }
    }

    private func explainLock() {
        model.explainLock(now: Date())
        refresh()
    }

    private func setOpacity(_ opacity: CGFloat) {
        model.setOpacity(opacity, now: Date())
        refresh()
    }

    /// Zooms by `factor` around `anchor` (in the pin, from its top-left) and shows the new zoom.
    private func zoom(by factor: CGFloat, around anchor: CGPoint?) {
        let ratio = model.setZoom(model.zoom * factor, windowScale: panel.backingScaleFactor)
        model.showZoom(now: Date())
        resize(by: ratio, around: anchor)
    }

    // MARK: Geometry

    /// AppKit's frame (y up from the primary screen's bottom) and the global one (y down from
    /// its top) swap with the same formula.
    private static func appKit(_ frame: CGRect) -> CGRect {
        Overlay.appKitFrame(of: frame, primaryHeight: NSScreen.screens.first?.frame.height ?? 0)
    }

    /// The window's size in points at the current zoom, in whole pixels.
    private func windowSize() -> CGSize {
        let k = panel.backingScaleFactor
        let size = model.displaySize
        return CGSize(width: (size.width * k).rounded() / k, height: (size.height * k).rounded() / k)
    }

    /// Resizes to the model's zoom, keeping the point `anchor` fixed. AppKit keeps a resized
    /// window's bottom-left corner, so the top-left is always put back explicitly.
    private func resize(by ratio: CGFloat, around anchor: CGPoint?) {
        place(origin: PinModel.origin(after: ratio, from: frame.origin, anchor: anchor))
    }

    /// Sets the window to the model's size with its top-left at `origin`, and repaints.
    private func place(origin: CGPoint) {
        panel.setFrame(Self.appKit(CGRect(origin: origin, size: windowSize())), display: true)
        refresh()
    }

    /// A point of the content view (y up) as a point in the pin from its top-left.
    private func fromTopLeft(_ point: CGPoint, in view: NSView) -> CGPoint {
        CGPoint(x: point.x, y: view.bounds.height - point.y)
    }

    // MARK: Painting

    /// Brings the layers, the window's fade, the floating readout and the timer up to date
    /// with the model. Call after anything that may have changed them.
    private func refresh() {
        panel.isOpaque = !isCard && !model.dimmed
        panel.alphaValue = model.opacity
        let scale = panel.backingScaleFactor
        let size = view.bounds.size
        // A faded pin would fade its chip too: `floatReadout` shows it instead.
        let texts = model.dimmed ? nil : model.readout.map { PinLayers.Texts(full: $0.full, short: $0.short) }
        layers.update(
            size: size, scale: scale,
            look: PinLayers.Look(
                isCard: isCard, locked: model.locked, focused: focused,
                badge: hovered || model.badgeUntil != nil, readout: texts))
        floatReadout(size: size, scale: scale)
        scheduleExpiry()
    }

    /// Shows the readout in the HUD's window while the pin is faded, and takes it away
    /// when it isn't or has gone.
    private func floatReadout(size: CGSize, scale k: CGFloat) {
        let text = (model.dimmed && !isHidden ? model.readout : nil).flatMap {
            PinLayers.fitting(
                PinLayers.Texts(full: $0.full, short: $0.short),
                width: Int((size.width * k).rounded()), height: Int((size.height * k).rounded()), scale: k
            )?.text
        }
        guard let text else {
            floating?.hud.close()
            floating = nil
            return
        }
        let notice = Notice.chip(text)
        let place = HUDPlace.above(x: panel.frame.midX, bottom: panel.frame.minY + PinLayers.chipMargin)
        // Always update: the HUD's own clock may have closed it while the readout lives on.
        if let floating {
            floating.hud.update(notice, at: place)
            self.floating?.text = text
        } else {
            floating = (text, HUD(notice, at: place))
        }
    }

    /// Drops the readout and the badge when they are due: one timer, nothing animates.
    private func scheduleExpiry() {
        expiry?.cancel()
        expiry = nil
        guard let until = model.nextExpiry else { return }
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(until.timeIntervalSinceNow, 0)))
            guard !Task.isCancelled else { return }
            self?.expire()
        }
    }

    private func expire() {
        model.expire(now: Date())
        refresh()
    }

    // MARK: Input from the view

    fileprivate func setHovered(_ hovered: Bool) {
        self.hovered = hovered
        refresh()
    }

    fileprivate func mouseDown(_ event: NSEvent) {
        if !panel.isKeyWindow { panel.makeKey() }
        let double = clicks.press(at: NSEvent.mouseLocation, time: event.timestamp)
        if !model.locked {
            if double {
                onCommand?(.close)
            } else {
                panel.performDrag(with: event)
            }
        } else if double {
            explainLock()
        } else {
            heldAt = event.locationInWindow
        }
    }

    /// A locked pin's press that turns into a drag is told why it goes nowhere.
    fileprivate func mouseDragged(_ event: NSEvent) {
        guard let from = heldAt, !Scene.near(from, event.locationInWindow, slop: PinModel.doubleClickSlop) else { return }
        heldAt = nil
        explainLock()
    }

    fileprivate func mouseUp() { heldAt = nil }

    fileprivate func showMenu(with event: NSEvent, in view: NSView) {
        let menu = PinCommand.makeMenu(
            locked: model.locked, dimmed: model.dimmed, target: self, action: #selector(menuItemChosen(_:)))
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    @objc private func menuItemChosen(_ item: NSMenuItem) {
        guard let box = item.representedObject as? PinCommand.CommandBox else { return }
        perform(box.command)
    }

    /// Scroll zooms around the pointer; with ⌘ or ⌥ it fades the pin instead (⌃-scroll is
    /// macOS's screen zoom).
    fileprivate func scroll(_ event: NSEvent, in view: NSView) {
        // A wheel reports lines; a trackpad pixels, 30 to a line.
        let lines = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 30 : event.deltaY
        // A trackpad's phase changes and sideways swipes carry no scroll.
        guard lines != 0 else { return }
        if !event.modifierFlags.isDisjoint(with: [.command, .option]) {
            setOpacity(model.opacity + lines * PinModel.opacityStep)
        } else {
            let anchor = fromTopLeft(view.convert(event.locationInWindow, from: nil), in: view)
            zoom(by: pow(PinModel.zoomStep, lines), around: anchor)
        }
    }

    /// The trackpad's pinch: `magnification` is the change in size, 0.1 for 10% bigger.
    fileprivate func magnify(_ event: NSEvent, in view: NSView) {
        guard event.magnification.isFinite, event.magnification != 0 else { return }
        let anchor = fromTopLeft(view.convert(event.locationInWindow, from: nil), in: view)
        zoom(by: 1 + event.magnification, around: anchor)
    }

    /// A key press. Whether the pin used it.
    fileprivate func key(_ event: NSEvent) -> Bool {
        let (key, _) = OverlayView.translate(
            keyCode: event.keyCode, characters: event.characters,
            ignoringModifiers: event.charactersIgnoringModifiers, flags: event.modifierFlags)
        let flags = event.modifierFlags
        let action = PinKeyAction.of(
            key, command: !flags.isDisjoint(with: [.command, .control]), shift: flags.contains(.shift))
        switch action {
        case .none: return false
        case let .command(command): perform(command)
        case .closeUnlessLocked: closeUnlessLocked()
        case let .zoom(factor):
            // The pointer may be anywhere, so the keys zoom around the pin's centre.
            let size = view.bounds.size
            zoom(by: factor, around: CGPoint(x: size.width / 2, y: size.height / 2))
        }
        return true
    }

    // MARK: NSWindowDelegate

    public func windowDidBecomeKey(_ notification: Notification) {
        focused = true
        refresh()
    }

    public func windowDidResignKey(_ notification: Notification) {
        focused = false
        refresh()
    }

    public func windowDidChangeBackingProperties(_ notification: Notification) {
        // A new display scale changes how the size rounds to whole pixels and how far it may zoom.
        model.setZoom(model.zoom, windowScale: panel.backingScaleFactor)
        place(origin: frame.origin)
    }
}
