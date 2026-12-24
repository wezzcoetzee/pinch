import AppKit
import CoreGraphics
import Foundation

// The capture overlay's state machine, with no windows attached, so it can be driven
// and rendered headlessly. It holds `Screen`, `Drag`, `Edges`,
// `Exit`, `Notice`, `Reopened`, and the key handling. The window layer (OverlayWindow
// / OverlayView, loupe, hint bar, label and handle drawing, IME) feeds it input and
// draws what `view(of:)` describes.
//
// COORDINATE CONVENTION (all four overlay parts follow it)
// - Everything inside the Scene, Annotation and Toolbar is in a screen's DEVICE PIXELS,
//   origin at that screen's top-left, y down: `Px`, `IRect`, `CGPoint` in annotations.
// - Each screen has its own pixel space (index into `Scene.screens`); a position is a
//   `ScreenPoint` (screen index + `Px`). There is no cross-screen pixel space.
// - GLOBAL coordinates (`Frame`, `Screen.origin`, pins' `at`, `Scene.area`) are POINTS,
//   origin at the primary display's top-left, y down (CoreGraphics display space, as
//   CGWindowList and SCDisplay report). AppKit's bottom-left global space is converted
//   only at the AppKit edge (windows, NSEvent, NSScreen) by the window layer and
//   `Capture`. `Screen.toGlobal` / `local` convert between pixels and global points.
// - Drawing targets are `PixelContext.make` bitmaps: flipped user space, one unit per
//   pixel, (0, 0) top-left. A view that is `isFlipped` can show one 1:1 per backing pixel.
// - Colours are packed 0xRRGGBB `UInt32` (`Ink`).

// MARK: - Input types

/// Modifier keys held. Set `Scene.mods` from `flagsChanged`/event flags.
public struct Modifiers: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let shift = Modifiers(rawValue: 1)
    public static let command = Modifiers(rawValue: 2)
    public static let option = Modifiers(rawValue: 4)
    public static let control = Modifiers(rawValue: 8)
}

/// A pressed key, as the Scene cares about it.
public enum Key: Equatable, Sendable {
    case escape
    case enter
    case backspace
    case arrow(Arrow)
    /// A printable key: for shortcuts, the Latin letter or digit (see `Key.latin`).
    /// The text it types is passed separately to `onKey`.
    case character(String)
    /// Anything else (function keys, Tab...); ignored.
    case other

    public enum Arrow: Sendable { case left, right, up, down }

    /// The letters and digits printed on an ANSI keyboard's keys, by macOS virtual key code.
    private static let ansi: [UInt16: String] = [
        0: "a", 11: "b", 8: "c", 2: "d", 14: "e", 3: "f", 5: "g", 4: "h", 34: "i", 38: "j",
        40: "k", 37: "l", 46: "m", 45: "n", 31: "o", 35: "p", 12: "q", 15: "r", 1: "s",
        17: "t", 32: "u", 9: "v", 13: "w", 7: "x", 16: "y", 6: "z",
        29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9",
    ]

    /// The key a shortcut should match: `characters` (NSEvent.charactersIgnoringModifiers),
    /// except that a character outside ASCII (Cyrillic, Greek layouts) becomes the letter
    /// or digit printed on the physical key `keyCode` (ANSI layout), so `R` still means
    /// the rectangle.
    public static func latin(characters: String, keyCode: UInt16) -> String {
        guard !characters.allSatisfy(\.isASCII), let ascii = ansi[keyCode] else { return characters }
        return ascii
    }
}

/// How the pointer should look. The window layer maps these to `NSCursor`.
public enum CursorKind: Equatable, Sendable {
    case crosshair, arrow, pointingHand, move, text
    case resizeLeftRight, resizeUpDown
    /// Top-left/bottom-right diagonal, and the other diagonal.
    case resizeNWSE, resizeNESW
}

// MARK: - Output types

/// What the user chose to do with the capture. Images are
/// selection-sized RGBA CGImages at the screen's pixel resolution.
public enum Export: @unchecked Sendable {
    case copy(CGImage)
    case save(CGImage)
    /// Copy a colour as `text` (hex or rgb()); `color` is for the HUD swatch.
    case copyColor(text: String, color: UInt32)
    /// Copy the text in this image, once recognised.
    case recogniseText(CGImage)
    /// `at` is the image's top-left in global points, `scale` its backing scale.
    case pin(image: CGImage, at: CGPoint, scale: CGFloat)
    case pinColor(color: UInt32, at: CGPoint, scale: CGFloat)
}

/// What an input did to the capture.
public enum Outcome: @unchecked Sendable {
    case `continue`
    case cancel
    case export(Export)
    /// The overlay closed itself and the user should hear why (display layout or scale changed).
    case closed(String)
}

// MARK: - Screen

/// A monitor's frozen pixels, in the screen's device pixels.
/// Keeps the original `CGImage` directly (zero full-screen CPU copy on capture) and
/// reads only the regions needed for exports, the loupe, or single-pixel colour picks.
public final class Pixels: @unchecked Sendable {
    public let width: Int
    public let height: Int
    private let image: CGImage

    /// Lazily materialized RGBA8 sRGB buffer, allocated only if `color(x:y:)` is called
    /// repeatedly on the same instance (e.g. full-image scans in tests). Normal interactive
    /// capture never allocates it.
    private let lock = NSLock()
    private var colorReads = 0
    private var backing: (context: CGContext, bytes: UnsafeMutableRawPointer)?

    /// Wraps `image` without copying its pixels; nil for an empty image.
    public init?(_ image: CGImage) {
        let (width, height) = (image.width, image.height)
        guard width > 0, height > 0 else { return nil }
        self.width = width
        self.height = height
        self.image = image
    }

