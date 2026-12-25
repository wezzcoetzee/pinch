import CoreGraphics
import Foundation

// The capture toolbar, and the panel/chip/shadow/mask drawing
// (`Chrome`), which the overlay's labels, pills and loupe reuse. All geometry is in
// a screen's device pixels, y down (see Overlay/Scene.swift); all drawing goes into
// a `PixelContext.make` bitmap, or any context with the same flipped, one-unit-per-pixel
// space. The overlay shifts that bitmap to cover just what is drawn (`Toolbar.bounds`).

/// The capture toolbar: its buttons, where it sits beside the selection, and how it
/// draws. Tool shortcuts sit below their icons; action shortcuts appear on hover.
public enum Toolbar {
    public enum Button: Hashable, Sendable {
        case tool(Tool)
        case color, undo, pin, copyText, save, copy, cancel

        /// The shortcut shown under the icon or on hover: "R"..., "1–6", "⌘Z", "P", "⇧T", "⌘S", "⏎", "esc".
        public var key: String {
            switch self {
            case .tool(let tool): tool.key
            case .color: "1–6"
            case .undo: "⌘Z"
            case .pin: "P"
            case .copyText: "⇧T"
            case .save: "⌘S"
            case .copy: "⏎"
            case .cancel: "esc"
            }
        }

        /// The name in the hover chip ("Rectangle", "Highlighter", "Numbered step", "Colour", "Save to Desktop"...).
        public var name: String {
            switch self {
            case .tool(.rect): "Rectangle"
            case .tool(.oval): "Oval"
            case .tool(.arrow): "Arrow"
            case .tool(.pen): "Pen"
            case .tool(.marker): "Highlighter"
            case .tool(.mosaic): "Mosaic"
            case .tool(.step): "Numbered step"
            case .tool(.text): "Text"
            case .color: "Colour"
            case .undo: "Undo"
            case .pin: "Pin"
            case .copyText: "Copy Text"
            case .save: "Save to Desktop"
            case .copy: "Copy"
            case .cancel: "Cancel"
            }
        }

        /// The gesture that does the same without the button ("scroll for size", "or double-click",
        /// "or right-click", "⇧⌘Z redo", "click to cycle"), where there is one.
        public var alternative: String? {
            switch self {
            case .tool: "scroll for size"
            case .copy: "or double-click"
            case .cancel: "or right-click"
            case .undo: "⇧⌘Z redo"
            case .color: "click to cycle"
            case .pin, .copyText, .save: nil
            }
        }

        /// The hover chip's text: the name, then " · " and the gesture if any.
        public var chip: String {
            alternative.map { "\(name) · \($0)" } ?? name
        }
    }

    /// A laid-out button: its hit box in screen pixels.
    public typealias Placement = (button: Button, frame: IRect)

    /// The three groups, in order: tools; colour + undo; pin, copy text, save, copy, cancel.
    public static let groups: [[Button]] = [
        Tool.allCases.map { .tool($0) },
        [.color, .undo],
        [.pin, .copyText, .save, .copy, .cancel],
    ]

    // Metrics in points.
    static let buttonW: CGFloat = 34
    static let buttonH: CGFloat = 42
    static let icon: CGFloat = 18
    static let iconTop: CGFloat = 5
    static let gap: CGFloat = 8
    static let pad: CGFloat = 4
    static let margin: CGFloat = 8
    static let handleReach: CGFloat = 6
    static let well: CGFloat = 14
    static let chipGap: CGFloat = 4
    static let fillRadius: CGFloat = 6
    static let fillInset: CGFloat = 2
    static var panelRadius: CGFloat { fillRadius + pad + fillInset }
    static let captionPt: CGFloat = 10
    static let caption: UInt32 = Chrome.hint
    static let disabled: UInt32 = 0xA59C8C
    static let solidAlpha = 110
    /// The colour well's outer ring, so a white colour still shows on the panel.
    static let wellShadow: UInt32 = 0

    /// Points to device pixels at `scale`, rounded.
    static func ui(_ points: CGFloat, _ scale: CGFloat) -> Int { Int((points * scale).rounded()) }

    /// How far from the selection's edge the overlay's chrome (toolbar, size label)
    /// keeps clear: the handles' reach plus a gap, in pixels.
    public static func gapFromSelection(scale: CGFloat) -> Int { ui(handleReach + gap, scale) }

