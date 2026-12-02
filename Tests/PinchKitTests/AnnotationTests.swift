import CoreGraphics
import Foundation
import Testing
@testable import PinchKit

@Suite struct AnnotationTests {
    /// A bitmap filled with `color`.
    private func bitmap(_ width: Int, _ height: Int, fill color: UInt32 = Ink.white) throws -> CGContext {
        let context = try #require(PixelContext.make(width: width, height: height))
        let (r, g, b) = Ink.channels(color)
        context.setFillColor(CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }

    private func pixel(_ context: CGContext, _ x: Int, _ y: Int) throws -> [UInt8] {
        let pixels = try #require(PixelBuffer(context))
        let i = pixels.offset(x, y)
        return (0..<4).map { pixels.bytes[i + $0] }
    }

    @Test func textGetsAnOutlineOnlyWhereItWouldBlendIn() {
        let red = Palette.colors[0]
        func on(_ background: UInt32) -> Double { Ink.contrast(red, under: Ink.luminance(background)) }
        #expect(on(Ink.white) >= 3, "red reads on white unaided")
        #expect(on(Ink.rgb(200, 60, 50)) < 3, "red on red needs the outline")
    }

    @Test func stepBadgeIsTheSameSizeInPointsAtAnyScale() {
        // Stroke width is 3 pt, which the overlay hands over in device pixels.
        func radiusPoints(_ scale: CGFloat) -> CGFloat {
            Annotation.start(.step, at: .zero, color: Ink.white, size: 3 * scale, step: 1, scale: scale)
                .stepRadius / scale
        }
        #expect(radiusPoints(1) == radiusPoints(2))
    }

    @Test func markerOverlapWithinOneStrokeDoesNotDarken() throws {
        let context = try bitmap(40, 20)
        var marker = Annotation.start(.marker, at: CGPoint(x: 5, y: 10), color: 0xFF0000, size: 2, step: 0, scale: 1)
        // Out and back over the same line.
        marker.dragTo(CGPoint(x: 35, y: 10))
        marker.dragTo(CGPoint(x: 5, y: 10))
        marker.draw(into: context, origin: .zero, caret: false)
        let (a, b) = (try pixel(context, 20, 10), try pixel(context, 30, 10))
        #expect(a == b)
        #expect(a[1] < 255, "the marker should tint the pixel")
    }

    @Test func mosaicReplacesEachBlockWithItsAverage() throws {
        let context = try bitmap(4, 4)
        // Left half black, right half white: one 4px block averages to grey.
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 4))
        Raster.pixelate(context, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 4, y: 4), block: 4)
        for y in 0..<4 {
            for x in 0..<4 { #expect(try pixel(context, x, y) == [127, 127, 127, 255]) }
        }
    }

    @Test func aDragOrientsTheShapeAndAClickAloneIsNotKept() {
        var rect = Annotation.start(.rect, at: CGPoint(x: 10, y: 10), color: 0, size: 3, step: 1, scale: 1)
        #expect(!rect.isVisible)
        rect.dragTo(CGPoint(x: 10, y: 14))
        #expect(rect.isVisible)

        var pen = Annotation.start(.pen, at: .zero, color: 0, size: 3, step: 1, scale: 1)
        #expect(!pen.isVisible)
        pen.dragTo(CGPoint(x: 1, y: 0))
        #expect(pen.isVisible)

        #expect(Annotation.start(.step, at: .zero, color: 0, size: 3, step: 1, scale: 1).isVisible)
        #expect(Annotation.start(.step, at: .zero, color: 0, size: 3, step: 1, scale: 1).isStep)
        #expect(!Annotation.start(.text, at: .zero, color: 0, size: 3, step: 1, scale: 1).isVisible)
    }

    @Test func textEditingAndLabelBoxFollowTheString() {
        var text = Annotation.start(.text, at: CGPoint(x: 20, y: 30), color: 0, size: 3, step: 1, scale: 2)
        var rect = Annotation.start(.rect, at: .zero, color: 0, size: 3, step: 1, scale: 2)
        #expect(!rect.editText { $0 += "x" })
        #expect(rect.labelBox() == nil)

        let empty = text.labelBox()
        #expect(empty?.x == 20 && empty?.y == 30)
        #expect(text.editText { $0 = "Hello" })
        #expect(text.isVisible)
        let box = text.labelBox()
        #expect((box?.w ?? 0) > (empty?.w ?? 0))
        // Caret room is two device pixels per point of scale.
        #expect(box?.w == TextMetrics.width("Hello", px: text.labelPx) + 4)
        #expect(box?.h == Int(text.labelPx * 1.3))

        text.moveLabelTo(x: 50)
        #expect(text.labelBox()?.x == 50 && text.labelBox()?.y == 30)
    }

    @Test func toolKeysRoundTripCaseInsensitively() {
        #expect(Tool.allCases.map(\.key).joined() == "ROADHMNT")
        #expect(Tool(key: "h") == .marker)
        #expect(Tool(key: "N") == .step)
        #expect(Tool(key: "x") == nil)
        #expect(Palette.colors.count == 6)
    }

    @Test func textMetricsAgreeWithEachOther() {
        #expect(TextMetrics.width("", px: 20) == 0)
        #expect(TextMetrics.width("Hello", px: 40) > TextMetrics.width("Hello", px: 20))
        #expect(TextMetrics.width("Hello", px: 20, weight: .bold) >= TextMetrics.width("Hello", px: 20))
        #expect(TextMetrics.ascent(px: 20) > 10)
    }

    @Test func textDrawsUprightInsideItsLineBox() throws {
        let context = try bitmap(120, 60)
        TextPainter.draw("Hl", px: 40, x: 4, top: 4, color: 0x000000, in: context)
        let pixels = try #require(PixelBuffer(context))
        func inkRows(_ columns: Range<Int>) -> [Int] {
            (0..<60).filter { y in columns.contains { pixels.bytes[pixels.offset($0, y)] < 128 } }
        }
        let rows = inkRows(0..<120)
        // Ink lies within the line box, and an upright "H" has its stems' top above its crossbar.
        #expect(rows.first! >= 4 && rows.last! < 4 + Int(40 * 1.4))
        let h = try #require(rows.first)
        let stemTop = (0..<60).first { pixels.bytes[pixels.offset(8, $0)] < 128 }
        #expect(stemTop.map { $0 <= h + 2 } == true)
    }

    @Test func clashingShareSeesInkThatMatchesTheBackground() throws {
        let red = Palette.colors[0]
        let onWhite = try bitmap(20, 20)
        let onRed = try bitmap(20, 20, fill: Ink.rgb(200, 60, 50))
        #expect(Raster.clashingShare(onWhite, rect: IRect(0, 0, 20, 20), ink: red, scale: 1) == 0)
        #expect(Raster.clashingShare(onRed, rect: IRect(0, 0, 20, 20), ink: red, scale: 1) == 1)
        #expect(Raster.clashingShare(onRed, rect: IRect(50, 50, 5, 5), ink: red, scale: 1) == 0)
    }

    @Test func textOnItsOwnColourGetsAHaloButOnWhiteDoesNot() throws {
        func halo(over background: UInt32) throws -> Bool {
            let context = try bitmap(160, 60, fill: background)
            var text = Annotation.start(.text, at: CGPoint(x: 10, y: 10), color: Palette.colors[0], size: 3, step: 1, scale: 1)
            text.editText { $0 = "Pinch" }
            text.draw(into: context, origin: .zero, caret: false)
            // White outline pixels are lighter than the red background around the glyphs.
            let pixels = try #require(PixelBuffer(context))
            return (0..<(160 * 60)).contains { i in
                pixels.bytes[pixels.offset(i % 160, i / 160) + 1] > 150
                    && pixels.bytes[pixels.offset(i % 160, i / 160) + 2] > 150
                    && background != Ink.white
            }
        }
        #expect(try halo(over: Ink.rgb(200, 60, 50)))
        #expect(try !halo(over: Ink.white))
    }

    @Test func drawingHonoursTheOriginAndClipsAtTheEdges() throws {
        let context = try bitmap(30, 30)
        var rect = Annotation.start(.rect, at: CGPoint(x: 110, y: 210), color: 0x000000, size: 2, step: 1, scale: 1)
        rect.dragTo(CGPoint(x: 120, y: 220))
        rect.draw(into: context, origin: CGPoint(x: 100, y: 200), caret: false)
        #expect(try pixel(context, 10, 15)[0] < 100, "left edge lands at the shifted position")
        #expect(try pixel(context, 3, 3) == [255, 255, 255, 255])

        // Text that overruns the bitmap must not crash.
        var text = Annotation.start(.text, at: CGPoint(x: 20, y: 20), color: 0xFF0000, size: 3, step: 1, scale: 2)
        text.editText { $0 = "overflowing label" }
        text.draw(into: context, origin: .zero, caret: true)
    }

    /// Renders every tool onto a busy backdrop for a look by eye, under `.build/preview/`.
    @MainActor @Test func rendersEveryToolToAPreview() throws {
        let (width, height) = (720, 420)
        let context = try bitmap(width, height, fill: Ink.rgb(236, 238, 242))
        // Colour bands and a stripe field give the mosaic and halos something to work on.
        for (i, c) in [Ink.rgb(200, 60, 50), Ink.rgb(250, 210, 40), Ink.rgb(60, 130, 230), Ink.rgb(28, 28, 30)].enumerated() {
            let (r, g, b) = Ink.channels(c)
            context.setFillColor(CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1))
            context.fill(CGRect(x: 0, y: 260 + i * 40, width: width, height: 40))
        }
        for x in stride(from: 380, to: 700, by: 8) {
            context.setFillColor(CGColor(gray: x % 16 == 0 ? 0.1 : 0.9, alpha: 1))
            context.fill(CGRect(x: x, y: 20, width: 8, height: 100))
        }

        func add(_ tool: Tool, _ from: CGPoint, _ to: [CGPoint] = [], color: UInt32 = Palette.colors[0],
                 scale: CGFloat = 1, step: Int = 1, text: String? = nil, caret: Bool = false) {
            var a = Annotation.start(tool, at: from, color: color, size: 3 * scale, step: step, scale: scale)
            to.forEach { a.dragTo($0) }
            if let text { a.editText { $0 = text } }
            a.draw(into: context, origin: .zero, caret: caret)
        }
        add(.rect, CGPoint(x: 20, y: 20), [CGPoint(x: 140, y: 100)])
        add(.oval, CGPoint(x: 160, y: 20), [CGPoint(x: 280, y: 100)], color: Palette.colors[3])
        add(.arrow, CGPoint(x: 20, y: 200), [CGPoint(x: 200, y: 130)], color: Palette.colors[2])
        let wave: [CGPoint] = (1...20).map { i in
            let t = CGFloat(i)
            return CGPoint(x: 220 + t * 6, y: 200 - 30 * sin(t / 3))
        }
        add(.pen, CGPoint(x: 220, y: 200), wave)
        add(.marker, CGPoint(x: 20, y: 240), [CGPoint(x: 120, y: 240), CGPoint(x: 20, y: 240)], color: Palette.colors[1])
        add(.mosaic, CGPoint(x: 400, y: 30), [CGPoint(x: 540, y: 110)])
        for n in 1...3 {
            add(.step, CGPoint(x: 320 + CGFloat(n) * 50, y: 180), color: Palette.colors[n == 3 ? 5 : 0], step: n)
        }
        add(.text, CGPoint(x: 20, y: 290), text: "Red on red needs a halo", caret: true)
        add(.text, CGPoint(x: 20, y: 330), color: Palette.colors[5], text: "White on yellow")
        add(.text, CGPoint(x: 20, y: 372), color: Palette.colors[3], text: "Blue on white", caret: true)
        add(.text, CGPoint(x: 360, y: 290), color: Palette.colors[0], scale: 2, text: "Retina text")

        let image = try #require(context.makeImage())
        let preview = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/preview/annotations.png")
        try Snapshot.writePNG(image, to: preview)
    }
}