    /// The colour at (x, y), coordinates clamped to the image, as 0xRRGGBB.
    public func color(x: Int, y: Int) -> UInt32 {
        let cx = min(max(x, 0), width - 1)
        let cy = min(max(y, 0), height - 1)
        lock.lock()
        if let backing {
            let color = Self.readColor(from: backing, x: cx, y: cy)
            lock.unlock()
            return color
        }
        colorReads += 1
        if colorReads > 4, let built = Self.makeBacking(from: image, width: width, height: height) {
            backing = built
            let color = Self.readColor(from: built, x: cx, y: cy)
            lock.unlock()
            return color
        }
        lock.unlock()
        // Single-pixel sample: crop 1×1 into a 4-byte sRGB context over opaque black.
        var pixel: (UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 255)
        guard let cropped = image.cropping(to: CGRect(x: cx, y: cy, width: 1, height: 1)),
              let space = Self.sRGB
        else { return 0 }
        withUnsafeMutableBytes(of: &pixel) { raw in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(
                      data: base, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  )
            else { return }
            ctx.setFillColor(Self.opaqueBlack)
            ctx.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
            ctx.interpolationQuality = .none
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return Ink.rgb(Int(pixel.0), Int(pixel.1), Int(pixel.2))
    }

    /// Draws the `rect` part of the picture at (0, 0) of `context` (a `PixelContext.make` bitmap
    /// of at least that size). Pixels outside the screen are left untouched (or filled black if
    /// `fillOutsideBlack` is true).
    public func draw(_ rect: IRect, into context: CGContext) {
        let from = rect.intersect(IRect(0, 0, width, height))
        let (dx, dy) = (from.x - rect.x, from.y - rect.y)
        let cols = min(from.w, context.width - dx)
        let rows = min(from.h, context.height - dy)
        guard cols > 0, rows > 0 else { return }
        lock.lock()
        let cached = backing
        lock.unlock()
        if let cached, let target = context.data {
            for row in 0..<rows {
                let src = cached.bytes + (from.y + row) * cached.context.bytesPerRow + from.x * 4
                memcpy(target + (dy + row) * context.bytesPerRow + dx * 4, src, cols * 4)
            }
            return
        }
        guard let cropped = image.cropping(to: CGRect(x: from.x, y: from.y, width: cols, height: rows)) else { return }
        context.saveGState()
        context.setFillColor(Self.opaqueBlack)
        context.fill(CGRect(x: dx, y: dy, width: cols, height: rows))
        // `PixelContext` is flipped (y down); flip back locally so row 0 of `cropped` lands at `dy`.
        context.translateBy(x: CGFloat(dx), y: CGFloat(dy + rows))
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .none
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: cols, height: rows))
        context.restoreGState()
    }

    /// The whole picture, for the window layer's base layer.
    public var cgImage: CGImage? { image }

    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)
    private static let opaqueBlack = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)

    private static func readColor(from backing: (context: CGContext, bytes: UnsafeMutableRawPointer), x: Int, y: Int) -> UInt32 {
        let row = backing.bytes.assumingMemoryBound(to: UInt8.self) + y * backing.context.bytesPerRow
        let p = row + x * 4
        return Ink.rgb(Int(p[0]), Int(p[1]), Int(p[2]))
    }

    private static func makeBacking(from image: CGImage, width: Int, height: Int) -> (context: CGContext, bytes: UnsafeMutableRawPointer)? {
        guard let space = sRGB,
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              let bytes = context.data
        else { return nil }
        let whole = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(opaqueBlack)
        context.fill(whole)
        context.draw(image, in: whole)
        return (context, bytes)
    }
}

/// One monitor's frozen pixels and the window frames on it. The icons and
/// loupe width belong to the window layer.
public struct Screen {
    public let pixels: Pixels
    /// The screen's bounds in pixels: (0, 0, width, height).
    public let bounds: IRect
    /// The monitor's top-left in global points.
    public let origin: CGPoint
    /// Backing scale: pixels per point.
    public let scale: CGFloat
    /// Snappable windows, topmost first, in pixels, clipped to `bounds`, those with a side under `Scene.minWindow` points dropped.
    public let windows: [IRect]
    /// What the menu bar and Dock leave free, in pixels, when known.
    public let visible: IRect?

    /// `frames` are global window frames; `visible` is the monitor's free area in global points
    /// (`Capture.visibleFrame`). nil for an empty image.
    public init?(shot: Shot, frames: [Frame], visible: Frame?) {
        guard let pixels = shot.pixels else { return nil }
        let bounds = IRect(0, 0, pixels.width, pixels.height)
        let (origin, scale) = (shot.monitor.origin, shot.scale)
        self.pixels = pixels
        self.bounds = bounds
        self.origin = origin
        self.scale = scale
        // What shows of a window is what can be picked, so helper windows and
        // slivers at the edge of the screen are not worth snapping to.
        let least = Int((Scene.minWindow * scale).rounded())
        let clipped = { (frame: Frame) in Screen.pixels(of: frame, origin: origin, scale: scale).intersect(bounds) }
        windows = frames.map(clipped).filter { $0.w >= least && $0.h >= least }
        self.visible = visible.map(clipped).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Scales a UI metric in points to this screen's pixels.
    public func ui(_ points: CGFloat) -> Int { Int((points * scale).rounded()) }

    /// Whether `r` is too thin to grab or use: its short side is under `Scene.minSide` points.
    public func tooThin(_ r: IRect) -> Bool { min(r.w, r.h) < ui(Scene.minSide) }

    /// The top of the free area, below the menu bar.
    public var top: Int { visible?.y ?? 0 }

    /// Where a pill of chrome text sits: its horizontal centre and bottom edge (above the Dock when known).
    public var pillAnchor: Px {
        guard let visible else { return Px(bounds.w / 2, bounds.h - ui(40)) }
        return Px(visible.x + visible.w / 2, visible.bottom - ui(12))
    }

    /// The colour under `p` (clamped to the screen).
    public func pixel(_ p: Px) -> UInt32 { pixels.color(x: p.x, y: p.y) }

    /// A pixel on this screen in global points.
    public func toGlobal(_ p: Px) -> CGPoint {
        CGPoint(x: origin.x + CGFloat(p.x) / scale, y: origin.y + CGFloat(p.y) / scale)
    }

    /// A rectangle on this screen in global points.
    public func toFrame(_ r: IRect) -> Frame {
        let at = toGlobal(Px(r.x, r.y))
        return Frame(x: at.x, y: at.y, width: CGFloat(r.w) / scale, height: CGFloat(r.h) / scale)
    }

    /// A global point in this screen's pixels (truncating, not rounding).
    public func local(_ global: CGPoint) -> Px {
        Px(Int((global.x - origin.x) * scale), Int((global.y - origin.y) * scale))
    }

    /// The topmost window under `p`, or the whole screen.
    public func snap(_ p: Px) -> IRect { windows.first { $0.contains(p) } ?? bounds }

    /// A global frame in this screen's pixels (each value rounded).
    public func pixels(of frame: Frame) -> IRect { Screen.pixels(of: frame, origin: origin, scale: scale) }

    private static func pixels(of frame: Frame, origin: CGPoint, scale: CGFloat) -> IRect {
        func px(_ v: CGFloat) -> Int { Int((v * scale).rounded()) }
        return IRect(px(frame.minX - origin.x), px(frame.minY - origin.y), px(frame.width), px(frame.height))
    }
}

// MARK: - Scene state

/// A pointer or text position: which screen, and where on it.
public struct ScreenPoint: Equatable, Sendable {
    public var screen: Int
    public var at: Px
    public init(screen: Int, at: Px) {
        self.screen = screen
        self.at = at
    }
}

/// The selected area: which screen, and its pixels.
public struct Selection: Equatable, Sendable {
    public var screen: Int
    public var rect: IRect
    public init(screen: Int, rect: IRect) {
        self.screen = screen
        self.rect = rect
    }
}

/// Which edges of the selection a drag grabs.
public struct Edges: Equatable, Sendable {
    public var left = false, right = false, top = false, bottom = false
    public init(left: Bool = false, right: Bool = false, top: Bool = false, bottom: Bool = false) {
        self.left = left
        self.right = right
        self.top = top
        self.bottom = bottom
    }
    public var any: Bool { left || right || top || bottom }
    public var cursor: CursorKind {
        switch (left || right, top || bottom) {
        case (true, true): left == top ? .resizeNWSE : .resizeNESW
        case (true, false): .resizeLeftRight
        default: .resizeUpDown
        }
    }
}

/// What a held mouse button is doing.
public enum Drag: Equatable, Sendable {
    case idle
    case selecting(from: Px)
    /// Dragging the selection by `grab`, the press's offset inside it. `from` is the rectangle before the drag, which Esc restores.
    case moving(grab: Px, from: IRect)
    /// Dragging `edges` of `from`, the rectangle before the drag.
    case resizing(from: IRect, edges: Edges)
    case drawing
}

/// What asked to give up the markup; the discard warning names it.
public enum Exit: Equatable, Sendable {
    case escape, rightClick, click, button

