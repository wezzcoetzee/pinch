import AppKit
import CoreGraphics
import Foundation
import Testing

@testable import PinchKit

/// Mac App Store marketing screenshots: 1440 x 900 points, rendered at 2x to the 2880 x 1800
/// App Store size. Each frame is a short headline with a grey line of detail, above or beside
/// the app's real drawing (the capture overlay, pins, HUD and setup window, driven through the
/// same code the app runs, over the made-up `Desktop`), on black. Drawn entirely offscreen.
/// Skipped unless `$APPSTORE_SCREENSHOTS_DIR` is set; run it with `scripts/appstore-screenshots.sh`.
@MainActor
@Suite struct AppStoreScreenshots {
    nonisolated static let outputDirectory = ProcessInfo.processInfo.environment["APPSTORE_SCREENSHOTS_DIR"].map {
        URL(fileURLWithPath: $0, isDirectory: true)
    }

    /// Where the words go relative to the picture.
    enum Arrangement {
        /// Headline across the top, the picture wide beneath it.
        case above
        /// Headline in a column on the left, the picture on the right.
        case beside
    }

    struct Frame {
        let id: String
        let headline: String
        let detail: String
        let arrangement: Arrangement
        let theme: PreviewTheme
        /// The pictures to show, side by side, drawn from the stage.
        let pictures: @MainActor (Stage) throws -> [CGImage]
    }

    /// A made-up desktop rendered at 3x, so a crop magnified on the canvas stays sharp.
    struct Stage {
        let desktop: Desktop
        let pictures: PinPreview.Pictures
    }

    static let canvas = CGSize(width: 1440, height: 900)
    /// Pixels per point of the rendered desktops.
    static let sourceScale: CGFloat = 3

    @Test(.enabled(if: outputDirectory != nil))
    func renderFrames() throws {
        let directory = try #require(Self.outputDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var stages: [PreviewTheme: Stage] = [:]
        for theme in PreviewTheme.allCases {
            let desktop = try #require(Desktop.make(theme, size: CGSize(width: 1440, height: 900), scale: Self.sourceScale))
            let pictures = try #require(PinPreview.pictures(on: desktop, dark: theme == .dark))
            stages[theme] = Stage(desktop: desktop, pictures: pictures)
        }
        for (index, frame) in Self.frames.enumerated() {
            let stage = try #require(stages[frame.theme])
            let image = try Self.compose(frame, pictures: try frame.pictures(stage))
            try #require(image.width == 2880 && image.height == 1800, "\(frame.id) rendered at \(image.width) x \(image.height)")
            try Snapshot.writePNG(image, to: directory.appendingPathComponent("\(index + 1)-\(frame.id).png"))
        }
    }
}

// MARK: - Frames

extension AppStoreScreenshots {
    private static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    /// The wide crop of the 1440 x 900 desktop that fills the picture box above the headline.
    private static func wide(_ image: CGImage, x: CGFloat, y: CGFloat, width: CGFloat = 900) throws -> CGImage {
        try crop(image, CGRect(x: x, y: y, width: width, height: width / aspectAbove))
    }

    private static func crop(_ image: CGImage, _ region: CGRect) throws -> CGImage {
        try #require(OverlayPreview.crop(image, to: region, scale: sourceScale))
    }

    private static func state(_ name: String) throws -> OverlayPreview.State {
        try #require(OverlayPreview.states.first { $0.name == name })
    }

