import CoreGraphics
import Foundation

// Annotations, plus the small pieces the capture overlay shares
// (Rect, colour helpers, text metrics). See the coordinate convention at the top
// of Overlay/Scene.swift: everything here is in a screen's device pixels, y down.

// MARK: - Geometry

/// A pixel position on one screen.
public struct Px: Hashable, Sendable {
    public var x: Int
    public var y: Int
    public init(_ x: Int, _ y: Int) {
        self.x = x
        self.y = y
    }
    public var point: CGPoint { CGPoint(x: x, y: y) }
}

/// An integer pixel rectangle, y down.
public struct IRect: Hashable, Sendable {
    public var x: Int
    public var y: Int
    public var w: Int
    public var h: Int

    public init(_ x: Int, _ y: Int, _ w: Int, _ h: Int) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    /// The rectangle spanned by two corners, in either order.
    public static func spanning(_ a: Px, _ b: Px) -> IRect {
        IRect(min(a.x, b.x), min(a.y, b.y), abs(a.x - b.x), abs(a.y - b.y))
    }

    public var right: Int { x + w }
    public var bottom: Int { y + h }
    public var isEmpty: Bool { w <= 0 || h <= 0 }
    public var cgRect: CGRect { CGRect(x: x, y: y, width: w, height: h) }

    /// Half-open: the right and bottom edges are outside.
    public func contains(_ p: Px) -> Bool {
        p.x >= x && p.x < right && p.y >= y && p.y < bottom
    }

    public func intersect(_ other: IRect) -> IRect {
        let (nx, ny) = (max(x, other.x), max(y, other.y))
        return IRect(nx, ny, max(min(right, other.right) - nx, 0), max(min(bottom, other.bottom) - ny, 0))
    }

    /// Shrinks every side by `d` (grows when negative).
    public func inset(_ d: Int) -> IRect { IRect(x + d, y + d, w - 2 * d, h - 2 * d) }

    /// The smallest rectangle holding both; an empty one adds nothing.
    public func union(_ other: IRect) -> IRect {
        if other.isEmpty { return self }
        if isEmpty { return other }
        let (nx, ny) = (min(x, other.x), min(y, other.y))
        return IRect(nx, ny, max(right, other.right) - nx, max(bottom, other.bottom) - ny)
    }

    /// The pixels covering `r` (rounded outwards).
    public static func covering(_ r: CGRect) -> IRect {
        let (x0, y0) = (Int(r.minX.rounded(.down)), Int(r.minY.rounded(.down)))
        return IRect(x0, y0, Int(r.maxX.rounded(.up)) - x0, Int(r.maxY.rounded(.up)) - y0)
    }
}

// MARK: - Colour

/// Colours are packed 0xRRGGBB `UInt32`s, so palette values, the
/// colour picker's result and `Notice.swatch` share one representation.
/// `Theme.rgb(hex:)` turns one into a `CGColor`.
public enum Ink {
    public static func rgb(_ r: Int, _ g: Int, _ b: Int) -> UInt32 {
        UInt32(r & 0xFF) << 16 | UInt32(g & 0xFF) << 8 | UInt32(b & 0xFF)
    }
    public static let white = rgb(255, 255, 255)

    public static func channels(_ c: UInt32) -> (r: UInt8, g: UInt8, b: UInt8) {
        (UInt8(c >> 16 & 0xFF), UInt8(c >> 8 & 0xFF), UInt8(c & 0xFF))
    }

    /// `#RRGGBB`, uppercase.
    public static func hex(_ c: UInt32) -> String { String(format: "#%06X", c & 0xFFFFFF) }

    /// `rgb(r, g, b)`.
    public static func rgbString(_ c: UInt32) -> String {
        let (r, g, b) = channels(c)
        return "rgb(\(r), \(g), \(b))"
    }

