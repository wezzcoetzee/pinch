import CoreGraphics
import Foundation

// Renders the capture overlay to PNGs without opening a window, so its look can be checked
// (and reviewed, and used for the App Store) headlessly. Each state is driven through the same `Scene` input methods the real windows
// call, over a made-up desktop, on a light and a dark wallpaper, through the same layer
// tree the overlay shows (`OverlayLayers`).

/// Drives a scene with input in points, like the overlay window would.
@MainActor
final class Driver {
    let scene: Scene
    let scale: CGFloat
    private let layers: OverlayLayers

    init(_ desktop: Desktop, cursor: CGPoint) throws {
        let shot = Shot(monitor: Frame(origin: .zero, size: desktop.size), image: desktop.image)
        guard let screen = Screen(shot: shot, frames: desktop.frames, visible: desktop.visible) else {
            throw Snapshot.Failure(reason: "the desktop has no pixels")
        }
        scene = Scene(screens: [screen], cursor: cursor, lastArea: nil)
        scale = desktop.scale
        layers = OverlayLayers(index: 0, screen: screen)
        at(cursor)
    }

    private func px(_ p: CGPoint) -> Px { Px(Int(p.x * scale), Int(p.y * scale)) }

    @discardableResult func at(_ p: CGPoint) -> Self {
        scene.onMove(0, px(p))
        return self
    }

    @discardableResult func press(_ p: CGPoint) -> Self {
        at(p)
        _ = scene.onPress(0)
        return self
    }

    @discardableResult func click(_ p: CGPoint) -> Self {
        press(p)
        _ = scene.onRelease()
        return self
    }

    @discardableResult func drag(_ from: CGPoint, _ to: CGPoint) -> Self {
        press(from).at(to)
        _ = scene.onRelease()
        return self
    }

    @discardableResult func key(_ key: String) -> Self {
        _ = scene.onKey(.character(key), text: key, repeat: false)
        return self
    }

    @discardableResult func named(_ key: Key) -> Self {
        _ = scene.onKey(key, text: nil, repeat: false)
        return self
    }

    @discardableResult func typing(_ text: String) -> Self {
        text.forEach { key(String($0)) }
        return self
    }

    @discardableResult func scroll(_ lines: CGFloat) -> Self {
        scene.onScroll(lines)
        return self
    }

    /// The whole screen as the overlay shows it now.
    func render() throws -> CGImage {
        layers.update(scene)
        return try Snapshot.image(of: layers.root, scale: scale)
    }
}

@MainActor
enum OverlayPreview {
    /// One state: its file name, how to reach it from a fresh capture, and the region
    /// (in points) to also save at full size, where the detail is.
    struct State {
        let name: String
        /// Which part of the app it shows, and what is going on, for the contact sheet.
        let surface: String
        let caption: String
        let zoom: (CGSize) -> CGRect
        let drive: @MainActor (Desktop) throws -> Driver
    }

    private static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    /// A region selected from the editor window's corner down to the page below it.
    private static func selected(_ desktop: Desktop) throws -> Driver {
        let d = try Driver(desktop, cursor: p(110, 390))
        return d.drag(p(110, 390), p(820, 600))
    }

    /// The selection with the tool `key` active, ready to draw in.
    private static func tool(_ desktop: Desktop, _ key: String) throws -> Driver {
        try selected(desktop).key(key)
    }

