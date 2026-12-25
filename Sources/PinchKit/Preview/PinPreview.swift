import CoreGraphics
import Foundation

// Renders pins to PNGs without opening a window: each pin
// state sits on the made-up desktop, drawn through the layer tree the real window shows
// (`PinLayers`), with a faded pin's readout floating above it as the HUD's chip.

@MainActor
enum PinPreview {
    /// A pin laid on the desktop: its picture, where its top-left goes (points) and how it looks.
    struct Placed {
        var image: CGImage
        var at: CGPoint
        var look = PinLayers.Look()
        var opacity: CGFloat = 1
        /// The chip a faded pin shows in a window of its own, so the fade doesn't reach it.
        var floating: String?
    }

    /// One state: a file name and the pins in it. The picture is cropped around the first.
    struct State {
        let name: String
        let caption: String
        let pins: (Pictures) -> [Placed]
    }

    /// The pictures the states are made from, at one desktop's size.
    struct Pictures {
        let chart: CGImage
        let small: CGImage
        let text: CGImage
        let swatch: CGImage
    }

    static let states: [State] = [
        // An image pin, focused: the accent edge.
        State(name: "image", caption: "An image pin, focused: the accent edge") { [Placed(image: $0.chart, at: CGPoint(x: 600, y: 140), look: .init(focused: true))] },
        // A text card.
        State(name: "text", caption: "A text card, from the clipboard or Pin Clipboard") { [Placed(image: $0.text, at: CGPoint(x: 120, y: 660), look: .init(isCard: true))] },
        // A colour swatch.
        State(name: "swatch", caption: "A colour swatch with its HEX and RGB values") { [Placed(image: $0.swatch, at: CGPoint(x: 1240, y: 420), look: .init(isCard: true))] },
        // Locked, with the pointer over it: the orange edge and the badge.
        State(name: "locked", caption: "Locked, pointer over it: orange edge and padlock") {
            [Placed(image: $0.small, at: CGPoint(x: 120, y: 420), look: .init(locked: true, badge: true))]
        },
        // Locked and focused, just zoomed: the readout chip along the bottom.
        State(name: "readout", caption: "Locked and just zoomed: the readout along the bottom") {
            [Placed(
                image: $0.chart, at: CGPoint(x: 600, y: 140),
                look: .init(locked: true, focused: true, readout: .init(full: "150% · 0 resets", short: "150%")))]
        },
        // Faded to 60%: the window fades and its readout floats above it at full opacity.
        State(name: "faded", caption: "Faded to 60%: its readout floats above at full opacity") {
            [Placed(image: $0.small, at: CGPoint(x: 980, y: 560), opacity: 0.6, floating: "Opacity 60% · 0 resets")]
        },
    ]

    /// Points of desktop kept around the first pin in each picture.
    static let margin: CGFloat = 40

    /// `state` on `desktop`, cropped to `margin` points around its first pin.
    static func render(_ state: State, on desktop: Desktop, pictures: Pictures) throws -> CGImage {
        let pins = state.pins(pictures)
        let image = try compose(pins, on: desktop)
        let region = try layout(pins[0], on: desktop).insetBy(dx: -margin, dy: -margin)
        return OverlayPreview.crop(image, to: region, scale: desktop.scale) ?? image
    }

    /// The whole desktop with every state's pins on it.
    static func renderAll(on desktop: Desktop, pictures: Pictures) throws -> CGImage {
        try compose(states.flatMap { $0.pins(pictures) }, on: desktop)
    }

    /// Renders every state on every desktop into `directory` as `pin-<state>-<theme>-<scale>x.png`,
    /// and the whole desktop with every state as `pin-all-<theme>-<scale>x.png`. Returns the files written.
    @discardableResult
    static func write(to directory: URL) throws -> [URL] {
        var written: [URL] = []
        for theme in PreviewTheme.allCases {
            for (scale, size) in OverlayPreview.sizes {
                guard let desktop = Desktop.make(theme, size: size, scale: scale),
                      let pictures = pictures(on: desktop, dark: theme == .dark)
                else { throw Snapshot.Failure(reason: "no desktop for \(theme.name) at \(scale)x") }
                let suffix = "\(theme.name)-\(Int(scale))x"
                for state in states {
                    let file = directory.appendingPathComponent("pin-\(state.name)-\(suffix).png")
                    try Snapshot.writePNG(try render(state, on: desktop, pictures: pictures), to: file)
                    written.append(file)
                }
                let file = directory.appendingPathComponent("pin-all-\(suffix).png")
                try Snapshot.writePNG(try renderAll(on: desktop, pictures: pictures), to: file)
                written.append(file)
            }
        }
        return written
    }

