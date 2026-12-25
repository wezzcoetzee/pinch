import AppKit
import Testing
@testable import PinchKit

/// The RGB of the pixel at (`x`, `y`) of `image`.
private func color(_ image: CGImage, _ x: Int, _ y: Int) throws -> UInt32 {
    let pixels = try #require(Pixels(image))
    return pixels.color(x: x, y: y)
}

@MainActor
@Suite struct PreviewTests {
    static let previews = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".build/preview")

    // MARK: Renders

    @Test func everyOverlayStateRendersToAPNG() throws {
        let files = try OverlayPreview.write(to: Self.previews)
        // Eleven states on two themes at two scales, each with its zoomed crop.
        #expect(files.count == OverlayPreview.states.count * 4 * 2)
        #expect(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test func theOutsideIsDimmedAndTheSelectionIsNot() throws {
        let desktop = try #require(Desktop.make(.light, size: CGSize(width: 1280, height: 800), scale: 1))
        let image = try OverlayPreview.states[2].drive(desktop).render()
        #expect(image.width == 1280 && image.height == 800)
        // (30, 300) is on the wallpaper; (400, 500) inside the selection.
        let outside = try color(image, 30, 300)
        let original = try color(desktop.image, 30, 300)
        #expect(outside == Ink.darken(original) || abs(Int(Ink.channels(outside).r) - Int(Ink.channels(original).r) / 2) <= 1)
        #expect(try color(image, 400, 500) == (try color(desktop.image, 400, 500)))
    }

    @Test func aHoveredWindowIsOutlinedInTheAccent() throws {
        let desktop = try #require(Desktop.make(.dark, size: CGSize(width: 1280, height: 800), scale: 1))
        let image = try OverlayPreview.states[0].drive(desktop).render()
        // The pointer is over the browser, whose top edge is at y = 60: the accent line sits
        // just outside it, over a dark one.
        #expect(try color(image, 400, 59) == Chrome.accent)
        #expect(try color(image, 400, 58) == Chrome.panelEdge)
    }

    @Test func theLoupeStaysOnTheScreen() {
        let canvas = IRect(0, 0, 1280, 800)
        for scale: CGFloat in [1, 2] {
            let columns = Loupe.columns(scale: scale)
            #expect(columns % 2 == 1)
            let size = Loupe.size(columns: columns, scale: scale)
            let box = IRect(0, 0, Int(1280 * scale), Int(800 * scale))
            for center in [Px(10, 10), Px(box.w - 5, 20), Px(30, box.h - 5), Px(box.w - 5, box.h - 5), Px(box.w / 2, box.h / 2)] {
                let frame = Loupe.frame(center: center, canvas: box, columns: columns, scale: scale)
                #expect(frame.w == size.w && frame.h == size.h)
                #expect(frame.right <= box.w && frame.bottom <= box.h)
            }
        }
        #expect(canvas.w == 1280)
    }

    // MARK: Chrome

    @Test func handlesAreSizedInPointsAndTheLabelClearsTheToolbar() throws {
        #expect(Marks.handleOuter(scale: 1) == 12)
        #expect(Marks.handleOuter(scale: 2) == 22)

        let canvas = IRect(0, 0, 800, 600)
        let context = try #require(PixelContext.make(width: 800, height: 600))
        // Room above: the label sits above the selection's top-left corner.
        let selection = IRect(100, 200, 300, 150)
        let above = Marks.drawLabel(
            context, text: "300 × 150", selection: selection, toolbar: nil, top: 25, canvas: canvas, scale: 1)
        #expect(above.bottom <= selection.y && above.x == selection.x)
        // At the top edge it moves inside, below the menu bar.
        let top = IRect(100, 0, 300, 150)
        let inside = Marks.drawLabel(
            context, text: "300 × 150", selection: top, toolbar: nil, top: 25, canvas: canvas, scale: 1)
        #expect(inside.y >= 25 + 6 && inside.y >= top.y && inside.x > top.x)
        // The toolbar above the selection pushes it inside too.
        let bar = IRect(90, selection.y - 60, 320, 50)
        let beside = Marks.drawLabel(
            context, text: "300 × 150", selection: selection, toolbar: bar, top: 25, canvas: canvas, scale: 1)
        #expect(beside.intersect(bar).isEmpty)
    }

    @Test func theHintListsLandsOnlyWhereThereIsALastArea() {
        #expect(Pill.hintItems(hasLastArea: false).map(\.key) == ["Click", "C", "P", "⇧T", "Esc"])
        #expect(Pill.hintItems(hasLastArea: true).map(\.key) == ["Click", "L", "C", "P", "⇧T", "Esc"])
    }

    @Test func aPillIsCentredOnItsAnchorAndNeverLeavesTheLeftEdge() throws {
        let context = try #require(PixelContext.make(width: 800, height: 600))
        let pill = Pill.draw(context, width: 200, anchor: Px(400, 560), scale: 1)
        #expect(pill == IRect(300, 528, 200, 32))
        #expect(Pill.draw(context, width: 200, anchor: Px(50, 560), scale: 1).x == 0)
    }

    // MARK: Windows and input

    @Test func monitorFramesFlipFromTopLeftToAppKitSpace() {
        let primary = Overlay.appKitFrame(of: Frame(x: 0, y: 0, width: 1440, height: 900), primaryHeight: 900)
        #expect(primary == NSRect(x: 0, y: 0, width: 1440, height: 900))
        // A second monitor above the primary one.
        let above = Overlay.appKitFrame(of: Frame(x: 100, y: -1080, width: 1920, height: 1080), primaryHeight: 900)
        #expect(above == NSRect(x: 100, y: 900, width: 1920, height: 1080))
    }

    @Test func aCaptureWithNothingCapturedSaysWhyItCouldNotOpen() {
        #expect {
            try Overlay(shots: [], frames: [], cursor: nil, lastArea: nil) { _ in }
        } throws: { ($0 as? OverlayFailure)?.message.contains("Screen Recording") == true }
    }

    @Test func keysReachTheSceneAsTheKeyAndTheTextTheyType() {
        func translate(_ code: UInt16, _ typed: String?, _ base: String?, _ flags: NSEvent.ModifierFlags = []) -> (Key, String?) {
            OverlayView.translate(keyCode: code, characters: typed, ignoringModifiers: base, flags: flags)
        }
        #expect(translate(53, "\u{1B}", "\u{1B}") == (.escape, nil))
        #expect(translate(36, "\r", "\r") == (.enter, nil))
        #expect(translate(76, "\u{3}", "\u{3}") == (.enter, nil))
        #expect(translate(51, "\u{7F}", "\u{7F}") == (.backspace, nil))
        #expect(translate(123, "\u{F702}", "\u{F702}") == (.arrow(.left), nil))
        #expect(translate(126, "\u{F700}", "\u{F700}") == (.arrow(.up), nil))
        #expect(translate(0, "a", "a") == (.character("a"), "a"))
        #expect(translate(49, " ", " ") == (.character(" "), " "))
        // ⇧ keeps the capital in the text; the shortcut is matched by the scene.
        #expect(translate(17, "T", "T", .shift) == (.character("T"), "T"))
        // A ⌘ chord types nothing; ⌃ makes a control character, which is not text.
        #expect(translate(9, "v", "v", .command) == (.character("v"), nil))
        #expect(translate(0, "\u{1}", "a", .control) == (.character("a"), nil))
        // A function key is no character at all.
        #expect(translate(122, "\u{F704}", "\u{F704}") == (.other, nil))
        // Shortcuts follow the key on a non-Latin layout, the text what it types.
        #expect(translate(0, "ф", "ф") == (.character("a"), "ф"))
    }

    @Test func everyCursorKindHasAPointer() {
        for kind in [CursorKind.crosshair, .arrow, .pointingHand, .move, .text, .resizeLeftRight, .resizeUpDown, .resizeNWSE, .resizeNESW] {
            _ = kind.cursor
        }
        #expect(CursorKind.crosshair.cursor == NSCursor.crosshair)
        #expect(CursorKind.pointingHand.cursor == NSCursor.pointingHand)
    }

    @Test func modifiersCarryOverFromAppKit() {
        #expect(Modifiers([.command, .shift] as NSEvent.ModifierFlags) == [.command, .shift])
        #expect(Modifiers([] as NSEvent.ModifierFlags).isEmpty)
        #expect(Modifiers([.option, .control, .capsLock] as NSEvent.ModifierFlags) == [.option, .control])
    }
}
