import AppKit

// The pin without its window: what the right-click menu offers, which key does what,
// and `PinModel`, the zoom, opacity, lock and readout state the window reflects.
// Everything here is plain values, so tests drive it without a screen.

/// What a pin can be told to do. Copy, Copy Text, Save and Close go to the app;
/// the others the pin does itself.
public enum PinCommand: Equatable, Sendable {
    case copy
    /// Recognise the text in the image and copy that.
    case copyText
    case save
    case rotate
    case toggleLock
    case actualSize
    case close

    /// Context menu entries, in order.
    public static let menu: [PinCommand] = [.copy, .copyText, .save, .rotate, .toggleLock, .actualSize, .close]

    /// The pin menu's last line, disabled: the gestures that have no menu entry.
    public static let menuHint = "Scroll to zoom · ⌘-scroll for opacity"

    /// The key the menu shows next to the entry (the pin handles the key itself).
    /// A locked pin ignores Esc, so Close shows none.
    public func accelerator(locked: Bool) -> (key: String, modifiers: NSEvent.ModifierFlags)? {
        switch self {
        case .copy: ("c", .command)
        case .copyText: ("t", .shift)
        case .save: ("s", .command)
        case .rotate: ("r", [])
        case .toggleLock: ("l", [])
        case .actualSize: ("0", [])
        case .close: locked ? nil : ("\u{1B}", [])
        }
    }

    /// The menu entry's text. Actual Size also restores the opacity, which it
    /// says once the pin is `dimmed`.
    public func label(locked: Bool, dimmed: Bool) -> String {
        switch self {
        case .copy: "Copy"
        case .copyText: "Copy Text"
        case .save: "Save to Desktop"
        case .rotate: "Rotate"
        case .toggleLock: locked ? "Unlock Position" : "Lock Position"
        case .actualSize: dimmed ? "Actual Size and Opacity" : "Actual Size"
        case .close: "Close"
        }
    }

    /// The right-click menu: each entry with its key, a separator before Close, and the hint last.
    /// Choosing an entry sends `action` to `target` with the command in `representedObject`.
    @MainActor
    public static func makeMenu(locked: Bool, dimmed: Bool, target: AnyObject, action: Selector) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for command in Self.menu {
            if command == .close { menu.addItem(.separator()) }
            let accelerator = command.accelerator(locked: locked)
            let item = NSMenuItem(
                title: command.label(locked: locked, dimmed: dimmed), action: action,
                keyEquivalent: accelerator?.key ?? "")
            let symbol = switch command {
            case .copy: "doc.on.doc"
            case .copyText: "text.viewfinder"
            case .save: "square.and.arrow.down"
            case .rotate: "rotate.right"
            case .toggleLock: locked ? "lock.open" : "lock"
            case .actualSize: "1.magnifyingglass"
            case .close: "xmark"
            }
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.keyEquivalentModifierMask = accelerator?.modifiers ?? []
            item.target = target
            item.representedObject = CommandBox(command)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let hint = NSMenuItem(title: menuHint, action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)
        return menu
    }

    /// `representedObject` has to be a class.
    final class CommandBox {
        let command: PinCommand
        init(_ command: PinCommand) { self.command = command }
    }
}

/// What a key press means to a pin.
enum PinKeyAction: Equatable {
    case command(PinCommand)
    /// Esc and ⌘W: closes, unless the pin is locked.
    case closeUnlessLocked
    /// ⌘= and ⌘-: zoom by this factor around the pin's centre.
    case zoom(CGFloat)
    case none

    /// `command` is ⌘ or ⌃. The key is the letter on the physical key (`Key.latin`), so R and L
    /// work on non-Latin layouts, and caps lock or shift don't turn R into another key.
    static func of(_ key: Key, command: Bool, shift: Bool) -> PinKeyAction {
        switch key {
        case .escape:
            return .closeUnlessLocked
        case let .character(c):
            switch (c.lowercased(), command) {
            case ("c", true): return .command(.copy)
            case ("t", false) where shift: return .command(.copyText)
            case ("s", true): return .command(.save)
            case ("w", true): return .closeUnlessLocked
            case ("=", true), ("+", true): return .zoom(PinModel.zoomStep)
            case ("-", true): return .zoom(1 / PinModel.zoomStep)
            case ("r", false): return .command(.rotate)
            case ("l", false): return .command(.toggleLock)
            case ("0", false), ("1", false), ("0", true): return .command(.actualSize)
            default: return .none
            }
        default:
            return .none
        }
    }
}

