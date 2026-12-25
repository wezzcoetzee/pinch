import AppKit
import Testing
@testable import PinchKit

@MainActor
@Suite struct CardTests {
    static let previews = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".build/preview")

    /// A pasteboard of its own, so tests never touch the user's clipboard.
    private func pasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("pinch.test.\(UUID().uuidString)"))
    }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> UInt32 {
        try #require(Pixels(image)).color(x: x, y: y)
    }

    // MARK: parseHex

    @Test func longLinesAreNotCutInsideACharacter() {
        let family = "👨‍👩‍👧‍👦"
        let line = Cards.lines(of: String(repeating: "a", count: Cards.maxChars - 1) + family + "tail")[0]
        #expect(line == String(repeating: "a", count: Cards.maxChars - 1) + family + "…")
    }

    @Test func onlySixDigitHexParsesAsAColour() {
        #expect(Cards.parseHex(" #ff8800 ") == Ink.rgb(255, 136, 0))
        #expect(Cards.parseHex("FF8800") == Ink.rgb(255, 136, 0))
        #expect(Cards.parseHex("#fff") == nil)
        #expect(Cards.parseHex("not a colour") == nil)
        #expect(Cards.parseHex("+12345") == nil)
        #expect(Cards.parseHex("#GG0000") == nil)
        #expect(Cards.parseHex("") == nil)
    }

    // MARK: Text card

    @Test func longTextAndLongLinesAreCutAndMarked() {
        let tall = (1...70).map { "line \($0)" }.joined(separator: "\n")
        let lines = Cards.lines(of: tall)
        #expect(lines.count == Cards.maxLines + 1)
        #expect(lines[Cards.maxLines - 1] == "line 60" && lines.last == "…")

        let wide = Cards.lines(of: String(repeating: "x", count: 200))
        #expect(wide == [String(repeating: "x", count: Cards.maxChars) + "…"])
        // Counted in characters, not bytes: 160 multi-byte scalars fit.
        #expect(Cards.lines(of: String(repeating: "é", count: 160)).first?.hasSuffix("…") == false)
    }

    @Test func linesSplitAtLineBreaksAndTabsBecomeSpaces() {
        #expect(Cards.lines(of: "a\r\nb\n") == ["a", "b"])
        #expect(Cards.lines(of: "a\n\nb") == ["a", "", "b"])
        #expect(Cards.lines(of: "\tx") == ["    x"])
        #expect(Cards.lines(of: "exactly").count == 1)
    }

    @Test func aTextCardIsPaddedAroundItsLinesAtTheScale() throws {
        for scale in [1.0, 2.0] {
            let image = try #require(Cards.text("one\ntwo\nthree", scale: scale, dark: false))
            #expect(image.height == 3 * Int(20 * scale) + 2 * Int(12 * scale))
            let widest = try #require(Cards.text("three", scale: scale, dark: false))
            #expect(image.width == widest.width)
            let pixels = try #require(Pixels(image))
            let pad = Int(12 * scale)
            for y in 0..<image.height {
                #expect(pixels.color(x: pad - 2, y: y) == 0xFFF096)
                #expect(pixels.color(x: image.width - pad + 1, y: y) == 0xFFF096)
            }
        }
    }

    @Test func aTextCardIsPaperWithInkOnIt() throws {
        let light = try #require(Cards.text("Hello", scale: 1, dark: false))
        let dark = try #require(Cards.text("Hello", scale: 1, dark: true))
        #expect(try pixel(light, 0, 0) == 0xFFF096)
        #expect(try pixel(dark, 0, 0) == 0xF5DB79)
        let pixels = try #require(Pixels(light))
        let ink = (0..<light.height).flatMap { y in (0..<light.width).map { (x: $0, y: y) } }
            .contains { pixels.color(x: $0.x, y: $0.y) != 0xFFF096 }
        #expect(ink)
    }

    // MARK: Swatch card

    @Test func aSwatchHasTheColourOnTopAndLabelsBelow() throws {
        let color = Ink.rgb(255, 136, 0)
        let image = try #require(Cards.swatch(color, scale: 2, dark: false))
        #expect(image.width == 300 && image.height == 144 + 100)
        #expect(try pixel(image, 0, 0) == color)
        #expect(try pixel(image, 299, 143) == color)
        #expect(try pixel(image, 299, 144) == Chrome.panelEdge)
        #expect(try pixel(image, 0, 243) == Chrome.panel)
        #expect(try #require(Cards.swatch(color, scale: 1, dark: true)).height == 72 + 50)
    }

    // MARK: Clipboard

    @Test func anImageOnTheClipboardPinsAsItIs() throws {
        let board = pasteboard()
        let source = try #require(Cards.swatch(Ink.rgb(1, 2, 3), scale: 1, dark: false))
        _ = Exporter.copy(source, to: board)
        guard case .image(let image) = ClipboardContent.read(from: board) else {
            Issue.record("expected an image")
            return
        }
        #expect(image.width == source.width && image.height == source.height)
        let card = try #require(ClipboardContent.pinCard(from: board, scale: 2, dark: false))
        #expect(!card.isCard && card.scale == 2 && card.image.width == source.width)
    }

    @Test func textPinsAsATextCardAndAColourAsASwatch() throws {
        let board = pasteboard()
        board.clearContents()
        board.setString("hello\nworld", forType: .string)
        guard case .text(let text) = ClipboardContent.read(from: board) else {
            Issue.record("expected text")
            return
        }
        #expect(text == "hello\nworld")
        let textCard = try #require(ClipboardContent.pinCard(from: board, scale: 1, dark: false))
        #expect(textCard.image.width != 150)

        board.clearContents()
        board.setString(" #FF8800\n", forType: .string)
        guard case .color(let color) = ClipboardContent.read(from: board) else {
            Issue.record("expected a colour")
            return
        }
        #expect(color == Ink.rgb(255, 136, 0))
        #expect(textCard.isCard)
        let swatch = try #require(ClipboardContent.pinCard(from: board, scale: 1, dark: true))
        #expect(swatch.image.width == 150 && swatch.scale == 1)
    }

    @Test func anEmptyBlankOrUnsupportedClipboardPinsNothing() {
        let board = pasteboard()
        board.clearContents()
        #expect(ClipboardContent.read(from: board) == nil)
        board.setString("  \n\t ", forType: .string)
        #expect(ClipboardContent.read(from: board) == nil)
        board.clearContents()
        board.setData(Data([1, 2, 3]), forType: .pdf)
        #expect(ClipboardContent.pinCard(from: board, scale: 1, dark: false) == nil)
        #expect(ClipboardContent.unsupported == .problem("Clipboard has no image, text or colour"))
    }

    @Test func anUnreadableImageFallsBackToTheText() {
        let board = pasteboard()
        board.clearContents()
        board.setData(Data([1, 2, 3]), forType: .png)
        board.setString("still text", forType: .string)
        guard case .text("still text") = ClipboardContent.read(from: board) else {
            Issue.record("expected the text")
            return
        }
    }

    // MARK: Look

    /// Renders the cards for a look by eye, under `.build/preview/`.
    @Test func rendersTheCardsToPNGs() throws {
        let sample = "func pin() {\n\tlet x = 1\n}\nA much longer line to see the card grow wider than the code above it"
        for (dark, name) in [(false, "light"), (true, "dark")] {
            for scale in [1.0, 2.0] {
                let tag = "\(name)@\(Int(scale))x"
                let cards = [
                    ("text", Cards.text(sample, scale: scale, dark: dark)),
                    ("swatch", Cards.swatch(Ink.rgb(255, 136, 0), scale: scale, dark: dark)),
                ]
                for (kind, card) in cards {
                    let image = try #require(card)
                    let url = Self.previews.appendingPathComponent("card-\(kind)-\(tag).png")
                    try Snapshot.writePNG(image, to: url)
                    #expect(FileManager.default.fileExists(atPath: url.path))
                }
            }
        }
    }
}
