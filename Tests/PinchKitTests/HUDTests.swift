import AppKit
import Testing
@testable import PinchKit

@MainActor
@Suite struct HUDTests {
    static let scale: CGFloat = 2

    /// Where `swift test` writes the HUD in each kind, for looking at.
    static let previews = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".build/preview")

    static let kinds: [(name: String, notice: Notice)] = [
        ("success", .success("Copied")),
        ("problem", .problem("Couldn't save to Desktop")),
        ("plain", .plain("Copied")),
        ("busy", .busy("Saving…")),
        ("reading", .reading),
        ("swatch", .swatch("Copied #0A84FF", color: 0x0A84FF)),
        ("chip", .chip("320 × 180")),
        ("long", .problem(String(repeating: "A very long error message. ", count: 10))),
    ]

    // MARK: Size

    @Test func theCardFitsItsMessageAndMarksGrowIt() {
        func size(_ n: Notice) -> CGSize { HUDCard.size(for: n, scale: Self.scale) }
        let plain = size(.plain("Copied"))
        let marked = size(.success("Copied"))
        #expect(plain.height == 32)
        #expect(marked.width - plain.width == Theme.hudMark + Theme.hudGap)
        // The reading mark takes the result's mark's room, so the text doesn't move.
        #expect(size(.reading).width - size(.plain(Notice.readingText)).width == Theme.hudMark + Theme.hudGap)
        #expect(size(.swatch("Copied", color: 0)) == marked)
        #expect(size(.problem(String(repeating: "x", count: 500))).width < 600, "long text is cut")
        #expect(size(.chip("320 × 180")).height == Theme.chipHeight)
    }

    @Test func theWidthLandsOnWholePixels() {
        let width = HUDCard.size(for: .success("Copied · 12 × 7"), scale: 3).width
        #expect((width * 3).rounded() == width * 3)
    }

    // MARK: Placement

    @Test func aScreenMessageSitsAboveTheDockAtTheBottomCentre() throws {
        let free = CGRect(x: 100, y: 80, width: 1000, height: 700)
        let origin = try #require(HUDPlace.origin(size: CGSize(width: 200, height: 32), place: .screen(under: nil), free: free))
        #expect(origin == CGPoint(x: 500, y: 80 + Theme.hudBottomMargin))
        #expect(HUDPlace.origin(size: .zero, place: .screen(under: nil), free: nil) == nil)
    }

    @Test func anAboveMessageIsCentredOnXWithItsBottomEdgeAtBottom() {
        let origin = HUDPlace.origin(size: CGSize(width: 100, height: 20), place: .above(x: 300, bottom: 50), free: nil)
        #expect(origin == CGPoint(x: 250, y: 50))
    }

    // MARK: Drawing

    /// The pixel at (`x`, `y`) points from the image's top-left, as 0-255 RGBA.
    func pixel(_ image: CGImage, x: CGFloat, y: CGFloat) throws -> [Int] {
        var bytes = [UInt8](repeating: 0, count: 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let px = Int(x * Self.scale), py = Int(y * Self.scale)
        let cropped = try #require(image.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)))
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return bytes.map(Int.init)
    }

    func render(_ notice: Notice) throws -> CGImage {
        try Snapshot.image(of: HUDCard.layer(for: notice, scale: Self.scale), scale: Self.scale)
    }

    @Test func marksAndColoursComeOutOfTheDrawing() throws {
        // The disc's left edge is clear of the glyph: slot starts at the pad, 16 wide, centred.
        let discX = Theme.hudPad + 1.5, midY: CGFloat = 16
        #expect(try pixel(render(.success("Copied")), x: discX, y: midY) == [90, 211, 157, 255])
        #expect(try pixel(render(.problem("Oops")), x: discX, y: midY) == [255, 159, 10, 255])
        #expect(try pixel(render(.reading), x: discX, y: midY) == [255, 232, 154, 255])
        // No mark: the panel colour is there instead, above where the text sits.
        #expect(try pixel(render(.plain("Copied")), x: discX, y: 5) == [255, 249, 233, 255])
        // A swatch shows its colour in the middle of its slot.
        let swatch = try render(.swatch("Copied #0A84FF", color: 0x0A84FF))
        #expect(try pixel(swatch, x: Theme.hudPad + 8, y: midY) == [10, 132, 255, 255])
        // And its ring where the swatch's edge is.
        #expect(try pixel(swatch, x: Theme.hudPad + 1.25, y: midY) == [33, 27, 26, 255])
    }

    @Test func theCapsuleHasAnEdgeHairlineAndClearCorners() throws {
        let image = try render(.plain("Copied"))
        #expect(try pixel(image, x: 0.25, y: 0.25)[3] == 0, "corner is outside the capsule")
        #expect(try pixel(image, x: 0.75, y: 16) == [33, 27, 26, 255])
        let chip = try render(.chip("320 × 180"))
        #expect(try pixel(chip, x: 0.75, y: 10) == [33, 27, 26, 255])
    }

    @Test func theTextContrastsWithThePaper() throws {
        let notice = Notice.plain("Copied")
        let image = try render(notice)
        let layer = HUDCard.layer(for: notice, scale: Self.scale)
        let text = try #require(layer.sublayers?.compactMap { $0 as? CATextLayer }.first)
        var ink = 0
        for dy in stride(from: text.frame.minY, to: text.frame.maxY, by: 0.5) {
            for dx in stride(from: text.frame.minX, to: text.frame.maxX, by: 0.5) {
                if try pixel(image, x: dx, y: dy).prefix(3).allSatisfy({ $0 < 90 }) { ink += 1 }
            }
        }
        #expect(ink > 10)
    }

    @Test func writesAPreviewOfEveryKind() throws {
        let grey = Theme.rgb(150, 150, 156)
        for (name, notice) in Self.kinds {
            let layer = HUDCard.layer(for: notice, scale: Self.scale)
            let image = try Snapshot.image(of: layer, scale: Self.scale, padding: 12, background: grey)
            let url = Self.previews.appendingPathComponent("hud-\(name).png")
            try Snapshot.writePNG(image, to: url)
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
    }
}
