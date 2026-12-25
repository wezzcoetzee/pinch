import CoreGraphics
import Foundation
import Testing

@testable import PinchKit

@Suite struct ToolbarTests {
    private func panel(_ selection: IRect, _ screen: IRect, _ scale: CGFloat) throws -> IRect {
        try #require(Toolbar.panel(of: Toolbar.layout(selection: selection, screen: screen, scale: scale), scale: scale))
    }

    @Test func toolbarStaysOnScreenAndFlipsAboveASelectionAtTheBottom() throws {
        let screen = IRect(0, 0, 1600, 1000)
        let selection = IRect(1200, 800, 380, 190)
        let panel = try panel(selection, screen, 2)
        #expect(panel.intersect(screen) == panel, "toolbar must be fully visible")
        #expect(
            selection.y - panel.bottom == Toolbar.ui(Toolbar.handleReach + Toolbar.gap, 2),
            "gap above the selection, from the handles' outer edge")
    }

    @Test(arguments: [1.0, 2.0] as [CGFloat])
    func aWholeScreenToolbarStaysClearOfTheCornerHandle(scale: CGFloat) throws {
        // Whole-screen selections have no room outside, and their corner
        // handles are pushed inside the screen, to `handleReach` from the edge.
        let screen = IRect(0, 0, 1600, 1000)
        let panel = try panel(screen, screen, scale)
        let reach = Toolbar.ui(Toolbar.handleReach, scale)
        let corner = IRect(screen.right - 2 * reach, screen.bottom - 2 * reach, 2 * reach, 2 * reach)
        #expect(panel.intersect(corner).isEmpty, "panel \(panel) overlaps the handle \(corner) at \(scale)x")
        let clear = Toolbar.ui(Toolbar.handleReach + Toolbar.gap, scale)
        #expect(screen.right - panel.right >= clear && screen.bottom - panel.bottom >= clear)
    }

    @Test(arguments: [1.0, 2.0] as [CGFloat])
    func actionsStackUnlessThatWouldCoverTheSelection(scale: CGFloat) throws {
        let k = Int(scale)
        let selection = IRect(100 * k, 75 * k, 200 * k, 150 * k)
        for height in [300, 480] {
            let screen = IRect(0, 0, 400 * k, height * k)
            let buttons = Toolbar.layout(selection: selection, screen: screen, scale: scale)
            let frame = try #require(Toolbar.panel(of: buttons, scale: scale))
            #expect(frame.intersect(selection).isEmpty)
            #expect(frame.intersect(screen) == frame)
            #expect(Set(buttons.map { $0.frame.y }).count == (height == 300 ? 1 : 2))
            #expect(buttons.map(\.button) == Toolbar.groups.flatMap { $0 })
            for (i, button) in buttons.enumerated() {
                #expect(buttons.dropFirst(i + 1).allSatisfy { button.frame.intersect($0.frame).isEmpty })
            }
        }
    }

    @Test func chipsNameTheButtonAndTheGestureThatDoesTheSame() {
        #expect(Toolbar.Button.tool(.pen).chip == "Pen · scroll for size")
        #expect(Toolbar.Button.copy.chip == "Copy · or double-click")
        #expect(Toolbar.Button.cancel.chip == "Cancel · or right-click")
        #expect(Toolbar.Button.undo.chip == "Undo · ⇧⌘Z redo")
        #expect(Toolbar.Button.color.chip == "Colour · click to cycle")
        #expect(Toolbar.Button.copyText.chip == "Copy Text")
    }

    @Test func panelKeepsTheScreenMarginAndAlignsToTheSelection() throws {
        let screen = IRect(0, 0, 1600, 1000)
        let safe = screen.inset(Toolbar.ui(Toolbar.margin, 2))
        for selection in [screen, IRect(1300, 100, 300, 200), IRect(0, 0, 40, 40)] {
            let panel = try panel(selection, screen, 2)
            #expect(panel.intersect(safe) == panel, "panel leaves the margin: \(selection)")
        }

        let selection = IRect(300, 100, 900, 400)
        let panel = try panel(selection, screen, 2)
        #expect(panel.right == selection.right, "panel is right-aligned to the selection")
        #expect(
            panel.y - selection.bottom == Toolbar.ui(Toolbar.handleReach + Toolbar.gap, 2),
            "gap below the selection, from the handles' outer edge")
    }

    @Test func everyButtonButColourHasAnIconMask() {
        let icons = Toolbar.Icons(scale: 2)
        #expect(icons.size == 36)
        for button in Toolbar.groups.joined() {
            let mask = icons.mask(for: button)
            if button == .color {
                #expect(mask == nil)
            } else {
                #expect(mask?.count == icons.size * icons.size)
                #expect(mask?.contains { $0 > 0 } == true, "\(button) draws something")
            }
        }
    }

    @Test func theMarkerKeepsItsSolidPartLighterThanTheOutline() throws {
        let icons = Toolbar.Icons(scale: 1)
        let mask = try #require(icons.mask(for: .tool(.marker)))
        // The broad mark sits on rows 20.5...23.5 of the 24-point grid, below the outline.
        let row = icons.size * 22 / 24
        let mark = mask[row * icons.size + icons.size / 2]
        #expect(mark > 0 && mark <= UInt8(Toolbar.solidAlpha))
    }

    /// An offscreen look at the toolbar: hover on Save, Rectangle active, Undo dimmed.
    @Test @MainActor func rendersPreview() throws {
        let scale: CGFloat = 2
        let screen = IRect(0, 0, 1000, 360)
        let selection = IRect(120, 40, 520, 160)
        let buttons = Toolbar.layout(selection: selection, screen: screen, scale: scale)
        let save = try #require(buttons.first { $0.button == .save }?.frame)
        let look = Toolbar.Look(
            cursor: Px(save.x + 10, save.y + 10), tool: .rect, color: Palette.colors[0],
            selection: selection, canUndo: false)
        let context = try #require(PixelContext.make(width: screen.w, height: screen.h))
        Chrome.fill(context, screen, color: Ink.rgb(236, 236, 240))
        Chrome.outline(context, selection, thickness: 2, color: Chrome.accent)
        Toolbar.draw(
            into: context, screen: screen, buttons: buttons, icons: Toolbar.Icons(scale: scale), look: look,
            scale: scale)
        let image = try #require(context.makeImage())
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/preview/toolbar.png")
        try Snapshot.writePNG(image, to: url)
    }
}
