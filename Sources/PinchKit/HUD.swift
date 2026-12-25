import AppKit

/// Where the message window goes, in AppKit's global coordinates: points, y up
/// from the primary screen's bottom-left corner.
public enum HUDPlace: Equatable, Sendable {
    /// Bottom centre of the screen under this point, above the Dock; the primary
    /// screen if there is no point.
    case screen(under: CGPoint?)
    /// Centred on `x`, its bottom edge at `bottom`. The screen is the one holding
    /// the point just inside that edge.
    case above(x: CGFloat, bottom: CGFloat)

    /// The window's bottom-left corner for a card of `size`. `free` is the screen's
    /// visible frame (less menu bar and Dock); nil if no screen could be read, in
    /// which case the system places a `.screen` message.
    static func origin(size: CGSize, place: HUDPlace, free: CGRect?) -> CGPoint? {
        switch place {
        case .screen:
            guard let free else { return nil }
            return CGPoint(x: free.midX - size.width / 2, y: free.minY + Theme.hudBottomMargin)
        case let .above(x, bottom):
            return CGPoint(x: x - size.width / 2, y: bottom)
        }
    }
}

/// The card's look as a layer tree: a rounded panel (or, for a chip, a small rounded
/// label) with an edge hairline, an optional status mark and one line of text.
@MainActor
enum HUDCard {
    /// The edge ring's width: one point.
    private static let edge: CGFloat = 1
    /// Where the glyph paths below are drawn.
    private static let grid: CGFloat = 24
    private static let glyphStroke: CGFloat = 1.8

    private static func hasMark(_ kind: Notice.Kind) -> Bool {
        switch kind {
        case .plain, .busy, .chip: false
        default: true
        }
    }

    private static func radius(_ kind: Notice.Kind) -> CGFloat {
        kind == .chip ? Theme.chipRadius : Theme.hudRadius
    }

    private static func font(_ kind: Notice.Kind) -> NSFont {
        .systemFont(ofSize: kind == .chip ? Theme.chipText : Theme.pillText)
    }

