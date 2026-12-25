import CoreGraphics

/// A pixel loupe beside the cursor with its coordinates and colour. The grid fills a cream
/// rounded frame of fixed width, its corners concentric with the frame's and its white edge
/// reading on white content, and the crosshair is edged in black or white per cell, so it
/// reads on dark, light and yellow content alike.
///
/// Measurements are in points; the frame's width comes from them and the widest values it
/// can show (see `columns`).
enum Loupe {
    static let rows = 17
    static let cell: CGFloat = 7
    /// The gap between the panel's edge and the grid, which is also the grid's side and top
    /// margin: the panel's 10 pt rounding less this is the grid's. The text rows share it,
    /// less the grid's white edge, so the swatch's ring and the coordinates line up with
    /// the grid's sides.
    static let pad: CGFloat = 4
    static let radius: CGFloat = 6
    /// The colour swatch and its gap to the hex value.
    static let swatch: CGFloat = 12
    static let swatchGap: CGFloat = 6
    /// Between a value and the key label that copies it.
    static let keyGap: CGFloat = 4
    /// The least clear space between the hex row's key label and the coordinates.
    static let coordsGap: CGFloat = 12
    static let text: CGFloat = 11
    static let small: CGFloat = 10
    /// The keys that copy the colour as hex and as RGB.
    static let keys = ["C", "⇧C"]
    static let keyLabel = Chrome.panelEdge
    /// A faint line under and beside each cell, so flat colour still reads as a grid.
    private static let gridLine = 28
    private static let crosshairTint = 110

    /// How many columns of pixels the loupe shows at `scale`. The frame is sized once from
    /// the widest values it can ever hold, so it keeps one width as the cursor moves, and
    /// the grid fills it edge to edge: whole cells, an odd count so one stays at the centre.
    static func columns(scale: CGFloat) -> Int {
        let (text, small) = (Self.text * scale, Self.small * scale)
        func widest(_ alphabet: String, _ px: CGFloat) -> Character {
            alphabet.max { TextMetrics.width(String($0), px: px) < TextMetrics.width(String($1), px: px) } ?? "8"
        }
        let (hexDigit, d, s) = (widest("0123456789ABCDEF", text), widest("0123456789", text), widest("0123456789", small))
        let hex = "#" + String(repeating: hexDigit, count: 6)
        let rgb = "rgb(\(String(repeating: d, count: 3)), \(String(repeating: d, count: 3)), \(String(repeating: d, count: 3)))"
        let coords = "\(String(repeating: s, count: 4)), \(String(repeating: s, count: 4))"

        func key(_ i: Int) -> Int { TextMetrics.width(keys[i], px: small) + Toolbar.ui(keyGap, scale) }
        let hexRow = Toolbar.ui(swatch + swatchGap, scale) + TextMetrics.width(hex, px: text) + key(0)
            + Toolbar.ui(coordsGap, scale) + TextMetrics.width(coords, px: small)
        let rgbRow = TextMetrics.width(rgb, px: text) + key(1)
        let wanted = max(hexRow, rgbRow) + 2 * Chrome.hairline(scale: scale)
        let cell = Toolbar.ui(Self.cell, scale)
        return ((wanted + cell - 1) / cell) | 1
    }

    /// The size of the loupe's frame in pixels.
    static func size(columns: Int, scale: CGFloat) -> (w: Int, h: Int) {
        let cell = Toolbar.ui(Self.cell, scale)
        return (columns * cell + 2 * Toolbar.ui(pad, scale), Toolbar.ui(pad, scale) + rows * cell + Toolbar.ui(44, scale))
    }

    /// Where the loupe's frame goes for a cursor at `center` on a `canvas`: below and
    /// right of the cursor, or the other side of it where that would leave the screen.
    static func frame(center: Px, canvas: IRect, columns: Int, scale: CGFloat) -> IRect {
        let (w, h) = size(columns: columns, scale: scale)
        let gap = Toolbar.ui(22, scale)
        var (x, y) = (center.x + gap, center.y + gap)
        if x + w > canvas.w { x = center.x - gap - w }
        if y + h > canvas.h { y = center.y - gap - h }
        return IRect(x, y, w, h)
    }