    /// Halves every channel: the cheap dimming outside the selection.
    public static func darken(_ c: UInt32) -> UInt32 { (c >> 1) & 0x7F7F7F }

    /// `src` over `dst` at `alpha` (0-255), per channel, integer maths.
    public static func blend(_ dst: UInt32, _ src: UInt32, alpha: UInt8) -> UInt32 {
        func mix(_ d: UInt8, _ s: UInt8) -> Int { (Int(s) * Int(alpha) + Int(d) * (255 - Int(alpha))) / 255 }
        let (d, s) = (channels(dst), channels(src))
        return rgb(mix(d.r, s.r), mix(d.g, s.g), mix(d.b, s.b))
    }

    /// `#RRGGBB` or `RRGGBB` to a colour.
    public static func parseHex(_ text: String) -> UInt32? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let digits = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        return digits.count == 6 ? UInt32(digits, radix: 16) : nil
    }

    /// Whether black reads better than white over `c`.
    public static func isLight(_ c: UInt32) -> Bool {
        let (r, g, b) = channels(c)
        return (2126 * Int(r) + 7152 * Int(g) + 722 * Int(b)) / 10_000 > 128
    }

    /// Relative luminance (WCAG), 0 to 1.
    public static func luminance(_ c: UInt32) -> Double {
        func linear(_ v: UInt8) -> Double {
            let c = Double(v) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let (r, g, b) = channels(c)
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    /// The WCAG contrast ratio between `ink` and a background of luminance `under`.
    public static func contrast(_ ink: UInt32, under: Double) -> Double {
        let ink = luminance(ink)
        return (max(ink, under) + 0.05) / (min(ink, under) + 0.05)
    }

    /// The outline that keeps ink readable: near-black behind light ink, white behind the rest.
    public static func haloFor(_ ink: UInt32) -> UInt32 {
        let (r, g, b) = channels(ink)
        let luma = 0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b)
        return luma > 170 ? rgb(20, 20, 22) : white
    }
}

// MARK: - Pixel contexts

/// Bitmap contexts the annotations draw into.
public enum PixelContext {
    /// An RGBA8 premultiplied (sRGB) bitmap of `width` x `height` device pixels, with
    /// the user space flipped so (0, 0) is the top-left pixel and one unit is one
    /// pixel. `context.data` row 0 is the top row, so a pixel at (x, y) is at
    /// `(y * bytesPerRow + x * 4)` whatever the transform. nil for an empty size.
    public static func make(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        return context
    }
}

// MARK: - Tools

/// What the user draws with.
public enum Tool: CaseIterable, Hashable, Sendable {
    case rect, oval, arrow, pen, marker, mosaic, step, text

    /// The key that selects the tool while capturing, as shown on the toolbar.
    public var key: String {
        switch self {
        case .rect: "R"
        case .oval: "O"
        case .arrow: "A"
        case .pen: "D"
        case .marker: "H"
        case .mosaic: "M"
        case .step: "N"
        case .text: "T"
        }
    }

    /// The tool a key selects, case-insensitively.
    public init?(key: String) {
        guard let tool = Tool.allCases.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame })
        else { return nil }
        self = tool
    }
}

/// The six ink colours, picked with keys 1-6.
public enum Palette {
    public static let colors: [UInt32] = [
        Ink.rgb(255, 59, 48), Ink.rgb(255, 204, 0), Ink.rgb(52, 199, 89),
        Ink.rgb(10, 132, 255), Ink.rgb(28, 28, 30), Ink.white,
    ]
}

// MARK: - Annotation

/// One piece of markup. Geometry is kept in the overlay's screen pixels (y down)
/// so the selection can still move or resize after drawing; `draw` translates it
/// into the selection's bitmap.
public struct Annotation: Sendable {
    enum Shape: Sendable {
        case rect(CGPoint, CGPoint)
        case oval(CGPoint, CGPoint)
        case arrow(CGPoint, CGPoint)
        case pen([CGPoint])
        case marker([CGPoint])
        case mosaic(CGPoint, CGPoint)
        case step(CGPoint, Int)
        case text(CGPoint, String)
    }