    /// Lays the toolbar out with its panel under the selection's right edge, flipping
    /// above it (or inside it) when there is no room, and keeping the panel `margin`
    /// clear of the screen edge. `screen` is the screen's bounds in pixels.
    public static func layout(selection: IRect, screen: IRect, scale: CGFloat) -> [Placement] {
        let (h, gap, pad) = (ui(buttonH, scale), ui(Self.gap, scale), ui(Self.pad, scale))
        let margin = ui(Self.margin, scale)
        let clear = gapFromSelection(scale: scale)
        let below = selection.bottom + clear
        let room = max(screen.h - below, selection.y - clear) - margin
        let toolsH = h + 2 * pad
        let actionH = ui(36, scale)
        let stackedH = toolsH + gap + actionH + 2 * pad
        // Prefer a single strip outside the selection over covering the user's markup.
        let compact = room >= toolsH && room < stackedH && screen.w >= ui(400, scale)
        let rows = compact ? groups[...] : groups.prefix(2)
        let count = rows.reduce(0) { $0 + $1.count }
        let spacing = 2 * pad + gap * (rows.count - 1)
        let w = max(1, min(ui(buttonW, scale), (screen.w - 2 * margin - spacing) / count))
        let panelW = w * count + spacing
        let panelH = compact ? toolsH : stackedH
        let above = selection.y - clear - panelH
        let right: Int
        let y: Int
        if below + panelH <= screen.h - margin {
            (right, y) = (selection.right, below)
        } else if above >= margin {
            (right, y) = (selection.right, above)
        } else {
            (right, y) = (selection.right - clear, selection.bottom - clear - panelH)
        }
        let x = min(max(right - panelW, margin), max(screen.w - panelW - margin, margin))

        var cursor = x + pad
        var placed: [Placement] = []
        for group in rows {
            for button in group {
                placed.append((button, IRect(cursor, y + pad, w, h)))
                cursor += w
            }
            cursor += gap
        }
        guard !compact else { return placed }
        let actionY = y + toolsH + gap + pad
        cursor = x + pad
        for (button, units) in zip(groups[2], [2, 2, 2, 3, 1]) {
            let width = units * w + (button == .copy ? gap : 0)
            placed.append((button, IRect(cursor, actionY, width, actionH)))
            cursor += width
        }
        return placed
    }

    /// The panel behind the buttons, padding included; nil for no buttons.
    public static func panel(of buttons: [Placement], scale: CGFloat) -> IRect? {
        guard let first = buttons.first?.frame, let last = buttons.last?.frame else { return nil }
        return IRect(first.x, first.y, last.right - first.x, last.bottom - first.y).inset(-ui(pad, scale))
    }

    /// The icons as coverage masks (0-255 alpha), rasterised once per screen at its
    /// scale.
    public struct Icons {
        public let size: Int
        let masks: [Button: [UInt8]]

        public init(scale: CGFloat) {
            size = max(Toolbar.ui(Toolbar.icon, scale), 1)
            var masks: [Button: [UInt8]] = [:]
            for button in Toolbar.groups.joined() {
                guard let (line, solid) = Toolbar.glyph(button) else { continue }
                var mask = Toolbar.rasterise(line: line, solid: nil, size: size)
                if let solid {
                    // Solid parts are lighter than the outline so they read as a fill.
                    let fill = Toolbar.rasterise(line: nil, solid: solid, size: size)
                    for i in mask.indices {
                        mask[i] = max(mask[i], UInt8(Int(fill[i]) * Toolbar.solidAlpha / 255))
                    }
                }
                masks[button] = mask
            }
            self.masks = masks
        }

        /// The mask of a button's icon; nil for Color, which draws a well instead.
        public func mask(for button: Button) -> [UInt8]? { masks[button] }
    }

    /// What the toolbar shows besides its buttons.
    public struct Look {
        /// The pointer, if over this screen; its button gets a hover fill and name chip.
        public var cursor: Px?
        /// The active tool, filled with the accent.
        public var tool: Tool?
        /// The colour the active tool draws with, shown as a fixed-size well.
        public var color: UInt32
        /// The selection; the name chip goes on the side of the panel away from it.
        public var selection: IRect
        /// Whether there is markup to undo; Undo is dimmed when not.
        public var canUndo: Bool

        public init(cursor: Px?, tool: Tool?, color: UInt32, selection: IRect, canUndo: Bool) {
            self.cursor = cursor
            self.tool = tool
            self.color = color
            self.selection = selection
            self.canUndo = canUndo
        }
    }