    /// "Press Esc again to discard markup", "Right-click again to clear markup",
    /// "Click again to discard markup", "Click Cancel again to discard markup".
    public var warning: String {
        switch self {
        case .escape: "Press Esc again to discard markup"
        case .rightClick: "Right-click again to clear markup"
        case .click: "Click again to discard markup"
        case .button: "Click Cancel again to discard markup"
        }
    }
}

/// What the window layer draws for one screen. These are the decisions made
/// before drawing (layer order: dimmed base, `markupImage`, `liveShape`, highlight outline, label +
/// handles + toolbar, pill, loupe).
public struct ScreenView {
    /// The selection on this screen.
    public var selection: IRect?
    /// With no selection, the window under the pointer (what a click would pick).
    public var hover: IRect?
    /// `selection ?? hover`: undimmed, outlined in accent over a dark line.
    public var highlight: IRect? { selection ?? hover }
    /// Annotations or a shape in progress exist, so draw `Scene.markupImage` and `Scene.liveShape` over the selection.
    public var markedUp: Bool
    /// The toolbar's buttons, empty while there is no idle selection here.
    public var toolbar: [Toolbar.Placement]
    /// Handles are hidden while a shape is being drawn.
    public var showHandles: Bool
    /// The size label's text (warning, notice, size readout, typing hint or "W × H"); nil with no selection.
    public var label: String?
    /// The toolbar's look for `Toolbar.draw`; nil with no selection. While a button is held only it lights up.
    public var look: Toolbar.Look?
    /// The loupe's centre when it shows on this screen.
    public var loupe: Px?
    /// Whether the idle hint pill shows (no press yet, no selection, pointer here, and no `pill`
    /// taking its place); `hasLastArea` adds the L item.
    public var showHint: Bool
    public var hasLastArea: Bool
    /// A pill under the cursor carrying a warning or notice when the label is on another screen.
    public var pill: String?
}

/// The capture overlay's state machine.
@MainActor
public final class Scene {
    // Constants.
    /// A double-click's presses may be this far apart, in points.
    public nonisolated static let doubleClickSlop: CGFloat = 3
    /// How far the pointer may drift from where a notice appeared before it goes, in points.
    public nonisolated static let noticeReach: CGFloat = 12
    /// Windows with a side shorter than this, in points, are not snapped to.
    public nonisolated static let minWindow: CGFloat = 40
    /// The shortest side a selection may have, in points.
    public nonisolated static let minSide: CGFloat = 2
    /// The least reach, in pixels, of a selection's edge grab zone.
    public nonisolated static let minGrab = 2
    /// Why the overlay closes itself when a display changes mid-capture.
    public nonisolated static let displayChanged = "Display changed · capture closed"

    // Collaborators, injectable so tests are headless and deterministic.
    /// Monotonic seconds; default `ProcessInfo.systemUptime`. Used for double-clicks.
    public var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// The system's double-click interval; default `NSEvent.doubleClickInterval`.
    public var doubleClickInterval: TimeInterval = NSEvent.doubleClickInterval
    /// The pasteboard's text on one line (lines joined by a space); read only on paste.
    public var pasteboardText: () -> String? = {
        NSPasteboard.general.string(forType: .string).map { text in
            var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            if lines.last?.isEmpty == true { lines.removeLast() }
            return lines.joined(separator: " ")
        }
    }
    /// Modifiers currently held. A modifier still held from the capture shortcut counts at once, so the window layer seeds it from `NSEvent.modifierFlags`.
    public var mods: Modifiers = []

    // State the window layer reads.
    public private(set) var screens: [Screen]
    public private(set) var cursor: ScreenPoint?
    public private(set) var selection: Selection?
    public private(set) var drag: Drag = .idle
    public private(set) var tool: Tool?
    /// Stroke width in points (default 3, 1...20).
    public private(set) var size: CGFloat = 3
    /// The text being typed: its screen and where the user placed it. Non-nil means input-method composition should be on and the candidate window opens at `at`.
    public private(set) var typing: ScreenPoint?
    /// The previous capture's area, in global points, for L to reselect.
    public let lastArea: Frame?

    /// The palette slot the user picked. Until they do, the highlighter is yellow and every
    /// other tool red (see `ink(for:)`).
    var color: Int?
    var annotations = Markup()
    /// The shape being drawn, or the text being typed.
    var current: Annotation?
    /// What warned that the next one discards the markup.
    var discardArmed: Exit?
    /// The toolbar button under the held press. It acts on release over the same button, so sliding off aborts.
    var armed: Toolbar.Button?
    /// The last input was a scroll, so the size readout shows. A move, press or key ends it.
    var scrolled = false
    /// The first press of this capture has happened, so the idle hint is gone.
    var pressed = false
    /// The previous press: when, on which screen, and where.
    var lastClick: (at: TimeInterval, screen: Int, p: Px)?
    /// Screens whose picture changed since they were last asked to repaint.
    var dirty: [Bool]

    /// A message in the size label's slot, and where the pointer was when it appeared.
    /// It goes once the pointer is `noticeReach` away.
    struct Note: Equatable {
        var text: String
        /// The pointer's screen and position when the note was set, or when it first moved if there was none.
        var from: ScreenPoint?
    }
    var note: Note?

    /// A finished text label reopened for typing. It is lifted out of the markup while
    /// `current` holds the copy being edited, and goes back at the end.
    struct Reopened {
        /// Where it sat in the markup.
        var at: Int
        /// The label as it was, which undo restores.
        var was: Annotation
        /// Whether the text or size was touched; if not, `was` goes straight back and leaves no undo step.
        var changed: Bool
    }
    var reopened: Reopened?