    /// The pictures for `desktop`: the chart on its page, halved, and the two cards.
    static func pictures(on desktop: Desktop, dark: Bool) -> Pictures? {
        let scale = desktop.scale
        let region = CGRect(x: 118 * scale, y: 400 * scale, width: 700 * scale, height: 190 * scale)
        guard let chart = desktop.image.cropping(to: region),
              let small = resized(chart, to: (chart.width / 2, chart.height / 2)),
              let text = Cards.text(
                  "Meeting moved to Thursday, 3pm\nRoom 4B · bring the printed mocks",
                  scale: scale, dark: dark),
              let swatch = Cards.swatch(Ink.rgb(10, 132, 255), scale: scale, dark: dark)
        else { return nil }
        return Pictures(chart: chart, small: small, text: text, swatch: swatch)
    }

    /// Where `pin` sits on `desktop`, in points. The pins are laid out for the 1440 pt desktop;
    /// they are kept on a smaller one.
    static func layout(_ pin: Placed, on desktop: Desktop) throws -> CGRect {
        let scale = desktop.scale
        let size = CGSize(width: CGFloat(pin.image.width) / scale, height: CGFloat(pin.image.height) / scale)
        return CGRect(
            x: min(pin.at.x, desktop.size.width - size.width - 20),
            y: min(pin.at.y, desktop.size.height - size.height - 90),
            width: size.width, height: size.height)
    }

    /// `pins` drawn over the desktop, in order.
    static func compose(_ pins: [Placed], on desktop: Desktop) throws -> CGImage {
        let scale = desktop.scale
        let (w, h) = (desktop.image.width, desktop.image.height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Snapshot.Failure(reason: "no bitmap for the desktop") }
        context.draw(desktop.image, in: CGRect(x: 0, y: 0, width: w, height: h))
        for pin in pins {
            let rect = try layout(pin, on: desktop)
            // CGContext is y up; the layout is from the top.
            let target = CGRect(
                x: (rect.minX * scale).rounded(), y: CGFloat(h) - (rect.maxY * scale).rounded(),
                width: CGFloat(pin.image.width), height: CGFloat(pin.image.height))
            context.setAlpha(pin.opacity)
            context.draw(try draw(pin, scale: scale), in: target)
            context.setAlpha(1)
            if let readout = pin.floating {
                let chip = try Snapshot.image(of: HUDCard.layer(for: .chip(readout), scale: scale), scale: scale)
                context.draw(chip, in: CGRect(
                    x: target.minX + (target.width - CGFloat(chip.width)) / 2,
                    y: target.minY + (PinLayers.chipMargin * scale).rounded(),
                    width: CGFloat(chip.width), height: CGFloat(chip.height)))
            }
        }
        guard let image = context.makeImage() else { throw Snapshot.Failure(reason: "no image") }
        return image
    }

    /// The pin's window content: its picture with the edge, badge and chip.
    static func draw(_ pin: Placed, scale: CGFloat) throws -> CGImage {
        let layers = PinLayers()
        layers.setImage(pin.image)
        layers.update(
            size: CGSize(width: CGFloat(pin.image.width) / scale, height: CGFloat(pin.image.height) / scale),
            scale: scale, look: pin.look)
        return try Snapshot.image(of: layers.root, scale: scale)
    }

    /// `image` redrawn at `size` pixels, smoothly.
    private static func resized(_ image: CGImage, to size: (Int, Int)) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: size.0, height: size.1, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: size.0, height: size.1))
        return context.makeImage()
    }
}
