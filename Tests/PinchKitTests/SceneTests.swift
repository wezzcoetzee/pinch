import CoreGraphics
import Foundation
import Testing
@testable import PinchKit

// Tests for the Scene, Markup and Screen. Everything is headless: the
// scene is driven with events and read back through its state and `view(of:)`.

extension Outcome {
    var isContinue: Bool { if case .continue = self { true } else { false } }
    var isCancel: Bool { if case .cancel = self { true } else { false } }
    var exported: Export? { if case let .export(export) = self { export } else { nil } }
    var copied: CGImage? { if case let .copy(image) = exported { image } else { nil } }
}

/// An opaque picture of `width` x `height` pixels coloured by `color(x, y)`.
private func picture(_ width: Int, _ height: Int, _ color: (Int, Int) -> UInt32 = { _, _ in 0 }) throws -> CGImage {
    var bytes = [UInt8]()
    for y in 0..<height {
        for x in 0..<width {
            let (r, g, b) = Ink.channels(color(x, y))
            bytes += [r, g, b, 255]
        }
    }
    let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    return try #require(CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
        space: space,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    ))
}

/// The RGBA bytes of an image, top row first.
private func bytes(of image: CGImage) throws -> [UInt8] {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
        space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let data = try #require(context.data)
    return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: image.width * image.height * 4))
}

