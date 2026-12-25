import CoreGraphics
import Foundation

// The setup window without the pixels: it places everything the window
// draws, in device pixels with y down, as a list of shapes and
// text. `OnboardingLayers` turns the list into layers, and tests read it directly.

extension Onboarding {
    /// Window size in points. The height fits the tallest step (the key rows on
    /// Try It), so every step shares one window with no dead band.
    static let width: CGFloat = 520
    static let height: CGFloat = 424
    static let pad: CGFloat = 32
    /// Footer height, and the least space left between content and its divider.
    static let footer: CGFloat = 58
    static let minGap: CGFloat = 16
    /// The most Shortcuts rows the fixed window holds; more are summed up in a callout.
    static let maxShortcutRows = 4

    enum Colors {
        static let panel = Chrome.panel
        static let accent = Chrome.accent
        static let hint = Chrome.hint
        static let ink = Chrome.panelEdge
        static let green: UInt32 = 0x146749
        static let orange: UInt32 = 0xA33D10
        static let divider: UInt32 = 0xC9BDA5
        static let caption = Chrome.hint
        static let chip: UInt32 = 0xFFF0C1
        static let calloutText = ink
    }

    /// One thing to draw, later ones over earlier ones.
    enum Shape: Equatable {
        case fill(IRect, UInt32)
        case round(IRect, radius: CGFloat, UInt32)
        /// A line of text; `top` is its line box's top, as in `TextPainter`.
        case text(String, px: CGFloat, weight: TextWeight, x: Int, top: Int, UInt32)
        /// A status mark's disc and glyph, filling the square.
        case mark(Mark, IRect)
        /// The app icon, filling the square.
        case appIcon(IRect)
    }

    /// A step laid out for a window of `Onboarding.width` x `Onboarding.height` points.
    struct Layout {
        var shapes: [Shape] = []
        /// Where the buttons landed, for hit testing.
        var buttons: [Placed] = []
        /// The first pixel row below the step's content, so a test can check every
        /// step fits the window.
        var contentBottom = 0

        /// Lays out `page` at `scale` pixels per point. `hover` is the pointer, in
        /// pixels, when a button should light up.
        static func make(_ step: Step, _ page: Page, scale: CGFloat, hover: Px?) -> Layout {
            var layout = Layout()
            layout.place(step, page, scale: scale, hover: hover)
            return layout
        }

        /// Points to pixels, rounded.
        static func ui(_ points: CGFloat, _ scale: CGFloat) -> Int { Int((points * scale).rounded()) }

        private mutating func place(_ step: Step, _ page: Page, scale: CGFloat, hover: Px?) {
            func ui(_ points: CGFloat) -> Int { Self.ui(points, scale) }
            let (w, h) = (ui(Onboarding.width), ui(Onboarding.height))
            let (left, right) = (ui(Onboarding.pad), w - ui(Onboarding.pad))
            shapes.append(.fill(IRect(0, 0, w, h), Colors.panel))

            // Progress: one segment per step; done steps dimmer than the current one.
            let (segW, segGap) = (ui(28), ui(6))
            let barW = Step.allCases.count * (segW + segGap) - segGap
            for i in Step.allCases.indices {
                let x = (w - barW) / 2 + i * (segW + segGap)
                let color =
                    i < step.index ? Colors.ink
                    : i == step.index ? Colors.accent : Colors.divider
                shapes.append(.round(IRect(x, ui(18), segW, ui(4)), radius: 2 * scale, color))
            }

            var y = ui(44)
            if step == .welcome {
                let icon = ui(76)
                shapes.append(.appIcon(IRect(left - ui(6), y - ui(6), icon, icon)))
                y += icon - ui(4)
            }

            shapes.append(.text(page.title, px: 22 * scale, weight: .semibold, x: left, top: y, Colors.ink))
            y += ui(34)
            let (bodyPx, bodyLine) = (13 * scale, ui(17))
            for line in Self.wrap(page.body, px: bodyPx, maxWidth: right - left) {
                shapes.append(.text(line, px: bodyPx, weight: .regular, x: left, top: y, Colors.hint))
                y += bodyLine
            }
            y += ui(12)

            let markSize = ui(24)
            let textX = left + markSize + ui(12)
            var previous: Mark?
            for row in page.rows {
                // Tips are lighter than the status rows: no disc, regular grey text,
                // under a caption, so they don't read as more steps to finish.
                let tip = row.mark == .tip
                let startsTips = tip && previous != .tip
                if startsTips {
                    y += ui(8)
                    let top = TextMetrics.centeredTop(boxY: y, boxH: ui(16), px: 12 * scale)
                    shapes.append(.text("While capturing, try", px: 12 * scale, weight: .regular, x: textX, top: top, Colors.caption))
                    y += ui(18)
                }
                let rowH = ui(tip ? 30 : row.detail == nil ? 38 : 48)
                if previous != nil, !startsTips {
                    // Dividers start where the row's text does.
                    let from = tip ? textX : left
                    shapes.append(.fill(IRect(from, y, right - from, 1), Colors.divider))
                }
                previous = row.mark
                let titlePx = 13.5 * scale
                let titleTop = row.detail != nil ? y + ui(8) : TextMetrics.centeredTop(boxY: y, boxH: rowH, px: titlePx)
                if tip {
                    shapes.append(.text(row.title, px: titlePx, weight: .regular, x: textX, top: titleTop, Colors.hint))
                } else {
                    shapes.append(.mark(row.mark, IRect(left, y + (rowH - markSize) / 2, markSize, markSize)))
                    shapes.append(.text(row.title, px: titlePx, weight: .semibold, x: textX, top: titleTop, Colors.ink))
                }
                if let detail = row.detail {
                    shapes.append(.text(detail, px: 12 * scale, weight: .regular, x: textX, top: y + ui(27), Colors.hint))
                }
                if let keys = row.keys {
                    let px = 12.5 * scale
                    let chipW = TextMetrics.width(keys, px: px) + ui(16)
                    let chip = IRect(right - chipW, y + (rowH - ui(24)) / 2, chipW, ui(24))
                    shapes.append(.round(chip, radius: 6 * scale, Colors.ink))
                    shapes.append(.round(chip.inset(ui(1)), radius: 5 * scale, Colors.chip))
                    let color = row.mark == .problem ? Colors.orange : Colors.ink
                    let top = TextMetrics.centeredTop(boxY: chip.y, boxH: chip.h, px: px)
                    shapes.append(.text(keys, px: px, weight: .regular, x: chip.x + ui(8), top: top, color))
                }
                y += rowH
            }

            if let callout = page.callout {
                y += ui(14)
                let (px, lineH, inset) = (12.5 * scale, ui(17), ui(12))
                let lines = Self.wrap(callout, px: px, maxWidth: right - left - 2 * inset)
                let boxH = lines.count * lineH + 2 * inset - ui(2)
                shapes.append(.round(IRect(left, y, right - left, boxH), radius: 9 * scale, Ink.blend(Colors.panel, Colors.accent, alpha: 38)))
                for (i, line) in lines.enumerated() {
                    let top = y + inset + i * lineH - ui(1)
                    shapes.append(.text(line, px: px, weight: .regular, x: left + inset, top: top, Colors.calloutText))
                }
                y += boxH
            }
            contentBottom = y

            placeFooter(step, page, scale: scale, hover: hover, size: (w, h), right: right)
        }