    static let frames: [Frame] = [
        Frame(
            id: "capture", headline: "Capture and mark up.",
            detail: "Click a window or drag a region, then add boxes, arrows, steps and text. Return copies it.",
            arrangement: .above, theme: .light
        ) { stage in
            // The annotated state, as the overlay draws it.
            let shot = try OverlayPreview.render(try state("05-annotated"), on: stage.desktop).full
            return [try wide(shot, x: 50, y: 342)]
        },
        Frame(
            id: "pin", headline: "Pin anything above your windows.",
            detail: "Pins stay on top while you work. Scroll to zoom, hold ⌘ to fade one, lock it in place.",
            arrangement: .above, theme: .dark
        ) { stage in
            let pins = stage.pictures
            let all: [PinPreview.Placed] = [
                .init(image: pins.chart, at: p(300, 120), look: .init(focused: true)),
                .init(image: pins.text, at: p(80, 345), look: .init(isCard: true)),
                .init(image: pins.small, at: p(520, 350), look: .init(locked: true, badge: true)),
                .init(image: pins.swatch, at: p(900, 335), look: .init(isCard: true)),
            ]
            let shot = try PinPreview.compose(all, on: stage.desktop)
            return [try wide(shot, x: 40, y: 80, width: 1040)]
        },
        Frame(
            id: "loupe", headline: "Pixel-precise selection.",
            detail: "The loupe magnifies the pixels under the cursor. C copies the colour as HEX, ⇧C as RGB.",
            arrangement: .beside, theme: .dark
        ) { stage in
            let shot = try OverlayPreview.render(try state("12-loupe"), on: stage.desktop).full
            return [try crop(shot, CGRect(x: 118, y: 280, width: 412, height: 400))]
        },
        Frame(
            id: "text", headline: "Copy text from anything.",
            detail: "Press ⇧T over a selection or a window. Pinch reads the text on your Mac and copies it.",
            arrangement: .above, theme: .light
        ) { stage in
            let d = try Driver(stage.desktop, cursor: p(150, 300))
            d.drag(p(108, 205), p(848, 300)).at(p(1070, 520))
            let screen = try d.render()
            let region = CGRect(x: 60, y: 155, width: 900, height: 900 / aspectAbove)
            let summary = Exporter.textSummary(
                "Visits grew through the week and peaked on Friday, with most readers arriving from search. Saturday was the\nquietest day. Export the figures as a spreadsheet, or share the link with the rest of the team before Monday's\nmeeting.")
            let shot = try crop(screen, region)
            return [try addHUD(.success(summary), to: shot, scale: sourceScale, bottom: 22)]
        },
        Frame(
            id: "clipboard", headline: "Pin the clipboard.",
            detail: "Text, images and #RRGGBB colours become pins with ⌃2, ready to keep beside your work.",
            arrangement: .above, theme: .dark
        ) { stage in
            let pins = stage.pictures
            let all: [PinPreview.Placed] = [
                .init(image: pins.text, at: p(110, 600), look: .init(isCard: true)),
                .init(image: pins.small, at: p(500, 590)),
                .init(image: pins.swatch, at: p(900, 560), look: .init(isCard: true)),
            ]
            let shot = try PinPreview.compose(all, on: stage.desktop)
            let strip = try wide(shot, x: 70, y: 455, width: 1000)
            return [try addHUD(.success(Notice.firstPin), to: strip, scale: sourceScale, bottom: 110)]
        },
        Frame(
            id: "setup", headline: "Set up in a minute.",
            detail: "One permission, a check that your shortcuts are free, then your first capture.",
            arrangement: .above, theme: .dark
        ) { _ in
            let states = ChromePreview.setupStates
            @MainActor func step(_ name: String) throws -> CGImage {
                let state = try #require(states.first { $0.name == name })
                return try ChromePreview.setup(state, scale: sourceScale)
            }
            return [try step("3-shortcuts-free"), try step("4-try-it")]
        },
    ]
}

// MARK: - Composition

extension AppStoreScreenshots {
    /// The picture box under the headline, in points from the canvas's top-left.
    private static let boxAbove = CGRect(x: 96, y: 290, width: 1248, height: 550)
    private static let aspectAbove = boxAbove.width / boxAbove.height
    /// The picture box to the right of the text column.
    private static let boxBeside = CGRect(x: 612, y: 96, width: 732, height: 708)

