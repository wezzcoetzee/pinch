import AppKit
import CoreText

/// A picture ready to pin, and the pixels per point it is at.
public struct PinCard {
    public let image: CGImage
    public let scale: CGFloat
    public let isCard: Bool
}

/// The cards a copied text or colour is pinned as. Sizes are in points, drawn at `scale` pixels per point.
public enum Cards {
    /// A long text is cut at this many lines, and a long line at this many characters,
    /// each cut marked with "…".
    static let maxLines = 60
    static let maxChars = 160

    /// A colour from `#RRGGBB` or `RRGGBB`, ignoring surrounding whitespace.
    /// Unlike a plain radix parse, it refuses a sign.
    public static func parseHex(_ text: String) -> UInt32? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard digits.utf8.count == 6, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isHexDigit) else {
            return nil
        }
        return UInt32(digits, radix: 16)
    }

    /// The lines of `text` as a card shows them: tabs as four spaces, long lines and
    /// a long text cut. Splits on line breaks (no empty line after a final newline).
    static func lines(of text: String) -> [String] {
        var source = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" })
        if source.last?.isEmpty == true { source.removeLast() }
        var lines = source.prefix(maxLines).map { line -> String in
            let line = String(line).replacingOccurrences(of: "\t", with: "    ")
            guard line.count > maxChars else { return line }
            return String(line.prefix(maxChars)) + "…"
        }
        if source.count > maxLines { lines.append("…") }
        return lines
    }

    /// Lines of `text` on paper, matching the system appearance (`dark`).
    public static func text(_ text: String, scale: CGFloat, dark: Bool) -> CGImage? {
        let (px, pad, lineH) = (14 * scale, Int(12 * scale), Int(20 * scale))
        let colors = Theme.cardColors(dark: dark)
        let font = NSFont(name: "Georgia", size: px) ?? .systemFont(ofSize: px)
        let lines = lines(of: text).map {
            CTLineCreateWithAttributedString(NSAttributedString(string: $0, attributes: [
                .font: font, .foregroundColor: colors.ink.nsColor,
            ]))
        }
        let width = lines.map { Int(ceil(CTLineGetTypographicBounds($0, nil, nil, nil))) }.max() ?? 0
        let height = max(lines.count, 1) * lineH + 2 * pad
        return card(width: width + 2 * pad, height: height, paper: colors.paper) { context in
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            for (i, line) in lines.enumerated() {
                context.textPosition = CGPoint(x: pad, y: pad + i * lineH + Int(15 * scale))
                CTLineDraw(line, context)
            }
        }
    }

    /// A colour sample with its HEX and RGB values.
    public static func swatch(_ color: UInt32, scale: CGFloat, dark: Bool) -> CGImage? {
        let (width, swatchH, labelH) = (Int(150 * scale), Int(72 * scale), Int(50 * scale))
        let (px, pad, lineH) = (13 * scale, Int(10 * scale), Int(19 * scale))
        let colors = Theme.cardColors(dark: dark)
        return card(width: width, height: swatchH + labelH, paper: Theme.panel) { context in
            context.setFillColor(Theme.rgb(hex: color))
            context.fill(CGRect(x: 0, y: 0, width: width, height: swatchH))
            Chrome.fill(context, IRect(0, swatchH, width, Chrome.hairline(scale: scale)), color: Chrome.panelEdge)
            let first = swatchH + (labelH - 2 * lineH) / 2
            let firstTop = TextMetrics.centeredTop(boxY: first, boxH: lineH, px: px)
            TextPainter.draw(Ink.hex(color), px: px, x: pad, top: firstTop, color: colors.ink.packed, weight: .semibold, in: context)
            let secondTop = TextMetrics.centeredTop(boxY: first + lineH, boxH: lineH, px: px)
            TextPainter.draw(Ink.rgbString(color), px: px, x: pad, top: secondTop, color: colors.soft.packed, in: context)
        }
    }

    /// A `width` x `height` bitmap filled with `paper`, then drawn on in pixel coordinates.
    private static func card(
        width: Int, height: Int, paper: CGColor, draw: (CGContext) -> Void
    ) -> CGImage? {
        guard let context = PixelContext.make(width: width, height: height) else { return nil }
        context.setFillColor(paper)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw(context)
        return context.makeImage()
    }
}

private extension CGColor {
    /// 0xRRGGBB of an sRGB colour from `Theme.rgb`.
    var packed: UInt32 {
        let c = components ?? []
        guard c.count >= 3 else { return 0 }
        return Ink.rgb(Int((c[0] * 255).rounded()), Int((c[1] * 255).rounded()), Int((c[2] * 255).rounded()))
    }
}