    private static func textWidth(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// Size of the card in points, rounded up to whole pixels at `scale`.
    static func size(for notice: Notice, scale: CGFloat) -> CGSize {
        let text = textWidth(notice.shortened, font: font(notice.kind))
        let size: CGSize
        if notice.kind == .chip {
            size = CGSize(width: text + 2 * Theme.chipPad, height: Theme.chipHeight)
        } else {
            let mark = hasMark(notice.kind) ? Theme.hudMark + Theme.hudGap : 0
            size = CGSize(width: 2 * Theme.hudPad + mark + text, height: Theme.pillHeight)
        }
        return CGSize(width: ceil(size.width * scale) / scale, height: size.height)
    }

    /// The painted card, origin at its bottom-left, `size(for:scale:)` big.
    static func layer(for notice: Notice, scale: CGFloat) -> CALayer {
        let size = size(for: notice, scale: scale)
        let radius = radius(notice.kind)
        let frame = CGRect(origin: .zero, size: size)

        // The ring is the card's own fill, with the panel inset inside it.
        let card = CALayer()
        card.frame = frame
        card.backgroundColor = Theme.panelEdge
        card.cornerRadius = radius
        card.masksToBounds = true

        let panel = CALayer()
        panel.frame = frame.insetBy(dx: edge, dy: edge)
        panel.backgroundColor = Theme.panel
        panel.cornerRadius = max(radius - edge, 0)
        card.addSublayer(panel)

        var x = notice.kind == .chip ? Theme.chipPad : Theme.hudPad
        if hasMark(notice.kind) {
            let slot = CGRect(x: x, y: (size.height - Theme.hudMark) / 2, width: Theme.hudMark, height: Theme.hudMark)
            card.addSublayer(mark(for: notice.kind, in: slot))
            x += Theme.hudMark + Theme.hudGap
        }
        card.addSublayer(text(notice.shortened, kind: notice.kind, x: x, boxHeight: size.height))

        applyScale(scale, to: card)
        return card
    }

    // MARK: Text

    /// One line of text whose capitals are centred in the box, the way
    /// the card places them: the baseline sits 0.36 em below the box's middle.
    private static func text(_ string: String, kind: Notice.Kind, x: CGFloat, boxHeight: CGFloat) -> CATextLayer {
        let font = font(kind)
        let height = ceil(font.ascender - font.descender)
        let baselineFromTop = boxHeight / 2 + font.pointSize * 0.36
        let layer = CATextLayer()
        layer.string = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: Theme.panelEdge.nsColor])
        layer.isWrapped = false
        layer.truncationMode = .none
        layer.alignmentMode = .left
        layer.frame = CGRect(
            x: x,
            y: boxHeight - (baselineFromTop - font.ascender) - height,
            width: textWidth(string, font: font) + 4,
            height: height
        )
        return layer
    }

    // MARK: Marks

    private static func mark(for kind: Notice.Kind, in slot: CGRect) -> CALayer {
        let mark = CALayer()
        mark.frame = slot
        let local = CGRect(origin: .zero, size: slot.size)

        if case let .swatch(hex) = kind {
            let side = Theme.hudSwatch
            let rim = CALayer()
            rim.frame = local.insetBy(dx: (slot.width - side) / 2, dy: (slot.height - side) / 2)
            rim.backgroundColor = Theme.swatchEdge
            rim.cornerRadius = Theme.hudSwatchRadius
            let fill = CALayer()
            fill.frame = rim.bounds.insetBy(dx: edge, dy: edge)
            fill.backgroundColor = Theme.rgb(hex: hex)
            fill.cornerRadius = max(Theme.hudSwatchRadius - edge, 0)
            rim.addSublayer(fill)
            mark.addSublayer(rim)
            return mark
        }

        let disc = CALayer()
        disc.frame = local
        disc.cornerRadius = slot.width / 2
        let glyph: Glyph
        switch kind {
        case .success:
            disc.backgroundColor = Theme.green
            glyph = .check
        case .problem:
            disc.backgroundColor = Theme.orange
            glyph = .exclamation
        default:
            disc.backgroundColor = Theme.panelHover
            glyph = .copyText
        }
        mark.addSublayer(disc)

        // The Copy Text glyph spans most of its grid, so it is drawn smaller to keep
        // the margin the check and "!" have inside the disc.
        let side = kind == .reading ? (slot.width * Theme.hudReadingGlyph).rounded() : slot.width
        let inset = (slot.width - side) / 2
        mark.addSublayer(glyph.layer(side: side, origin: CGPoint(x: inset, y: inset)))
        return mark
    }

    /// A glyph on a 24-point grid: a stroked path and, optionally, a filled one.
    private enum Glyph {
        case check, exclamation, copyText

        var line: CGPath {
            switch self {
            case .check:
                Self.polylines([[(6.5, 12.5), (10.5, 16.5), (17.5, 8.0)]])
            case .exclamation:
                Self.polylines([[(12, 6.5), (12, 13.5)]])
            case .copyText:
                // A T inside selection corners.
                Self.polylines(
                    [(4.0, 4.0), (20.0, 4.0), (4.0, 20.0), (20.0, 20.0)].map { sx, sy in
                        let dx: CGFloat = sx < 12 ? 4 : -4
                        let dy: CGFloat = sy < 12 ? 4 : -4
                        return [(sx, sy + dy), (sx, sy), (sx + dx, sy)]
                    } + [[(9, 9), (15, 9)], [(12, 9), (12, 16)]]
                )
            }
        }

        var solid: CGPath? {
            guard self == .exclamation else { return nil }
            return CGPath(ellipseIn: CGRect(x: 12 - 1.3, y: 17.5 - 1.3, width: 2.6, height: 2.6), transform: nil)
        }

        private static func polylines(_ lines: [[(CGFloat, CGFloat)]]) -> CGPath {
            let path = CGMutablePath()
            for points in lines {
                guard let first = points.first else { continue }
                path.move(to: CGPoint(x: first.0, y: first.1))
                for p in points.dropFirst() { path.addLine(to: CGPoint(x: p.0, y: p.1)) }
            }
            return path
        }

        /// The glyph in a `side`-point square at `origin` (y up), the grid's y axis flipped.
        @MainActor
        func layer(side: CGFloat, origin: CGPoint) -> CALayer {
            let k = side / HUDCard.grid
            var transform = CGAffineTransform(a: k, b: 0, c: 0, d: -k, tx: 0, ty: side)
            let holder = CALayer()
            holder.frame = CGRect(origin: origin, size: CGSize(width: side, height: side))

            let stroke = CAShapeLayer()
            stroke.frame = holder.bounds
            stroke.path = line.copy(using: &transform)
            stroke.fillColor = nil
            stroke.strokeColor = Theme.panelEdge
            stroke.lineWidth = HUDCard.glyphStroke * k
            stroke.lineCap = .round
            stroke.lineJoin = .round
            holder.addSublayer(stroke)

            if let solid {
                let fill = CAShapeLayer()
                fill.frame = holder.bounds
                fill.path = solid.copy(using: &transform)
                fill.fillColor = Theme.panelEdge
                holder.addSublayer(fill)
            }
            return holder
        }
    }

    private static func applyScale(_ scale: CGFloat, to layer: CALayer) {
        layer.contentsScale = scale
        layer.sublayers?.forEach { applyScale(scale, to: $0) }
    }
}

