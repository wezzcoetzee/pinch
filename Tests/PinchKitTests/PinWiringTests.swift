import AppKit
import Testing
@testable import PinchKit

/// A pin with no window: just what the desk asks of one.
@MainActor
private final class FakePin: PinHandle {
    var locked: Bool
    var frame: Frame
    var isHidden = false
    var isClosed = false
    var recovered: [(areas: [Frame], home: Frame)] = []
    private let image: CGImage

    init(image: CGImage, at: CGPoint = .zero, locked: Bool = false) {
        self.image = image
        self.locked = locked
        frame = Frame(origin: at, size: CGSize(width: 100, height: 50))
    }

    func seed() -> PinSeed { PinSeed(image: image, at: frame.origin, scale: 2, isCard: true, locked: locked) }
    func recover(areas: [Frame], home: Frame) { recovered.append((areas, home)) }
    func close() { isClosed = true }
}

@MainActor
@Suite struct PinWiringTests {
    private static let area = Frame(x: 0, y: 25, width: 1000, height: 600)
    private let image: CGImage

    init() throws {
        image = try #require(Cards.swatch(Ink.rgb(10, 132, 255), scale: 1, dark: false))
    }

    /// Screens that fit a seed to `area` and say the pointer is on it.
    private func desk(areas: [Frame] = [area]) -> PinDesk<FakePin> {
        PinDesk(screens: PinScreens(areas: { areas }, home: { Self.area }, fit: { $0.fitted(in: Self.area) }))
    }

    private func pin(at: CGPoint = .zero, locked: Bool = false) -> FakePin {
        FakePin(image: image, at: at, locked: locked)
    }

    private func open(_ desk: PinDesk<FakePin>, locked: Bool = false, at: CGPoint = .zero) -> FakePin {
        let made = pin(at: at, locked: locked)
        _ = desk.open(PinSeed(image: image, at: at, scale: 2)) { _ in made }
        return made
    }

    // MARK: Opening

    @Test func onlyTheFirstPinExplainsHowToUsePins() {
        let desk = desk()
        let first = desk.open(PinSeed(image: image, at: .zero, scale: 2)) { _ in pin() }
        let second = desk.open(PinSeed(image: image, at: .zero, scale: 2)) { _ in pin() }
        #expect(first == .success("Pinned · scroll to zoom, right-click for more"))
        #expect(second == .success("Pinned"))
        #expect(desk.pins.count == 2)
    }

    @Test func aPinThatCantOpenSaysNothingAndIsNotKept() {
        let desk = desk()
        #expect(desk.open(PinSeed(image: image, at: .zero, scale: 2)) { _ in nil } == nil)
        #expect(desk.pins.isEmpty)
        // It doesn't count as the first, so the next one still explains.
        #expect(desk.open(PinSeed(image: image, at: .zero, scale: 2)) { _ in pin() } == .success(Notice.firstPin))
    }

    @Test func openingAPinShowsTheHiddenOnes() {
        let desk = desk()
        let hidden = open(desk)
        _ = desk.toggleHidden(toggleKeys: { "⌃4" })
        #expect(desk.hidden && hidden.isHidden)
        _ = open(desk)
        #expect(!desk.hidden && !hidden.isHidden)
    }

    // MARK: Restore

    @Test func closingAPinKeepsItsSeedForRestore() {
        let desk = desk()
        let first = open(desk, locked: true, at: CGPoint(x: 30, y: 40))
        let notice = desk.close(first, restoreKeys: "⌃3")
        #expect(notice == .plain("Pin closed · ⌃3 brings it back"))
        #expect(first.isClosed && desk.pins.isEmpty)
        #expect(desk.closed?.at == CGPoint(x: 30, y: 40) && desk.closed?.locked == true)
        #expect(desk.closed?.pngData != nil)
    }

    @Test func restoreFitsTheSeedToTheScreenAndForgetsIt() {
        let desk = desk()
        desk.close(open(desk, at: CGPoint(x: 5000, y: 5000)), restoreKeys: "")
        var opened: PinSeed?
        let notice = desk.restore { seed in
            opened = seed
            return pin(at: seed.at)
        }
        #expect(notice.kind == .success)
        // The pin is 50 x 25 points at 2x; it ends up inside the area.
        #expect(opened?.isCard == true)
        #expect(opened.map { Self.area.contains(CGRect(origin: $0.at, size: $0.naturalSize)) } == true)
        #expect(desk.closed == nil && desk.pins.count == 1)
    }

    @Test func aFailedRestoreKeepsTheSeedForTheNextTry() {
        let desk = desk()
        desk.close(open(desk), restoreKeys: "")
        #expect(desk.restore { _ in nil } == .problem("Couldn't restore the pin"))
        #expect(desk.closed != nil)
        #expect(desk.restore { _ in pin() }.kind == .success)
    }

    @Test func restoreWithNothingClosedSaysSo() {
        #expect(desk().restore { _ in pin() } == .problem("No closed pin to restore"))
    }

    // MARK: Hide and show

    @Test func hidingNeedsPinsAndSaysHowToBringThemBack() {
        let desk = desk()
        #expect(desk.toggleHidden(toggleKeys: { "⌃4" }) == .problem("No pins to hide"))
        let one = open(desk)
        #expect(desk.toggleHidden(toggleKeys: { "⌃4" }) == .plain("Pins hidden · ⌃4 brings them back"))
        #expect(one.isHidden && desk.frames.isEmpty)
    }

