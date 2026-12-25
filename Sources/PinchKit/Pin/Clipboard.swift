import AppKit
import ImageIO

/// What the clipboard holds that a pin can be made from: an image first, else text, which pins as a colour
/// swatch if it is a `#RRGGBB` colour.
public enum ClipboardContent {
    case image(CGImage)
    case text(String)
    case color(UInt32)

    /// Shown when the clipboard holds nothing a pin can be made from.
    public static let unsupported = Notice.problem("Clipboard has no image, text or colour")

    /// The content of `pasteboard`. An image that can't be read counts as no image,
    /// so its text still pins; blank text counts as no text.
    public static func read(from pasteboard: NSPasteboard = .general) -> ClipboardContent? {
        if let image = image(on: pasteboard) { return .image(image) }
        guard let text = pasteboard.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return Cards.parseHex(text).map(ClipboardContent.color) ?? .text(text)
    }

    /// The picture to pin: the image as it is, or a card drawn at `scale`.
    /// An image is pinned at `scale` too, as the screen it lands on shows it.
    public func card(scale: CGFloat, dark: Bool) -> PinCard? {
        let image: CGImage?
        switch self {
        case .image(let original): return PinCard(image: original, scale: scale, isCard: false)
        case .text(let text): image = Cards.text(text, scale: scale, dark: dark)
        case .color(let color): image = Cards.swatch(color, scale: scale, dark: dark)
        }
        return image.map { PinCard(image: $0, scale: scale, isCard: true) }
    }

    /// What to pin from `pasteboard`; nil when there is nothing to pin, which
    /// `unsupported` tells the user.
    public static func pinCard(
        from pasteboard: NSPasteboard = .general, scale: CGFloat, dark: Bool
    ) -> PinCard? {
        read(from: pasteboard)?.card(scale: scale, dark: dark)
    }

    private static func image(on pasteboard: NSPasteboard) -> CGImage? {
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            guard let data = pasteboard.data(forType: type),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { continue }
            return image
        }
        return nil
    }
}
