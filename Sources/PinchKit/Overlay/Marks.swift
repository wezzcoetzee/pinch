import CoreGraphics

// The chrome the capture overlay draws on a selection: its size label and its handles.
// They draw into a
// `PixelContext` bitmap the size of the screen (one unit per pixel, origin top-left).

enum Marks {
    /// The diameter of a selection handle with its outer ring, in pixels.
    static func handleOuter(scale: CGFloat) -> Int {
        let ring = Chrome.hairline(scale: scale)
        return Toolbar.ui(8, scale) + 2 * (ring + 1)
    }

    /// A small chrome label on the selection: above its top-left corner, clear of the
    /// corner handle's disc, or just inside it when that spot is off the screen or under
    /// the toolbar. Inside, it sits past the corner handle and below `top`, the bottom of
    /// the menu bar.
    @discardableResult
    static func drawLabel(
        _ context: CGContext, text: String, selection sel: IRect, toolbar: IRect?, top: Int,
        canvas: IRect, scale: CGFloat
    ) -> IRect {
        let (w, h) = Chrome.chipSize(text, scale: scale)
        // The toolbar's distance from the selection, so both clear the handles alike.
        let above = IRect(
            min(max(sel.x, 0), max(canvas.w - w, 0)),
            sel.y - h - Toolbar.gapFromSelection(scale: scale), w, h)
        let clear = above.y >= 0 && (toolbar.map { $0.intersect(above).isEmpty } ?? true)
        let at: IRect
        if clear {
            at = above
        } else {
            // The handle is kept `outer / 2` inside the screen, so a whole-screen
            // selection's handle sits further in than its corner.
            let outer = handleOuter(scale: scale)
            at = IRect(
                max(sel.x, outer / 2) + outer / 2 + Toolbar.ui(4, scale),
                max(sel.y + Toolbar.ui(8, scale), top + Toolbar.ui(6, scale)), w, h)
        }
        return Chrome.chip(context, at: Px(at.x, at.y), text: text, scale: scale)
    }

    /// White discs with an accent ring and a faint dark outer ring, which keeps them
    /// visible on white and on blue content alike: the four corners, plus the middle of
    /// each side long enough to fit five discs. Centres stay far enough inside the
    /// screen that no disc is cut off.
    static func drawHandles(_ context: CGContext, selection sel: IRect, canvas: IRect, scale: CGFloat) {
        let ring = Chrome.hairline(scale: scale)
        let disc = Toolbar.ui(8, scale)
        let outer = handleOuter(scale: scale)
        let (cx, cy) = (sel.x + sel.w / 2, sel.y + sel.h / 2)
        var spots = [Px(sel.x, sel.y), Px(sel.right, sel.y), Px(sel.x, sel.bottom), Px(sel.right, sel.bottom)]
        if sel.w >= 5 * outer { spots += [Px(cx, sel.y), Px(cx, sel.bottom)] }
        if sel.h >= 5 * outer { spots += [Px(sel.x, cy), Px(sel.right, cy)] }
        func inside(_ v: Int, _ bound: Int) -> Int { min(max(v, outer / 2), max(bound - outer / 2, outer / 2)) }
        for spot in spots {
            let (x, y) = (inside(spot.x, canvas.w), inside(spot.y, canvas.h))
            for (d, color) in [(outer, Chrome.panel), (disc + 2 * ring, Chrome.accent), (disc, Ink.white)] {
                Chrome.round(context, IRect(x - d / 2, y - d / 2, d, d), radius: CGFloat(d), color: color)
            }
        }
    }
}
