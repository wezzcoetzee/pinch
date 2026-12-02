import AppKit
import Testing
@testable import PinchKit

/// A flat `w` x `h` picture of `color`, with `marks` painted over it (pixels, y down).
private func picture(_ w: Int, _ h: Int, color: UInt32 = Ink.rgb(128, 128, 128), marks: [(IRect, UInt32)] = []) throws -> CGImage {
    let context = try #require(PixelContext.make(width: w, height: h))
    Chrome.fill(context, IRect(0, 0, w, h), color: color)
    for (rect, mark) in marks { Chrome.fill(context, rect, color: mark) }
    return try #require(context.makeImage())
}

@MainActor
private func render(_ image: CGImage, scale: CGFloat, look: PinLayers.Look = .init()) throws -> CGImage {
    let layers = PinLayers()
    layers.setImage(image)
    layers.update(size: CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale), scale: scale, look: look)
    return try Snapshot.image(of: layers.root, scale: scale)
}

private func near(_ a: UInt32, _ b: UInt32, within tolerance: Int = 2) -> Bool {
    let (x, y) = (Ink.channels(a), Ink.channels(b))
    return abs(Int(x.r) - Int(y.r)) <= tolerance && abs(Int(x.g) - Int(y.g)) <= tolerance
        && abs(Int(x.b) - Int(y.b)) <= tolerance
}

private func frame(_ x: CGFloat, _ y: CGFloat) -> Frame { Frame(x: x, y: y, width: 100, height: 50) }

private final class MenuTarget: NSObject {
    @objc func chosen(_ item: NSMenuItem) {}
}