    @Test func hidingWordsTheKeysAfterThePinsAreHidden() {
        let desk = desk()
        _ = open(desk)
        let notice = desk.toggleHidden { Action.togglePins.menuText(pinsHidden: desk.hidden) + " in the menu bar" }
        #expect(notice == .plain("Pins hidden · Show Pins in the menu bar brings them back"))
    }

    @Test func showingBringsBackStrandedPinsAndSaysNothing() {
        let desk = desk()
        let one = open(desk)
        _ = desk.toggleHidden(toggleKeys: { "" })
        #expect(one.recovered.isEmpty)
        #expect(desk.toggleHidden(toggleKeys: { "" }) == nil)
        #expect(!one.isHidden && one.recovered.count == 1)
        #expect(one.recovered.first?.home == Self.area)
    }

    @Test func captureSnapsToPinsTopmostFirstAndNotHiddenOnes() {
        let desk = desk()
        let (below, above) = (open(desk, at: CGPoint(x: 1, y: 1)), open(desk, at: CGPoint(x: 2, y: 2)))
        #expect(desk.frames == [above.frame, below.frame])
        _ = desk.toggleHidden(toggleKeys: { "" })
        #expect(desk.frames.isEmpty)
    }

    // MARK: Close all

    @Test func closeAllKeepsLockedPinsAndRestoresTheLastClosed() {
        let desk = desk()
        let (a, kept, b) = (open(desk, at: CGPoint(x: 1, y: 1)), open(desk, locked: true), open(desk, at: CGPoint(x: 3, y: 3)))
        let notice = desk.closeAll(restoreKeys: "⌃3")
        #expect(notice == .plain("Closed 2 pins · 1 locked pin kept"))
        #expect(a.isClosed && b.isClosed && !kept.isClosed)
        #expect(desk.pins.count == 1 && desk.closed?.at == CGPoint(x: 3, y: 3))
    }

    @Test func closeAllWordsWhatBringsThemBack() {
        let one = desk()
        _ = open(one)
        #expect(one.closeAll(restoreKeys: "⌃3") == .plain("Closed 1 pin · ⌃3 brings it back"))
        let two = desk()
        _ = open(two)
        _ = open(two)
        #expect(two.closeAll(restoreKeys: "Restore Last Pin in the menu bar")
            == .plain("Closed 2 pins · Restore Last Pin in the menu bar brings back the last"))
    }

    @Test func closeAllWithNothingToCloseSaysWhy() {
        let desk = desk()
        #expect(desk.closeAll(restoreKeys: "") == .problem("No pins to close"))
        _ = open(desk, locked: true)
        #expect(desk.closeAll(restoreKeys: "") == .problem("1 locked pin kept · unlock it to close"))
        _ = open(desk, locked: true)
        #expect(desk.closeAll(restoreKeys: "") == .problem("2 locked pins kept · unlock them to close"))
        #expect(desk.closed == nil && desk.pins.count == 2)
    }

    @Test func closeAllShowsTheKeptPinsAgain() {
        let desk = desk()
        let kept = open(desk, locked: true)
        _ = open(desk)
        _ = desk.toggleHidden(toggleKeys: { "" })
        _ = desk.closeAll(restoreKeys: "")
        #expect(!desk.hidden && !kept.isHidden)
    }

    @Test func quittingClosesEveryWindow() {
        let desk = desk()
        let pins = [open(desk), open(desk, locked: true)]
        desk.close(pins[0], restoreKeys: "")
        desk.closeEverything()
        #expect(pins.allSatisfy(\.isClosed) && desk.pins.isEmpty && desk.closed == nil)
    }

    // MARK: Menu

    @Test func theMenuCountsPinsAndGreysOutWhatHasNothingToAct() {
        #expect(pinNoun(1) == "pin" && pinNoun(0) == "pins" && pinNoun(2) == "pins")
        let tray = TrayMenu(state: { TrayState(pinCount: 2, pinsHidden: true, canRestore: false) }, onAction: { _ in })
        tray.rebuild()
        let items = tray.menu.items.filter { !$0.isSeparatorItem }
        #expect(items.map(\.title).contains("Show Pins") && items.map(\.title).contains("Quit Pinch (closes 2 pins)"))
        #expect(!items[3].isEnabled && items[4].isEnabled && items[5].isEnabled)
    }

    // MARK: Previews

    @Test func everyPinStateRendersToAPNG() throws {
        let files = try PinPreview.write(to: PreviewTests.previews)
        // Each state and the whole desktop, on two themes at two scales.
        #expect(files.count == (PinPreview.states.count + 1) * 4)
        #expect(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test func aLockedPinsEdgeIsOrangeInThePreview() throws {
        let desktop = try #require(Desktop.make(.light, size: CGSize(width: 1280, height: 800), scale: 1))
        let pictures = try #require(PinPreview.pictures(on: desktop, dark: false))
        let pins = try #require(PinPreview.states.first { $0.name == "locked" }).pins(pictures)
        let image = try PinPreview.compose(pins, on: desktop)
        let at = try PinPreview.layout(pins[0], on: desktop)
        let pixels = try #require(Pixels(image))
        #expect(pixels.color(x: Int(at.minX) + 40, y: Int(at.minY)) == Ink.rgb(255, 159, 10))
    }
}
