import AppKit
import QuartzCore

/// One screen's picture as a layer tree, from the bottom: the frozen screen, four dim
/// strips around the highlight, the committed markup over the selection and the shape in
/// progress over that, the highlight's outline, then the size label, handles, toolbar,
/// pill and loupe. `update` changes only the layers whose inputs changed, and nothing
/// animates. It has no window, so the real overlay and the headless previews draw
/// through the same code.
///
/// Every piece is its own layer, sized to the piece, because handing Core Animation a
/// new screen-sized bitmap costs far more than drawing it (about 13 ms per frame on a 6K
/// screen). The dim and the outline are plain layers that only move; the chrome bitmaps
/// are a few hundred pixels across and are repainted only when what they show changes,
/// so dragging a selection mostly just moves layers.
///
/// The tree is geometry-flipped, so layer frames are in points with a top-left origin,
/// like the scene's pixels. AppKit flips it anyway once it hosts the tree in the
/// (flipped) `OverlayView`; setting it here makes headless renders match the window.
@MainActor
final class OverlayLayers {
    let root = CALayer()
    let index: Int
    let screen: Screen

    /// Above, below, left of and right of the highlight.
    private let dim = (0..<4).map { _ in CALayer() }
    private let markup = CALayer()
    private let live = CALayer()
    /// The highlight's accent line, and the dark line outside it so the edge reads on yellow content.
    private let outline = (inner: CALayer(), outer: CALayer())
    private let label: Patch<String>
    /// One sublayer per handle, all showing `handle`.
    private let handles = CALayer()
    private let handle: CGImage?
    private let toolbar: Patch<ToolbarContent>
    private let pill: Patch<PillContent>
    private let loupe = CALayer()

    private let icons: Toolbar.Icons
    private let columns: Int
    private let loupeContext: CGContext?
    private let loupeSampleContext: CGContext?
    private let loupeShell: CGImage?
    private let loupeSize: (w: Int, h: Int)
    /// Room around the loupe's frame for its drop shadow.
    private let loupeMargin: Int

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
        let loupeW = loupeSize.w + 2 * loupeMargin
        let loupeH = loupeSize.h + 2 * loupeMargin
        loupeContext = PixelContext.make(width: loupeW, height: loupeH)
        loupeSampleContext = PixelContext.make(width: columns, height: Loupe.rows)
        loupeShell = Loupe.makeShell(
            width: loupeW, height: loupeH,
            frame: IRect(loupeMargin, loupeMargin, loupeSize.w, loupeSize.h),
            columns: columns, scale: scale
        )
        label = Patch(scale: scale)
        toolbar = Patch(scale: scale)
        pill = Patch(scale: scale)
        handle = Self.handleImage(scale: scale)

        let bounds = CGRect(x: 0, y: 0, width: CGFloat(screen.bounds.w) / scale, height: CGFloat(screen.bounds.h) / scale)
        root.bounds = bounds
        root.anchorPoint = .zero
        root.position = .zero
        root.isGeometryFlipped = true