    /// What `markupImage` keeps between calls while markup is showing, so a repaint does not
    /// rebuild a selection-sized picture. Emptied once the markup is gone.
    private struct CropKey: Equatable {
        var screen: Int
        var rect: IRect
        var revision: UInt64
    }
    private var crop: (key: CropKey, context: CGContext)?
    /// How many times a crop was composed from scratch, for tests of the cache.
    private(set) var cropBuilds = 0
    var hasCachedCrop: Bool { crop != nil }

    /// `cursor` and `lastArea` are global points.
    public init(screens: [Screen], cursor: CGPoint?, lastArea: Frame?) {
        self.screens = screens
        self.lastArea = lastArea
        dirty = Array(repeating: false, count: screens.count)
        self.cursor = cursor.flatMap { global in
            screens.enumerated().lazy
                .map { ScreenPoint(screen: $0.offset, at: $0.element.local(global)) }
                .first { screens[$0.screen].bounds.contains($0.at) }
        }
    }

    // MARK: Pointer

    /// The pointer left screen `screen`.
    public func onLeave(_ screen: Int) {
        guard drag == .idle, cursor?.screen == screen else { return }
        cursor = nil
        redraw(screen)
    }

    /// The pointer moved on `screen` (pixels). Drives selecting, moving, resizing, drawing; ends the size readout; expires notices.
    public func onMove(_ screen: Int, _ p: Px) {
        endScroll()
        if var note {
            let from = note.from ?? ScreenPoint(screen: screen, at: p)
            note.from = from
            self.note = note
            let reach = Scene.noticeReach * screens[screen].scale
            if from.screen != screen || !Scene.near(from.at.point, p.point, slop: reach) {
                self.note = nil
                redrawAll()
            }
        }
        let previous = cursor?.screen
        cursor = ScreenPoint(screen: screen, at: p)
        if var sel = selection {
            let bounds = screens[sel.screen].bounds
            switch drag {
            case let .selecting(from):
                sel.rect = IRect.spanning(from, p).intersect(bounds)
            case let .moving(grab, _):
                sel.rect.x = Scene.clamp(p.x - grab.x, 0, bounds.w - sel.rect.w)
                sel.rect.y = Scene.clamp(p.y - grab.y, 0, bounds.h - sel.rect.h)
            case let .resizing(from, edges):
                func pick(_ moving: Bool, _ edge: Int, _ cursor: Int) -> Int { moving ? cursor : edge }
                let a = Px(pick(edges.left, from.x, p.x), pick(edges.top, from.y, p.y))
                let b = Px(pick(edges.right, from.right, p.x), pick(edges.bottom, from.bottom, p.y))
                sel.rect = IRect.spanning(a, b).intersect(bounds)
            case .drawing:
                current?.dragTo(p.point)
            case .idle:
                break
            }
            selection = sel
        }
        if let previous, previous != screen { redraw(previous) }
        redraw(screen)
    }

    /// Left press at the current cursor on `screen`: toolbar arm, double-click copy, edge resize, move, annotate or new selection.
    public func onPress(_ screen: Int) -> Outcome {
        endScroll()
        // The second press on Cancel must still find the warning the first raised.
        let again = discardArmed == .button
            && cursor.map { $0.screen == screen && button(screen: screen, at: $0.at) == .cancel } == true
        let wasArmed = again || disarm()
        armed = nil
        guard let here = cursor, here.screen == screen else { return .continue }
        let p = here.at
        pressed = true
        finishTyping()
        if let button = button(screen: screen, at: p) {
            armed = button
            redraw(screen)
            return .continue
        }
        // The gaps and padding of the toolbar swallow the press too.
        if overToolbar(screen, p) {
            redraw(screen)
            return .continue
        }
        // A double-click is two presses close in time and place, the first inside the
        // selection: a click that picked a window and a press that moves or resizes it
        // must not copy.
        let slop = Scene.doubleClickSlop * screens[screen].scale
        let now = clock()
        let first = lastClick.flatMap { last in
            last.screen == screen && now - last.at < doubleClickInterval
                && Scene.near(last.p.point, p.point, slop: slop) ? last.p : nil
        }
        lastClick = (now, screen, p)

        let sel = selection.flatMap { $0.screen == screen ? $0.rect : nil }
        let edges = sel.map { edgesAt(screen, $0, p) } ?? Edges()
        if let sel, tool == nil, sel.contains(p), let first, sel.contains(first) {
            return click(.copy)
        } else if let sel, edges.any {
            // Edges win over a tool, so the crop stays adjustable while marking up.
            drag = .resizing(from: sel, edges: edges)
        } else if let sel, sel.contains(p) {
            if let tool {
                beginAnnotation(screen, tool, p)
            } else {
                drag = .moving(grab: Px(p.x - sel.x, p.y - sel.y), from: sel)
            }
        } else {
            pressOutside(screen, p, armed: wasArmed)
        }
        redrawAll()
        return .continue
    }

    /// A press away from the selection starts a new one. Markup survives a stray click:
    /// the first press only warns, the second discards it.
    private func pressOutside(_ screen: Int, _ p: Px, armed: Bool) {
        if !annotations.isEmpty {
            if !armed {
                discardArmed = .click
                return
            }
            clearSelection()
        }
        selection = Selection(screen: screen, rect: IRect(p.x, p.y, 0, 0))
        drag = .selecting(from: p)
        tool = nil
    }

    private func beginAnnotation(_ screen: Int, _ tool: Tool, _ p: Px) {
        // The Text tool on a finished label edits it rather than adding another.
        if tool == .text, let (at, label) = labelUnder(p) {
            reopen(screen, at, label)
            return
        }
        let scale = screens[screen].scale
        let step = annotations.filter(\.isStep).count + 1
        let shape = Annotation.start(
            tool, at: p.point, color: ink(for: tool), size: size * scale, step: step, scale: scale
        )
        switch tool {
        case .step:
            annotations.push(shape)
        case .text:
            current = shape
            typing = ScreenPoint(screen: screen, at: p)
        default:
            current = shape
            drag = .drawing
        }
    }

    /// The newest finished label whose box covers `p`, and where it sits in the markup.
    private func labelUnder(_ p: Px) -> (at: Int, box: IRect)? {
        for i in annotations.indices.reversed() {
            if let box = annotations[i].labelBox(), box.contains(p) { return (i, box) }
        }
        return nil
    }

    /// Reopens the finished label at `at`, which covers `label`, for typing, caret at the end of its text.
    private func reopen(_ screen: Int, _ at: Int, _ label: IRect) {
        let was = annotations.lift(at)
        typing = ScreenPoint(screen: screen, at: Px(label.x, label.y))
        current = was
        reopened = Reopened(at: at, was: was, changed: false)
    }

