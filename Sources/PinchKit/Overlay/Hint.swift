import CoreGraphics

// The pills at the bottom of the capture: a warning or notice, and the idle hint.
// They share the HUD's shape (a capsule `Theme.pillHeight` tall, `Theme.pillText` text).

enum Pill {
    /// A rounded chrome pill `width` wide, centred on `anchor.x` with its bottom edge at
    /// `anchor.y` (see `Screen.pillAnchor`).
    @discardableResult
    static func draw(_ context: CGContext, width: Int, anchor: Px, scale: CGFloat) -> IRect {
        let pill = frame(width: width, anchor: anchor, scale: scale)
        Chrome.drawPanel(context, pill, radius: CGFloat(pill.h) / 2, edge: Chrome.hairline(scale: scale))
        return pill
    }

    /// Where a pill `width` wide goes for `anchor`.
    static func frame(width: Int, anchor: Px, scale: CGFloat) -> IRect {
        let h = Toolbar.ui(Theme.pillHeight, scale)
        return IRect(max(anchor.x - width / 2, 0), anchor.y - h, width, h)
    }

    /// How wide the warning pill for `text` is.
    static func warningWidth(_ text: String, scale: CGFloat) -> Int {
        TextMetrics.width(text, px: Theme.pillText * scale) + 2 * Toolbar.ui(16, scale)
    }

    /// A line of plain text in a pill.
    static func drawWarning(_ context: CGContext, text: String, anchor: Px, scale: CGFloat) {
        let px = Theme.pillText * scale
        let pad = Toolbar.ui(16, scale)
        let pill = draw(context, width: warningWidth(text, scale: scale), anchor: anchor, scale: scale)
        let top = TextMetrics.centeredTop(boxY: pill.y, boxH: pill.h, px: px)
        TextPainter.draw(text, px: px, x: pill.x + pad, top: top, color: Ink.white, in: context)
    }

    /// What the idle hint says: each key and what it does.
    static func hintItems(hasLastArea: Bool) -> [(key: String, label: String)] {
        var items = [(key: "Click", label: "a window or drag")]
        if hasLastArea { items.append((key: "L", label: "last area")) }
        items += [
            (key: "C", label: "copy colour"),
            (key: "P", label: "pin colour"),
            (key: "⇧T", label: "copy text"),
            (key: "Esc", label: "or right-click back"),
        ]
        return items
    }

    /// The idle prompt, shown until the first press: what can be done.
    static func drawHint(_ context: CGContext, hasLastArea: Bool, anchor: Px, scale: CGFloat) {
        let items = hintItems(hasLastArea: hasLastArea)
        let px = Theme.pillText * scale
        let pad = Toolbar.ui(16, scale)
        let (space, divider) = (TextMetrics.width(" ", px: px), TextMetrics.width("  ·  ", px: px))
        func keyWidth(_ key: String) -> Int { TextMetrics.width(key, px: px, weight: .bold) }
        let pill = draw(context, width: hintWidth(hasLastArea: hasLastArea, scale: scale), anchor: anchor, scale: scale)

        let top = TextMetrics.centeredTop(boxY: pill.y, boxH: pill.h, px: px)
        var x = pill.x + pad
        for (i, item) in items.enumerated() {
            if i > 0 {
                TextPainter.draw("  ·  ", px: px, x: x, top: top, color: Chrome.hint, in: context)
                x += divider
            }
            TextPainter.draw(item.key, px: px, x: x, top: top, color: Ink.white, weight: .bold, in: context)
            x += keyWidth(item.key) + space
            TextPainter.draw(item.label, px: px, x: x, top: top, color: Chrome.hint, in: context)
            x += TextMetrics.width(item.label, px: px)
        }
    }

    /// How wide the idle hint's pill is.
    static func hintWidth(hasLastArea: Bool, scale: CGFloat) -> Int {
        let items = hintItems(hasLastArea: hasLastArea)
        let px = Theme.pillText * scale
        let space = TextMetrics.width(" ", px: px)
        let itemsWidth = items.reduce(0) {
            $0 + TextMetrics.width($1.key, px: px, weight: .bold) + space + TextMetrics.width($1.label, px: px)
        }
        return itemsWidth + TextMetrics.width("  ·  ", px: px) * (items.count - 1) + 2 * Toolbar.ui(16, scale)
    }
}