    /// Draws the panel, dividers, icons, key captions, hover/active fills and the
    /// hover name chip (on the side away from the selection, clamped to `screen`).
    public static func draw(
        into context: CGContext, screen: IRect, buttons: [Placement], icons: Icons, look: Look, scale: CGFloat
    ) {
        guard !buttons.isEmpty else { return }
        let ui = { (points: CGFloat) in Toolbar.ui(points, scale) }
        let topRow = buttons.prefix { $0.frame.y == buttons[0].frame.y }
        let actions = buttons.dropFirst(topRow.count)
        for row in [topRow, actions] {
            guard let first = row.first?.frame, let last = row.last?.frame else { continue }
            let strip = first.union(last).inset(-ui(pad))
            Chrome.shadow(context, strip, radius: CGFloat(ui(panelRadius)), scale: scale)
            Chrome.drawPanel(context, strip, radius: CGFloat(ui(panelRadius)), edge: ui(1.5))
        }

        for (a, b) in zip(buttons, buttons.dropFirst()) where b.frame.x > a.frame.right {
            let inset = ui(8)
            let divider = IRect((a.frame.right + b.frame.x) / 2, a.frame.y + inset, 1, a.frame.h - 2 * inset)
            Chrome.fill(context, divider, color: Chrome.panelEdge)
        }

        let captionPx = captionPt * scale
        for (button, r) in topRow {
            let active: Bool
            if case .tool(let t) = button { active = t == look.tool } else { active = false }
            let dimmed = button == .undo && !look.canUndo
            let hovered = look.cursor.map(r.contains) ?? false
            if button == .copy {
                Chrome.round(context, r.inset(ui(fillInset)), radius: CGFloat(ui(fillRadius)),
                             color: hovered ? Chrome.hint : Chrome.panelEdge)
            } else if active {
                Chrome.drawPanel(context, r.inset(ui(fillInset)), radius: CGFloat(ui(fillRadius)), edge: ui(1), fill: Chrome.accent)
            } else if !dimmed && hovered {
                Chrome.round(
                    context, r.inset(ui(fillInset)), radius: CGFloat(ui(fillRadius)),
                    color: Chrome.panelHover)
            }

            let icon = IRect(r.x + (r.w - icons.size) / 2, r.y + ui(iconTop), icons.size, icons.size)
            if button == .color {
                // The colour inside a white ring (dark colours show on the panel),
                // with a faint dark ring outside it (white ones do too).
                let ring = ui(1)
                let d = min(ui(well), icons.size - 2 * ring)
                let disc = IRect(icon.x + (icon.w - d) / 2, icon.y + (icon.h - d) / 2, d, d)
                for (rect, fill) in [(disc.inset(-ring), wellShadow), (disc, Ink.white), (disc.inset(ring), look.color)] {
                    Chrome.round(context, rect, radius: CGFloat(rect.w) / 2, color: fill)
                }
            } else if let mask = icons.mask(for: button) {
                Chrome.mask(
                    context, mask, maskWidth: icons.size, at: Px(icon.x, icon.y),
                    color: button == .copy ? Chrome.panel : dimmed ? disabled : Chrome.panelEdge)
            }

            let key = button.key
            let x = r.x + (r.w - TextMetrics.width(key, px: captionPx)) / 2
            let belowIcon = icon.bottom + ui(1)
            let top = TextMetrics.centeredTop(boxY: belowIcon, boxH: r.bottom - belowIcon, px: captionPx)
            let ink = button == .copy ? Chrome.panel : active ? Chrome.panelEdge : dimmed ? disabled : caption
            TextPainter.draw(key, px: captionPx, x: x, top: top, color: ink, in: context)
        }

        for (button, r) in actions {
            let hovered = look.cursor.map(r.contains) ?? false
            let primary = button == .copy
            let color = primary ? Chrome.panel : Chrome.panelEdge
            if primary || hovered {
                let fill = primary ? (hovered ? Chrome.hint : Chrome.panelEdge) : Chrome.panelHover
                Chrome.round(context, r.inset(ui(2)), radius: CGFloat(ui(6)), color: fill)
            }
            let label = switch button {
            case .copy where r.w >= ui(78): "Copy ↵"
            case .pin where r.w >= ui(54): "Pin"
            default: ""
            }
            let px = 13 * scale
            let extra = label.isEmpty ? 0 : ui(4) + TextMetrics.width(label, px: px, weight: .semibold)
            let x = r.x + (r.w - icons.size - extra) / 2
            if let mask = icons.mask(for: button) {
                Chrome.mask(context, mask, maskWidth: icons.size, at: Px(x, r.y + (r.h - icons.size) / 2), color: color)
            }
            if !label.isEmpty {
                let top = TextMetrics.centeredTop(boxY: r.y, boxH: r.h, px: px)
                TextPainter.draw(label, px: px, x: x + icons.size + ui(4), top: top, color: color, weight: .semibold, in: context)
            }
        }

        if let (name, frame) = nameChip(screen: screen, buttons: buttons, look: look, scale: scale) {
            Chrome.chip(context, at: Px(frame.x, frame.y), text: name, scale: scale)
        }
    }

