import AppKit
import QuartzCore

/// One screen's picture as a layer tree, from the bottom: the frozen screen, a dim layer
/// with a cut-out for the highlight, the markup over the selection, then one bitmap of
/// chrome (outline, size label, handles, toolbar, pills) and the loupe. `update` repaints
/// only the layers whose inputs changed, and nothing animates. It has no window, so the
/// real overlay and the headless previews draw through the same code.
///
/// Layer frames are in points with AppKit's bottom-left origin; the scene's pixels are
/// top-left, so `frame(of:)` flips them.
@MainActor
final class OverlayLayers {
    let root = CALayer()
    let index: Int
    let screen: Screen

    private let dim = CAShapeLayer()
    private let markup = CALayer()
    private let chrome = CALayer()
    private let loupe = CALayer()

    private let icons: Toolbar.Icons
    private let columns: Int
    private let chromeContext: CGContext?
    private let loupeContext: CGContext?
    private let loupeSize: (w: Int, h: Int)
    /// Room around the loupe's frame for its drop shadow.
    private let loupeMargin: Int

    private var chromeKey: ChromeKey?
    private var markupKey: MarkupKey?

    /// What `Dim` leaves of the picture: `Ink.darken` halves every channel.
    private static let dimAlpha: CGFloat = 0.5

    init(index: Int, screen: Screen) {
        self.index = index
        self.screen = screen
        let scale = screen.scale
        icons = Toolbar.Icons(scale: scale)
        columns = Loupe.columns(scale: scale)
        loupeSize = Loupe.size(columns: columns, scale: scale)
        loupeMargin = Toolbar.ui(10, scale)
        chromeContext = PixelContext.make(width: screen.bounds.w, height: screen.bounds.h)
        loupeContext = PixelContext.make(width: loupeSize.w + 2 * loupeMargin, height: loupeSize.h + 2 * loupeMargin)

        let bounds = CGRect(x: 0, y: 0, width: CGFloat(screen.bounds.w) / scale, height: CGFloat(screen.bounds.h) / scale)
        root.bounds = bounds
        root.anchorPoint = .zero
        root.position = .zero

        let picture = CALayer()
        picture.contents = screen.pixels.cgImage
        picture.frame = bounds
        dim.frame = bounds
        dim.fillColor = CGColor(gray: 0, alpha: Self.dimAlpha)
        dim.fillRule = .evenOdd
        chrome.frame = bounds
        markup.isHidden = true
        loupe.isHidden = true
        for layer in [picture, dim, markup, chrome, loupe] {
            // The pictures are 1:1 with the backing pixels: never smooth them.
            layer.contentsScale = scale
            layer.magnificationFilter = .nearest
            layer.minificationFilter = .nearest
            root.addSublayer(layer)
        }
    }

    /// `r` (pixels, top-left origin) as a layer frame (points, bottom-left origin).
    private func frame(of r: IRect) -> CGRect {
        let scale = screen.scale
        return CGRect(
            x: CGFloat(r.x) / scale, y: CGFloat(screen.bounds.h - r.bottom) / scale,
            width: CGFloat(r.w) / scale, height: CGFloat(r.h) / scale)
    }

    /// Brings the layers up to date with `scene`.
    func update(_ scene: Scene) {
        let view = scene.view(of: index)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        updateDim(view)
        updateMarkup(scene, view)
        updateChrome(view)
        updateLoupe(view)
    }

    private func updateDim(_ view: ScreenView) {
        let path = CGMutablePath()
        path.addRect(dim.bounds)
        if let lit = view.highlight?.intersect(screen.bounds), !lit.isEmpty {
            path.addRect(frame(of: lit))
        }
        dim.path = path
    }

