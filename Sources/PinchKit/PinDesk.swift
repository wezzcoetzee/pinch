import AppKit

/// "pin" or "pins" for a count of `n`.
func pinNoun(_ n: Int) -> String { n == 1 ? "pin" : "pins" }

/// What the desk needs of a pin. `Pin` is one; tests use a stand-in, since a real pin is a window.
@MainActor
protocol PinHandle: AnyObject {
    var locked: Bool { get }
    var frame: Frame { get }
    var isHidden: Bool { get set }
    func seed() -> PinSeed
    func recover(areas: [Frame], home: Frame)
    func close()
}

extension Pin: PinHandle {}

/// What the desk asks of the screens, in global top-left points.
@MainActor
struct PinScreens {
    /// The part of every screen the menu bar and Dock leave free.
    var areas: @MainActor () -> [Frame]
    /// The free part of the screen the pointer is on, the one a stranded pin comes back to.
    var home: @MainActor () -> Frame?
    /// `seed` moved inside the free part of the screen it is on, zoomed out if it is bigger.
    var fit: @MainActor (PinSeed) -> PinSeed

    /// The Mac's own screens. A point outside every screen falls back to the primary one.
    static let system = PinScreens(
        areas: { free(of: NSScreen.screens) },
        home: { screen(at: Capture.cursorPosition()).flatMap { free(of: [$0]).first } },
        fit: { seed in
            screen(at: seed.at).flatMap { free(of: [$0]).first }.map(seed.fitted(in:)) ?? seed
        }
    )

    /// The screen holding `point`, else the primary one.
    @MainActor
    private static func screen(at point: CGPoint?) -> NSScreen? {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return nil }
        guard let point else { return primary }
        return screens.first { topLeft($0.frame, primary: primary.frame).contains(point) } ?? primary
    }

    @MainActor
    private static func free(of screens: [NSScreen]) -> [Frame] {
        guard let primary = NSScreen.screens.first?.frame else { return [] }
        return screens.map { topLeft($0.visibleFrame, primary: primary) }
    }

    /// A Cocoa rectangle (origin bottom-left of the primary screen) in global top-left points.
    private static func topLeft(_ rect: CGRect, primary: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primary.height - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// The open pins and the one most recently closed, with the rules that tie them together
/// (Hide Pins, Close All Pins, Restore Last Pin) and what each says. Windows come from the caller, so this runs without a screen.
@MainActor
final class PinDesk<P: PinHandle> {
    private(set) var pins: [P] = []
    /// Whether the pins are out of sight (Hide Pins), still open.
    private(set) var hidden = false
    /// The last closed pin, for Restore Last Pin.
    private(set) var closed: PinSeed?
    /// Whether a pin has opened since launch: only the first one explains how to use pins.
    private var explained = false
    private let screens: PinScreens

    init(screens: PinScreens) {
        self.screens = screens
    }

    /// Where a capture can snap to a pin: the latest (topmost) first, none while hidden.
    var frames: [Frame] {
        hidden ? [] : pins.reversed().map(\.frame)
    }

    // MARK: Opening

    /// Opens `seed` as a pin, showing the others if they were hidden. nil if `make` can't
    /// open it, so a restore keeps the seed.
    func open(_ seed: PinSeed, make: (PinSeed) -> P?) -> Notice? {
        guard let pin = make(seed) else { return nil }
        if hidden { setHidden(false) }
        pins.append(pin)
        defer { explained = true }
        return .success(explained ? "Pinned" : Notice.firstPin)
    }

    /// Brings the last closed pin back, fitted to the screen it was on. A failure keeps it.
    func restore(make: (PinSeed) -> P?) -> Notice {
        guard let seed = closed else { return .problem("No closed pin to restore") }
        guard let notice = open(screens.fit(seed), make: make) else {
            return .problem("Couldn't restore the pin")
        }
        closed = nil
        return notice
    }

    // MARK: Closing

    /// Closes `pin`, keeping its seed for Restore. `restoreKeys` says what brings it back.
    @discardableResult
    func close(_ pin: P, restoreKeys: String) -> Notice? {
        guard let index = pins.firstIndex(where: { $0 === pin }) else { return nil }
        closed = pins.remove(at: index).seed()
        pin.close()
        return .plain("Pin closed · \(restoreKeys) brings it back")
    }

    /// Closes every pin that isn't locked: locking is the user's way of saying "keep this".
    func closeAll(restoreKeys: String) -> Notice {
        let locked = pins.filter(\.locked).count
        let closing = pins.count - locked
        // The last pin closed is the one Restore brings back.
        guard let last = pins.last(where: { !$0.locked }) else {
            guard locked > 0 else { return .problem("No pins to close") }
            return .problem("\(locked) locked \(pinNoun(locked)) kept · unlock \(locked == 1 ? "it" : "them") to close")
        }
        closed = last.seed()
        pins.filter { !$0.locked }.forEach { $0.close() }
        pins.removeAll { !$0.locked }
        setHidden(false)
        if locked > 0 {
            return .plain("Closed \(closing) \(pinNoun(closing)) · \(locked) locked \(pinNoun(locked)) kept")
        }
        let brings = closing == 1 ? "it back" : "back the last"
        return .plain("Closed \(closing) \(pinNoun(closing)) · \(restoreKeys) brings \(brings)")
    }

    /// Closes every window, for quitting. Nothing is kept for a restore.
    func closeEverything() {
        pins.forEach { $0.close() }
        pins = []
    }

    // MARK: Hiding

    /// Hides the pins or shows them again; says how to get them back when hiding.
    /// `toggleKeys` is asked after the flip, since the menu entry it names depends on it.
    func toggleHidden(toggleKeys: () -> String) -> Notice? {
        guard !pins.isEmpty else { return .problem("No pins to hide") }
        setHidden(!hidden)
        return hidden ? .plain("Pins hidden · \(toggleKeys()) brings them back") : nil
    }

    /// Hides every pin window or shows them again. They stay open, so nothing is held that wasn't.
    /// Showing them brings back any pin that is no longer on a screen, which hiding
    /// can't be blamed for but is when the user would find out.
    private func setHidden(_ hide: Bool) {
        if hidden, !hide, let home = screens.home() {
            let areas = screens.areas()
            pins.forEach { $0.recover(areas: areas, home: home) }
        }
        hidden = hide
        pins.forEach { $0.isHidden = hide }
    }
}
