import CoreGraphics

// A made-up desktop for rendering the overlay without a screen: a wallpaper, a menu bar,
// three windows (a report in a browser, a checklist, a conversation) and a Dock, in a light
// and a dark look. It is also what the App Store screenshots
// are made from, so it is meant to look real, and it is deterministic.

enum PreviewTheme: CaseIterable {
    case light, dark

    var name: String { self == .light ? "light" : "dark" }
}

/// A desktop in points, with the frames of its windows topmost first.
struct Desktop {
    let image: CGImage
    let frames: [Frame]
    let size: CGSize
    let scale: CGFloat

    /// Height of the made-up Dock's strip, in points, including its margin.
    static let dock: CGFloat = 80
    /// Height of the made-up menu bar, in points.
    static let menuBar: CGFloat = 25

    /// What macOS leaves free: below the menu bar, above the Dock.
    var visible: Frame {
        Frame(x: 0, y: Self.menuBar, width: size.width, height: size.height - Self.menuBar - Self.dock)
    }
}

extension Desktop {
    // swiftlint:disable:next function_body_length
    static func make(_ theme: PreviewTheme, size: CGSize, scale: CGFloat) -> Desktop? {
        let (pw, ph) = (size.width, size.height)
        func k(_ points: CGFloat) -> Int { Int((points * scale).rounded()) }
        func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> IRect { IRect(k(x), k(y), k(w), k(h)) }
        guard let c = PixelContext.make(width: k(pw), height: k(ph)) else { return nil }
        let dark = theme == .dark
        let rgb = Ink.rgb

        // Wallpaper: a soft diagonal gradient.
        let (from, to) = dark ? ([24, 26, 52], [70, 36, 78]) : ([170, 196, 232], [236, 206, 222])
        let (w, h) = (CGFloat(k(pw)), CGFloat(k(ph)))
        // Its colour is `0.6 x / w + 0.4 y / h` along the way: an axial gradient whose
        // end is where that reaches 1.
        let normal = CGPoint(x: 0.6 / w, y: 0.4 / h)
        let reach = normal.x * normal.x + normal.y * normal.y
        let colors = [from, to].map { Theme.rgb($0[0], $0[1], $0[2]) } as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: nil) {
            c.drawLinearGradient(
                gradient, start: .zero, end: CGPoint(x: normal.x / reach, y: normal.y / reach),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }

        let (windowBackground, chrome, ink, soft, rule) =
            dark
            ? (rgb(30, 30, 32), rgb(44, 44, 47), rgb(236, 236, 240), rgb(152, 152, 160), rgb(58, 58, 62))
            : (rgb(255, 255, 255), rgb(236, 236, 238), rgb(28, 28, 30), rgb(108, 108, 116), rgb(222, 222, 226))
        func text(_ s: String, _ pt: CGFloat, _ x: CGFloat, _ y: CGFloat, _ color: UInt32) {
            TextPainter.draw(s, px: pt * scale, x: k(x), top: k(y), color: color, in: c)
        }
        func round(_ rect: IRect, _ radius: CGFloat, _ color: UInt32) {
            Chrome.round(c, rect, radius: radius, color: color)
        }
        func window(_ f: (x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat), _ title: String, _ bg: UInt32, _ bar: UInt32) {
            round(r(f.x - 1, f.y - 1, f.w + 2, f.h + 2), 11 * scale, rgb(0, 0, 0))
            round(r(f.x, f.y, f.w, f.h), 10 * scale, bg)
            round(r(f.x, f.y, f.w, 30), 10 * scale, bar)
            Chrome.fill(c, r(f.x, f.y + 20, f.w, 10), color: bar)
            for (i, dot) in [rgb(255, 95, 87), rgb(254, 188, 46), rgb(40, 200, 64)].enumerated() {
                round(r(f.x + 12 + CGFloat(i) * 20, f.y + 9, 12, 12), 6 * scale, dot)
            }
            let titleWidth = TextMetrics.width(title, px: 13 * scale)
            TextPainter.draw(
                title, px: 13 * scale, x: k(f.x + f.w / 2) - titleWidth / 2, top: k(f.y + 7),
                color: bar == rgb(37, 37, 38) ? rgb(200, 200, 204) : ink, in: c)
        }
        func advance(_ s: String, _ pt: CGFloat) -> CGFloat {
            CGFloat(TextMetrics.width(s, px: pt * scale)) / scale
        }

        // Menu bar.
        let menuTint = dark ? Ink.rgb(0, 0, 0) : Ink.rgb(255, 255, 255)
        let (tr, tg, tb) = Ink.channels(menuTint)
        c.setFillColor(CGColor(srgbRed: CGFloat(tr) / 255, green: CGFloat(tg) / 255, blue: CGFloat(tb) / 255, alpha: 110 / 255))
        c.fill(r(0, 0, pw, Desktop.menuBar).cgRect)
        let barInk = dark ? rgb(240, 240, 244) : rgb(20, 20, 22)
        var x: CGFloat = 46
        for item in ["Safari", "File", "Edit", "View", "History", "Bookmarks", "Window", "Help"] {
            text(item, 13.5, x, 4, barInk)
            x += advance(item, 13.5) + 20
        }
        text("Tue 1 Dec  9:41", 13.5, pw - 130, 4, barInk)

        // Browser, back: a made-up analytics page, with a chart worth capturing.
        let browser = (x: CGFloat(70), y: CGFloat(60), w: CGFloat(800), h: CGFloat(560))
        window(browser, "Atlas: Weekly report", windowBackground, chrome)
        let (bx, by) = (browser.x, browser.y)
        round(r(bx + 180, by + 40, 440, 24), 6 * scale, chrome)
        text("atlas.example/reports/weekly", 12.5, bx + 196, by + 44, soft)
        Chrome.fill(c, r(bx, by + 74, browser.w, 1), color: rule)
        text("Weekly report", 30, bx + 48, by + 102, ink)
        let body = "Visits grew through the week and peaked on Friday, with most readers arriving "
            + "from search. Saturday was the quietest day. Export the figures as a spreadsheet, "
            + "or share the link with the rest of the team before Monday's meeting."
        for (i, line) in wrap(body, px: 15 * scale, width: k(700)).enumerated() {
            TextPainter.draw(line, px: 15 * scale, x: k(bx + 48), top: k(by + 156 + CGFloat(i) * 24), color: soft, in: c)
        }
        round(r(bx + 48, by + 270, 130, 40), 9 * scale, rgb(10, 132, 255))
        text("Export CSV", 15, bx + 72, by + 280, rgb(255, 255, 255))
        text("Updated today at 9:41", 13, bx + 196, by + 283, soft)
        // A bar chart, a natural thing to capture.
        let chart = (x: bx + 48, y: by + 340, w: CGFloat(700), h: CGFloat(190))
        round(r(chart.x, chart.y, chart.w, chart.h), 10 * scale, chrome)
        text("Visits by source (thousands)", 13, chart.x + 16, chart.y + 12, soft)
        let bars: [(String, CGFloat, UInt32)] = [
            ("Search", 18, rgb(10, 132, 255)), ("Direct", 11, rgb(255, 159, 10)),
            ("Social", 7, rgb(52, 199, 89)), ("Email", 4, rgb(175, 82, 222)),
        ]
        for (i, (name, v, color)) in bars.enumerated() {
            let y = chart.y + 42 + CGFloat(i) * 34
            text(name, 13, chart.x + 16, y + 4, ink)
            round(r(chart.x + 110, y, v * 28, 24), 4 * scale, color)
            text(String(format: "%.0f", v), 12, chart.x + 118 + v * 28, y + 5, soft)
        }

        // Checklist, right.
        let notes = (x: CGFloat(930), y: CGFloat(80), w: CGFloat(420), h: CGFloat(300))
        window(notes, "Launch checklist", windowBackground, chrome)
        let items = [
            (true, "Review the copy"), (true, "Resize the hero image"),
            (false, "Check the mobile layout"), (false, "Send it to Mia for approval"),
            (false, "Schedule the post"),
        ]
        for (i, (done, item)) in items.enumerated() {
            let y = notes.y + 50 + CGFloat(i) * 44
            round(r(notes.x + 24, y, 20, 20), 10 * scale, done ? rgb(255, 159, 10) : rule)
            text(item, 15, notes.x + 56, y + 1, done ? soft : ink)
            Chrome.fill(c, r(notes.x + 56, y + 32, 340, 1), color: rule)
        }

        // Messages, front, clear of the chart so a pinned copy of it stays clean.
        let chat = (x: CGFloat(870), y: CGFloat(400), w: CGFloat(500), h: CGFloat(400))
        window(chat, "Design review", windowBackground, chrome)
        let messages: [(mine: Bool, String)] = [
            (false, "Can you send me the final mock?"), (true, "Sending it over now."),
            (false, "Thanks. Is the hero image resized?"), (true, "Done this morning."),
            (false, "Great, I'll approve it after lunch."),
        ]
        for (i, message) in messages.enumerated() {
            let width = advance(message.1, 14) + 28
            let y = chat.y + 52 + CGFloat(i) * 52
            let x = message.mine ? chat.x + chat.w - 20 - width : chat.x + 20
            round(r(x, y, width, 36), 18 * scale, message.mine ? rgb(10, 132, 255) : rule)
            text(message.1, 14, x + 14, y + 9, message.mine ? rgb(255, 255, 255) : ink)
        }
        round(r(chat.x + 20, chat.y + chat.h - 52, chat.w - 40, 34), 17 * scale, chrome)
        text("Message", 14, chat.x + 38, chat.y + chat.h - 43, soft)

        // Dock.
        let dockWidth = 9 * 58 + CGFloat(16)
        round(r((pw - dockWidth) / 2, ph - 72, dockWidth, 64), 18 * scale, dark ? rgb(52, 50, 70) : rgb(232, 232, 240))
        let tiles = [
            rgb(10, 132, 255), rgb(52, 199, 89), rgb(255, 159, 10), rgb(255, 69, 58), rgb(175, 82, 222),
            rgb(90, 200, 250), rgb(255, 214, 10), rgb(142, 142, 147), rgb(48, 48, 52),
        ]
        for (i, tile) in tiles.enumerated() {
            round(r((pw - dockWidth) / 2 + 12 + CGFloat(i) * 58, ph - 64, 48, 48), 11 * scale, tile)
        }

        guard let image = c.makeImage() else { return nil }
        func frame(_ f: (x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat)) -> Frame {
            Frame(x: f.x, y: f.y, width: f.w, height: f.h)
        }
        return Desktop(image: image, frames: [frame(chat), frame(notes), frame(browser)], size: size, scale: scale)
    }

    /// `text` broken into lines no wider than `width` pixels at `px`, at spaces.
    static func wrap(_ text: String, px: CGFloat, width: Int) -> [String] {
        var lines: [String] = []
        var line = ""
        for word in text.split(separator: " ") {
            let next = line.isEmpty ? String(word) : line + " " + word
            if line.isEmpty || TextMetrics.width(next, px: px) <= width {
                line = next
            } else {
                lines.append(line)
                line = String(word)
            }
        }
        if !line.isEmpty { lines.append(line) }
        return lines
    }
}
