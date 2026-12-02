import AppKit

/// Pinch's mark, crop corners around a pin head, as the menu bar's template image.
public enum MenuBarIcon {
    /// Points: 44 px on a 2x menu bar.
    public static let size: CGFloat = 22

    /// A black mark on transparent. As a template image the menu bar tints it.
    public static func image() -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            draw(in: rect)
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Draws the mark so it fills `rect` less a 3/44 inset, stroke included.
    static func draw(in rect: NSRect) {
        let inset = rect.width * 3 / 44
        let area = rect.insetBy(dx: inset, dy: inset)
        let width = area.width * 0.13
        let x = area.minX + width / 2
        let y = area.minY + width / 2
        let span = area.width - width
        let arm = span / 3

        NSColor.black.set()
        let corners = NSBezierPath()
        corners.move(to: NSPoint(x: x, y: y + arm))
        corners.line(to: NSPoint(x: x, y: y))
        corners.line(to: NSPoint(x: x + arm, y: y))
        corners.move(to: NSPoint(x: x + span, y: y + span - arm))
        corners.line(to: NSPoint(x: x + span, y: y + span))
        corners.line(to: NSPoint(x: x + span - arm, y: y + span))
        corners.lineWidth = width
        corners.lineCapStyle = .round
        corners.lineJoinStyle = .round
        corners.stroke()

        let radius = span * 0.2
        let half = area.width / 2
        NSBezierPath(ovalIn: NSRect(
            x: area.minX + half - radius, y: area.minY + half - radius,
            width: radius * 2, height: radius * 2)).fill()
    }
}