/// Borderless and click-through, and it never becomes key or main, so showing a
/// message can't take focus from what the user is doing.
private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The feedback HUD: a small static message at the bottom centre of the screen under
/// the cursor ("Copied", "Saved to Desktop as …", failures).
///
/// It is painted when it opens (or when a pin's readout changes in place) and dropped
/// by a timer, so nothing is animated or held while idle. It has the system's shadow,
/// redone after each paint so it follows the rounded corners.
@MainActor
public final class HUD {
    /// `NSScreenSaverWindowLevel`: above the capture overlay too, so a message about a
    /// screen it failed to cover can't hide behind it. The window ignores the mouse,
    /// so nothing is blocked.
    private static let level = NSWindow.Level(rawValue: 1000)

    private let panel: HUDPanel
    private let host = CALayer()
    private var dropTask: Task<Void, Never>?

    /// Called once, when the timer or `close()` removes the message.
    public var onClose: (() -> Void)?
    /// When the message is dropped.
    public private(set) var until = Date()

    /// Shows `notice` at `place`.
    public init(_ notice: Notice, at place: HUDPlace) {
        panel = HUDPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.level = Self.level
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let view = NSView()
        view.layer = host
        view.wantsLayer = true
        panel.contentView = view

        show(notice, at: place)
        panel.orderFrontRegardless()
    }

    /// Changes the message in place: the same window is resized, moved and repainted,
    /// so a readout that changes on every scroll tick opens no window of its own.
    public func update(_ notice: Notice, at place: HUDPlace) {
        show(notice, at: place)
    }

    /// Removes the message now.
    public func close() {
        dropTask?.cancel()
        dropTask = nil
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        onClose?()
    }

    /// Paints `notice` over the whole window and restarts its clock.
    private func show(_ notice: Notice, at place: HUDPlace) {
        let screen = Self.screen(for: place)
        let scale = screen?.backingScaleFactor ?? 2
        let card = HUDCard.layer(for: notice, scale: scale)
        let size = card.bounds.size

        // No implicit animations: the swap must not cross-fade or flicker.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host.sublayers = [card]
        var frame = panel.frame
        frame.size = size
        if let origin = HUDPlace.origin(size: size, place: place, free: screen?.visibleFrame) {
            frame.origin = origin
        }
        panel.setFrame(frame, display: true)
        CATransaction.commit()
        panel.invalidateShadow()

        let lifetime = Notice.lifetime(for: notice)
        until = Date(timeIntervalSinceNow: lifetime)
        dropTask?.cancel()
        dropTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(lifetime))
            guard !Task.isCancelled else { return }
            self?.close()
        }
    }

    /// The screen under `place`'s anchor, else the primary one.
    private static func screen(for place: HUDPlace) -> NSScreen? {
        let point: CGPoint? = switch place {
        case let .screen(under): under
        case let .above(x, bottom): CGPoint(x: x, y: bottom + 1)
        }
        let hit = point.flatMap { p in NSScreen.screens.first { $0.frame.contains(p) } }
        return hit ?? NSScreen.screens.first
    }
}