    /// Left release: acts on an armed toolbar button still under the pointer, snaps a click or sliver to the window, commits a stroke.
    public func onRelease() -> Outcome {
        if let held = armed {
            armed = nil
            if let cursor, button(screen: cursor.screen, at: cursor.at) == held { return click(held) }
            redrawAll()
            return .continue
        }
        switch drag {
        case .selecting(let from):
            if var sel = selection {
                let screen = screens[sel.screen]
                // A click rather than a drag picks the window under the cursor; so does a
                // sliver, which would be too thin to use.
                if max(sel.rect.w, sel.rect.h) < screen.ui(4) || screen.tooThin(sel.rect) {
                    sel.rect = screen.snap(from)
                    selection = sel
                }
            }
        case .drawing:
            if let shape = current, shape.isVisible { annotations.push(shape) }
            current = nil
        case .resizing(let from, _):
            // A resize that collapsed the selection to a sliver would leave edges too
            // close to grab again, so it reverts.
            if var sel = selection, screens[sel.screen].tooThin(sel.rect) {
                sel.rect = from
                selection = sel
            }
        case .idle, .moving:
            break
        }
        drag = .idle
        redrawAll()
        return .continue
    }

    /// Right press: steps back like Esc, clearing the selection instead of cancelling.
    public func onRightClick() -> Outcome {
        endScroll()
        return stepBack(armed: disarm(), exit: .rightClick)
    }

    /// Clears a pending discard warning, returning whether there was one, and any notice.
    private func disarm() -> Bool {
        let wasArmed = discardArmed != nil
        discardArmed = nil
        let hadNote = note != nil
        note = nil
        if wasArmed || hadNote { redrawAll() }
        return wasArmed
    }

    /// Drops the size readout, which only lasts while the user keeps scrolling.
    private func endScroll() {
        guard scrolled else { return }
        scrolled = false
        redrawAll()
    }

    /// Esc or right-click: undoes one level of state. Esc during a move or resize cancels
    /// only the drag, putting the rectangle back; while the selection is first being
    /// dragged out, it drops that selection. A stroke in progress is dropped first,
    /// leaving the tool on. Otherwise both finish typing, then leave the tool. With markup
    /// drawn they then warn, then give up (cancel for Esc, clear the selection for
    /// right-click), so markup is never lost to a single stray press; without markup the
    /// next one gives up at once. `armed` says the warning was showing.
    private func stepBack(armed wasArmed: Bool, exit: Exit) -> Outcome {
        switch (exit, drag, selection) {
        case let (.escape, .moving(_, from), .some(sel)), let (.escape, .resizing(from, _), .some(sel)):
            var restored = sel
            restored.rect = from
            selection = restored
            drag = .idle
        case (_, .selecting, _):
            // Dragging out the first selection: Esc drops just that drag.
            clearSelection()
        case (_, .drawing, _):
            current = nil
            drag = .idle
        default:
            if typing != nil {
                finishTyping()
            } else if annotations.isEmpty {
                switch (exit, tool, selection) {
                case (_, .some, _): tool = nil
                case (.rightClick, nil, .some): clearSelection()
                default: return .cancel
                }
            } else if tool != nil {
                tool = nil
            } else if !wasArmed {
                discardArmed = exit
            } else if exit == .escape {
                return .cancel
            } else {
                clearSelection()
            }
        }
        redrawAll()
        return .continue
    }

    private func clearSelection() {
        selection = nil
        tool = nil
        annotations.clear()
        current = nil
        drag = .idle
    }

    /// Scrolling by `dy` lines changes the stroke or text size (0.5 pt per line, 1...20); zero-length scrolls are ignored.
    public func onScroll(_ dy: CGFloat) {
        // Trackpads send zero-length scrolls at the start and end of a gesture.
        guard dy != 0 else { return }
        _ = disarm()
        guard tool != nil || typing != nil else { return }
        size = Scene.clamp(size + dy * 0.5, 1, 20)
        if let selection, typing != nil {
            current?.setSize(size * screens[selection.screen].scale)
        }
        if typing != nil { labelChanged() }
        scrolled = true
        redrawAll()
    }

    // MARK: Keys

    /// Whether a held key keeps acting. Nudging, undo and text entry repeat; every other
    /// key fires once, so holding Esc cannot run through the discard warning.
    private func repeats(_ key: Key, command: Bool) -> Bool {
        switch key {
        case .arrow: true
        case .escape, .enter: false
        case let .character(c) where command && c.lowercased() == "z": true
        default: typing != nil
        }
    }

    /// A key press: its shortcut key, the text it types if any, and whether the OS is repeating
    /// a held key (only nudging, undo and text entry repeat). Handles typing, Esc, Return, arrow
    /// nudging (shift 10, option resizes), ⌘C/⌘S/⌘Z/⇧⌘Z/⌘2, P, C/⇧C, ⇧T, L, tool keys and 1-6.
    public func onKey(_ key: Key, text: String?, repeat isRepeat: Bool) -> Outcome {
        // Only ⌘: a ⌃ still held from the ⌃1 that opened the capture must not turn C into a copy.
        let command = mods.contains(.command)
        if isRepeat, !repeats(key, command: command) { return .continue }
        endScroll()
        let wasArmed = disarm()
        let character: String? = if case let .character(c) = key { c.lowercased() } else { nil }
        let chord = command && character != nil
        let paste = command && character == "v"
        if typing != nil, !chord || paste {
            switch key {
            case .escape: return stepBack(armed: wasArmed, exit: .escape)
            case .enter: finishTyping()
            case _ where paste:
                if let text = pasteboardText() { insert(text) }
            case .backspace: editText { Scene.popGrapheme(&$0) }
            default: insert(text ?? "")
            }
            redrawAll()
            return .continue
        }
        // A ⌘ or ⌃ chord commits the text, then runs as the shortcut it is.
        finishTyping()

        switch key {
        case .escape:
            return stepBack(armed: wasArmed, exit: .escape)
        case .enter:
            // An export mid-drag would act on a rectangle still changing.
            if !dragging { return click(.copy) }
        case let .arrow(arrow):
            nudge(arrow)
        case .character:
            return shortcut(character ?? "", command: command)
        case .backspace, .other:
            break
        }
        return .continue
    }

