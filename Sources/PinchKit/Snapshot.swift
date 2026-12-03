import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Renders a layer tree offscreen, so tests can look at what the UI draws without
/// putting a window on screen.
@MainActor
public enum Snapshot {
    public struct Failure: Error { public let reason: String }

    /// `layer` drawn at `scale` pixels per point, `padding` points of `background`
    /// (transparent if nil) around it. The layer's bottom-left is at the padding.
    public static func image(
        of layer: CALayer,
        scale: CGFloat,
        padding: CGFloat = 0,
        background: CGColor? = nil
    ) throws -> CGImage {
        let width = Int(ceil((layer.bounds.width + 2 * padding) * scale))
        let height = Int(ceil((layer.bounds.height + 2 * padding) * scale))
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { throw Failure(reason: "no bitmap for \(layer.bounds.size)") }

        if let background {
            context.setFillColor(background)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        if layer.isGeometryFlipped {
            // Top-down, as the flipped view it is shown in draws it.
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
        }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: padding, y: padding)
        CATransaction.flush()
        layer.render(in: context)
        guard let image = context.makeImage() else { throw Failure(reason: "no image") }
        return image
    }

    public static func writePNG(_ image: CGImage, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil
        ) else { throw Failure(reason: "cannot write \(url.path)") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure(reason: "cannot write \(url.path)") }
    }
}