        let picture = CALayer()
        picture.contents = screen.pixels.cgImage
        picture.frame = bounds
        for strip in dim {
            strip.backgroundColor = CGColor(gray: 0, alpha: Self.dimAlpha)
        }
        let edge = CGFloat(Chrome.hairline(scale: scale)) / scale
        for (line, color) in [(outline.inner, Chrome.accent), (outline.outer, Chrome.panelEdge)] {
            line.borderWidth = edge
            line.borderColor = Theme.rgb(hex: color)
            line.isHidden = true
        }
        handles.frame = bounds
        markup.isHidden = true
        live.isHidden = true
        loupe.isHidden = true
        let layers = [picture] + dim + [markup, live, outline.outer, outline.inner]
            + [label.layer, handles, toolbar.layer, pill.layer, loupe]
        for layer in layers {
            Self.showPixels(layer, scale: scale)
            root.addSublayer(layer)
        }
    }

    /// The pictures are 1:1 with the backing pixels: never smooth them.
    fileprivate static func showPixels(_ layer: CALayer, scale: CGFloat) {
        layer.contentsScale = scale
        layer.magnificationFilter = .nearest
        layer.minificationFilter = .nearest
    }

    /// A handle drawn once: every handle is the same disc, only its place differs.
    private static func handleImage(scale: CGFloat) -> CGImage? {
        let outer = Marks.handleOuter(scale: scale)
        guard let context = PixelContext.make(width: outer, height: outer) else { return nil }
        Marks.drawHandle(context, centre: Px(outer / 2, outer / 2), scale: scale)
        return context.makeImage()
    }

    private func frame(of r: IRect) -> CGRect { layerFrame(r, scale: screen.scale) }

    /// Brings the layers up to date with `scene`.
    func update(_ scene: Scene) {
        let view = scene.view(of: index)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        updateDim(view)
        updateMarkup(scene, view)
        updateOutline(view)
        updateSelectionChrome(view)
        updatePill(view)
        updateLoupe(view)
    }

    private func updateDim(_ view: ScreenView) {
        let b = screen.bounds
        guard let lit = view.highlight?.intersect(b), !lit.isEmpty else {
            dim[0].frame = frame(of: b)
            dim[1...].forEach { $0.frame = .zero }
            return
        }
        let strips = [
            IRect(0, 0, b.w, lit.y),
            IRect(0, lit.bottom, b.w, b.h - lit.bottom),
            IRect(0, lit.y, lit.x, lit.h),
            IRect(lit.right, lit.y, b.w - lit.right, lit.h),
        ]
        for (layer, strip) in zip(dim, strips) { layer.frame = frame(of: strip) }
    }

    private func updateMarkup(_ scene: Scene, _ view: ScreenView) {
        guard view.markedUp, let selection = view.selection, !selection.isEmpty else {
            // Asked once as the markup goes, so the scene lets go of its cached crop.
            if markupKey != nil { _ = scene.markupImage(screen: index) }
            for layer in [markup, live] {
                layer.isHidden = true
                layer.contents = nil
            }
            markupKey = nil
            return
        }
        // The committed markup changes only with its revision or the selection, so a
        // stroke or a hover doesn't upload the picture again.
        let key = MarkupKey(rect: selection, revision: scene.annotations.revision)
        if key != markupKey {
            markupKey = key
            markup.contents = scene.markupImage(screen: index)
            markup.frame = frame(of: selection)
            markup.isHidden = markup.contents == nil
        }
        // The shape in progress comes as a patch of just the pixels it can touch.
        if let (image, rect) = scene.liveShape(screen: index) {
            live.contents = image
            live.frame = frame(of: rect)
            live.isHidden = false
        } else {
            live.isHidden = true
            live.contents = nil
        }
    }

    private func updateOutline(_ view: ScreenView) {
        guard let lit = view.highlight else {
            outline.inner.isHidden = true
            outline.outer.isHidden = true
            return
        }
        let edge = Chrome.hairline(scale: screen.scale)
        outline.inner.frame = frame(of: lit.inset(-edge))
        outline.outer.frame = frame(of: lit.inset(-2 * edge))
        outline.inner.isHidden = false
        outline.outer.isHidden = false
    }

    /// The size label, the handles and the toolbar.
    private func updateSelectionChrome(_ view: ScreenView) {
        guard let selection = view.selection, !selection.isEmpty, let text = view.label, let look = view.look else {
            label.hide()
            toolbar.hide()
            handles.isHidden = true
            return
        }
        let (scale, canvas) = (screen.scale, screen.bounds)
        let at = Marks.labelFrame(
            text: text, selection: selection, toolbar: Toolbar.panel(of: view.toolbar, scale: scale),
            top: screen.top, canvas: canvas, scale: scale)
        label.show(text, in: at) { Chrome.chip($0, at: Px(at.x, at.y), text: text, scale: scale, fill: Chrome.accent) }

        updateHandles(view.showHandles ? Marks.handleCentres(selection: selection, canvas: canvas, scale: scale) : [])

        guard let area = Toolbar.bounds(screen: canvas, buttons: view.toolbar, look: look, scale: scale) else {
            toolbar.hide()
            return
        }
        let content = ToolbarContent(view.toolbar, look: look, chip: Toolbar.nameChip(
            screen: canvas, buttons: view.toolbar, look: look, scale: scale)?.frame, in: area)
        toolbar.show(content, in: area) { [icons] in
            Toolbar.draw(into: $0, screen: canvas, buttons: view.toolbar, icons: icons, look: look, scale: scale)
        }
    }

    private func updateHandles(_ centres: [Px]) {
        handles.isHidden = centres.isEmpty
        while (handles.sublayers?.count ?? 0) < centres.count {
            let layer = CALayer()
            layer.contents = handle
            Self.showPixels(layer, scale: screen.scale)
            handles.addSublayer(layer)
        }
        for (i, layer) in (handles.sublayers ?? []).enumerated() {
            layer.isHidden = i >= centres.count
            if i < centres.count { layer.frame = frame(of: Marks.handleFrame(centre: centres[i], scale: screen.scale)) }
        }
    }

    private func updatePill(_ view: ScreenView) {
        let (scale, anchor) = (screen.scale, screen.pillAnchor)
        if let message = view.pill {
            let area = Pill.frame(width: Pill.warningWidth(message, scale: scale), anchor: anchor, scale: scale)
            pill.show(.warning(message), in: area) { Pill.drawWarning($0, text: message, anchor: anchor, scale: scale) }
        } else if view.showHint {
            let hasLastArea = view.hasLastArea
            let area = Pill.frame(width: Pill.hintWidth(hasLastArea: hasLastArea, scale: scale), anchor: anchor, scale: scale)
            pill.show(.hint(hasLastArea: hasLastArea), in: area) {
                Pill.drawHint($0, hasLastArea: hasLastArea, anchor: anchor, scale: scale)
            }
        } else {
            pill.hide()
        }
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
        // The frame in the bitmap's own pixels, which `Loupe.draw` writes straight into.
        let local = IRect(frame.x - area.x, frame.y - area.y, frame.w, frame.h)
        Loupe.draw(
            into: context, pixels: screen.pixels, center: center, frame: local, columns: columns, scale: screen.scale,
            shell: loupeShell, sampleContext: loupeSampleContext)
        loupe.contents = context.makeImage()
        loupe.frame = self.frame(of: area)
        loupe.isHidden = false
    }
}