/// Tells a double-click from two clicks: the second press comes within the system's
/// interval and `slop` points of the first. Positions are global; an unknown one counts as close.
struct ClickTracker {
    private var last: (time: TimeInterval, at: CGPoint?)?

    /// The system's double-click interval, or a fallback when it reads as zero.
    static var systemInterval: TimeInterval {
        let interval = NSEvent.doubleClickInterval
        return interval > 0 ? interval : 0.35
    }

    /// Records a press and says whether it completes a double-click.
    mutating func press(
        at: CGPoint?, time: TimeInterval,
        interval: TimeInterval = ClickTracker.systemInterval, slop: CGFloat = PinModel.doubleClickSlop
    ) -> Bool {
        defer { last = (time, at) }
        guard let last, time - last.time < interval else { return false }
        guard let from = last.at, let at else { return true }
        return hypot(from.x - at.x, from.y - at.y) <= slop
    }
}

/// A pin's state, in points. The window reflects it and never decides anything itself.
struct PinModel: Equatable {
    /// The readout chip: its text, a shorter form for narrow pins, and when it goes.
    struct Readout: Equatable {
        var full: String
        var short: String
        var until: Date
    }

    /// A double-click's presses may be this far apart, in points.
    static let doubleClickSlop = Scene.doubleClickSlop
    /// How long the readout chip and, after a lock change, the lock badge stay up.
    static let readoutLifetime: TimeInterval = 1
    /// One scroll line, or one ⌘= / ⌘- press, zooms by this factor.
    static let zoomStep: CGFloat = 1.1
    /// Zooming out stops when the pin's short side would drop below this, in points.
    static let minSide: CGFloat = 24
    /// Zooming in stops at this many times the image's size...
    static let maxZoom: CGFloat = 8
    /// ...or when the pin's window would hold this many pixels, whichever comes first.
    /// Every zoom step resizes the window, so this bounds its memory.
    static let maxWindowPixels: CGFloat = 16_000_000
    static let opacityRange: ClosedRange<CGFloat> = 0.15...1
    /// Opacity change per scroll line.
    static let opacityStep: CGFloat = 0.05

    /// The image's size in pixels.
    var pixels: CGSize
    /// Image pixels per point at 100% zoom.
    var scale: CGFloat
    var zoom: CGFloat = 1
    var opacity: CGFloat = 1
    var locked = false
    var readout: Readout?
    /// Until when the lock badge shows even though the pointer is elsewhere.
    var badgeUntil: Date?

    init(pixels: CGSize, scale: CGFloat, zoom: CGFloat = 1, opacity: CGFloat = 1, locked: Bool = false) {
        self.pixels = pixels
        self.scale = scale
        self.zoom = zoom
        self.opacity = opacity
        self.locked = locked
    }

    // MARK: Size

    /// Whether the pin is faded, so Actual Size has an opacity to restore.
    var dimmed: Bool { opacity < 1 }

    /// The size in points at 100% zoom.
    var naturalSize: CGSize { PinGeometry.naturalSize(pixels: pixels, scale: scale) }

    /// The size in points at the current zoom.
    var displaySize: CGSize {
        CGSize(width: naturalSize.width * zoom, height: naturalSize.height * zoom)
    }

    /// The smallest zoom that keeps the short side at `minSide` points (never above 100%).
    var minZoom: CGFloat { Self.minZoom(naturalSize: naturalSize) }

    /// `minZoom` for a pin whose size at 100% is `naturalSize`.
    static func minZoom(naturalSize: CGSize) -> CGFloat {
        min(max(minSide / min(naturalSize.width, naturalSize.height), 0.1), 1)
    }

    /// The largest zoom for a window of `windowScale` pixels per point: `maxZoom`, or less
    /// if the window would pass `maxWindowPixels`. Never below 100%, which is always allowed.
    func maxZoom(windowScale: CGFloat) -> CGFloat {
        let pixelsAt100 = pixels.width * pixels.height * pow(windowScale / scale, 2)
        return min(max((Self.maxWindowPixels / pixelsAt100).squareRoot(), 1), Self.maxZoom)
    }