    var shape: Shape
    var color: UInt32
    /// Stroke width in device pixels; text and step badges scale from it.
    var size: CGFloat
    /// The screen's backing scale: fixed sizes are points, so a badge or label is
    /// the same physical size at 1x and 2x.
    var scale: CGFloat

    /// Highlighter opacity (102/255); the stroke is one path, so overlaps don't build up.
    static let markerAlpha: CGFloat = 102.0 / 255.0
    /// Contrasting text outline width in points, and its opacity (165/255; 215/255 at a 1 px halo).
    static let haloPoints: CGFloat = 1
    static let haloAlpha: CGFloat = 165.0 / 255.0

    /// Begins a shape of `tool` at `at`. `size` is the stroke width in device pixels,
    /// `step` the number a Step badge shows, `scale` the screen's backing scale.
    public static func start(
        _ tool: Tool, at: CGPoint, color: UInt32, size: CGFloat, step: Int, scale: CGFloat
    ) -> Annotation {
        let shape: Shape = switch tool {
        case .rect: .rect(at, at)
        case .oval: .oval(at, at)
        case .arrow: .arrow(at, at)
        case .pen: .pen([at])
        case .marker: .marker([at])
        case .mosaic: .mosaic(at, at)
        case .step: .step(at, step)
        case .text: .text(at, "")
        }
        return Annotation(shape: shape, color: color, size: size, scale: scale)
    }

    /// Extends the shape to `p`: moves a corner or end, or adds a stroke point.
    public mutating func dragTo(_ p: CGPoint) {
        switch shape {
        case .rect(let a, _): shape = .rect(a, p)
        case .oval(let a, _): shape = .oval(a, p)
        case .arrow(let a, _): shape = .arrow(a, p)
        case .mosaic(let a, _): shape = .mosaic(a, p)
        case .pen(var points):
            // Drop the enum's reference before appending so Swift mutates in place (O(1) instead of O(N)).
            shape = .pen([])
            points.append(p)
            shape = .pen(points)
        case .marker(var points):
            shape = .marker([])
            points.append(p)
            shape = .marker(points)
        case .step, .text: break
        }
    }

    /// Whether the shape is worth keeping (a click without a drag is not).
    public var isVisible: Bool {
        func spans(_ a: CGPoint, _ b: CGPoint) -> Bool { hypot(b.x - a.x, b.y - a.y) > 2 }
        switch shape {
        case .rect(let a, let b), .oval(let a, let b), .arrow(let a, let b), .mosaic(let a, let b): return spans(a, b)
        case .pen(let points), .marker(let points): return points.count > 1
        case .step: return true
        case .text(_, let text): return !text.isEmpty
        }
    }

    public var isStep: Bool {
        if case .step = shape { true } else { false }
    }

    /// Sets the size, in device pixels.
    public mutating func setSize(_ size: CGFloat) { self.size = size }

    /// Edits a text annotation's string; false (and `edit` not called) for any other shape.
    @discardableResult
    public mutating func editText(_ edit: (inout String) -> Void) -> Bool {
        guard case .text(let at, var text) = shape else { return false }
        edit(&text)
        shape = .text(at, text)
        return true
    }

    /// The pixels a text label covers, measured with the same size and line height
    /// as `draw` and with room for its caret, so the overlay can hit-test it and keep
    /// it inside the selection. nil for any other shape.
    public func labelBox() -> IRect? {
        guard case .text(let at, let text) = shape else { return nil }
        let px = labelPx
        let caretRoom = 2 * max(Int(scale.rounded()), 1)
        return IRect(
            Int(at.x), Int(at.y), max(TextMetrics.width(text, px: px), 1) + caretRoom, Int(px * 1.3)
        )
    }