@MainActor
@Suite struct SceneTests {
    static let previews = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".build/preview")

    static let window = Frame(x: 100, y: 75, width: 200, height: 150)

    /// A 400x300 screen at 1x with one 200x150 window, the cursor over it.
    func scene(lastArea: Frame? = nil) throws -> Scene {
        let shot = Shot(monitor: Frame(x: 0, y: 0, width: 400, height: 300), image: try picture(400, 300))
        let screen = try #require(Screen(shot: shot, frames: [Self.window], visible: nil))
        return Scene(screens: [screen], cursor: CGPoint(x: 200, y: 150), lastArea: lastArea)
    }

    func press(_ scene: Scene, _ key: Key) -> Outcome { scene.onKey(key, text: nil, repeat: false) }

    func character(_ scene: Scene, _ c: String) -> Outcome { scene.onKey(.character(c), text: c, repeat: false) }

    func pressAt(_ scene: Scene, _ p: Px) {
        scene.onMove(0, p)
        _ = scene.onPress(0)
    }

    /// A ⌘ chord, with ⇧ when `shift`.
    func chord(_ scene: Scene, _ key: String, shift: Bool = false) -> Outcome {
        scene.mods = shift ? [.command, .shift] : [.command]
        defer { scene.mods = [] }
        return scene.onKey(.character(key), text: nil, repeat: false)
    }

    /// Selects the window, then draws one rectangle with the tool left active.
    func withRectangle(_ scene: Scene) {
        scene.onMove(0, Px(200, 150))
        _ = scene.onPress(0)
        _ = scene.onRelease()
        _ = character(scene, "r")
        scene.onMove(0, Px(150, 120))
        _ = scene.onPress(0)
        scene.onMove(0, Px(250, 180))
        _ = scene.onRelease()
        #expect(scene.annotations.count == 1)
    }

    /// Selects the window and arms the Text tool.
    func withTextTool(_ scene: Scene) {
        scene.onMove(0, Px(200, 150))
        _ = scene.onPress(0)
        _ = scene.onRelease()
        _ = character(scene, "t")
        #expect(scene.tool == .text)
    }

    func typeText(_ scene: Scene, _ text: String) {
        for c in text { _ = character(scene, String(c)) }
    }

    /// The text of every finished label, oldest first.
    func labels(_ scene: Scene) -> [String] {
        scene.annotations.map { shape in
            var text = ""
            var copy = shape
            copy.editText { text = $0 }
            return text
        }
    }

    /// The centre of `button` on the only screen.
    func buttonCentre(_ scene: Scene, _ button: Toolbar.Button) throws -> Px {
        let r = try #require(scene.view(of: 0).toolbar.first { $0.button == button }).frame
        return Px(r.x + r.w / 2, r.y + r.h / 2)
    }

    // MARK: Esc, right-click, and giving up markup

    @Test func escapeWhileDraggingOutASelectionDropsOnlyThatDrag() throws {
        let scene = try scene()
        scene.onMove(0, Px(100, 100))
        _ = scene.onPress(0)
        scene.onMove(0, Px(300, 260))
        #expect(press(scene, .escape).isContinue)
        #expect(scene.selection == nil && scene.drag == .idle)
    }

    @Test func escapeStepsBackBeforeItDiscardsMarkup() throws {
        let scene = try scene()
        withRectangle(scene)

        #expect(press(scene, .escape).isContinue)
        #expect(scene.tool == nil && scene.discardArmed == nil, "leaves the tool")
        #expect(press(scene, .escape).isContinue)
        #expect(scene.discardArmed == .escape, "warns")

        // Any other action disarms, and Esc then starts the warning again.
        _ = press(scene, .arrow(.left))
        #expect(scene.discardArmed == nil)
        _ = press(scene, .escape)
        #expect(scene.discardArmed != nil)

        #expect(press(scene, .escape).isCancel)
        #expect(scene.annotations.count == 1, "markup survives until then")
    }

    @Test func rightClickClearsTheSelectionOnlyAfterTheWarning() throws {
        let scene = try scene()
        withRectangle(scene)

        _ = scene.onRightClick()
        _ = scene.onRightClick()
        #expect(scene.discardArmed == .rightClick)
        #expect(scene.selection != nil)
        #expect(scene.onRightClick().isContinue)
        #expect(scene.selection == nil && scene.annotations.isEmpty)
    }

    @Test func aPressOutsideStartsOverButOnlyDiscardsMarkupOnTheSecond() throws {
        let first = try scene()
        first.onMove(0, Px(200, 150))
        _ = first.onPress(0)
        _ = first.onRelease()
        _ = press(first, .character("r"))

        // No markup: the tool is left and a new selection starts at once.
        pressAt(first, Px(390, 20))
        #expect(first.tool == nil)
        #expect(first.drag == .selecting(from: Px(390, 20)))

        let scene = try scene()
        withRectangle(scene)
        pressAt(scene, Px(390, 20))
        #expect(scene.discardArmed == .click)
        #expect(scene.annotations.count == 1, "the first press only warns")
        #expect(scene.label(try #require(scene.selection).rect) == Exit.click.warning)

        pressAt(scene, Px(390, 20))
        #expect(scene.annotations.isEmpty && !scene.hasMarkup)
        guard case .selecting = scene.drag else {
            Issue.record("a new selection starts")
            return
        }
    }

    @Test func edgesResizeWithAToolOnAndAnEmptiedSelectionReverts() throws {
        let scene = try scene()
        withRectangle(scene)
        let before = try #require(scene.selection).rect

        // The right edge, with the rectangle tool still active.
        pressAt(scene, Px(before.right, 150))
        guard case .resizing = scene.drag else {
            Issue.record("the edge is grabbed")
            return
        }
        scene.onMove(0, Px(340, 150))
        _ = scene.onRelease()
        let sel = try #require(scene.selection).rect
        #expect(sel.x == before.x && sel.right == 340)
        #expect(scene.annotations.count == 1, "no shape was started")

        // Dragging it back over the left edge leaves no width.
        pressAt(scene, Px(sel.right, 150))
        scene.onMove(0, Px(sel.x, 150))
        _ = scene.onRelease()
        #expect(scene.selection?.rect == sel)

        // So does a sliver 1 pt wide, which the edges could no longer grab.
        pressAt(scene, Px(sel.right, 150))
        scene.onMove(0, Px(sel.x + 1, 150))
        _ = scene.onRelease()
        #expect(scene.selection?.rect == sel)
    }

    @Test func toolbarButtonsActOnReleaseOverTheSameButton() throws {
        let scene = try scene()
        scene.onMove(0, Px(200, 150))
        _ = scene.onPress(0)
        _ = scene.onRelease()
        let copy = try buttonCentre(scene, .copy)
        let save = try buttonCentre(scene, .save)

        pressAt(scene, copy)
        #expect(scene.armed != nil, "the press only arms it")
        #expect(scene.onRelease().copied != nil)

        // Sliding off, or onto another button, aborts.
        for elsewhere in [Px(5, 5), save] {
            pressAt(scene, copy)
            scene.onMove(0, elsewhere)
            #expect(scene.onRelease().isContinue)
            #expect(scene.armed == nil && scene.selection != nil)
        }
    }

    @Test func aNoticeClearsOnceThePointerIs12PtAway() throws {
        let scene = try scene()
        scene.notify("Nothing to undo")
        scene.onMove(0, Px(201, 150))
        scene.onMove(0, Px(208, 156))
        #expect(scene.note != nil, "jitter and a short drift stay")
        scene.onMove(0, Px(200, 138))
        #expect(scene.note != nil, "12 pt away still counts as near")
        scene.onMove(0, Px(200, 137))
        #expect(scene.note == nil)

        // Measured from where it appeared, not from the last move.
        scene.notify("Nothing to undo")
        for x in 201...211 { scene.onMove(0, Px(x, 137)) }
        #expect(scene.note != nil)
        scene.onMove(0, Px(213, 137))
        #expect(scene.note == nil)
    }

    @Test func windowsUnder40PtAreNotSnappedTo() throws {
        let shot = Shot(monitor: Frame(x: 0, y: 0, width: 400, height: 300), image: try picture(400, 300))
        // A 30 pt helper window over a 200 x 150 one.
        let frames = [Frame(x: 100, y: 100, width: 30, height: 30), Frame(x: 100, y: 100, width: 200, height: 150)]
        let screen = try #require(Screen(shot: shot, frames: frames, visible: nil))
        #expect(screen.snap(Px(110, 110)) == IRect(100, 100, 200, 150))
    }

    @Test func heldKeysRepeatOnlyForUndoAndNudging() throws {
        let scene = try scene()
        withRectangle(scene)
        func held(_ key: Key) { _ = scene.onKey(key, text: nil, repeat: true) }

        held(.escape)
        #expect(scene.tool != nil, "a held Esc does nothing")
        held(.character("o"))
        #expect(scene.tool == .rect, "nor does a held tool key")

        let x = try #require(scene.selection).rect.x
        held(.arrow(.right))
        #expect(scene.selection?.rect.x == x + 1)

        // A held ⌘Z keeps undoing.
        scene.mods = [.command]
        _ = scene.onKey(.character("z"), text: nil, repeat: true)
        #expect(scene.annotations.isEmpty)
    }

    @Test func theSizeReadoutLastsUntilTheNextInput() throws {
        let scene = try scene()
        withRectangle(scene)
        let sel = try #require(scene.selection).rect

        scene.onScroll(2)
        #expect(scene.label(sel) == "Stroke 4 pt")
        scene.onScroll(-1)
        #expect(scene.label(sel) == "Stroke 3.5 pt")
        scene.onMove(0, Px(10, 10))
        #expect(scene.label(sel) == "\(sel.w) × \(sel.h)")
    }

    @Test func scrollingClampsTheSizeAndShowsTextPointsForTheTextTool() throws {
        let scene = try scene()
        scene.onScroll(5)
        #expect(scene.size == 3, "no tool, nothing to resize")
        withTextTool(scene)
        scene.onScroll(100)
        #expect(scene.size == 20)
        scene.onScroll(-100)
        #expect(scene.size == 1)
        scene.onScroll(2)
        #expect(scene.label(IRect(0, 0, 1, 1)) == "Text 20 pt")
    }

    // MARK: Text

    @Test func typingEndsBeforeTheToolDoes() throws {
        let scene = try scene()
        withTextTool(scene)
        _ = scene.onPress(0)
        _ = character(scene, "a")
        #expect(scene.typing != nil)
        #expect(scene.label(try #require(scene.selection).rect) == "Return to finish the label")

        _ = press(scene, .escape)
        #expect(scene.typing == nil && scene.tool == .text)
        #expect(scene.annotations.count == 1)
    }

    @Test func theTextToolReopensAFinishedLabelAsOneUndoStep() throws {
        let scene = try scene()
        withTextTool(scene)
        pressAt(scene, Px(120, 100))
        typeText(scene, "hell")
        _ = press(scene, .enter)
        #expect(labels(scene) == ["hell"])

        // A press on the label edits it, with the caret after its last letter.
        pressAt(scene, Px(125, 105))
        _ = scene.onRelease()
        #expect(scene.typing != nil && scene.annotations.isEmpty)
        typeText(scene, "o")
        _ = press(scene, .enter)
        #expect(labels(scene) == ["hello"], "replaced, not added")

        _ = chord(scene, "z")
        #expect(labels(scene) == ["hell"], "one undo restores the old text")
        _ = chord(scene, "z")
        #expect(scene.annotations.isEmpty)
        _ = chord(scene, "Z", shift: true)
        _ = chord(scene, "Z", shift: true)
        #expect(labels(scene) == ["hello"], "and redo goes forward again")

        // A press elsewhere in the selection still starts a new label.
        pressAt(scene, Px(250, 200))
        typeText(scene, "new")
        _ = press(scene, .enter)
        #expect(labels(scene) == ["hello", "new"])
    }

    @Test func aReopenedLabelLeftAloneAddsNoUndoStepAndAnEmptiedOneIsDeleted() throws {
        let scene = try scene()
        withTextTool(scene)
        pressAt(scene, Px(120, 100))
        typeText(scene, "hello")
        _ = press(scene, .enter)

        pressAt(scene, Px(125, 105))
        _ = press(scene, .other)
        _ = press(scene, .enter)
        #expect(labels(scene) == ["hello"])
        #expect(scene.annotations.done.count == 1, "nothing new to undo")

        pressAt(scene, Px(125, 105))
        for _ in 0..<5 { _ = press(scene, .backspace) }
        _ = press(scene, .enter)
        #expect(scene.annotations.isEmpty)
        _ = chord(scene, "z")
        #expect(labels(scene) == ["hello"])
    }

    @Test func aLabelSlidesLeftToStayInsideTheSelectionAndBackAsItShrinks() throws {
        let scene = try scene()
        withTextTool(scene)
        // The window spans x 100 to 300; the label starts 10 pt from its right edge.
        pressAt(scene, Px(290, 100))
        func label() throws -> IRect { try #require(scene.current?.labelBox()) }

        typeText(scene, "Fits")
        #expect(try label().x < 290 && label().right <= 300)

        typeText(scene, String(repeating: "a long label ", count: 10))
        #expect(try label().x == 100, "stops at the selection's left edge")

        for _ in 0..<200 { _ = press(scene, .backspace) }
        #expect(try label().x == 290, "back where it was placed")
    }

    @Test func pastingTypesTheClipboardOnOneLineAndControlCharactersAreDropped() throws {
        let scene = try scene()
        withTextTool(scene)
        pressAt(scene, Px(120, 100))
        scene.pasteboardText = { "one two" }
        scene.mods = [.command]
        _ = scene.onKey(.character("v"), text: nil, repeat: false)
        scene.mods = []
        scene.onCommit("!\u{7}")
        _ = press(scene, .enter)
        #expect(labels(scene) == ["one two!"])
    }

    // MARK: Selecting, snapping and exporting

    @Test func escapeWithoutMarkupLeavesTheToolThenCancels() throws {
        let scene = try scene()
        #expect(press(scene, .escape).isCancel, "nothing to step back from")

        scene.onMove(0, Px(200, 150))
        _ = scene.onPress(0)
        _ = scene.onRelease()
        _ = press(scene, .character("r"))
        #expect(scene.tool != nil)

        #expect(press(scene, .escape).isContinue)
        #expect(scene.tool == nil && scene.selection != nil)
        #expect(press(scene, .escape).isCancel)
    }

    @Test func escapeAndRightClickCancelTheStrokeBeingDrawn() throws {
        for fromRightClick in [false, true] {
            let scene = try scene()
            withRectangle(scene)
            scene.onMove(0, Px(120, 100))
            _ = scene.onPress(0)
            scene.onMove(0, Px(200, 160))
            #expect(scene.drag == .drawing && scene.current != nil)

            let outcome = fromRightClick ? scene.onRightClick() : press(scene, .escape)
            #expect(outcome.isContinue)
            #expect(scene.current == nil && scene.drag == .idle)
            #expect(scene.tool == .rect, "the tool stays on")
            #expect(scene.discardArmed == nil)

            scene.onMove(0, Px(220, 170))
            _ = scene.onRelease()
            #expect(scene.annotations.count == 1, "the stroke is not committed")
        }
    }

    @Test func escapeMidDragPutsTheRectangleBackAndKeepsTheCapture() throws {
        for edge in [false, true] {
            let scene = try scene()
            pressAt(scene, Px(200, 150))
            _ = scene.onRelease()
            let before = try #require(scene.selection).rect

            // An interior press moves the selection; one on the right edge resizes it.
            pressAt(scene, edge ? Px(before.right, 150) : Px(230, 170))
            scene.onMove(0, Px(260, 190))
            #expect(scene.selection?.rect != before)

            #expect(press(scene, .escape).isContinue)
            #expect(scene.selection?.rect == before, "edge: \(edge)")
            #expect(scene.drag == .idle)

            scene.onMove(0, Px(280, 200))
            _ = scene.onRelease()
            #expect(scene.selection?.rect == before, "the drag is over")
            #expect(press(scene, .escape).isCancel)
        }
    }

    @Test func theCancelButtonWarnsBeforeItDiscardsMarkup() throws {
        func click(_ scene: Scene) throws -> Outcome {
            scene.onMove(0, try buttonCentre(scene, .cancel))
            _ = scene.onPress(0)
            return scene.onRelease()
        }

        let scene = try scene()
        withRectangle(scene)
        #expect(try click(scene).isContinue)
        #expect(scene.discardArmed == .button)
        #expect(scene.label(try #require(scene.selection).rect) == Exit.button.warning)
        #expect(try click(scene).isCancel, "second click")

        // Any other input disarms, so the next click warns again.
        let other = try self.scene()
        withRectangle(other)
        _ = try click(other)
        _ = press(other, .arrow(.left))
        #expect(try click(other).isContinue)

        // Nothing to lose: it cancels at once.
        let bare = try self.scene()
        pressAt(bare, Px(200, 150))
        _ = bare.onRelease()
        #expect(try click(bare).isCancel)
    }

    @Test func cWithMarkupDrawnSaysSoAndKeepsTheOverlayOpen() throws {
        let scene = try scene()
        withRectangle(scene)
        _ = press(scene, .escape)
        scene.onMove(0, Px(10, 10))
        #expect(scene.loupe != nil, "the colour is under the loupe")

        for shift in [false, true] {
            scene.mods = shift ? [.shift] : []
            #expect(scene.onKey(.character("c"), text: nil, repeat: false).isContinue)
            #expect(scene.label(try #require(scene.selection).rect) == "Copy the markup first, or clear it to pick a colour")
        }
        #expect(scene.annotations.count == 1, "the markup is still there")
    }

    @Test func cCopiesTheColourUnderTheLoupeAsHexOrRGB() throws {
        let image = try picture(400, 300) { _, _ in 0x0A84FF }
        let shot = Shot(monitor: Frame(x: 0, y: 0, width: 400, height: 300), image: image)
        let scene = Scene(
            screens: [try #require(Screen(shot: shot, frames: [], visible: nil))],
            cursor: CGPoint(x: 5, y: 5), lastArea: nil
        )
        guard case let .copyColor(text, color)? = character(scene, "c").exported else {
            Issue.record("C copies the colour")
            return
        }
        #expect(text == "#0A84FF" && color == 0x0A84FF)
        scene.mods = [.shift]
        guard case let .copyColor(rgb, _)? = scene.onKey(.character("C"), text: nil, repeat: false).exported else {
            Issue.record("Shift C copies it as rgb()")
            return
        }
        #expect(rgb == "rgb(10, 132, 255)")
    }

    @Test func aTinySelectionKeepsEdgesToGrab() throws {
        let scene = try scene()
        let sliver = IRect(50, 50, 2, 40)
        #expect(scene.edgesAt(0, sliver, Px(sliver.right + 2, 70)).right)
        #expect(!scene.edgesAt(0, sliver, Px(sliver.right + 3, 70)).any)
    }

    @Test func colourKeysWithoutASelectionSelectTheWindowUnderTheCursorFirst() throws {
        let scene = try scene()
        #expect(scene.selection == nil)
        _ = press(scene, .character("4"))
        #expect(scene.selection?.rect == IRect(100, 75, 200, 150))
        #expect(scene.color == 3)
        #expect(scene.ink(for: .rect) == Palette.colors[3])
    }

    @Test func aSliverDragSnapsLikeAClick() throws {
        let scene = try scene()
        // 80 pt wide but 1 pt tall: too thin to use, so it picks the window.
        scene.onMove(0, Px(150, 100))
        _ = scene.onPress(0)
        scene.onMove(0, Px(230, 101))
        _ = scene.onRelease()
        let sel = try #require(scene.selection).rect
        #expect(sel.w == 200 && sel.h == 150)

        // A real drag is kept.
        scene.onMove(0, Px(10, 10))
        _ = scene.onPress(0)
        scene.onMove(0, Px(60, 40))
        _ = scene.onRelease()
        #expect(scene.selection?.rect == IRect(10, 10, 50, 30))
    }

    @Test func exportKeysWithoutASelectionActOnTheWindowUnderTheCursor() throws {
        let scene = try scene()
        let image = try #require(press(scene, .enter).copied, "Enter copies the hovered window")
        #expect(image.width == 200 && image.height == 150)

        // P keeps pinning the colour, and C says why it copies nothing.
        let other = try self.scene()
        guard case .pinColor? = press(other, .character("p")).exported else {
            Issue.record("P pins the colour")
            return
        }
        _ = press(other, .character("t"))
        #expect(other.tool != nil)
        #expect(press(other, .character("c")).isContinue)
        #expect(other.note != nil)
        other.onMove(0, Px(1, 1))
        _ = press(other, .arrow(.left))
        #expect(other.note == nil, "the next input clears it")
    }

    @Test func pinAndSaveCarryTheSelectionAndItsGlobalPosition() throws {
        let scene = try scene()
        pressAt(scene, Px(200, 150))
        _ = scene.onRelease()
        guard case let .pin(image, at, scale)? = press(scene, .character("p")).exported else {
            Issue.record("P pins the selection")
            return
        }
        #expect(image.width == 200 && scale == 1)
        #expect(at == CGPoint(x: 100, y: 75))
        guard case .save? = chord(scene, "s").exported else {
            Issue.record("⌘S saves")
            return
        }
        #expect(scene.area == Frame(x: 100, y: 75, width: 200, height: 150))
    }

    @Test func exportKeysWaitForADragToFinish() throws {
        let scene = try scene()
        scene.onMove(0, Px(10, 10))
        _ = scene.onPress(0)
        scene.onMove(0, Px(60, 40))
        for key in ["p", "P"] {
            #expect(press(scene, .character(key)).isContinue, "\(key) mid-drag")
        }
        #expect(press(scene, .enter).isContinue)
        #expect(chord(scene, "c").isContinue)

        _ = scene.onRelease()
        #expect(press(scene, .enter).copied != nil)
    }

    @Test func shiftTReadsTheTextInTheSelection() throws {
        let scene = try scene()
        pressAt(scene, Px(200, 150))
        _ = scene.onRelease()
        scene.mods = [.shift]
        guard case let .recogniseText(image)? = scene.onKey(.character("T"), text: nil, repeat: false).exported else {
            Issue.record("⇧T recognises text")
            return
        }
        #expect(image.width == 200)
    }

    @Test func onlyAChangedScaleCountsAsADifferentDisplay() throws {
        #expect(!Scene.scaleDiffers(reported: 2, captured: 2))
        #expect(!Scene.scaleDiffers(reported: 2.004, captured: 2))
        #expect(Scene.scaleDiffers(reported: 1, captured: 2))
        #expect(Scene.scaleDiffers(reported: 2, captured: 1))

        let scene = try scene()
        #expect(!scene.sizeDiffers(screen: 0, width: 402, height: 298))
        #expect(scene.sizeDiffers(screen: 0, width: 403, height: 300))
    }

    @Test func backspaceRemovesACharacterAsTheUserSeesIt() {
        func after(_ text: String) -> String {
            var text = text
            Scene.popGrapheme(&text)
            return text
        }
        #expect(after("abc") == "ab")
        #expect(after("cafe\u{301}") == "caf", "e with an acute accent")
        #expect(after("a👍🏽") == "a", "emoji with a skin tone")
        #expect(after("a❤\u{FE0F}") == "a", "variation selector")
        #expect(after("a👩\u{200D}💻") == "a", "joined emoji")
        #expect(after("a👩🏽\u{200D}💻") == "a", "joined, with a skin tone")
        #expect(after("a🇿🇦") == "a", "flag")
        #expect(after("\u{200D}") == "", "a lone joiner")
        #expect(after("") == "")
    }

    @Test func shiftCommandZRedoesUntilANewShapeClearsIt() throws {
        let scene = try scene()
        withRectangle(scene)
        let sel = try #require(scene.selection).rect

        _ = chord(scene, "z")
        #expect(scene.annotations.isEmpty)
        _ = chord(scene, "z")
        #expect(scene.label(sel) == "Nothing to undo")

        _ = chord(scene, "Z", shift: true)
        #expect(scene.annotations.count == 1, "redo puts it back")
        _ = chord(scene, "Z", shift: true)
        #expect(scene.label(sel) == "Nothing to redo")

        // Drawing anything new forgets what was undone.
        _ = chord(scene, "z")
        scene.onMove(0, Px(120, 100))
        _ = scene.onPress(0)
        scene.onMove(0, Px(200, 160))
        _ = scene.onRelease()
        _ = chord(scene, "Z", shift: true)
        #expect(scene.annotations.count == 1)
        #expect(scene.label(sel) == "Nothing to redo")
    }

    @Test func lSaysWhyItCannotReselect() throws {
        let inside = Frame(x: 120, y: 90, width: 100, height: 60)
        let scene = try scene(lastArea: inside)
        withRectangle(scene)
        let before = scene.selection
        _ = press(scene, .character("l"))
        #expect(scene.note?.text == "Clear the markup to reselect")
        #expect(scene.selection == before)

        let gone = try self.scene(lastArea: Frame(x: 5000, y: 5000, width: 100, height: 60))
        _ = press(gone, .character("l"))
        #expect(gone.note?.text == "Last area isn't on a connected screen")
        #expect(gone.selection == nil)
    }

    @Test func lReselectsThePreviousAreaOnTheScreenHoldingItsCentre() throws {
        let scene = try scene(lastArea: Frame(x: 120, y: 90, width: 100, height: 60))
        _ = press(scene, .character("l"))
        #expect(scene.selection == Selection(screen: 0, rect: IRect(120, 90, 100, 60)))
    }

    @Test func aDoubleClickNeedsTwoClosePressesTheFirstInsideTheSelection() throws {
        func selectWindow(_ scene: Scene) {
            pressAt(scene, Px(200, 150))
            _ = scene.onRelease()
        }

        let close = try scene()
        selectWindow(close)
        close.onMove(0, Px(202, 151))
        #expect(close.onPress(0).copied != nil)

        // 4 px apart: a new gesture, here moving the selection.
        let far = try scene()
        selectWindow(far)
        far.onMove(0, Px(204, 150))
        #expect(far.onPress(0).isContinue)
        guard case .moving = far.drag else {
            Issue.record("the press moves the selection")
            return
        }

        // The first press was on the edge, outside the selection.
        let outside = try scene()
        selectWindow(outside)
        pressAt(outside, Px(98, 150))
        _ = outside.onRelease()
        outside.onMove(0, Px(101, 150))
        #expect(outside.onPress(0).isContinue)
    }

    @Test func aSlowSecondPressIsNotADoubleClick() throws {
        let scene = try scene()
        var now: TimeInterval = 100
        scene.clock = { now }
        scene.doubleClickInterval = 0.5
        pressAt(scene, Px(200, 150))
        _ = scene.onRelease()

        now += 0.49
        scene.onMove(0, Px(201, 150))
        #expect(scene.onPress(0).copied != nil, "inside the interval")

        let slow = try self.scene()
        slow.clock = { now }
        slow.doubleClickInterval = 0.5
        pressAt(slow, Px(200, 150))
        _ = slow.onRelease()
        now += 0.5
        slow.onMove(0, Px(201, 150))
        #expect(slow.onPress(0).isContinue)
    }

    @Test func altArrowsResizeTheBottomRightEdgeWithinTheScreen() throws {
        let scene = try scene()
        pressAt(scene, Px(200, 150))
        _ = scene.onRelease()
        func key(_ arrow: Key.Arrow, _ mods: Modifiers) {
            scene.mods = mods
            _ = scene.onKey(.arrow(arrow), text: nil, repeat: false)
        }
        func sel() throws -> IRect { try #require(scene.selection).rect }
        #expect(try sel() == IRect(100, 75, 200, 150))

        key(.right, [.option])
        key(.down, [.option, .shift])
        #expect(try sel() == IRect(100, 75, 201, 160))

        for _ in 0..<50 { key(.right, [.option, .shift]) }
        #expect(try sel().right == 400, "stops at the screen edge")
        for _ in 0..<50 { key(.left, [.option, .shift]) }
        #expect(try sel().w == 2, "never below the 2 pt a drag leaves")
        #expect(try sel().x == 100, "the top-left stays put")
    }

    @Test func plainArrowsMoveTheSelectionAndStayOnScreen() throws {
        let scene = try scene()
        pressAt(scene, Px(200, 150))
        _ = scene.onRelease()
        for _ in 0..<50 { _ = press(scene, .arrow(.left)) }
        #expect(scene.selection?.rect.x == 50)
        scene.mods = [.shift]
        for _ in 0..<50 { _ = press(scene, .arrow(.left)) }
        #expect(scene.selection?.rect.x == 0, "stops at the screen edge")
    }

    @Test func shortcutsFallBackToThePhysicalKeyOnNonLatinLayouts() {
        #expect(Key.latin(characters: "к", keyCode: 15) == "r", "Cyrillic к on the R key")
        #expect(Key.latin(characters: "٣", keyCode: 20) == "3", "Arabic-Indic digit on the 3 key")
        #expect(Key.latin(characters: "r", keyCode: 38) == "r", "ASCII wins")
        #expect(Key.latin(characters: "к", keyCode: 43) == "к", "a key with no letter or digit")
        #expect(Key.latin(characters: "к", keyCode: 200) == "к", "an unknown key")
    }

    // MARK: Screen

    @Test func aScreenConvertsBetweenPixelsAndGlobalPoints() throws {
        // A 2x monitor to the right of and below the primary display's origin.
        let monitor = Frame(x: -100.5, y: 20, width: 100, height: 50)
        let shot = Shot(monitor: monitor, image: try picture(200, 100))
        let frames = [
            Frame(x: -90, y: 25, width: 60, height: 40),
            Frame(x: -300, y: -300, width: 500, height: 500),
            Frame(x: -90, y: 30, width: 10, height: 10),
        ]
        let visible = Frame(x: -100.5, y: 40, width: 100, height: 30)
        let screen = try #require(Screen(shot: shot, frames: frames, visible: visible))

        #expect(screen.scale == 2 && screen.bounds == IRect(0, 0, 200, 100))
        #expect(screen.toGlobal(Px(20, 10)) == CGPoint(x: -90.5, y: 25))
        #expect(screen.local(CGPoint(x: -90.5, y: 25)) == Px(20, 10))
        #expect(screen.toFrame(IRect(20, 10, 40, 20)) == Frame(x: -90.5, y: 25, width: 20, height: 10))
        #expect(screen.pixels(of: Frame(x: -90.5, y: 25, width: 20, height: 10)) == IRect(20, 10, 40, 20))
        // The huge window is clipped to the screen; the 10 pt one is too small to snap to.
        #expect(screen.windows == [IRect(21, 10, 120, 80), IRect(0, 0, 200, 100)])
        #expect(screen.snap(Px(30, 20)) == IRect(21, 10, 120, 80), "topmost wins")
        #expect(screen.snap(Px(190, 90)) == IRect(0, 0, 200, 100), "the big window clips to the screen")
        #expect(screen.visible == IRect(0, 40, 200, 60))
        #expect(screen.top == 40)
        #expect(screen.pillAnchor == Px(100, 100 - 24))
        #expect(screen.ui(2) == 4)
        #expect(screen.tooThin(IRect(0, 0, 3, 50)) && !screen.tooThin(IRect(0, 0, 4, 50)))
    }

    @Test func aScreenWithoutAFreeAreaKeepsFixedMargins() throws {
        let scene = try scene()
        let screen = scene.screens[0]
        #expect(screen.top == 0)
        #expect(screen.pillAnchor == Px(200, 300 - 40))
    }

    @Test func pixelsReadAndCopyTheScreenshot() throws {
        let image = try picture(8, 6) { x, y in Ink.rgb(x * 30, y * 40, 7) }
        let pixels = try #require(Pixels(image))
        #expect(pixels.color(x: 2, y: 3) == Ink.rgb(60, 120, 7))
        #expect(pixels.color(x: -5, y: 99) == pixels.color(x: 0, y: 5), "coordinates clamp")

        let context = try #require(PixelContext.make(width: 3, height: 2))
        pixels.draw(IRect(1, 2, 3, 2), into: context)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        #expect(Array(UnsafeBufferPointer(start: data, count: 4)) == [30, 80, 7, 255], "top-left of the crop")
        let last = (1 * context.bytesPerRow) + 2 * 4
        #expect(Array(UnsafeBufferPointer(start: data + last, count: 4)) == [90, 120, 7, 255], "bottom-right")
        #expect(try bytes(of: try #require(pixels.cgImage)) == bytes(of: image))
    }

    // MARK: What the window layer draws

    @Test func theViewDescribesWhatEachScreenDraws() throws {
        let scene = try scene()
        var view = scene.view(of: 0)
        #expect(view.selection == nil && view.hover == IRect(100, 75, 200, 150), "the window a click would pick")
        #expect(view.showHint && view.pill == nil && view.label == nil && view.look == nil && !view.markedUp)
        #expect(view.loupe == Px(200, 150) && !view.hasLastArea)

        scene.onMove(0, Px(200, 150))
        _ = scene.onPress(0)
        _ = scene.onRelease()
        view = scene.view(of: 0)
        #expect(view.selection == IRect(100, 75, 200, 150) && view.hover == nil)
        #expect(view.highlight == view.selection)
        #expect(view.label == "200 × 150" && view.look?.selection == IRect(100, 75, 200, 150))
        #expect(!view.showHint && view.showHandles && view.toolbar.count == Toolbar.groups.flatMap { $0 }.count)
        #expect(view.look?.canUndo == false && view.look?.color == Palette.colors[0])
    }

    @Test func aWarningGoesToAPillWhenTheLabelIsOnAnotherScreen() throws {
        let one = try scene()
        let shot = Shot(monitor: Frame(x: 400, y: 0, width: 400, height: 300), image: try picture(400, 300))
        let second = try #require(Screen(shot: shot, frames: [], visible: nil))
        let scene = Scene(screens: [one.screens[0], second], cursor: CGPoint(x: 500, y: 100), lastArea: nil)
        #expect(scene.cursor == ScreenPoint(screen: 1, at: Px(100, 100)), "the cursor lands on its screen")

        scene.onMove(0, Px(200, 150))
        _ = scene.onPress(0)
        _ = scene.onRelease()
        scene.notify("Nothing to undo")
        scene.onMove(1, Px(100, 100))
        #expect(scene.note == nil, "moving to another screen ends it")
        scene.notify("Nothing to undo")
        #expect(scene.view(of: 1).pill == "Nothing to undo")
        #expect(scene.view(of: 0).pill == nil && scene.view(of: 0).label == "Nothing to undo")
        #expect(!scene.view(of: 1).showHint, "the pill takes the hint's place")
    }

    @Test func dirtyScreensAreHandedOutOnce() throws {
        let scene = try scene()
        #expect(scene.takeDirty().isEmpty)
        scene.onMove(0, Px(1, 1))
        #expect(scene.takeDirty() == [0])
        #expect(scene.takeDirty().isEmpty)
    }

    @Test func theToolbarAndCursorFollowTheSelection() throws {
        let scene = try scene()
        #expect(scene.cursorIcon(screen: 0, at: Px(5, 5)) == .crosshair)
        pressAt(scene, Px(200, 150))
        _ = scene.onRelease()
        #expect(scene.cursorIcon(screen: 0, at: Px(200, 150)) == .move)
        #expect(scene.cursorIcon(screen: 0, at: Px(300, 150)) == .resizeLeftRight)
        #expect(scene.cursorIcon(screen: 0, at: Px(100, 75)) == .resizeNWSE)
        #expect(scene.cursorIcon(screen: 0, at: Px(300, 75)) == .resizeNESW)
        #expect(scene.cursorIcon(screen: 0, at: Px(200, 225)) == .resizeUpDown)
        #expect(scene.cursorIcon(screen: 0, at: try buttonCentre(scene, .copy)) == .pointingHand)
        _ = press(scene, .character("t"))
        #expect(scene.cursorIcon(screen: 0, at: Px(200, 150)) == .text)
        _ = press(scene, .character("r"))
        #expect(scene.cursorIcon(screen: 0, at: Px(200, 150)) == .crosshair)
    }

    @Test func theColourButtonCyclesThePaletteAndAToolButtonTogglesItsTool() throws {
        let scene = try scene()
        pressAt(scene, Px(200, 150))
        _ = scene.onRelease()
        _ = scene.click(.color)
        #expect(scene.color == 1)
        for _ in 0..<5 { _ = scene.click(.color) }
        #expect(scene.color == 0, "wraps")
        _ = scene.click(.tool(.marker))
        #expect(scene.tool == .marker && scene.ink(for: .marker) == Palette.colors[0])
        _ = scene.click(.tool(.marker))
        #expect(scene.tool == nil)
    }

    @Test func theHighlighterDefaultsToYellowUntilAColourIsPicked() throws {
        let scene = try scene()
        #expect(scene.ink(for: .marker) == Palette.colors[1])
        #expect(scene.ink(for: .rect) == Palette.colors[0])
    }

    // MARK: The markup picture

    @Test func theMarkupPictureIsReusedUntilTheMarkupChangesAndNeverAltersTheExport() throws {
        let scene = try scene()
        withRectangle(scene)
        let exported = try bytes(of: try #require(scene.exportImage()))
        #expect(exported != (try bytes(of: try picture(200, 150))), "the rectangle shows")

        let first = try #require(scene.markupImage(screen: 0))
        #expect(try bytes(of: first) == exported)
        #expect(scene.cropBuilds == 1)

        // An unchanged picture comes from the cache, not a rebuild.
        _ = scene.markupImage(screen: 0)
        #expect(scene.cropBuilds == 1)
        #expect(try bytes(of: try #require(scene.exportImage())) == exported, "export ignores the cache")

        // A shape in progress is a patch of its own over the cached picture, which stays as it was.
        scene.onMove(0, Px(120, 100))
        _ = scene.onPress(0)
        scene.onMove(0, Px(200, 160))
        #expect(try bytes(of: try #require(scene.markupImage(screen: 0))) == exported)
        let exportedDrawing = try #require(scene.exportImage())
        let drawing = try bytes(of: exportedDrawing)
        #expect(drawing != exported)
        let live = try #require(scene.liveShape(screen: 0))
        let sel = try #require(scene.selection?.rect)
        #expect(live.rect.w < sel.w || live.rect.h < sel.h, "only the part the shape can touch")
        let underPatch = try #require(exportedDrawing.cropping(to: CGRect(
            x: live.rect.x - sel.x, y: live.rect.y - sel.y, width: live.rect.w, height: live.rect.h)))
        #expect(try bytes(of: live.image) == (try bytes(of: underPatch)), "the same as the export there")
        #expect(scene.cropBuilds == 1)
        _ = scene.onRelease()
        #expect(scene.liveShape(screen: 0) == nil)
        let twoShapes = try bytes(of: try #require(scene.exportImage()))
        #expect(twoShapes == drawing)
        _ = scene.markupImage(screen: 0)
        #expect(scene.cropBuilds == 2, "a new shape rebuilds it")

        // Undo and redo change the markup, so the crop is rebuilt.
        _ = chord(scene, "z")
        _ = chord(scene, "Z", shift: true)
        _ = scene.markupImage(screen: 0)
        #expect(scene.cropBuilds == 3)

        _ = chord(scene, "z")
        _ = chord(scene, "z")
        #expect(scene.markupImage(screen: 0) == nil, "nothing to show without markup")
        #expect(!scene.hasCachedCrop, "dropped with the markup")

        _ = chord(scene, "Z", shift: true)
        _ = chord(scene, "Z", shift: true)
        #expect(try bytes(of: try #require(scene.markupImage(screen: 0))) == twoShapes)
        #expect(try bytes(of: try #require(scene.exportImage())) == twoShapes)
    }

    @Test func aMovedSelectionRebuildsTheCropAtTheNewPlace() throws {
        let scene = try scene()
        withRectangle(scene)
        _ = scene.markupImage(screen: 0)
        _ = press(scene, .arrow(.right))
        let moved = try bytes(of: try #require(scene.markupImage(screen: 0)))
        #expect(scene.cropBuilds == 2)
        #expect(moved == (try bytes(of: try #require(scene.exportImage()))))
    }

    @Test func markupOnlyShowsOnTheSelectionsScreen() throws {
        let scene = try scene()
        withRectangle(scene)
        #expect(scene.markupImage(screen: 1) == nil)
        #expect(scene.view(of: 0).markedUp)
    }

    // MARK: Previews

    @Test func rendersPreview() throws {
        // A 2x screen with a gradient, so the markup's scale handling shows.
        let image = try picture(800, 600) { x, y in Ink.rgb(40 + x / 5, 90 + y / 8, 200 - x / 8) }
        let shot = Shot(monitor: Frame(x: 0, y: 0, width: 400, height: 300), image: image)
        let screen = try #require(Screen(shot: shot, frames: [Self.window], visible: nil))
        let scene = Scene(screens: [screen], cursor: CGPoint(x: 200, y: 150), lastArea: nil)

        scene.onMove(0, Px(400, 300))
        _ = scene.onPress(0)
        _ = scene.onRelease()
        for (key, from, to) in [("r", Px(260, 180), Px(420, 280)), ("a", Px(300, 400), Px(500, 330))] {
            _ = character(scene, key)
            scene.onMove(0, from)
            _ = scene.onPress(0)
            scene.onMove(0, to)
            _ = scene.onRelease()
        }
        _ = character(scene, "n")
        pressAt(scene, Px(250, 380))
        _ = scene.onRelease()
        _ = character(scene, "t")
        pressAt(scene, Px(300, 200))
        typeText(scene, "Pinch")
        _ = press(scene, .enter)

        let drawn = try #require(scene.markupImage(screen: 0))
        #expect(drawn.width == 400 && drawn.height == 300)
        try Snapshot.writePNG(drawn, to: Self.previews.appendingPathComponent("scene-markup.png"))
    }
}

// MARK: - Markup

@Suite struct MarkupTests {
    /// A shape told apart by its stroke size.
    func shape(_ n: Int) -> Annotation {
        Annotation.start(.rect, at: .zero, color: Ink.white, size: CGFloat(n), step: 1, scale: 1)
    }

    func undo(_ markup: inout Markup) -> Bool { markup.undo() }
    func redo(_ markup: inout Markup) -> Bool { markup.redo() }

    func sizes(_ markup: Markup) -> [Int] { markup.map { Int($0.size) } }

    @Test func undoAndRedoWalkTheHistory() {
        var markup = Markup()
        markup.push(shape(1))
        markup.push(shape(2))
        #expect(sizes(markup) == [1, 2])

        #expect(undo(&markup) && sizes(markup) == [1])
        #expect(undo(&markup) && markup.isEmpty)
        #expect(!undo(&markup), "nothing left to undo")

        #expect(redo(&markup) && sizes(markup) == [1])
        #expect(redo(&markup) && sizes(markup) == [1, 2])
        #expect(!redo(&markup))
    }

    @Test func aNewChangeForgetsWhatWasUndone() {
        var markup = Markup()
        markup.push(shape(1))
        _ = markup.undo()
        markup.push(shape(2))
        #expect(!redo(&markup))
        #expect(sizes(markup) == [2])
    }

    @Test func everyChangeBumpsTheRevision() {
        var markup = Markup()
        var seen = [markup.revision]
        markup.push(shape(1)); seen.append(markup.revision)
        _ = markup.undo(); seen.append(markup.revision)
        _ = markup.redo(); seen.append(markup.revision)
        let lifted = markup.lift(0); seen.append(markup.revision)
        markup.putBack(0, lifted); seen.append(markup.revision)
        markup.clear(); seen.append(markup.revision)
        #expect(Set(seen).count == seen.count)
    }

    @Test func liftAndPutBackLeaveNoHistory() {
        var markup = Markup()
        markup.push(shape(1))
        markup.push(shape(2))
        let lifted = markup.lift(0)
        #expect(sizes(markup) == [2])
        markup.putBack(0, lifted)
        #expect(sizes(markup) == [1, 2])
        #expect(markup.done.count == 2)
    }

    @Test func anAmendedShapeIsOneStepThatUndoReverses() {
        var markup = Markup()
        markup.push(shape(1))
        markup.push(shape(2))
        let was = markup.lift(0)
        markup.amend(0, edited: shape(9), was: was)
        #expect(sizes(markup) == [9, 2])

        #expect(undo(&markup) && sizes(markup) == [1, 2], "one undo restores the old shape")
        #expect(redo(&markup) && sizes(markup) == [9, 2])
    }

    @Test func anAmendWithNoShapeDeletesItAndUndoBringsItBack() {
        var markup = Markup()
        markup.push(shape(1))
        markup.push(shape(2))
        let was = markup.lift(0)
        markup.amend(0, edited: nil, was: was)
        #expect(sizes(markup) == [2])
        #expect(undo(&markup) && sizes(markup) == [1, 2])
        #expect(redo(&markup) && sizes(markup) == [2])
    }

    @Test func clearForgetsTheHistoryToo() {
        var markup = Markup()
        markup.push(shape(1))
        markup.clear()
        #expect(markup.isEmpty && !undo(&markup) && !markup.redo())
    }
}