    /// Moves the selection by an arrow key (⇧ for 10 pixels), or with ⌥ its bottom-right edge.
    private func nudge(_ arrow: Key.Arrow) {
        let step = mods.contains(.shift) ? 10 : 1
        let (dx, dy) = switch arrow {
        case .left: (-step, 0)
        case .right: (step, 0)
        case .up: (0, -step)
        case .down: (0, step)
        }
        if var sel = selection {
            let b = screens[sel.screen].bounds
            if mods.contains(.option) {
                // ⌥ moves the bottom-right edge instead of the whole selection, down to the least a drag may leave.
                let least = screens[sel.screen].ui(Scene.minSide)
                sel.rect.w = max(min(sel.rect.w + dx, b.w - sel.rect.x), least)
                sel.rect.h = max(min(sel.rect.h + dy, b.h - sel.rect.y), least)
            } else {
                sel.rect.x = Scene.clamp(sel.rect.x + dx, 0, b.w - sel.rect.w)
                sel.rect.y = Scene.clamp(sel.rect.y + dy, 0, b.h - sel.rect.h)
            }
            selection = sel
        }
        redrawAll()
    }

    /// A shortcut on the lowercased key `key`, with ⌘ held or not.
    private func shortcut(_ key: String, command: Bool) -> Outcome {
        let shift = mods.contains(.shift)
        let exports = command ? ["c", "s", "2"].contains(key) : key == "p"
        if (exports || (!command && key == "t" && shift)) && dragging { return .continue }
        switch (command, key) {
        case (true, "c"): return click(.copy)
        case (true, "s"): return click(.save)
        // ⇧⌘Z is the macOS redo chord.
        case (true, "z"): stepHistory(redo: shift)
        case (true, "2"), (false, "p"): return pin()
        case (false, "c"): return copyColor(asRGB: shift)
        // ⇧T reads text; plain T stays the Text tool.
        case (false, "t") where shift: return recogniseText()
        case (false, "l"): selectLastArea()
        case (false, _):
            if let slot = Int(key), (1...Palette.colors.count).contains(slot) {
                // Like a tool key, it acts on the window under the cursor.
                selectUnderCursor()
                color = slot - 1
                redrawAll()
            } else if let tool = Tool(key: key) {
                return click(.tool(tool))
            }
        default:
            break
        }
        return .continue
    }

    /// Whether a mouse button is held on a drag, so the rectangle is changing.
    private var dragging: Bool { drag != .idle }

    /// Text an input method composed.
    public func onCommit(_ text: String) {
        guard typing != nil else { return }
        insert(text)
        redrawAll()
    }

    private func editText(_ edit: (inout String) -> Void) {
        current?.editText(edit)
        labelChanged()
    }

    /// The label being typed changed in text or size: a reopened one now needs recording,
    /// and the label must still fit the selection.
    private func labelChanged() {
        reopened?.changed = true
        fitLabel()
    }

    /// Slides the label being typed left from where the user placed it, as far as the
    /// selection's left edge, so it does not run past the right edge.
    private func fitLabel() {
        guard let typing, let selection, var label = current, let covered = label.labelBox() else { return }
        let sel = selection.rect
        label.moveLabelTo(x: max(min(typing.at.x, sel.right - covered.w), sel.x))
        current = label
    }

    /// Types `text` into the label, without control characters.
    private func insert(_ text: String) {
        var typed = String.UnicodeScalarView()
        typed.append(contentsOf: text.unicodeScalars.filter { $0.properties.generalCategory != .control })
        guard !typed.isEmpty else { return }
        editText { $0.unicodeScalars.append(contentsOf: typed) }
    }

    // MARK: Commands (the overlay's public API)

    /// What Esc does: finishes text, leaves the tool, warns before discarding markup, then
    /// cancels. The capture shortcut pressed during a capture does this.
    public func stepBack() -> Outcome {
        endScroll()
        return stepBack(armed: disarm(), exit: .escape)
    }

    /// A toolbar button's action, as a click or its shortcut key runs it.
    public func click(_ button: Toolbar.Button) -> Outcome {
        finishTyping()
        switch button {
        case let .tool(tool):
            selectUnderCursor()
            if selection != nil { self.tool = self.tool == tool ? nil : tool }
        case .color:
            color = (inkIndex(tool) + 1) % Palette.colors.count
        case .undo:
            stepHistory(redo: false)
        case .pin:
            return pin()
        case .copyText:
            return recogniseText()
        case .save:
            selectUnderCursor()
            return exportImage().map { Outcome.export(.save($0)) } ?? .continue
        case .copy:
            selectUnderCursor()
            return exportImage().map { Outcome.export(.copy($0)) } ?? .continue
        case .cancel where hasMarkup && discardArmed != .button:
            // Right beside Copy, so markup gets the same warning as Esc.
            discardArmed = .button
        case .cancel:
            return .cancel
        }
        redrawAll()
        return .continue
    }

    /// Undoes the newest annotation, or redoes the one undone last. With nothing to move it
    /// says so in the label's slot.
    private func stepHistory(redo: Bool) {
        if !(redo ? annotations.redo() : annotations.undo()) {
            notify(redo ? "Nothing to redo" : "Nothing to undo")
        }
        redrawAll()
    }

    /// Shows `text` in the size label's slot until the next input or until the pointer
    /// moves `noticeReach` from where it is now.
    func notify(_ text: String) {
        note = Note(text: text, from: cursor)
    }

    /// With nothing selected, selects the window under the cursor, as a click there would,
    /// so a tool or export key has something to act on.
    private func selectUnderCursor() {
        guard selection == nil, let cursor else { return }
        select(cursor.screen, screens[cursor.screen].snap(cursor.at))
    }

    /// Pins the selection, or the colour under the cursor when nothing is selected.
    public func pin() -> Outcome {
        finishTyping()
        if let selection {
            let screen = screens[selection.screen]
            let at = screen.toGlobal(Px(selection.rect.x, selection.rect.y))
            return exportImage().map { Outcome.export(.pin(image: $0, at: at, scale: screen.scale)) } ?? .continue
        }
        guard let loupe else { return .continue }
        let screen = screens[loupe.screen]
        return .export(.pinColor(color: screen.pixel(loupe.at), at: screen.toGlobal(loupe.at), scale: screen.scale))
    }

    /// Recognises the text in the selection, or in the window under the cursor when nothing is selected.
    private func recogniseText() -> Outcome {
        let target = selection ?? cursor.map { Selection(screen: $0.screen, rect: screens[$0.screen].snap($0.at)) }
        return target.flatMap { image(of: $0) }.map { Outcome.export(.recogniseText($0)) } ?? .continue
    }

    /// Selects the whole screen under the cursor (screen 0 with no cursor).
    public func selectScreen() {
        let screen = cursor?.screen ?? 0
        select(screen, screens[screen].bounds)
    }

    /// Selects the previous capture's area on whichever screen holds its centre.
    private func selectLastArea() {
        guard let area = lastArea else { return }
        if hasMarkup {
            notify("Clear the markup to reselect")
            redrawAll()
            return
        }
        let centre = CGPoint(x: area.midX, y: area.midY)
        let found = screens.enumerated().first { $0.element.bounds.contains($0.element.local(centre)) }
        if let (screen, s) = found.map({ ($0.offset, $0.element) }) {
            select(screen, s.pixels(of: area).intersect(s.bounds))
        } else {
            notify("Last area isn't on a connected screen")
            redrawAll()
        }
    }