    /// Every screen pixel `draw` can change, generously: the shape's points grown by the
    /// widest stroke, arrowhead, badge ring or text halo it may draw. The overlay repaints
    /// only this much of a shape in progress.
    public func bounds() -> IRect {
        func around(_ points: [CGPoint], _ reach: CGFloat) -> IRect {
            let xs = points.map(\.x), ys = points.map(\.y)
            guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else {
                return IRect(0, 0, 0, 0)
            }
            let pad = reach + 2
            return IRect.covering(CGRect(x: x0 - pad, y: y0 - pad, width: x1 - x0 + 2 * pad, height: y1 - y0 + 2 * pad))
        }
        switch shape {
        case .rect(let a, let b), .oval(let a, let b), .mosaic(let a, let b):
            return around([a, b], size)
        case .arrow(let a, let b):
            // The head's half-width is 0.55 of its length, at most `max(size * 4, 14 * scale)`.
            return around([a, b], max(size, 0.55 * max(size * 4, 14 * scale)))
        case .pen(let points):
            return around(points, size)
        case .marker(let points):
            // A square cap of half a 4x-wide stroke reaches out diagonally.
            return around(points, size * 2 * 2.0.squareRoot())
        case .step(let at, _):
            return around([at], stepRadius + 3 * scale)
        case .text:
            guard let box = labelBox() else { return IRect(0, 0, 0, 0) }
            // Room for descenders, the halo and the caret.
            return box.inset(-(Int((labelPx * 0.3).rounded(.up)) + 2 * max(Int(scale.rounded()), 1) + 2))
        }
    }

    /// Moves a text label so it starts at pixel column `x`, keeping its row. No-op for other shapes.
    public mutating func moveLabelTo(x: Int) {
        guard case .text(let at, let text) = shape else { return }
        shape = .text(CGPoint(x: CGFloat(x), y: at.y), text)
    }

    /// The text size in points for a stroke of `size` points: `14 + size * 3`. What a
    /// label draws at and what the size readout reports.
    public static func textPoints(size: CGFloat) -> CGFloat { 14 + size * 3 }

    /// Draws into `context`, a `PixelContext.make` bitmap whose top-left pixel is
    /// `origin` in screen pixels (so pass the selection's origin and a selection-sized
    /// bitmap). Rasterises as follows: round-capped rect/oval/pen
    /// strokes, arrow with a filled head, 4x wide square-capped highlighter at
    /// `markerAlpha` as one path, mosaic pixelate of the pixels already in `context`,
    /// numbered step badges with two rings, and text with a halo only where it would
    /// blend into what is under it. `caret` draws the typing caret after a label.
    public func draw(into context: CGContext, origin: CGPoint, caret: Bool) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setShouldAntialias(true)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(size)
        context.setStrokeColor(Self.cgColor(color))
        context.setFillColor(Self.cgColor(color))