    /// Pre-renders the static chrome of the loupe (drop shadow, rounded panel, and white grid plate)
    /// once per scale so mouse moves only repaint the magnified pixel grid and text.
    static func makeShell(width: Int, height: Int, frame: IRect, columns cols: Int, scale: CGFloat) -> CGImage? {
        guard let context = PixelContext.make(width: width, height: height) else { return nil }
        let ui = { (points: CGFloat) in Toolbar.ui(points, scale) }
        let (cell, pad, edge) = (ui(Self.cell), ui(Self.pad), Chrome.hairline(scale: scale))
        Chrome.shadow(context, frame, radius: CGFloat(ui(10)), scale: scale)
        Chrome.drawPanel(context, frame, radius: CGFloat(ui(10)), edge: edge)
        let grid = IRect(frame.x + pad, frame.y + pad, cols * cell, rows * cell)
        let radius = ui(Self.radius)
        Chrome.round(context, grid.inset(-edge), radius: CGFloat(radius + edge), color: Ink.white)
        return context.makeImage()
    }

    /// Draws the loupe for the cursor at `center` into `frame`, sampling `pixels`. Whatever
    /// lies outside the screen reads as black. `context` is a `PixelContext.make` bitmap
    /// with no further transform, and `frame` is in its pixels: the grid is written
    /// straight into its bytes, as a few thousand Core Graphics fills per move cost more
    /// than the rest of the overlay.
    static func draw(
        into context: CGContext, pixels: Pixels, center: Px, frame: IRect, columns cols: Int, scale: CGFloat,
        shell: CGImage? = nil, sampleContext: CGContext? = nil
    ) {
        guard let bitmap = PixelBuffer(context) else { return }
        let ui = { (points: CGFloat) in Toolbar.ui(points, scale) }
        let (cell, pad, edge) = (ui(Self.cell), ui(Self.pad), Chrome.hairline(scale: scale))
        let (width, height) = (cols * cell, rows * cell)

        // Sample the `cols × rows` patch around `center` in one small crop rather than
        // triggering a full-screen CPU copy of `pixels`.
        let patchContext = sampleContext ?? PixelContext.make(width: cols, height: rows)
        if let patchContext {
            patchContext.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            patchContext.fill(CGRect(x: 0, y: 0, width: cols, height: rows))
            pixels.draw(IRect(center.x - cols / 2, center.y - rows / 2, cols, rows), into: patchContext)
        }
        let patchBuffer = patchContext.flatMap(PixelBuffer.init)
        func sample(_ col: Int, _ row: Int) -> UInt32 {
            if let patchBuffer {
                let i = patchBuffer.offset(col, row)
                return Ink.rgb(Int(patchBuffer.bytes[i]), Int(patchBuffer.bytes[i + 1]), Int(patchBuffer.bytes[i + 2]))
            }
            let (sx, sy) = (center.x + col - cols / 2, center.y + row - rows / 2)
            return sx >= 0 && sy >= 0 && sx < pixels.width && sy < pixels.height ? pixels.color(x: sx, y: sy) : 0
        }

        let (midCol, midRow) = (cols / 2, rows / 2)
        let color = sample(midCol, midRow)
        let (hex, rgb) = (Ink.hex(color), Ink.rgbString(color))
        let coords = "\(center.x), \(center.y)"
        // The text rows start and end `edge` inside the grid, which puts the swatch's
        // outer ring on the grid's white edge.
        let (margin, rowHeight) = (pad + edge, ui(14))
        let (px, small) = (text * scale, Self.small * scale)
        let (x, y) = (frame.x, frame.y)

        let grid = IRect(x + pad, y + pad, width, height)
        let radius = ui(Self.radius)
        if let shell {
            // `context` is flipped; undo flip to blit the pre-rendered static shell 1:1.
            context.saveGState()
            context.translateBy(x: 0, y: CGFloat(context.height))
            context.scaleBy(x: 1, y: -1)
            context.interpolationQuality = .none
            context.draw(shell, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
            context.restoreGState()
        } else {
            Chrome.shadow(context, frame, radius: CGFloat(ui(10)), scale: scale)
            Chrome.drawPanel(context, frame, radius: CGFloat(ui(10)), edge: edge)
            // The white edge, as a plate under the grid so it follows the rounded corners.
            Chrome.round(context, grid.inset(-edge), radius: CGFloat(radius + edge), color: Ink.white)
        }
        func cellAt(_ col: Int, _ row: Int) -> IRect { IRect(grid.x + col * cell, grid.y + row * cell, cell, cell) }
        for row in 0..<rows {
            for col in 0..<cols {
                let (r, color) = (cellAt(col, row), sample(col, row))
                let line = Ink.isLight(color) ? 0 : Ink.white
                bitmap.fill(r, color)
                bitmap.tint(IRect(r.right - 1, r.y, 1, cell), line, alpha: gridLine)
                bitmap.tint(IRect(r.x, r.bottom - 1, cell, 1), line, alpha: gridLine)
            }
        }
        // The crosshair: a tint, with a 1 px line along both sides of each cell in
        // whichever of black and white contrasts with that cell.
        for col in 0..<cols where col != midCol {
            let r = cellAt(col, midRow)
            let line = Ink.isLight(sample(col, midRow)) ? 0 : Ink.white
            bitmap.tint(r, Chrome.accent, alpha: crosshairTint)
            bitmap.fill(IRect(r.x, r.y, cell, 1), line)
            bitmap.fill(IRect(r.x, r.bottom - 1, cell, 1), line)
        }
        for row in 0..<rows where row != midRow {
            let r = cellAt(midCol, row)
            let line = Ink.isLight(sample(midCol, row)) ? 0 : Ink.white
            bitmap.tint(r, Chrome.accent, alpha: crosshairTint)
            bitmap.fill(IRect(r.x, r.y, 1, cell), line)
            bitmap.fill(IRect(r.right - 1, r.y, 1, cell), line)
        }
        let centre = cellAt(midCol, midRow)
        Chrome.outline(context, centre.inset(-edge), thickness: edge, color: Chrome.panelEdge)
        Chrome.outline(context, centre, thickness: edge, color: Ink.white)
        roundCorners(bitmap, grid: grid, radius: radius, edge: edge)

        let (hexRow, rgbRow) = (grid.bottom + ui(6), grid.bottom + ui(24))
        // Two rings, a dark one against the colour and a light one outside it, so a
        // colour near the panel's own still reads as a chip.
        let swatch = IRect(x + margin, hexRow + ui(1), ui(Self.swatch), ui(Self.swatch))
        let inner = swatch.inset(-edge)
        let outer = inner.inset(-edge)
        Chrome.round(context, outer, radius: CGFloat(ui(4)), color: Ink.white)
        Chrome.round(context, inner, radius: CGFloat(ui(3)), color: 0)
        Chrome.round(context, swatch, radius: CGFloat(ui(2)), color: color)
        let hexX = x + margin + ui(Self.swatch + swatchGap)
        let rgbX = x + margin
        TextPainter.draw(
            hex, px: px, x: hexX, top: TextMetrics.centeredTop(boxY: hexRow, boxH: rowHeight, px: px),
            color: Chrome.panelEdge, in: context)
        TextPainter.draw(
            rgb, px: px, x: rgbX, top: TextMetrics.centeredTop(boxY: rgbRow, boxH: rowHeight, px: px),
            color: Chrome.hint, in: context)
        // Each key label follows its own value; the coordinates stand apart on the right.
        for (key, valueEnd, row) in [
            (keys[0], hexX + TextMetrics.width(hex, px: px), hexRow),
            (keys[1], rgbX + TextMetrics.width(rgb, px: px), rgbRow),
        ] {
            TextPainter.draw(
                key, px: small, x: valueEnd + ui(keyGap),
                top: TextMetrics.centeredTop(boxY: row, boxH: rowHeight, px: small), color: keyLabel, in: context)
        }
        let coordsX = x + frame.w - margin - TextMetrics.width(coords, px: small)
        TextPainter.draw(
            coords, px: small, x: coordsX, top: TextMetrics.centeredTop(boxY: hexRow, boxH: rowHeight, px: small),
            color: Chrome.hint, in: context)
    }

    /// Rounds the corners of `grid`, which was painted square over a white edge plate
    /// rounded to `radius + edge`: pixels outside the inner arc go back to the edge colour
    /// and those outside the outer arc to the panel's, both anti-aliased.
    static func roundCorners(_ bitmap: PixelBuffer, grid: IRect, radius: Int, edge: Int) {
        let r = CGFloat(radius)
        for dy in 0..<radius {
            for dx in 0..<radius {
                // How far the pixel's centre is past an arc of `radius` about the corner's centre.
                let fromCentre = hypot(r - CGFloat(dx) - 0.5, r - CGFloat(dy) - 0.5)
                func past(_ arc: CGFloat) -> Int { Int(min(max(fromCentre - arc + 0.5, 0), 1) * 255) }
                let (edgeAlpha, panelAlpha) = (past(r), past(r + CGFloat(edge)))
                if edgeAlpha == 0 { continue }
                for (x, y) in [
                    (grid.x + dx, grid.y + dy),
                    (grid.right - 1 - dx, grid.y + dy),
                    (grid.x + dx, grid.bottom - 1 - dy),
                    (grid.right - 1 - dx, grid.bottom - 1 - dy),
                ] {
                    let pixel = IRect(x, y, 1, 1)
                    bitmap.tint(pixel, Ink.white, alpha: edgeAlpha)
                    bitmap.tint(pixel, Chrome.panel, alpha: panelAlpha)
                }
            }
        }
    }
}