        /// Back on the left, actions on the right with the default last.
        private mutating func placeFooter(
            _ step: Step, _ page: Page, scale: CGFloat, hover: Px?, size: (w: Int, h: Int), right: Int
        ) {
            func ui(_ points: CGFloat) -> Int { Self.ui(points, scale) }
            let footer = size.h - ui(Onboarding.footer)
            shapes.append(.fill(IRect(0, footer, size.w, 1), Colors.divider))
            let buttonH = ui(30)
            let buttonY = footer + (size.h - footer - buttonH) / 2
            func widthOf(_ label: String) -> Int { Self.buttonWidth(label, scale: scale) }

            var placed: [(button: Button, frame: IRect)] = []
            if step.canGoBack {
                let back = Button("Back", .plain, .back)
                placed.append((back, IRect(ui(18), buttonY, widthOf(back.label), buttonH)))
            }
            // A plain button's label is its visible edge, so a trailing one (Skip) is
            // nudged out by its padding to end on the content margin, like Back.
            var x = right + (page.buttons.last?.style == .plain ? ui(14) : 0)
            for button in page.buttons.reversed() {
                let bw = widthOf(button.label)
                x -= bw
                placed.append((button, IRect(x, buttonY, bw, buttonH)))
                x -= ui(8)
            }

            for (button, frame) in placed {
                shapes += Self.button(button.label, button.style, frame, hovered: hover.map(frame.contains) ?? false, scale: scale)
            }
            buttons = placed.map { ($0.frame, $0.button.target) }
        }

        static let buttonLabelPx: CGFloat = 13

        /// How wide a button labelled `label` is, in pixels.
        static func buttonWidth(_ label: String, scale: CGFloat) -> Int {
            TextMetrics.width(label, px: buttonLabelPx * scale) + ui(28, scale)
        }

        /// A button's shapes: its fill, unless it is plain, and its centred label.
        static func button(_ label: String, _ style: Style, _ frame: IRect, hovered: Bool, scale: CGFloat) -> [Shape] {
            let labelPx = buttonLabelPx * scale
            let fill: UInt32?
            let text: UInt32
            switch style {
            case .primary:
                (fill, text) = (hovered ? Colors.hint : Colors.ink, Colors.panel)
            case .secondary:
                (fill, text) = (hovered ? Colors.accent : Colors.panel, Colors.ink)
            case .plain:
                (fill, text) = (nil, hovered ? Colors.ink : Colors.hint)
            }
            var shapes: [Shape] = []
            if let fill {
                let edge = ui(1, scale)
                let shadow = IRect(frame.x + 2 * edge, frame.y + 2 * edge, frame.w, frame.h)
                shapes.append(.round(shadow, radius: 7 * scale, Colors.ink))
                shapes.append(.round(frame, radius: 7 * scale, Colors.ink))
                shapes.append(.round(frame.inset(edge), radius: 6 * scale, fill))
            }
            let labelX = frame.x + (frame.w - TextMetrics.width(label, px: labelPx)) / 2
            let top = TextMetrics.centeredTop(boxY: frame.y, boxH: frame.h, px: labelPx)
            shapes.append(.text(label, px: labelPx, weight: .regular, x: labelX, top: top, text))
            return shapes
        }

        /// Word-wraps `text` into lines no wider than `maxWidth` pixels. Newlines
        /// start new lines.
        static func wrap(_ text: String, px: CGFloat, maxWidth: Int) -> [String] {
            var lines: [String] = []
            for paragraph in text.split(separator: "\n", omittingEmptySubsequences: false) {
                var line = ""
                for word in paragraph.split(whereSeparator: \.isWhitespace) {
                    let candidate = line.isEmpty ? String(word) : "\(line) \(word)"
                    if !line.isEmpty, TextMetrics.width(candidate, px: px) > maxWidth {
                        lines.append(line)
                        line = String(word)
                    } else {
                        line = candidate
                    }
                }
                lines.append(line)
            }
            return lines
        }
    }
}