    /// The button under the look's pointer.
    public static func hovered(_ buttons: [Placement], look: Look) -> Placement? {
        buttons.first { look.cursor.map($0.frame.contains) ?? false }
    }

    /// Every pixel `draw` touches: the panel with its shadow, and the name chip.
    public static func bounds(screen: IRect, buttons: [Placement], look: Look, scale: CGFloat) -> IRect? {
        guard let panel = panel(of: buttons, scale: scale) else { return nil }
        let chip = nameChip(screen: screen, buttons: buttons, look: look, scale: scale)?.frame
        return Chrome.shadowBounds(panel, scale: scale).union(chip ?? IRect(0, 0, 0, 0))
    }

    /// The chip naming the hovered button, and where it goes: centred on the button and
    /// clamped to the screen margin, on the side of the panel away from the selection
    /// (below it when the panel sits inside the selection), unless that side has no room.
    static func nameChip(
        screen: IRect, buttons: [Placement], look: Look, scale: CGFloat
    ) -> (name: String, frame: IRect)? {
        guard let hovered = hovered(buttons, look: look), let panel = panel(of: buttons, scale: scale) else {
            return nil
        }
        let shortcut = hovered.frame.y == panel.y + ui(pad, scale) ? "" : "  \(hovered.button.key)"
        let (name, button, selection) = (hovered.button.chip + shortcut, hovered.frame, look.selection)
        let (w, h) = Chrome.chipSize(name, scale: scale)
        let gap = ui(chipGap, scale)
        let margin = ui(Self.margin, scale)
        let x = min(max(button.x + (button.w - w) / 2, margin), max(screen.w - w - margin, margin))
        let (below, above) = (panel.bottom + gap, panel.y - gap - h)
        let fitsBelow = below + h <= screen.h - margin
        let fitsAbove = above >= margin
        let panelAboveSelection = panel.bottom <= selection.y
        let y = switch (panelAboveSelection, fitsBelow, fitsAbove) {
        case (true, _, true), (false, false, true): above
        default: below
        }
        return (name, IRect(x, y, w, h))
    }