    static func compose(_ frame: Frame, pictures: [CGImage]) throws -> CGImage {
        let (w, h) = (Int(canvas.width * 2), Int(canvas.height * 2))
        guard let context = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Snapshot.Failure(reason: "no canvas") }
        context.interpolationQuality = .high
        context.scaleBy(x: 2, y: 2)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(origin: .zero, size: canvas))

        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.current = previous }

        /// `top`-based rectangle to the context's y-up one.
        func up(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: canvas.height - r.maxY, width: r.width, height: r.height) }
        func words(_ text: String, size: CGFloat, weight: NSFont.Weight, white: CGFloat, kern: CGFloat, spacing: CGFloat, in r: CGRect) -> CGFloat {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = spacing
            let string = NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: weight), .kern: kern, .paragraphStyle: style,
                .foregroundColor: NSColor(white: white, alpha: 1),
            ])
            let height = ceil(string.boundingRect(
                with: CGSize(width: r.width, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin).height)
            string.draw(with: up(CGRect(x: r.minX, y: r.minY, width: r.width, height: height)), options: .usesLineFragmentOrigin)
            return height
        }

        let box: CGRect
        switch frame.arrangement {
        case .above:
            let used = words(frame.headline, size: 72, weight: .bold, white: 1, kern: -1.4, spacing: 0,
                             in: CGRect(x: 96, y: 76, width: 1248, height: 100))
            _ = words(frame.detail, size: 26, weight: .regular, white: 0.64, kern: 0, spacing: 6,
                      in: CGRect(x: 96, y: 76 + used + 14, width: 1060, height: 100))
            box = boxAbove
        case .beside:
            let used = words(frame.headline, size: 68, weight: .bold, white: 1, kern: -1.3, spacing: 0,
                             in: CGRect(x: 96, y: 250, width: 460, height: 300))
            _ = words(frame.detail, size: 26, weight: .regular, white: 0.64, kern: 0, spacing: 6,
                      in: CGRect(x: 96, y: 250 + used + 22, width: 440, height: 300))
            box = boxBeside
        }

        // The pictures side by side, as large as the box allows, centred in it.
        let gap: CGFloat = 24
        let aspects = pictures.map { CGFloat($0.width) / CGFloat($0.height) }
        let height = min(box.height, (box.width - gap * CGFloat(pictures.count - 1)) / aspects.reduce(0, +))
        var x = box.midX - (aspects.reduce(0, +) * height + gap * CGFloat(pictures.count - 1)) / 2
        let top = box.midY - height / 2
        for (picture, aspect) in zip(pictures, aspects) {
            let rect = up(CGRect(x: x, y: top, width: aspect * height, height: height))
            let shape = CGPath(roundedRect: rect, cornerWidth: 14, cornerHeight: 14, transform: nil)
            context.saveGState()
            context.addPath(shape)
            context.clip()
            context.draw(picture, in: rect)
            context.restoreGState()
            context.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 14, cornerHeight: 14, transform: nil))
            context.setStrokeColor(CGColor(gray: 1, alpha: 0.16))
            context.setLineWidth(1)
            context.strokePath()
            x += aspect * height + gap
        }
        guard let image = context.makeImage() else { throw Snapshot.Failure(reason: "no image") }
        return image
    }

    /// `notice` as the HUD draws it, centred `bottom` points above the foot of `image`.
    static func addHUD(_ notice: Notice, to image: CGImage, scale: CGFloat, bottom: CGFloat) throws -> CGImage {
        let card = try Snapshot.image(of: HUDCard.layer(for: notice, scale: scale), scale: scale)
        guard let context = ChromePreview.bitmap(width: image.width, height: image.height) else {
            throw Snapshot.Failure(reason: "no bitmap")
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.draw(card, in: CGRect(
            x: ((CGFloat(image.width) - CGFloat(card.width)) / 2).rounded(), y: (bottom * scale).rounded(),
            width: CGFloat(card.width), height: CGFloat(card.height)))
        guard let result = context.makeImage() else { throw Snapshot.Failure(reason: "no image") }
        return result
    }
}
