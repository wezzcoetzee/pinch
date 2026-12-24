import AppKit
import CoreText

// Measuring and drawing one line of system-font
// (SF) text into a pixel bitmap. Measuring and drawing share one font and one
// layout, so hit-testing, layout and pixels agree.

public enum TextWeight: Hashable, Sendable {
    case regular, semibold, bold
}

/// Caches `CTFont` instances by size and weight so repeated text measurements and
/// loupe/chrome draws don't look up the system font descriptor on every call.
private final class FontCache: @unchecked Sendable {
    static let shared = FontCache()
    private struct Key: Hashable {
        let pxBits: UInt64
        let weight: TextWeight
    }
    private let lock = NSLock()
    private var entries: [Key: CTFont] = [:]

    func font(px: CGFloat, weight: TextWeight) -> CTFont {
        let key = Key(pxBits: Double(px).bitPattern, weight: weight)
        lock.lock()
        if let cached = entries[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let appKitWeight: NSFont.Weight = switch weight {
        case .regular: .regular
        case .semibold: .semibold
        case .bold: .bold
        }
        let created = NSFont.systemFont(ofSize: px, weight: appKitWeight) as CTFont
        lock.lock()
        entries[key] = created
        lock.unlock()
        return created
    }
}

/// The system font at `px` pixels per em. SF is a variable font; AppKit picks the
/// point on its weight axis.
private func font(px: CGFloat, weight: TextWeight) -> CTFont {
    FontCache.shared.font(px: px, weight: weight)
}

private func line(_ text: String, px: CGFloat, weight: TextWeight) -> CTLine {
    // Without this Core Text paints black rather than the context's fill colour.
    let attributes: [NSAttributedString.Key: Any] = [
        .font: font(px: px, weight: weight),
        NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
    ]
    let attributed = NSAttributedString(string: text, attributes: attributes)
    return CTLineCreateWithAttributedString(attributed)
}

/// Text measuring that matches `TextPainter` exactly, so layout, hit-testing and
/// drawing agree. It uses the system font (SF).
public enum TextMetrics {
    /// The advance width in pixels of `text` at `px` pixels per em.
    public static func width(_ text: String, px: CGFloat, weight: TextWeight = .regular) -> Int {
        Int(CTLineGetTypographicBounds(line(text, px: px, weight: weight), nil, nil, nil).rounded())
    }

    /// The font's ascent in pixels at `px`.
    public static func ascent(px: CGFloat) -> CGFloat {
        CTFontGetAscent(font(px: px, weight: .regular))
    }

    /// The top (y of the line box) that centres a line of `px` text in the box
    /// `boxY ..< boxY + boxH`: it centres the capitals.
    public static func centeredTop(boxY: Int, boxH: Int, px: CGFloat) -> Int {
        boxY + boxH / 2 + Int(px * 0.36) - Int(ascent(px: px))
    }
}

/// Draws text into a flipped pixel context (see `PixelContext.make`).
public enum TextPainter {
    /// Draws one line of `text` with its line box's top-left at (`x`, `top`),
    /// blending `color` at `alpha` (0...1).
    public static func draw(
        _ text: String, px: CGFloat, x: Int, top: Int, color: UInt32, alpha: CGFloat = 1,
        weight: TextWeight = .regular, in context: CGContext
    ) {
        guard !text.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }
        let (r, g, b) = Ink.channels(color)
        // Grayscale coverage, as in the rest of the drawing: no LCD-style smoothing, which
        // would thicken glyphs and fringe them on translucent bitmaps.
        context.setShouldSmoothFonts(false)
        context.setShouldAntialias(true)
        context.setShouldSubpixelPositionFonts(true)
        context.setFillColor(CGColor(
            srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: alpha
        ))
        // The context is flipped; flip the glyphs back upright.
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: CGFloat(x), y: CGFloat(top) + TextMetrics.ascent(px: px))
        CTLineDraw(line(text, px: px, weight: weight), context)
    }

    /// The glyph coverage (0-255 per pixel, row-major, `width` x `height`) of `text`
    /// drawn with its line box's top-left at (`x`, `top`). Pixels off the mask are dropped.
    static func coverage(
        _ text: String, px: CGFloat, x: Int, top: Int, weight: TextWeight = .regular,
        width: Int, height: Int
    ) -> [UInt8] {
        guard width > 0, height > 0,
              let mask = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
              )
        else { return [] }
        mask.translateBy(x: 0, y: CGFloat(height))
        mask.scaleBy(x: 1, y: -1)
        draw(text, px: px, x: x, top: top, color: Ink.white, weight: weight, in: mask)
        guard let data = mask.data else { return [] }
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height))
    }
}