    /// A button's line icon on a 24-point grid: the stroked outline, plus any solid
    /// parts. nil for Color.
    static func glyph(_ button: Button) -> (line: CGPath, solid: CGPath?)? {
        let line = CGMutablePath()
        let solid = CGMutablePath()
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            CGRect(x: x, y: y, width: w, height: h)
        }
        func polyline(_ points: [(CGFloat, CGFloat)]) {
            for (i, p) in points.enumerated() {
                let point = CGPoint(x: p.0, y: p.1)
                if i == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
        }
        switch button {
        case .tool(.rect): line.addRect(rect(4, 6, 16, 12))
        case .tool(.oval): line.addEllipse(in: rect(3.5, 5.5, 17, 13))
        case .tool(.arrow):
            polyline([(5, 19), (18, 6)])
            polyline([(10, 6), (18, 6), (18, 14)])
        case .tool(.pen):
            polyline([(4, 20), (5, 16), (16, 5), (19, 8), (8, 19)])
            line.closeSubpath()
        case .tool(.marker):
            polyline([(9, 14), (15, 4), (20, 7), (14, 17)])
            line.closeSubpath()
            polyline([(9, 14), (8, 18), (12, 19), (14, 17)])
            // The broad mark it leaves, so it differs from the pen at 18 px.
            solid.addRect(rect(3, 20.5, 18, 3))
        case .tool(.mosaic):
            line.addRect(rect(4, 4, 16, 16))
            polyline([(4, 12), (20, 12)])
            polyline([(12, 4), (12, 20)])
            solid.addRect(rect(5, 5, 6, 6))
            solid.addRect(rect(13, 13, 6, 6))
        case .tool(.step):
            line.addEllipse(in: rect(3.5, 3.5, 17, 17))
            polyline([(10.5, 9.5), (12.5, 8), (12.5, 16)])
        case .tool(.text):
            polyline([(6, 6), (18, 6)])
            polyline([(12, 6), (12, 19)])
            polyline([(9.5, 19), (14.5, 19)])
        case .color: return nil
        case .undo:
            polyline([(9, 5), (5, 9), (9, 13)])
            polyline([(5, 9), (14, 9)])
            // A half circle of radius 5 back to the bottom.
            line.addCurve(to: CGPoint(x: 19, y: 14), control1: CGPoint(x: 16.76, y: 9), control2: CGPoint(x: 19, y: 11.24))
            line.addCurve(to: CGPoint(x: 14, y: 19), control1: CGPoint(x: 19, y: 16.76), control2: CGPoint(x: 16.76, y: 19))
            line.addLine(to: CGPoint(x: 10, y: 19))
        case .pin:
            polyline([(9, 4), (15, 4)])
            polyline([(10, 4), (10, 10), (7, 14), (17, 14), (14, 10), (14, 4)])
            polyline([(12, 14), (12, 20)])
        case .copyText:
            // A T inside selection corners.
            for (sx, sy) in [(CGFloat(4), CGFloat(4)), (20, 4), (4, 20), (20, 20)] {
                let (dx, dy): (CGFloat, CGFloat) = (sx < 12 ? 4 : -4, sy < 12 ? 4 : -4)
                polyline([(sx, sy + dy), (sx, sy), (sx + dx, sy)])
            }
            polyline([(9, 9), (15, 9)])
            polyline([(12, 9), (12, 16)])
        case .save:
            polyline([(12, 4), (12, 15)])
            polyline([(7, 10), (12, 15), (17, 10)])
            polyline([(5, 19), (19, 19)])
        case .copy:
            line.addRect(rect(8, 8, 11, 12))
            polyline([(5, 15), (5, 6)])
            line.addQuadCurve(to: CGPoint(x: 7, y: 4), control: CGPoint(x: 5, y: 4))
            line.addLine(to: CGPoint(x: 15, y: 4))
        case .cancel:
            polyline([(6, 6), (18, 18)])
            polyline([(18, 6), (6, 18)])
        }
        return (line, solid.isEmpty ? nil : solid)
    }

    /// Rasterises a line icon (2.1 wide, round caps and joins, white) into a
    /// `size` x `size` coverage mask.
    static func rasterise(line: CGPath?, solid: CGPath?, size: Int) -> [UInt8] {
        guard let context = PixelContext.make(width: size, height: size), let data = context.data else {
            return [UInt8](repeating: 0, count: size * size)
        }
        let grid = CGFloat(size) / 24
        context.scaleBy(x: grid, y: grid)
        context.setShouldAntialias(true)
        context.setFillColor(gray: 1, alpha: 1)
        context.setStrokeColor(gray: 1, alpha: 1)
        context.setLineWidth(2.1)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        if let line {
            context.addPath(line)
            context.strokePath()
        }
        if let solid {
            context.addPath(solid)
            context.fillPath(using: .winding)
        }
        let rowBytes = context.bytesPerRow
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        return (0..<size * size).map { bytes[($0 / size) * rowBytes + ($0 % size) * 4 + 3] }
    }
}

/// The overlay's shared chrome primitives: the drawing methods and the
/// chip/panel constants. Colours are packed 0xRRGGBB (`Ink`).
public enum Chrome {
    public static let accent = 0xFFCF32 as UInt32
    public static let panel = 0xFFF9E9 as UInt32
    public static let panelHover = 0xFFE89A as UInt32
    public static let panelEdge = 0x211B1A as UInt32
    public static let hint = 0x60554B as UInt32

    /// One point in pixels at `scale`, never less than a pixel: the width of chrome edges.
    public static func hairline(scale: CGFloat) -> Int { max(Int(scale.rounded()), 1) }

    /// The size in pixels of a chip holding `text` (Theme.chipText, chipPad, chipHeight).
    public static func chipSize(_ text: String, scale: CGFloat) -> (w: Int, h: Int) {
        let pad = Int((Theme.chipPad * scale).rounded())
        return (
            TextMetrics.width(text, px: Theme.chipText * scale) + 2 * pad,
            Int((Theme.chipHeight * scale).rounded())
        )
    }