    /// Zooms to `zoom`, kept between `minZoom` and `maxZoom`. Returns the new size over the old.
    @discardableResult
    mutating func setZoom(_ zoom: CGFloat, windowScale: CGFloat) -> CGFloat {
        let old = self.zoom
        self.zoom = min(max(zoom, minZoom), maxZoom(windowScale: windowScale))
        return self.zoom / old
    }

    /// Where the top-left corner goes when the pin is resized by `ratio` and the point
    /// `anchor` (in the pin, from its top-left) stays where it is. No anchor keeps the corner.
    static func origin(after ratio: CGFloat, from origin: CGPoint, anchor: CGPoint?) -> CGPoint {
        guard let anchor else { return origin }
        return CGPoint(x: origin.x + anchor.x * (1 - ratio), y: origin.y + anchor.y * (1 - ratio))
    }

    /// A quarter turn clockwise: the image's width and height swap.
    mutating func rotate() {
        pixels = CGSize(width: pixels.height, height: pixels.width)
    }

    // MARK: Opacity, lock and their readouts

    /// Sets the opacity (kept between 15% and 100%) and says so.
    mutating func setOpacity(_ opacity: CGFloat, now: Date) {
        self.opacity = min(max(opacity, Self.opacityRange.lowerBound), Self.opacityRange.upperBound)
        let percent = Self.percent(self.opacity)
        // A dimmed pin says how to undo it; narrow pins keep just the number.
        showReadout(dimmed ? "Opacity \(percent) · 0 resets" : "Opacity \(percent)", short: percent, now: now)
    }

    /// 100% zoom and full opacity, saying the zoom. Returns the size ratio, as `setZoom`.
    @discardableResult
    mutating func actualSize(windowScale: CGFloat, now: Date) -> CGFloat {
        let ratio = setZoom(1, windowScale: windowScale)
        setOpacity(1, now: now)
        showZoom(now: now)
        return ratio
    }

    /// Shows the zoom as a percentage in the chip.
    mutating func showZoom(now: Date) {
        let texts = Self.zoomTexts(zoom)
        showReadout(texts.full, short: texts.short, now: now)
    }

    /// Locks or unlocks the position. The lock badge shows for a second, with the new state.
    mutating func toggleLock(now: Date) {
        locked.toggle()
        if locked {
            badgeUntil = now + Self.readoutLifetime
            showReadout("Position locked", short: "Locked", now: now)
        } else {
            badgeUntil = nil
            showReadout("Unlocked", short: "Unlocked", now: now)
        }
    }

    /// Tells the user why a locked pin ignored what they just did.
    mutating func explainLock(now: Date) {
        badgeUntil = now + Self.readoutLifetime
        showReadout("Locked · L to unlock", short: "Locked", now: now)
    }

    private mutating func showReadout(_ full: String, short: String, now: Date) {
        readout = Readout(full: full, short: short, until: now + Self.readoutLifetime)
    }

    /// When `expire` should next run, if a chip or badge is timed.
    var nextExpiry: Date? {
        [readout?.until, badgeUntil].compactMap { $0 }.min()
    }

    /// Removes the chip and the badge once they are due. Whether anything went.
    @discardableResult
    mutating func expire(now: Date) -> Bool {
        var changed = false
        if let readout, readout.until <= now {
            self.readout = nil
            changed = true
        }
        if let badgeUntil, badgeUntil <= now {
            self.badgeUntil = nil
            changed = true
        }
        return changed
    }

    // MARK: Texts

    /// The zoom chip's text and its short form for narrow pins. Away from 100% it
    /// says how to get back, as the opacity chip does.
    static func zoomTexts(_ zoom: CGFloat) -> (full: String, short: String) {
        let short = percent(zoom)
        return (zoom * 100).rounded() == 100 ? (short, short) : ("\(short) · 0 resets", short)
    }

    /// `fraction` as a whole percentage, e.g. "60%".
    static func percent(_ fraction: CGFloat) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }
}

/// Image helpers for pins.
enum PinImage {
    /// `image` turned a quarter clockwise, pixel for pixel; nil if no bitmap could be made.
    static func rotatedClockwise(_ image: CGImage) -> CGImage? {
        let (w, h) = (image.width, image.height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: h, height: w, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        // Context space is y up: a quarter turn the other way round the origin, then back up into view.
        context.interpolationQuality = .none
        context.translateBy(x: 0, y: CGFloat(w))
        context.rotate(by: -.pi / 2)
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage()
    }
}
