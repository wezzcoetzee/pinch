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

    public static let accent = rgb(10, 132, 255)
    public static let white = rgb(255, 255, 255)
    /// Overlay chrome: the toolbar, size label and magnifier panels.
    public static let panel = rgb(28, 28, 30)
    public static let panelHover = rgb(62, 62, 66)
    public static let panelEdge = rgb(80, 80, 86)
    /// Secondary text on panels.
    public static let hint = rgb(190, 190, 198)

    /// The HUD's check mark.
    public static let green = rgb(48, 209, 88)
    /// The HUD's exclamation mark.
    public static let orange = rgb(255, 159, 10)
    /// The ring that keeps a swatch visible when its colour matches the card.
    public static let swatchEdge = rgb(140, 140, 148)

    /// The bottom-centre messages (the HUD and the capture's hint and warning
    /// pills) share one shape: a capsule this tall, with text this size.
    public static let pillHeight: CGFloat = 32
    public static let pillText: CGFloat = 13

    /// Small label chips (the size label, hover names, pin readouts).
    public static let chipText: CGFloat = 11
    public static let chipPad: CGFloat = 6
    public static let chipHeight: CGFloat = 20
    public static let chipRadius: CGFloat = 6

    // The HUD card.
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
    /// A capsule, like the capture's hint pill in the same spot.
    public static var hudRadius: CGFloat { pillHeight / 2 }

    /// The card a copied text or colour is pinned as: light and dark paper.
    public struct CardColors: Sendable {
        public let paper: CGColor
        public let ink: CGColor
        public let soft: CGColor
    }

    public static func cardColors(dark: Bool) -> CardColors {
        dark
            ? CardColors(paper: rgb(44, 44, 46), ink: rgb(242, 242, 247), soft: rgb(160, 160, 168))
            : CardColors(paper: rgb(255, 254, 248), ink: rgb(28, 28, 30), soft: rgb(110, 110, 115))
    }
}