    /// Replaces the selection, unless annotations are already drawn against it.
    private func select(_ screen: Int, _ rect: IRect) {
        guard !rect.isEmpty, annotations.isEmpty, current == nil else { return }
        selection = Selection(screen: screen, rect: rect)
        tool = nil
        drag = .idle
        redrawAll()
    }

    /// The selection in global points.
    public var area: Frame? {
        guard let selection, !selection.rect.isEmpty else { return nil }
        return screens[selection.screen].toFrame(selection.rect)
    }

    /// Copies the colour under the loupe, so only while the loupe shows it. Elsewhere it
    /// copies nothing and says how to get the loupe back. With markup drawn it copies
    /// nothing either, since closing would lose it.
    private func copyColor(asRGB: Bool) -> Outcome {
        if hasMarkup {
            notify("Copy the markup first, or clear it to pick a colour")
            redrawAll()
            return .continue
        }
        guard let loupe else {
            if selection != nil {
                notify(tool != nil ? "Esc leaves the tool, then pick a colour" : "Move outside the selection to pick a colour")
                redrawAll()
            }
            return .continue
        }
        let color = screens[loupe.screen].pixel(loupe.at)
        return .export(.copyColor(text: asRGB ? Ink.rgbString(color) : Ink.hex(color), color: color))
    }

    /// Whether annotations are drawn or text is being typed.
    public var hasMarkup: Bool { !annotations.isEmpty || current?.isVisible == true }

    /// Commits the label being typed. A reopened one is one undo step, back to the old
    /// text; if nothing changed it just goes back, and if it was emptied it is deleted.
    private func finishTyping() {
        guard typing != nil else { return }
        typing = nil
        let text = current.flatMap { $0.isVisible ? $0 : nil }
        current = nil
        let wasReopened = reopened
        reopened = nil
        if let r = wasReopened {
            if r.changed {
                annotations.amend(r.at, edited: text, was: r.was)
            } else {
                annotations.putBack(r.at, r.was)
            }
        } else if let text {
            annotations.push(text)
        }
    }

    // MARK: Rendering queries

    private func redraw(_ screen: Int) {
        if dirty.indices.contains(screen) { dirty[screen] = true }
    }

    private func redrawAll() {
        dirty = Array(repeating: true, count: dirty.count)
    }

    /// Takes (and clears) the screens that changed since last asked, so the window layer repaints just those.
    public func takeDirty() -> [Int] {
        defer { dirty = Array(repeating: false, count: dirty.count) }
        return dirty.indices.filter { dirty[$0] }
    }

    /// What to draw on `screen`.
    public func view(of screen: Int) -> ScreenView {
        let sel = selection.flatMap { $0.screen == screen ? $0.rect : nil }
        let here = cursor.flatMap { $0.screen == screen ? $0.at : nil }
        let hover = selection == nil ? here.map { screens[screen].snap($0) } : nil
        let toolbar = toolbar(screen)
        let message = (discardArmed?.warning ?? note?.text)
            .flatMap { here != nil && (selection.map { $0.screen != screen } ?? true) ? $0 : nil }

        var label: String?
        var look: Toolbar.Look?
        if let sel, !sel.isEmpty {
            label = self.label(sel)
            // While a button is held only it lights up, so sliding off shows the abort.
            let lit = here.flatMap { p in
                armed.map { held in toolbar.contains { $0.button == held && $0.frame.contains(p) } } ?? true ? p : nil
            }
            look = Toolbar.Look(cursor: lit, tool: tool, color: ink(for: tool), selection: sel, canUndo: hasMarkup)
        }
        return ScreenView(
            selection: sel, hover: hover,
            markedUp: !annotations.isEmpty || current != nil,
            toolbar: toolbar, showHandles: drag != .drawing,
            label: label, look: look,
            loupe: loupe.flatMap { $0.screen == screen ? $0.at : nil },
            showHint: !pressed && selection == nil && here != nil && message == nil,
            hasLastArea: lastArea != nil, pill: message
        )
    }

    /// The selection's pixels with the committed shapes drawn, selection-sized; nil while
    /// nothing is committed or there is no selection on `screen`. Cached per screen,
    /// selection and markup revision, so a repaint doesn't rebuild it. The shape in
    /// progress is not in it: see `liveShape`.
    public func markupImage(screen: Int) -> CGImage? {
        guard !annotations.isEmpty else {
            crop = nil
            return nil
        }
        guard let sel = selection, sel.screen == screen, !sel.rect.isEmpty else { return nil }
        return cachedCrop(screen, sel.rect)?.makeImage()
    }

    /// The shape in progress (caret while typing) over what lies under it, cut to the part
    /// of the selection it can touch, and where that part is in screen pixels; nil with no
    /// shape in progress on `screen`. A move repaints this patch, not the whole selection.
    public func liveShape(screen: Int) -> (image: CGImage, rect: IRect)? {
        guard let shape = current, let sel = selection, sel.screen == screen else { return nil }
        let area = shape.bounds().intersect(sel.rect)
        guard !area.isEmpty, let context = PixelContext.make(width: area.w, height: area.h) else { return nil }
        if annotations.isEmpty {
            screens[screen].pixels.draw(area, into: context)
        } else {
            guard let base = cachedCrop(screen, sel.rect)?.data, let to = context.data,
                  let stride = crop?.context.bytesPerRow else { return nil }
            let from = base + (area.y - sel.rect.y) * stride + (area.x - sel.rect.x) * 4
            for row in 0..<area.h {
                memcpy(to + row * context.bytesPerRow, from + row * stride, area.w * 4)
            }
        }
        shape.draw(into: context, origin: CGPoint(x: area.x, y: area.y), caret: typing != nil)
        return context.makeImage().map { ($0, area) }
    }

    /// The committed markup over `rect`, composed once per screen, rectangle and revision.
    private func cachedCrop(_ screen: Int, _ rect: IRect) -> CGContext? {
        let key = CropKey(screen: screen, rect: rect, revision: annotations.revision)
        if crop?.key != key {
            guard let context = compose(screen, rect) else { return nil }
            crop = (key, context)
            cropBuilds += 1
        }
        return crop?.context
    }

    /// The pointer for `p` on `screen`.
    public func cursorIcon(screen: Int, at p: Px) -> CursorKind {
        if button(screen: screen, at: p) != nil { return .pointingHand }
        if overToolbar(screen, p) { return .arrow }
        guard let sel = selection, sel.screen == screen, drag == .idle else { return .crosshair }
        let edges = edgesAt(screen, sel.rect, p)
        if edges.any { return edges.cursor }
        guard sel.rect.contains(p) else { return .crosshair }
        return switch tool {
        case .text: .text
        case .some: .crosshair
        case nil: .move
        }
    }