    /// A small label chip with its top-left at `at`; returns its rectangle.
    @discardableResult
    public static func chip(_ context: CGContext, at: Px, text: String, scale: CGFloat, fill: UInt32 = panel) -> IRect {
        let (w, h) = chipSize(text, scale: scale)
        let r = IRect(at.x, at.y, w, h)
        drawPanel(context, r, radius: (Theme.chipRadius * scale).rounded(), edge: hairline(scale: scale), fill: fill)
        let px = Theme.chipText * scale
        let pad = Int((Theme.chipPad * scale).rounded())
        TextPainter.draw(
            text, px: px, x: at.x + pad, top: TextMetrics.centeredTop(boxY: at.y, boxH: h, px: px),
            color: panelEdge, in: context)
        return r
    }

    /// A rounded `panel`-coloured box inside a `panelEdge` ring `edge` pixels wide.
    public static func drawPanel(_ context: CGContext, _ r: IRect, radius: CGFloat, edge: Int, fill: UInt32 = panel) {
        round(context, r, radius: radius, color: panelEdge)
        round(context, r.inset(edge), radius: max(radius - CGFloat(edge), 0), color: fill)
    }

    public static func shadow(_ context: CGContext, _ r: IRect, radius: CGFloat, scale: CGFloat) {
        let d = Toolbar.ui(3, scale)
        round(context, IRect(r.x + d, r.y + d, r.w, r.h), radius: radius, color: panelEdge)
    }

    public static func shadowBounds(_ r: IRect, scale: CGFloat) -> IRect {
        let d = Toolbar.ui(3, scale)
        return IRect(r.x, r.y, r.w + d, r.h + d)
    }

    /// A filled rounded rectangle.
    public static func round(_ context: CGContext, _ r: IRect, radius: CGFloat, color: UInt32) {
        round(context, r, radius: radius, color: color, alpha: 1)
    }

    private static func round(_ context: CGContext, _ r: IRect, radius: CGFloat, color: UInt32, alpha: CGFloat) {
        guard !r.isEmpty else { return }
        let radius = min(radius, CGFloat(min(r.w, r.h)) / 2)
        context.setShouldAntialias(true)
        context.setFillColor(cgColor(color, alpha: alpha))
        context.addPath(CGPath(roundedRect: r.cgRect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.fillPath()
    }

    private static func cgColor(_ color: UInt32, alpha: CGFloat = 1) -> CGColor {
        let c = Ink.channels(color)
        return CGColor(
            srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: alpha)
    }

    /// A flat fill.
    public static func fill(_ context: CGContext, _ r: IRect, color: UInt32) {
        guard !r.isEmpty else { return }
        context.setFillColor(cgColor(color))
        context.fill(r.cgRect)
    }

    /// A `t`-pixel border just OUTSIDE `r` (callers pass `r.inset(-t)` for a ring
    /// around a ring).
    public static func outline(_ context: CGContext, _ r: IRect, thickness t: Int, color: UInt32) {
        let o = r.inset(-t)
        fill(context, IRect(o.x, o.y, o.w, t), color: color)
        fill(context, IRect(o.x, r.bottom, o.w, t), color: color)
        fill(context, IRect(o.x, r.y, t, r.h), color: color)
        fill(context, IRect(r.right, r.y, t, r.h), color: color)
    }

    /// Paints `color` through an 8-bit coverage mask `maskWidth` pixels wide, top-left at `at`.
    public static func mask(_ context: CGContext, _ alpha: [UInt8], maskWidth: Int, at: Px, color: UInt32) {
        guard maskWidth > 0, alpha.count >= maskWidth else { return }
        let height = alpha.count / maskWidth
        let c = Ink.channels(color)
        var rgba = [UInt8](repeating: 0, count: maskWidth * height * 4)
        for (i, a) in alpha.prefix(maskWidth * height).enumerated() where a > 0 {
            // Premultiplied, rounded.
            rgba[i * 4] = UInt8((Int(c.r) * Int(a) + 127) / 255)
            rgba[i * 4 + 1] = UInt8((Int(c.g) * Int(a) + 127) / 255)
            rgba[i * 4 + 2] = UInt8((Int(c.b) * Int(a) + 127) / 255)
            rgba[i * 4 + 3] = a
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(rgba) as CFData),
              let image = CGImage(
                  width: maskWidth, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: maskWidth * 4, space: space,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return }
        // The context is flipped; undo that so the image's first row stays on top.
        context.saveGState()
        context.translateBy(x: CGFloat(at.x), y: CGFloat(at.y + height))
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: maskWidth, height: height))
        context.restoreGState()
    }
}
