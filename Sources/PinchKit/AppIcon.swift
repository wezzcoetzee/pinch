import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum AppIcon {
    /// The iconset files `iconutil` expects: points and scale, so 16, 16@2x ... 512@2x.
    public static let iconsetFiles: [(name: String, pixels: Int)] = [16, 32, 128, 256, 512].flatMap { points in
        [(1, ""), (2, "@2x")].map { scale, suffix in
            ("icon_\(points)x\(points)\(suffix).png", points * scale)
        }
    }

    /// Draws the icon into a square `size` canvas, y down.
    static func draw(in context: CGContext, size: CGFloat) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: 0, y: size)
        context.scaleBy(x: 1, y: -1)

        let body = CGRect(x: size * 0.1, y: size * 0.1, width: size * 0.8, height: size * 0.8)
        let radius = body.width * 0.225
        context.setFillColor(Theme.panelEdge)
        context.addPath(CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.fillPath()
        let edge = max(1, size * 0.035)
        context.setFillColor(Theme.accent)
        context.addPath(CGPath(roundedRect: body.insetBy(dx: edge, dy: edge), cornerWidth: radius - edge,
                               cornerHeight: radius - edge, transform: nil))
        context.fillPath()

        let span = body.width * 0.56
        let origin = size / 2 - span / 2
        drawMark(in: context, area: CGRect(x: origin, y: origin, width: span, height: span), color: Theme.panelEdge)
    }

    /// The icon at `pixels` x `pixels`.
    static func image(pixels: Int) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        draw(in: context, size: CGFloat(pixels))
        return context.makeImage()
    }

    static func png(pixels: Int) -> Data? {
        let data = NSMutableData()
        guard let image = image(pixels: pixels),
              let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// The mark: crop corners around a pin head, filling the square `area`, stroke included.
    /// Same geometry as `MenuBarIcon.draw`, which hard-codes black.
    private static func drawMark(in context: CGContext, area: CGRect, color: CGColor) {
        let width = area.width * 0.13
        let x = area.minX + width / 2
        let y = area.minY + width / 2
        let span = area.width - width
        let arm = span / 3

        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.move(to: CGPoint(x: x, y: y + arm))
        context.addLine(to: CGPoint(x: x, y: y))
        context.addLine(to: CGPoint(x: x + arm, y: y))
        context.move(to: CGPoint(x: x + span, y: y + span - arm))
        context.addLine(to: CGPoint(x: x + span, y: y + span))
        context.addLine(to: CGPoint(x: x + span - arm, y: y + span))
        context.strokePath()

        let radius = span * 0.2
        let half = area.width / 2
        context.fillEllipse(in: CGRect(
            x: area.minX + half - radius, y: area.minY + half - radius,
            width: radius * 2, height: radius * 2))
    }

    private static let colorSpace = CGColorSpaceCreateDeviceRGB()
}