@MainActor
@Suite struct PinTests {
    static let previews = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".build/preview")

    // MARK: Placement

    @Test func aPinIsKeptInsideTheVisibleFrame() throws {
        let area = Frame(x: 0, y: 25, width: 1000, height: 700)
        func seed(_ w: Int, _ h: Int, _ x: CGFloat, _ y: CGFloat) throws -> PinSeed {
            PinSeed(image: try picture(w, h), at: CGPoint(x: x, y: y), scale: 2)
        }
        // 400×300 pt near the bottom right shifts back in, at full size.
        let moved = try seed(800, 600, 900, 600).fitted(in: area)
        #expect(moved.zoom == 1 && moved.at == CGPoint(x: 600, y: 425))
        // 2000×1400 pt shrinks to half size, which then fills the area exactly.
        let shrunk = try seed(4000, 2800, 500, 500).fitted(in: area)
        #expect(shrunk.zoom == 0.5 && shrunk.at == CGPoint(x: 0, y: 25))
    }

    @Test func fittingNeverZoomsBelowWhatThePinAllows() throws {
        // 3000×40 px at 1x is far wider than the area, but its short side must stay 24 pt.
        let seed = PinSeed(image: try picture(3000, 40), at: .zero, scale: 1)
        let fitted = seed.fitted(in: Frame(x: 0, y: 0, width: 1440, height: 900))
        #expect(fitted.zoom == 0.6)
    }

    @Test func onlyAPinClearOfEveryAreaCountsAsStranded() {
        let screen = frame(0, 0)
        #expect(PinGeometry.overlaps(screen, frame(99, 49)), "a corner still shows")
        #expect(!PinGeometry.overlaps(screen, frame(100, 0)), "touching isn't showing")
        #expect(!PinGeometry.overlaps(screen, frame(-500, -500)))
    }

    @Test func aStrandedPinComesBackToTheHomeScreen() {
        let home = Frame(x: 0, y: 25, width: 1000, height: 700)
        let natural = CGSize(width: 400, height: 300)
        let away = Frame(x: 3000, y: 100, width: 400, height: 300)
        let back = PinGeometry.recovery(of: away, areas: [home], home: home, natural: natural, zoom: 1)
        #expect(back?.zoom == 1 && back?.at == CGPoint(x: 600, y: 100))
        #expect(PinGeometry.recovery(of: frame(10, 30), areas: [home], home: home, natural: natural, zoom: 1) == nil)
        #expect(PinGeometry.recovery(of: away, areas: [], home: home, natural: natural, zoom: 1) == nil, "no screens known")
    }

    // MARK: Zoom and opacity

    @Test func zoomStopsAtThePixelBudgetButNeverBelowActualSize() {
        func maxZoom(_ w: CGFloat, _ h: CGFloat) -> CGFloat {
            PinModel(pixels: CGSize(width: w, height: h), scale: 2).maxZoom(windowScale: 2)
        }
        // A small pin reaches the zoom limit; a 2880×1800 px one (1440×900 pt) stops near 1.7×.
        #expect(maxZoom(100, 100) == PinModel.maxZoom)
        #expect((1.7..<1.8).contains(maxZoom(2880, 1800)))
        #expect(maxZoom(8000, 6000) == 1)
    }

    @Test func zoomingOutStopsAtTheMinimumSide() {
        var model = PinModel(pixels: CGSize(width: 400, height: 200), scale: 2)
        // The short side is 100 pt: 24 pt is 24%.
        model.setZoom(0.01, windowScale: 2)
        #expect(model.zoom == 0.24)
        // A tiny image never zooms below a tenth.
        var tiny = PinModel(pixels: CGSize(width: 20, height: 20), scale: 2)
        tiny.setZoom(0.01, windowScale: 2)
        #expect(tiny.zoom == 1, "its 10 pt side is already below the minimum, so 100% is the floor")
    }

    @Test func zoomingReportsTheSizeRatioAndKeepsTheAnchorStill() {
        var model = PinModel(pixels: CGSize(width: 400, height: 200), scale: 2)
        let ratio = model.setZoom(2, windowScale: 2)
        #expect(ratio == 2)
        #expect(model.displaySize == CGSize(width: 400, height: 200))
        // The point 50 pt in from the corner stays under the pointer: the corner moves back by as much.
        let origin = PinModel.origin(after: ratio, from: CGPoint(x: 100, y: 100), anchor: CGPoint(x: 50, y: 20))
        #expect(origin == CGPoint(x: 50, y: 80))
        #expect(PinModel.origin(after: ratio, from: CGPoint(x: 100, y: 100), anchor: nil) == CGPoint(x: 100, y: 100))
    }

    @Test func opacityStaysBetweenFifteenAndOneHundredPercent() {
        var model = PinModel(pixels: CGSize(width: 100, height: 100), scale: 1)
        let now = Date()
        model.setOpacity(0.01, now: now)
        #expect(model.opacity == 0.15)
        #expect(model.readout?.full == "Opacity 15% · 0 resets" && model.readout?.short == "15%")
        model.setOpacity(2, now: now)
        #expect(model.opacity == 1 && !model.dimmed)
        #expect(model.readout?.full == "Opacity 100%", "nothing to reset at full opacity")
    }

    @Test func theZoomChipSaysHowToResetOnlyWhenZoomed() {
        #expect(PinModel.zoomTexts(1).full == "100%" && PinModel.zoomTexts(1).short == "100%")
        #expect(PinModel.zoomTexts(1.5).full == "150% · 0 resets" && PinModel.zoomTexts(1.5).short == "150%")
        #expect(PinModel.zoomTexts(1.004).full == "100%", "rounds to 100%")
    }

    @Test func actualSizeRestoresZoomAndOpacityAndSaysTheZoom() {
        var model = PinModel(pixels: CGSize(width: 400, height: 400), scale: 2, zoom: 2, opacity: 0.5)
        let ratio = model.actualSize(windowScale: 2, now: Date())
        #expect(ratio == 0.5 && model.zoom == 1 && model.opacity == 1)
        #expect(model.readout?.full == "100%")
    }

    // MARK: Lock and readouts

    @Test func lockingShowsTheBadgeAndReadoutForASecond() {
        var model = PinModel(pixels: CGSize(width: 100, height: 100), scale: 1)
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        model.toggleLock(now: start)
        #expect(model.locked && model.readout?.full == "Position locked" && model.readout?.short == "Locked")
        #expect(model.badgeUntil == start + 1 && model.nextExpiry == start + 1)

        let early = model.expire(now: start + 0.5)
        #expect(!early, "not due yet")
        let due = model.expire(now: start + 1)
        #expect(due)
        #expect(model.readout == nil && model.badgeUntil == nil && model.nextExpiry == nil)

        model.toggleLock(now: start + 2)
        #expect(!model.locked && model.readout?.full == "Unlocked" && model.badgeUntil == nil)
    }

    @Test func aLockedPinSaysWhyItIgnoredYou() {
        var model = PinModel(pixels: CGSize(width: 100, height: 100), scale: 1, locked: true)
        model.explainLock(now: Date())
        #expect(model.readout?.full == "Locked · L to unlock" && model.readout?.short == "Locked")
        #expect(model.badgeUntil != nil)
    }

    @Test func aRotatedPinSwapsItsSides() {
        var model = PinModel(pixels: CGSize(width: 400, height: 100), scale: 2)
        model.rotate()
        #expect(model.pixels == CGSize(width: 100, height: 400))
        #expect(model.naturalSize == CGSize(width: 50, height: 200))
    }

    @Test func rotatingTurnsThePicturesPixelsClockwise() throws {
        let red = Ink.rgb(255, 0, 0), blue = Ink.rgb(0, 0, 255)
        let source = try picture(3, 2, color: Ink.white, marks: [(IRect(0, 0, 1, 1), red), (IRect(2, 1, 1, 1), blue)])
        let turned = try #require(PinImage.rotatedClockwise(source))
        #expect(turned.width == 2 && turned.height == 3)
        let pixels = try #require(Pixels(turned))
        #expect(pixels.color(x: 1, y: 0) == red, "top left goes to top right")
        #expect(pixels.color(x: 0, y: 2) == blue, "bottom right goes to bottom left")
        #expect(pixels.color(x: 0, y: 0) == Ink.white)
    }

    // MARK: Commands, keys, menu

    @Test func actualSizeNamesTheOpacityOnlyWhenThereIsSomeToRestore() {
        #expect(PinCommand.actualSize.label(locked: false, dimmed: false) == "Actual Size")
        #expect(PinCommand.actualSize.label(locked: false, dimmed: true) == "Actual Size and Opacity")
        #expect(PinCommand.toggleLock.label(locked: true, dimmed: false) == "Unlock Position")
    }

    @Test func aLockedPinHasNoEscapeAccelerator() {
        #expect(PinCommand.close.accelerator(locked: false)?.key == "\u{1B}")
        #expect(PinCommand.close.accelerator(locked: true) == nil)
        #expect(PinCommand.copy.accelerator(locked: true)?.modifiers == .command)
        #expect(PinCommand.copyText.accelerator(locked: false)?.modifiers == .shift)
    }

    @Test func theMenuListsEveryCommandWithItsKeyAndEndsWithTheHint() {
        let target = MenuTarget()
        let menu = PinCommand.makeMenu(locked: false, dimmed: true, target: target, action: #selector(MenuTarget.chosen(_:)))
        let titles = menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
        #expect(titles == [
            "Copy", "Copy Text", "Save to Desktop", "Rotate", "Lock Position", "Actual Size and Opacity",
            "-", "Close", "-", PinCommand.menuHint,
        ])
        #expect(menu.items.last?.isEnabled == false)
        #expect(menu.items[0].keyEquivalent == "c" && menu.items[0].keyEquivalentModifierMask == .command)
        #expect(menu.items[1].keyEquivalent == "t" && menu.items[1].keyEquivalentModifierMask == .shift)
        #expect(menu.items[3].keyEquivalent == "r" && menu.items[3].keyEquivalentModifierMask.isEmpty)
        #expect(menu.items[7].keyEquivalent == "\u{1B}")
        #expect((menu.items[2].representedObject as? PinCommand.CommandBox)?.command == .save)

        let locked = PinCommand.makeMenu(locked: true, dimmed: false, target: target, action: #selector(MenuTarget.chosen(_:)))
        #expect(locked.items[4].title == "Unlock Position")
        #expect(locked.items[7].keyEquivalent.isEmpty, "a locked pin ignores Esc")
    }

    @Test func keysMapToCommands() {
        func action(_ key: Key, command: Bool = false, shift: Bool = false) -> PinKeyAction {
            PinKeyAction.of(key, command: command, shift: shift)
        }
        #expect(action(.escape) == .closeUnlessLocked)
        #expect(action(.character("w"), command: true) == .closeUnlessLocked)
        #expect(action(.character("c"), command: true) == .command(.copy))
        #expect(action(.character("c")) == .none, "a bare C is not Copy")
        #expect(action(.character("S"), command: true) == .command(.save), "caps lock doesn't matter")
        #expect(action(.character("t"), shift: true) == .command(.copyText))
        #expect(action(.character("t")) == .none)
        #expect(action(.character("r")) == .command(.rotate))
        #expect(action(.character("R")) == .command(.rotate))
        #expect(action(.character("r"), command: true) == .none)
        #expect(action(.character("l")) == .command(.toggleLock))
        #expect(action(.character("0")) == .command(.actualSize))
        #expect(action(.character("1")) == .command(.actualSize))
        #expect(action(.character("0"), command: true) == .command(.actualSize))
        #expect(action(.character("1"), command: true) == .none)
        #expect(action(.character("="), command: true) == .zoom(1.1))
        #expect(action(.character("+"), command: true) == .zoom(1.1))
        #expect(action(.character("-"), command: true) == .zoom(1 / 1.1))
        #expect(action(.character("="), command: false) == .none)
        #expect(action(.enter) == .none)
    }

    @Test func aDoubleClickIsTwoPressesCloseInTimeAndPlace() {
        var clicks = ClickTracker()
        // `#expect` can't mutate, so each press goes through here.
        func press(_ at: CGPoint?, _ time: TimeInterval) -> Bool {
            clicks.press(at: at, time: time, interval: 0.35, slop: 3)
        }
        let here = CGPoint(x: 100, y: 100)
        let first = press(here, 10)
        let second = press(CGPoint(x: 102, y: 101), 10.2)
        // The press that completed a double-click starts the next.
        let late = press(here, 11)
        let far = press(CGPoint(x: 120, y: 100), 11.1)
        let unknown = press(nil, 11.2)
        #expect(!first, "the first press")
        #expect(second)
        #expect(!late, "too late")
        #expect(!far, "too far")
        #expect(unknown, "an unknown place counts as close")
    }

    // MARK: Chip

    @Test func theChipShortensForNarrowPinsAndGivesWayToTinyOnes() {
        let texts = PinLayers.Texts(full: "Opacity 60% · 0 resets", short: "60%")
        let fullWidth = Chrome.chipSize(texts.full, scale: 1).w
        let shortWidth = Chrome.chipSize(texts.short, scale: 1).w
        let margin = 2 * Int(PinLayers.chipMargin)
        func shown(_ w: Int, _ h: Int) -> String? { PinLayers.fitting(texts, width: w, height: h, scale: 1)?.text }
        #expect(shown(fullWidth + margin, 200) == "Opacity 60% · 0 resets")
        #expect(shown(fullWidth + margin - 1, 200) == "60%")
        #expect(shown(shortWidth + margin - 1, 200) == nil)
        #expect(shown(400, 20) == nil, "too short for the chip")
    }

    // MARK: Drawing

    @Test func theEdgeShowsFocusAndLock() throws {
        func edge(_ look: PinLayers.Look, scale: CGFloat = 1, _ points: [Int]) throws -> [UInt32] {
            let size = Int(scale)
            let drawn = try render(try picture(200 * size, 120 * size), scale: scale, look: look)
            let pixels = try #require(Pixels(drawn))
            return points.map { pixels.color(x: $0, y: $0) }
        }
        let orange = Ink.rgb(255, 159, 10), accent = Ink.rgb(10, 132, 255), panel = Ink.rgb(28, 28, 30)

        // Unfocused: a faint dark line, then grey.
        let grey = Ink.rgb(128, 128, 128)
        func matches(_ actual: [UInt32], _ expected: [UInt32]) -> Bool {
            actual.count == expected.count && zip(actual, expected).allSatisfy { near($0, $1) }
        }
        let plain = try edge(.init(), [0, 1, 2])
        #expect(matches(plain, [Ink.rgb(96, 96, 96), Ink.rgb(120, 120, 128), grey]), "\(plain.map(Ink.hex))")
        let focused = try edge(.init(focused: true), [0, 1])
        #expect(matches(focused, [accent, grey]), "\(focused.map(Ink.hex))")
        let locked = try edge(.init(locked: true), [0, 1])
        #expect(matches(locked, [orange, grey]), "\(locked.map(Ink.hex))")
        // Locked and focused: orange, the accent line, a dark hairline.
        let both = try edge(.init(locked: true, focused: true), [0, 1, 2, 3])
        #expect(matches(both, [orange, accent, panel, grey]), "\(both.map(Ink.hex))")
        // On a 2x display every line is two pixels.
        let retina = try edge(.init(locked: true), scale: 2, [0, 1, 2])
        #expect(matches(retina, [orange, orange, grey]), "\(retina.map(Ink.hex))")
    }

    @Test func theBadgeShowsOnLockedPinsUnderThePointerAndNotOnSmallOnes() throws {
        func changed(_ look: PinLayers.Look, size: (Int, Int) = (200, 120)) throws -> (inBadge: Int, outside: Int) {
            let base1 = try #require(Pixels(try render(try picture(size.0, size.1), scale: 1, look: .init(locked: true))))
            let drawn1 = try #require(Pixels(try render(try picture(size.0, size.1), scale: 1, look: look)))
            var count = (inBadge: 0, outside: 0)
            for y in 0..<size.1 {
                for x in 0..<size.0 where base1.color(x: x, y: y) != drawn1.color(x: x, y: y) {
                    // 20 pt badge, 6 pt from the top right.
                    if (size.0 - 26..<size.0 - 6).contains(x), (6..<26).contains(y) { count.inBadge += 1 } else { count.outside += 1 }
                }
            }
            return count
        }
        let shown = try changed(.init(locked: true, badge: true))
        #expect(shown.inBadge > 100 && shown.outside == 0)
        let hidden = try changed(.init(locked: true, badge: false))
        #expect(hidden.inBadge == 0 && hidden.outside == 0)
        // Unlocked pins never show it.
        let unlocked = try #require(Pixels(try render(try picture(200, 120), scale: 1, look: .init(badge: true))))
        let plain = try #require(Pixels(try render(try picture(200, 120), scale: 1)))
        #expect(unlocked.color(x: 180, y: 16) == plain.color(x: 180, y: 16))
        // Too small: the edge colour says it.
        let small = try changed(.init(locked: true, badge: true), size: (50, 30))
        #expect(small.inBadge == 0 && small.outside == 0)
    }

    @Test func theChipAppearsAlongTheBottomAndNotOnTinyPins() throws {
        func chipPixels(_ w: Int, _ h: Int) throws -> Int {
            let look = PinLayers.Look(readout: .init(full: "150% · 0 resets", short: "150%"))
            let base = try #require(Pixels(try render(try picture(w, h), scale: 1)))
            let drawn = try #require(Pixels(try render(try picture(w, h), scale: 1, look: look)))
            var count = 0
            for y in 0..<h { for x in 0..<w where base.color(x: x, y: y) != drawn.color(x: x, y: y) { count += 1 } }
            return count
        }
        #expect(try chipPixels(300, 120) > 300)
        #expect(try chipPixels(30, 120) == 0)
    }

    // MARK: Preview

    /// Pins on a made-up desktop in each state.
    @Test func everyPinStateRendersToAPNG() throws {
        let orange = Ink.rgb(255, 159, 10)
        for theme in PreviewTheme.allCases {
            for (scale, size) in OverlayPreview.sizes {
                let desktop = try #require(Desktop.make(theme, size: size, scale: scale))
                let (w, h) = (desktop.image.width, desktop.image.height)
                func k(_ points: CGFloat) -> Int { Int(points * scale) }
                let chart = try #require(desktop.image.cropping(to: CGRect(x: k(118), y: k(400), width: k(700), height: k(190))))
                let small = try #require(resized(chart, to: (chart.width / 2, chart.height / 2)))
                let dark = theme == .dark
                let text = try #require(Cards.text(
                    "Meeting moved to Thursday, 3pm\nRoom 4B · bring the printed mocks",
                    scale: scale, dark: dark))
                let swatch = try #require(Cards.swatch(Ink.rgb(10, 132, 255), scale: scale, dark: dark))

                typealias Case = (image: CGImage, at: (CGFloat, CGFloat), look: PinLayers.Look, opacity: CGFloat, floating: String?)
                // The chart pin is locked and focused and was just zoomed. The one under it is
                // faded to 60%: the window fades and its readout floats above it at full opacity.
                // The locked pin at the left has the pointer over it (badge), the locked text
                // card does not; the swatch is a plain unfocused pin.
                let cases: [Case] = [
                    (chart, (600, 140), .init(locked: true, focused: true, readout: .init(full: "150% · 0 resets", short: "150% · 0 resets")), 1, nil),
                    (small, (980, 560), .init(), 0.6, "Opacity 60% · 0 resets"),
                    (text, (120, 660), .init(locked: true), 1, nil),
                    (swatch, (1240, 420), .init(), 1, nil),
                    (small, (120, 420), .init(locked: true, badge: true), 1, nil),
                ]
                let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
                let context = try #require(CGContext(
                    data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(desktop.image, in: CGRect(x: 0, y: 0, width: w, height: h))
                for pin in cases {
                    let drawn = try render(pin.image, scale: scale, look: pin.look)
                    // The pins are laid out for the 1440 pt desktop; keep them on the smaller one.
                    let x = min(k(pin.at.0), w - drawn.width - k(20))
                    let y = min(k(pin.at.1), h - drawn.height - k(90))
                    context.setAlpha(pin.opacity)
                    context.draw(drawn, in: CGRect(x: x, y: h - y - drawn.height, width: drawn.width, height: drawn.height))
                    context.setAlpha(1)
                    if let readout = pin.floating {
                        let chip = try Snapshot.image(of: HUDCard.layer(for: .chip(readout), scale: scale), scale: scale)
                        context.draw(chip, in: CGRect(
                            x: x + (drawn.width - chip.width) / 2, y: h - y - drawn.height + k(PinLayers.chipMargin),
                            width: chip.width, height: chip.height))
                    }
                }
                let image = try #require(context.makeImage())
                try Snapshot.writePNG(image, to: Self.previews.appendingPathComponent("pins-\(theme.name)-\(Int(scale))x.png"))

                // The locked chart pin's orange edge is on the desktop where it was placed.
                let top = try #require(Pixels(image))
                let (cx, cy) = (min(k(600), w - cases[0].image.width - k(20)), min(k(140), h - cases[0].image.height - k(90)))
                #expect(top.color(x: cx + 40, y: cy) == orange)
            }
        }
    }

    /// `image` redrawn at `size` pixels, smoothly.
    private func resized(_ image: CGImage, to size: (Int, Int)) -> CGImage? {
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