/// `r` (pixels) as a layer frame (points). Both have a top-left origin.
private func layerFrame(_ r: IRect, scale: CGFloat) -> CGRect {
    CGRect(x: CGFloat(r.x) / scale, y: CGFloat(r.y) / scale, width: CGFloat(r.w) / scale, height: CGFloat(r.h) / scale)
}

/// A layer showing one piece of chrome as a bitmap covering just `area`, drawn in screen
/// pixels. It is repainted only when `content` changes; the same content somewhere else
/// only moves the layer. `content` must therefore describe everything the drawing
/// depends on relative to `area`'s origin.
@MainActor
private final class Patch<Content: Equatable> {
    let layer = CALayer()
    private let scale: CGFloat
    private var shown: (content: Content, w: Int, h: Int)?

    init(scale: CGFloat) {
        self.scale = scale
        layer.isHidden = true
    }

    func show(_ content: Content, in area: IRect, draw: (CGContext) -> Void) {
        guard !area.isEmpty else { return hide() }
        if let shown, shown.content == content, shown.w == area.w, shown.h == area.h {
            // Same picture, maybe somewhere else.
        } else {
            guard let context = PixelContext.make(width: area.w, height: area.h) else { return hide() }
            context.translateBy(x: CGFloat(-area.x), y: CGFloat(-area.y))
            draw(context)
            layer.contents = context.makeImage()
            shown = (content, area.w, area.h)
        }
        layer.frame = layerFrame(area, scale: scale)
        layer.isHidden = false
    }

    func hide() {
        layer.isHidden = true
        layer.contents = nil
        shown = nil
    }
}

/// The markup picture a layer shows: its place and which edit it was drawn at.
private struct MarkupKey: Equatable {
    var rect: IRect
    var revision: UInt64
}

/// Everything the toolbar's bitmap shows, placed relative to it, so hovering within one
/// button or moving the selection doesn't repaint it.
private struct ToolbarContent: Equatable {
    struct Slot: Equatable {
        var button: Toolbar.Button
        var frame: IRect
    }

    var slots: [Slot]
    var hovered: Toolbar.Button?
    var chip: IRect?
    var tool: Tool?
    var color: UInt32
    var canUndo: Bool

    init(_ buttons: [Toolbar.Placement], look: Toolbar.Look, chip: IRect?, in area: IRect) {
        func relative(_ r: IRect) -> IRect { IRect(r.x - area.x, r.y - area.y, r.w, r.h) }
        slots = buttons.map { Slot(button: $0.button, frame: relative($0.frame)) }
        hovered = Toolbar.hovered(buttons, look: look)?.button
        self.chip = chip.map(relative)
        tool = look.tool
        color = look.color
        canUndo = look.canUndo
    }
}

/// What the pill shows.
private enum PillContent: Equatable {
    case warning(String)
    case hint(hasLastArea: Bool)
}