    /// The text of the size label: the pending discard warning, else a notice, else the
    /// stroke or text size while scrolling it, else how to finish a label being typed,
    /// else the selection's size.
    func label(_ sel: IRect) -> String {
        if let discardArmed { return discardArmed.warning }
        if let note { return note.text }
        if scrolled {
            let (what, points) = tool == .text ? ("Text", Annotation.textPoints(size: size)) : ("Stroke", size)
            let readout = String(format: "%.1f", points)
            return "\(what) \(readout.hasSuffix(".0") ? String(readout.dropLast(2)) : readout) pt"
        }
        if typing != nil { return "Return to finish the label" }
        return "\(sel.w) × \(sel.h)"
    }

    private func toolbar(_ screen: Int) -> [Toolbar.Placement] {
        guard let sel = selection, sel.screen == screen, !sel.rect.isEmpty, drag == .idle || drag == .drawing
        else { return [] }
        let s = screens[screen]
        return Toolbar.layout(selection: sel.rect, screen: s.bounds, scale: s.scale)
    }

    /// The toolbar button under `p`.
    public func button(screen: Int, at p: Px) -> Toolbar.Button? {
        toolbar(screen).first { $0.frame.contains(p) }?.button
    }

    /// Whether `p` is on the toolbar's panel, buttons or not.
    private func overToolbar(_ screen: Int, _ p: Px) -> Bool {
        Toolbar.panel(of: toolbar(screen), scale: screens[screen].scale)?.contains(p) == true
    }

    /// Whether `p` is on the toolbar or in the gap around it, where the loupe would cover
    /// the toolbar as the pointer heads for it.
    private func nearToolbar(_ screen: Int, _ p: Px) -> Bool {
        let scale = screens[screen].scale
        return Toolbar.panel(of: toolbar(screen), scale: scale)?
            .inset(-Toolbar.gapFromSelection(scale: scale)).contains(p) == true
    }

    /// Where the loupe shows: under the cursor while no tool is active, except on or next to the toolbar or inside an idle selection.
    public var loupe: ScreenPoint? {
        guard let here = cursor else { return nil }
        let hovering: Bool
        if let sel = selection {
            switch drag {
            case .selecting, .resizing: hovering = true
            case .idle: hovering = sel.screen != here.screen || !sel.rect.contains(here.at)
            case .moving, .drawing: hovering = false
            }
        } else {
            hovering = true
        }
        return tool == nil && hovering && !nearToolbar(here.screen, here.at) ? here : nil
    }

    private func inkIndex(_ tool: Tool?) -> Int { color ?? (tool == .marker ? 1 : 0) }

    /// The palette colour `tool` draws with: the user's pick, else yellow for the highlighter and red for the rest.
    public func ink(for tool: Tool?) -> UInt32 { Palette.colors[inkIndex(tool)] }

    /// Which edges of `sel` the point grabs. The grab zone is 6 pt wide, but at most a
    /// third of the side, so a tiny selection keeps a middle to move, and never under
    /// `minGrab` so its edges can still be hit.
    func edgesAt(_ screen: Int, _ sel: IRect, _ p: Px) -> Edges {
        let reach = screens[screen].ui(6)
        func tolerance(_ side: Int) -> Int { max(min(reach, side / 3), Scene.minGrab) }
        let (tx, ty) = (tolerance(sel.w), tolerance(sel.h))
        let inX = p.x >= sel.x - tx && p.x <= sel.right + tx
        let inY = p.y >= sel.y - ty && p.y <= sel.bottom + ty
        return Edges(
            left: inY && abs(p.x - sel.x) <= tx,
            right: inY && abs(p.x - sel.right) <= tx,
            top: inX && abs(p.y - sel.y) <= ty,
            bottom: inX && abs(p.y - sel.bottom) <= ty
        )
    }

    // MARK: Export

    /// The selection with its annotations, as exported; nil with no selection.
    public func exportImage() -> CGImage? { selection.flatMap { image(of: $0) } }

    private func image(of target: Selection) -> CGImage? {
        let key = CropKey(screen: target.screen, rect: target.rect, revision: annotations.revision)
        if let cached = crop, cached.key == key {
            if current == nil { return cached.context.makeImage() }
            // Copy from the already-composed crop instead of re-drawing every committed annotation.
            guard let context = PixelContext.make(width: target.rect.w, height: target.rect.h),
                  let src = cached.context.data, let dst = context.data
            else { return nil }
            let rowBytes = min(cached.context.bytesPerRow, context.bytesPerRow)
            for row in 0..<target.rect.h {
                memcpy(dst + row * context.bytesPerRow, src + row * cached.context.bytesPerRow, rowBytes)
            }
            current?.draw(into: context, origin: CGPoint(x: target.rect.x, y: target.rect.y), caret: false)
            return context.makeImage()
        }
        guard let context = compose(target.screen, target.rect) else { return nil }
        if let shape = current {
            shape.draw(into: context, origin: CGPoint(x: target.rect.x, y: target.rect.y), caret: false)
        }
        return context.makeImage()
    }

    /// The screen's pixels under `rect` with the committed shapes drawn over them,
    /// rendered from scratch.
    private func compose(_ screen: Int, _ rect: IRect) -> CGContext? {
        guard let context = PixelContext.make(width: rect.w, height: rect.h) else { return nil }
        screens[screen].pixels.draw(rect, into: context)
        let origin = CGPoint(x: rect.x, y: rect.y)
        for shape in annotations { shape.draw(into: context, origin: origin, caret: false) }
        return context
    }

    // MARK: Helpers the window layer also needs

    /// Whether a scale an event reports is a different display from the one captured (> 0.01 apart).
    public static func scaleDiffers(reported: CGFloat, captured: CGFloat) -> Bool { abs(reported - captured) > 0.01 }

    /// Whether a window's new pixel size is a different display (> 2 px off in either axis).
    public func sizeDiffers(screen: Int, width: Int, height: Int) -> Bool {
        abs(width - screens[screen].bounds.w) > 2 || abs(height - screens[screen].bounds.h) > 2
    }

    /// Removes the last character as the user sees it (a whole grapheme cluster: marks, joined
    /// emoji, flags).
    static func popGrapheme(_ text: inout String) {
        if !text.isEmpty { text.removeLast() }
    }

    /// Whether two global positions are within `slop` of each other (shared with pins).
    public static func near(_ a: CGPoint, _ b: CGPoint, slop: CGFloat) -> Bool { hypot(a.x - b.x, a.y - b.y) <= slop }

    /// `value` limited to `low...high`; `low` wins when the range is inverted (a standard clamp would trap).
    private static func clamp<T: Comparable>(_ value: T, _ low: T, _ high: T) -> T { max(low, min(value, high)) }
}