    private func updateMarkup(_ scene: Scene, _ view: ScreenView) {
        guard view.markedUp, let selection = view.selection, !selection.isEmpty else {
            markup.isHidden = true
            markup.contents = nil
            markupKey = nil
            return
        }
        // A shape in progress changes with every move; a finished markup only with its
        // revision, so a hover over the toolbar doesn't upload the picture again.
        let key = MarkupKey(rect: selection, revision: scene.annotations.revision)
        if scene.current == nil, key == markupKey, !markup.isHidden { return }
        markupKey = scene.current == nil ? key : nil
        markup.contents = scene.markupImage(screen: index)
        markup.frame = frame(of: selection)
        markup.isHidden = markup.contents == nil
    }

    private func updateChrome(_ view: ScreenView) {
        let key = ChromeKey(view)
        guard key != chromeKey, let context = chromeContext else { return }
        chromeKey = key
        context.clear(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        let scale = screen.scale
        let canvas = screen.bounds

        if let lit = view.highlight {
            // A dark line outside the accent one, so the edge reads on blue content.
            let edge = Chrome.hairline(scale: scale)
            Chrome.outline(context, lit.inset(-edge), thickness: edge, color: Chrome.panel)
            Chrome.outline(context, lit, thickness: edge, color: Chrome.accent)
        }
        if let selection = view.selection, !selection.isEmpty, let label = view.label, let look = view.look {
            let bar = Toolbar.panel(of: view.toolbar, scale: scale)
            Marks.drawLabel(
                context, text: label, selection: selection, toolbar: bar, top: screen.top, canvas: canvas, scale: scale)
            if view.showHandles {
                Marks.drawHandles(context, selection: selection, canvas: canvas, scale: scale)
            }
            Toolbar.draw(into: context, screen: canvas, buttons: view.toolbar, icons: icons, look: look, scale: scale)
        }
        if let message = view.pill {
            Pill.drawWarning(context, text: message, anchor: screen.pillAnchor, scale: scale)
        } else if view.showHint {
            Pill.drawHint(context, hasLastArea: view.hasLastArea, anchor: screen.pillAnchor, scale: scale)
        }
        chrome.contents = context.makeImage()
    }

    private func updateLoupe(_ view: ScreenView) {
        guard let center = view.loupe, let context = loupeContext else {
            loupe.isHidden = true
            return
        }
        let frame = Loupe.frame(center: center, canvas: screen.bounds, columns: columns, scale: screen.scale)
        let area = IRect(
            frame.x - loupeMargin, frame.y - loupeMargin, loupeSize.w + 2 * loupeMargin, loupeSize.h + 2 * loupeMargin)
        context.clear(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.saveGState()
        // Draw as if the bitmap were the part of the screen under `area`.
        context.translateBy(x: CGFloat(-area.x), y: CGFloat(-area.y))
        Loupe.draw(
            into: context, pixels: screen.pixels, center: center, frame: frame, columns: columns, scale: screen.scale)
        context.restoreGState()
        loupe.contents = context.makeImage()
        loupe.frame = self.frame(of: area)
        loupe.isHidden = false
    }
}

/// The markup picture a layer shows: its place and which edit it was drawn at.
private struct MarkupKey: Equatable {
    var rect: IRect
    var revision: UInt64
}

/// Everything the chrome bitmap shows, so it is redrawn only when one of them changes
/// (the loupe moving doesn't).
private struct ChromeKey: Equatable {
    struct Slot: Equatable {
        var button: Toolbar.Button
        var frame: IRect
    }

    var highlight: IRect?
    var selection: IRect?
    var toolbar: [Slot]
    var showHandles: Bool
    var label: String?
    var cursor: Px?
    var tool: Tool?
    var color: UInt32?
    var canUndo: Bool?
    var showHint: Bool
    var hasLastArea: Bool
    var pill: String?

    init(_ view: ScreenView) {
        highlight = view.highlight
        selection = view.selection
        toolbar = view.toolbar.map { Slot(button: $0.button, frame: $0.frame) }
        showHandles = view.showHandles
        label = view.label
        cursor = view.look?.cursor
        tool = view.look?.tool
        color = view.look?.color
        canUndo = view.look?.canUndo
        showHint = view.showHint
        hasLastArea = view.hasLastArea
        pill = view.pill
    }
}
