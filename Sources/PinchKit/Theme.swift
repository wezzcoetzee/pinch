import CoreGraphics

/// Colours and sizes shared by the capture overlay, the HUD, pins and the toolbar.
/// Sizes are in points.
public enum Theme {
    /// An sRGB colour from 0-255 channels.
    public static func rgb(_ r: Int, _ g: Int, _ b: Int) -> CGColor {
        CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
    }

    /// An sRGB colour from 0xRRGGBB.
    public static func rgb(hex: UInt32) -> CGColor {
        rgb(Int(hex >> 16 & 0xFF), Int(hex >> 8 & 0xFF), Int(hex & 0xFF))
    }

    public static let accent = rgb(hex: Chrome.accent)
    public static let white = rgb(255, 255, 255)
    /// Overlay chrome: the toolbar, size label and magnifier panels.
    public static let panel = rgb(hex: Chrome.panel)
    public static let panelHover = rgb(hex: Chrome.panelHover)
    public static let panelEdge = rgb(hex: Chrome.panelEdge)
    /// Secondary text on panels.
    public static let hint = rgb(hex: Chrome.hint)

    /// The HUD's check mark.
    public static let green = rgb(90, 211, 157)
    /// The HUD's exclamation mark.
    public static let orange = rgb(255, 159, 10)
    /// The ring that keeps a swatch visible when its colour matches the card.
    public static let swatchEdge = panelEdge

    /// The bottom-centre messages (the HUD and the capture's hint and warning
    /// pills) share one shape: a panel this tall, with text this size.
    public static let pillHeight: CGFloat = 32
    public static let pillText: CGFloat = 13

    /// Small label chips (the size label, hover names, pin readouts).
    public static let chipText: CGFloat = 11
    public static let chipPad: CGFloat = 6
    public static let chipHeight: CGFloat = 20
    public static let chipRadius: CGFloat = 6

    public static let hudPad: CGFloat = 14
    /// The status mark's slot.
    public static let hudMark: CGFloat = 16
    /// How much of the mark's slot the Copy Text glyph fills; its corners would otherwise touch the disc.
    public static let hudReadingGlyph: CGFloat = 0.72
    /// A colour swatch sits in the mark's slot, a little smaller.
    public static let hudSwatch: CGFloat = 14
    public static let hudSwatchRadius: CGFloat = 4
    public static let hudGap: CGFloat = 8
    /// Distance above the bottom of the screen's visible frame (so above the Dock).
    public static let hudBottomMargin: CGFloat = 24
    public static var hudRadius: CGFloat { 9 }

    /// The card a copied text or colour is pinned as: paper and ink.
    public struct CardColors: Sendable {
        public let paper: CGColor
        public let ink: CGColor
        public let soft: CGColor
    }

    public static func cardColors(dark: Bool) -> CardColors {
        dark
            ? CardColors(paper: rgb(hex: 0xF5DB79), ink: panelEdge, soft: hint)
            : CardColors(paper: rgb(hex: 0xFFF096), ink: panelEdge, soft: hint)
    }
}