        /// Geometry is in screen pixels; bitmap-space work (mosaic, text) needs local ones.
        func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - origin.x, y: p.y - origin.y) }
        /// Runs `body` with the context shifted so screen-pixel geometry lands in the bitmap.
        func shifted(_ body: () -> Void) {
            context.saveGState()
            context.translateBy(x: -origin.x, y: -origin.y)
            body()
            context.restoreGState()
        }

        switch shape {
        case .rect(let a, let b):
            shifted { context.stroke(Self.span(a, b)) }
        case .oval(let a, let b):
            shifted { context.strokeEllipse(in: Self.span(a, b)) }
        case .arrow(let a, let b):
            shifted { drawArrow(from: a, to: b, in: context) }
        case .pen(let points):
            shifted { Self.strokePolyline(points, in: context) }
        case .marker(let points):
            // Translucent source-over reads on light and dark content alike and
            // lets the text underneath show through.
            shifted {
                context.setStrokeColor(Self.cgColor(color, alpha: Self.markerAlpha))
                context.setLineWidth(size * 4)
                context.setLineCap(.square)
                Self.strokePolyline(points, in: context)
            }
        case .mosaic(let a, let b):
            Raster.pixelate(context, from: local(a), to: local(b), block: Int(max(size * 3, 6 * scale)))
        case .step(let at, let number):
            drawStep(at: at, number: number, local: local(at), shifted: shifted, in: context)
        case .text(let at, let text):
            drawText(text, at: local(at), caret: caret, in: context)
        }
    }

    // MARK: Drawing

    private static func cgColor(_ ink: UInt32, alpha: CGFloat = 1) -> CGColor {
        let (r, g, b) = Ink.channels(ink)
        return CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: alpha)
    }

    /// The rectangle with corners `a` and `b`, in either order.
    private static func span(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// A single point makes no stroke: a click without a drag draws nothing.
    private static func strokePolyline(_ points: [CGPoint], in context: CGContext) {
        guard points.count > 1 else { return }
        context.beginPath()
        context.addLines(between: points)
        context.strokePath()
    }

    /// A round-capped shaft and a filled triangular head at `to`.
    private func drawArrow(from: CGPoint, to: CGPoint, in context: CGContext) {
        let length = hypot(to.x - from.x, to.y - from.y)
        guard length >= 1 else { return }
        let (dx, dy) = ((to.x - from.x) / length, (to.y - from.y) / length)
        let head = min(max(size * 4, 14 * scale), length)
        let half = head * 0.55
        let base = CGPoint(x: to.x - dx * head, y: to.y - dy * head)

        context.setLineCap(.round)
        Self.strokePolyline([from, base], in: context)

        context.beginPath()
        context.move(to: to)
        context.addLine(to: CGPoint(x: base.x - dy * half, y: base.y + dx * half))
        context.addLine(to: CGPoint(x: base.x + dy * half, y: base.y - dx * half))
        context.closePath()
        context.fillPath()
    }

    private func drawStep(
        at: CGPoint, number: Int, local: CGPoint, shifted: (() -> Void) -> Void, in context: CGContext
    ) {
        let radius = stepRadius
        // A faint dark ring, then a contrasting one, so the badge reads on content
        // of its own colour.
        let rings: [(radius: CGFloat, color: UInt32, alpha: CGFloat)] = [
            (radius + 2 * scale, Ink.rgb(0, 0, 0), 70.0 / 255),
            (radius + 1.5 * scale, Ink.haloFor(color), 1),
            (radius, color, 1),
        ]
        shifted {
            for ring in rings {
                context.setFillColor(Self.cgColor(ring.color, alpha: ring.alpha))
                context.fillEllipse(in: CGRect(
                    x: at.x - ring.radius, y: at.y - ring.radius, width: ring.radius * 2, height: ring.radius * 2
                ))
            }
        }
        let (label, px) = (String(number), radius * 1.2)
        let x = Int(local.x) - TextMetrics.width(label, px: px) / 2
        let top = Int(local.y - TextMetrics.ascent(px: px) * 0.55) - Int(px * 0.14)
        let ink = Ink.haloFor(color) == Ink.white ? Ink.white : Ink.rgb(28, 28, 30)
        TextPainter.draw(label, px: px, x: x, top: top, color: ink, in: context)
    }

    private func drawText(_ text: String, at p: CGPoint, caret: Bool, in context: CGContext) {
        let px = labelPx
        let (x, top) = (Int(p.x), Int(p.y))
        let width = TextMetrics.width(text, px: px)
        // Only text that would blend into what's under it gets an outline.
        let under = IRect(x, top, max(width, 1), Int(px * 1.3))
        let halo = Raster.clashingShare(context, rect: under, ink: color, scale: scale) >= 0.04
            ? max(Int((Self.haloPoints * scale).rounded()), 1) : 0
        let haloColor = Ink.haloFor(color)
        drawHaloedText(text, px: px, x: x, top: top, halo: halo, haloColor: haloColor, in: context)
        if caret {
            let bar = max(Int(scale.rounded()), 1)
            let height = Int(TextMetrics.ascent(px: px) + px * 0.22)
            // A point clear of the last letter.
            let caretX = x + width + Int(scale.rounded())
            fillHaloedBar(IRect(caretX, top, bar, height), halo: halo, haloColor: haloColor, in: context)
        }
    }

    /// A one-pixel outline (1x screens) needs more opacity to read as an edge rather than a glow.
    private static func haloOpacity(_ halo: Int) -> Int { halo <= 1 ? 215 : Int((haloAlpha * 255).rounded()) }

    /// Draws the text with `halo` pixels of soft contrasting outline: the glyph
    /// coverage, spread around the pen, is laid down once at the halo's opacity so
    /// the stamps don't stack into a hard edge; then the ink goes on top.
    private func drawHaloedText(
        _ text: String, px: CGFloat, x: Int, top: Int, halo: Int, haloColor: UInt32, in context: CGContext
    ) {
        if halo > 0, let pixels = PixelBuffer(context) {
            // Two rings of stamps, the full width and half of it, so the outline is
            // even rather than eight separate lumps.
            func ring(_ r: Int) -> [(Int, Int)] {
                let d = Int((CGFloat(r) * 0.5.squareRoot()).rounded())
                return [(r, 0), (-r, 0), (0, r), (0, -r), (d, d), (d, -d), (-d, d), (-d, -d)]
            }
            let offsets = ring(halo) + ring(max(halo / 2, 1))
            let (bx, by) = (x - halo, top - halo)
            let bw = TextMetrics.width(text, px: px) + 2 * halo + 2
            let bh = Int((px * 1.4).rounded(.up)) + 2 * halo
            // Rasterise the glyph coverage once, then dilate across the ring offsets in memory
            // instead of allocating and rasterising 16 separate CoreText bitmaps.
            let base = TextPainter.coverage(
                text, px: px, x: x - bx, top: top - by, width: bw, height: bh
            )
            var mask = [UInt8](repeating: 0, count: max(bw * bh, 0))
            if base.count == bw * bh {
                for sy in 0..<bh {
                    let srcRow = sy * bw
                    for sx in 0..<bw {
                        let c = base[srcRow + sx]
                        guard c > 0 else { continue }
                        for (dx, dy) in offsets {
                            let tx = sx + dx
                            let ty = sy + dy
                            if tx >= 0, tx < bw, ty >= 0, ty < bh {
                                let dst = ty * bw + tx
                                if c > mask[dst] { mask[dst] = c }
                            }
                        }
                    }
                }
            }
            let ink = Ink.channels(haloColor)
            let opacity = Self.haloOpacity(halo)
            for (i, coverage) in mask.enumerated() where coverage > 0 {
                pixels.blend(x: bx + i % bw, y: by + i / bw, ink: ink, a: UInt8(Int(coverage) * opacity / 255))
            }
        }
        TextPainter.draw(text, px: px, x: x, top: top, color: color, in: context)
    }

    /// A solid bar in the ink with the same outline as the text beside it.
    private func fillHaloedBar(_ bar: IRect, halo: Int, haloColor: UInt32, in context: CGContext) {
        if halo > 0 {
            context.setFillColor(Self.cgColor(haloColor, alpha: CGFloat(Self.haloOpacity(halo)) / 255))
            context.fill(bar.inset(-halo).cgRect)
        }
        context.setFillColor(Self.cgColor(color))
        context.fill(bar.cgRect)
    }

    /// A text label's size in pixels: `textPoints(size / scale) * scale`.
    var labelPx: CGFloat { Annotation.textPoints(size: size / scale) * scale }

    /// A step badge's radius in pixels: `10 * scale + size * 2`.
    var stepRadius: CGFloat { 10 * scale + size * 2 }
}