    static let states: [State] = [
        // Hovering picks out the window under the cursor, with the loupe.
        State(name: "01-hover-window", surface: "Capture overlay", caption: "Hovering a window: it is outlined and the loupe follows the cursor", zoom: { _ in CGRect(x: 300, y: 200, width: 420, height: 340) }) {
            try Driver($0, cursor: p(400, 300))
        },
        // Dragging out a region.
        State(name: "02-dragging", surface: "Capture overlay", caption: "Dragging out a region", zoom: { _ in CGRect(x: 60, y: 350, width: 820, height: 470) }) {
            let d = try Driver($0, cursor: p(110, 390))
            return d.press(p(110, 390)).at(p(820, 600))
        },
        // A region selected: handles, size and the toolbar.
        State(name: "03-selected", surface: "Toolbar", caption: "A region selected: handles, size label and toolbar", zoom: { _ in CGRect(x: 60, y: 350, width: 820, height: 340) }) {
            try selected($0).at(p(960, 720))
        },
        // Hovering a toolbar button.
        State(name: "04-toolbar-hover", surface: "Toolbar", caption: "Hovering a toolbar button names the tool", zoom: { _ in CGRect(x: 360, y: 580, width: 480, height: 120) }) {
            try selected($0).at(p(820 - 30 * 2 - 15, 600 + 8 + 20))
        },
        // Marked up: box, arrow, numbered steps, highlighter, mosaic, text.
        State(name: "05-annotated", surface: "Annotations", caption: "Marked up: box, arrow, numbered steps, highlighter, mosaic and text", zoom: { _ in CGRect(x: 60, y: 350, width: 820, height: 340) }) {
            let d = try selected($0)
            d.key("r").drag(p(222, 437), p(740, 471))
            d.key("a").drag(p(610, 425), p(500, 452))
            d.key("n").click(p(480, 522)).click(p(390, 556))
            d.key("h").drag(p(134, 420), p(300, 420))
            d.key("m").drag(p(742, 438), p(800, 478))
            d.key("t").click(p(620, 405)).typing("Search leads")
            d.named(.enter)
            return d.key("a").at(p(700, 450))
        },
        // Typing a label, with its caret, then scrolling to size it up: the size
        // readout takes the size label's place.
        State(name: "06-typing", surface: "Annotations", caption: "Typing a label, scrolled to size it: the size readout replaces the size label", zoom: { _ in CGRect(x: 60, y: 350, width: 820, height: 340) }) {
            try tool($0, "t").click(p(200, 430)).typing("Ship it").scroll(4)
        },
        // Typing without scrolling: the label slot says how to finish.
        State(name: "11-typing-hint", surface: "Annotations", caption: "Typing a label: the slot says how to finish", zoom: { _ in CGRect(x: 60, y: 350, width: 820, height: 340) }) {
            try tool($0, "t").click(p(200, 430)).typing("Ship it")
        },
        // Near the bottom edge the toolbar flips above the selection.
        State(name: "07-bottom-edge", surface: "Toolbar", caption: "Near the bottom edge the toolbar flips above the selection", zoom: { CGRect(x: 380, y: 600, width: 560, height: $0.height - 600) }) {
            let d = try Driver($0, cursor: p(500, 700))
            return d.drag(p(500, 700), p(900, $0.size.height - 10)).at(p(300, 300))
        },
        // The whole screen: the toolbar has to go inside.
        State(name: "08-whole-screen", surface: "Capture overlay", caption: "The whole screen selected, the toolbar inside it", zoom: { CGRect(x: $0.width - 560, y: $0.height - 140, width: 560, height: 140) }) {
            let d = try Driver($0, cursor: p(700, 400))
            d.scene.selectScreen()
            return d.at(p(700, 400))
        },
        // A tiny selection near the right edge.
        State(name: "09-tiny-selection", surface: "Toolbar", caption: "A tiny selection near the right edge", zoom: { CGRect(x: $0.width - 560, y: 80, width: 560, height: 200) }) {
            let w = $0.size.width
            let d = try Driver($0, cursor: p(w - 90, 140))
            return d.drag(p(w - 90, 140), p(w - 40, 176)).at(p(w - 200, 400))
        },
        // The loupe on its own: the pixels under the cursor and their colour.
        State(name: "12-loupe", surface: "Loupe", caption: "The loupe: pixels under the cursor, their colour as HEX and RGB", zoom: { _ in CGRect(x: 160, y: 270, width: 460, height: 250) }) {
            try Driver($0, cursor: p(246, 368))
        },
        // A fresh capture before the first press: the hint along the bottom lists the main keys.
        State(name: "13-hint", surface: "Hint", caption: "A fresh capture: the hint along the bottom lists the main keys", zoom: { CGRect(x: ($0.width - 760) / 2, y: $0.height - 220, width: 760, height: 150) }) {
            try Driver($0, cursor: p(700, 120))
        },
        // A click snaps to the window under the cursor; colour cycled.
        State(name: "10-window-snapped", surface: "Capture overlay", caption: "A click snapped to the window under the cursor, colour changed", zoom: { _ in CGRect(x: 880, y: 40, width: 520, height: 420) }) {
            let d = try Driver($0, cursor: p(1100, 200))
            return d.click(p(1100, 200)).key("r").at(p(1200, 250))
        },
    ]

    /// The desktop sizes the previews are made at: a Retina screen and a plain one.
    static let sizes: [(scale: CGFloat, size: CGSize)] = [
        (2, CGSize(width: 1440, height: 900)), (1, CGSize(width: 1280, height: 800)),
    ]

    /// `state` driven over `desktop`: the whole screen, and the crop of it where the detail is.
    static func render(_ state: State, on desktop: Desktop) throws -> (full: CGImage, zoom: CGImage?) {
        let image = try state.drive(desktop).render()
        return (image, crop(image, to: state.zoom(desktop.size), scale: desktop.scale))
    }

    /// Renders every state on every desktop into `directory` as `overlay-<state>-<theme>-<scale>x.png`,
    /// each with a `-zoom` crop. Returns the files written.
    @discardableResult
    static func write(to directory: URL, only names: Set<String>? = nil) throws -> [URL] {
        var written: [URL] = []
        for theme in PreviewTheme.allCases {
            for (scale, size) in sizes {
                guard let desktop = Desktop.make(theme, size: size, scale: scale) else {
                    throw Snapshot.Failure(reason: "no desktop for \(theme.name) at \(scale)x")
                }
                for state in states where names?.contains(state.name) ?? true {
                    let (image, zoom) = try render(state, on: desktop)
                    let stem = "overlay-\(state.name)-\(theme.name)-\(Int(scale))x"
                    let file = directory.appendingPathComponent("\(stem).png")
                    try Snapshot.writePNG(image, to: file)
                    written.append(file)
                    if let zoom {
                        let zoomFile = directory.appendingPathComponent("\(stem)-zoom.png")
                        try Snapshot.writePNG(zoom, to: zoomFile)
                        written.append(zoomFile)
                    }
                }
            }
        }
        return written
    }

    /// The part of `image` under `region` (points), cut off at the picture's edges.
    static func crop(_ image: CGImage, to region: CGRect, scale: CGFloat) -> CGImage? {
        let (x, y) = (max(Int(region.minX * scale), 0), max(Int(region.minY * scale), 0))
        let (w, h) = (min(Int(region.width * scale), image.width - x), min(Int(region.height * scale), image.height - y))
        guard w > 0, h > 0 else { return nil }
        return image.cropping(to: CGRect(x: x, y: y, width: w, height: h))
    }
}
