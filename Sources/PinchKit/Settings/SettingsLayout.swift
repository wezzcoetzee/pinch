import CoreGraphics
import Foundation

// The Settings window without the pixels: it places everything the window draws,
// in device pixels with y down, as `Onboarding.Shape`s, the same parts the setup
// window is drawn from. `Onboarding.Layers` turns them into layers, and tests read
// the layout directly. Unlike setup's fixed steps, the window is as tall as its
// content, so a callout grows it rather than crowding the rows.

extension Settings {
    static let width = Onboarding.width
    static let pad = Onboarding.pad

    private typealias Colors = Onboarding.Colors
    private typealias Shape = Onboarding.Shape

    struct Layout {
        var shapes: [Onboarding.Shape] = []
        /// Where the buttons landed, for hit testing. Earlier ones win where they
        /// overlap, so a shortcut's clear button sits before its field.
        var buttons: [(frame: IRect, target: Target)] = []
        /// The window's content size, in points.
        var size = CGSize.zero
        /// The first pixel row below the content, above the footer's gap.
        var contentBottom = 0

        /// Lays out `session` at `scale` pixels per point. `hover` is the pointer,
        /// in pixels, when something under it should light up.
        static func make(_ session: Session, scale: CGFloat, hover: Px?) -> Layout {
            var layout = Layout()
            layout.place(session, scale: scale, hover: hover)
            return layout
        }

        // swiftlint:disable:next function_body_length
        private mutating func place(_ session: Session, scale: CGFloat, hover: Px?) {
            func ui(_ points: CGFloat) -> Int { Onboarding.Layout.ui(points, scale) }
            func lit(_ frame: IRect) -> Bool { hover.map(frame.contains) ?? false }
            let status = session.status
            let w = ui(Settings.width)
            let (left, right) = (ui(Settings.pad), w - ui(Settings.pad))
            let markSize = ui(24)
            let textX = left + markSize + ui(12)
            let titlePx = 13.5 * scale

            // Header: the app icon, "Settings" and the version.
            var y = ui(22)
            let icon = ui(52)
            // The icon's body is inset 10% in its square; this puts the body on the margin.
            shapes.append(.appIcon(IRect(left - ui(5), y - ui(5), icon, icon)))
            let headerX = left + ui(54)
            if let version = status.version {
                shapes.append(.text("Settings", px: 20 * scale, weight: .semibold, x: headerX, top: y, Colors.white))
                shapes.append(.text("Pinch \(version)", px: 12.5 * scale, weight: .regular, x: headerX, top: y + ui(25), Colors.hint))
            } else {
                shapes.append(.text("Settings", px: 20 * scale, weight: .semibold, x: headerX, top: y + ui(9), Colors.white))
            }
            y += ui(42)

            func caption(_ text: String) {
                y += ui(18)
                shapes.append(.text(text, px: 12 * scale, weight: .regular, x: left, top: y, Colors.caption))
                y += ui(20)
            }

            /// A tinted box of wrapped text, with a button on its right when there is a fix.
            func callout(_ text: String, button: (label: String, target: Target)?) {
                y += ui(8)
                let (px, lineH, inset) = (12.5 * scale, ui(17), ui(12))
                let buttonW = button.map { Onboarding.Layout.buttonWidth($0.label, scale: scale) } ?? 0
                let textW = right - left - 2 * inset - (button == nil ? 0 : buttonW + ui(12))
                let lines = Onboarding.Layout.wrap(text, px: px, maxWidth: textW)
                let buttonH = ui(28)
                let boxH = max(lines.count * lineH + 2 * inset - ui(2), button == nil ? 0 : buttonH + 2 * ui(9))
                shapes.append(.round(
                    IRect(left, y, right - left, boxH), radius: 9 * scale, Ink.blend(Colors.panel, Colors.accent, alpha: 38)))
                let textTop = y + (boxH - lines.count * lineH) / 2 - ui(1)
                for (i, line) in lines.enumerated() {
                    shapes.append(.text(line, px: px, weight: .regular, x: left + inset, top: textTop + i * lineH, Colors.calloutText))
                }
                if let button {
                    let frame = IRect(right - ui(9) - buttonW, y + (boxH - buttonH) / 2, buttonW, buttonH)
                    shapes += Onboarding.Layout.button(button.label, .primary, frame, hovered: lit(frame), scale: scale)
                    buttons.append((frame, button.target))
                }
                y += boxH
            }

            // MARK: Shortcuts

            caption(session.recording == nil
                ? "Shortcuts · work in any app"
                : "Press the new shortcut · Esc cancels · Delete turns it off")

            if let problem = status.configProblem {
                // "can't read config.toml" or "config.toml has a mistake on line 4"; a file
                // name keeps its lower case at the start of a sentence.
                let subject = problem.hasPrefix("can't") ? "Pinch \(problem)" : problem
                callout(
                    "\(subject), so Pinch is using the default shortcuts until it's fixed.",
                    button: ("Open config.toml", .choice(.openConfig)))
                y += ui(4)
            }

            let rowH = ui(42)
            for (index, action) in Settings.actions.enumerated() {
                if index > 0 { shapes.append(.fill(IRect(left, y, right - left, 1), Colors.divider)) }
                let keys = status.keys(action)
                switch keys {
                case .on: shapes.append(.mark(.done, IRect(left, y + (rowH - markSize) / 2, markSize, markSize)))
                case .taken: shapes.append(.mark(.problem, IRect(left, y + (rowH - markSize) / 2, markSize, markSize)))
                case .off: break
                }
                let titleTop = TextMetrics.centeredTop(boxY: y, boxH: rowH, px: titlePx)
                shapes.append(.text(action.label, px: titlePx, weight: .semibold, x: textX, top: titleTop, Colors.white))
                placeField(action, keys, session: session, rowY: y, rowH: rowH, right: right, scale: scale, hover: hover)
                y += rowH
            }

            let rows = status.shortcutRows
            if rows.contains(where: { !$0.ok }) {
                let fix = Onboarding.alternativesLabel(rows)
                callout(
                    Onboarding.clashTitle(rows) + (fix == nil ? ". Record a different one." : "."),
                    button: fix.map { ($0, .choice(.useAlternatives)) })
            }

            // MARK: System

            caption("System")
            let recordingRowH = ui(status.screenRecording ? 42 : 50)
            shapes.append(.mark(
                status.screenRecording ? .done : .problem,
                IRect(left, y + (recordingRowH - markSize) / 2, markSize, markSize)))
            if status.screenRecording {
                let top = TextMetrics.centeredTop(boxY: y, boxH: recordingRowH, px: titlePx)
                shapes.append(.text("Screen Recording is on", px: titlePx, weight: .semibold, x: textX, top: top, Colors.white))
            } else {
                shapes.append(.text("Screen Recording is off", px: titlePx, weight: .semibold, x: textX, top: y + ui(8), Colors.white))
                shapes.append(.text(
                    "Captures only show your wallpaper", px: 12 * scale, weight: .regular, x: textX, top: y + ui(27), Colors.hint))
                let label = "Open System Settings"
                let bw = Onboarding.Layout.buttonWidth(label, scale: scale)
                let frame = IRect(right - bw, y + (recordingRowH - ui(28)) / 2, bw, ui(28))
                shapes += Onboarding.Layout.button(label, .secondary, frame, hovered: lit(frame), scale: scale)
                buttons.append((frame, .choice(.openScreenRecording)))
            }
            y += recordingRowH

            shapes.append(.fill(IRect(left, y, right - left, 1), Colors.divider))
            let loginRowH = ui(status.launchAtLogin == nil ? 50 : 42)
            if status.launchAtLogin == nil {
                shapes.append(.text("Launch at Login", px: titlePx, weight: .semibold, x: textX, top: y + ui(8), Colors.white))
                shapes.append(.text("Only from Pinch.app", px: 12 * scale, weight: .regular, x: textX, top: y + ui(27), Colors.hint))
            } else {
                let top = TextMetrics.centeredTop(boxY: y, boxH: loginRowH, px: titlePx)
                shapes.append(.text("Launch at Login", px: titlePx, weight: .semibold, x: textX, top: top, Colors.white))
            }
            let track = IRect(right - ui(38), y + (loginRowH - ui(22)) / 2, ui(38), ui(22))
            let on = status.launchAtLogin == true
            let trackColor = on ? Colors.green : Ink.blend(Colors.chip, Colors.white, alpha: lit(track) ? 40 : 24)
            shapes.append(.round(track, radius: CGFloat(track.h) / 2, status.launchAtLogin == nil ? Colors.chip : trackColor))
            let knob = ui(18)
            let knobX = on ? track.right - ui(2) - knob : track.x + ui(2)
            shapes.append(.round(
                IRect(knobX, track.y + ui(2), knob, knob), radius: CGFloat(knob) / 2,
                status.launchAtLogin == nil ? Ink.blend(Colors.panel, Colors.white, alpha: 80) : Colors.white))
            if status.launchAtLogin != nil { buttons.append((track, .choice(.toggleLaunchAtLogin))) }
            y += loginRowH
            contentBottom = y

            // MARK: Footer

            let footer = ui(Onboarding.footer)
            let heightPoints = (CGFloat(y) / scale).rounded(.up) + 24 + Onboarding.footer
            let h = ui(heightPoints)
            let footerY = h - footer
            shapes.insert(.fill(IRect(0, 0, w, h), Colors.panel), at: 0)
            shapes.append(.fill(IRect(0, footerY, w, 1), Colors.divider))
            let buttonH = ui(30)
            let buttonY = footerY + (footer - buttonH) / 2
            // Plain buttons' labels are their visible edge, so the first one is
            // nudged out by its padding to start on the content margin.
            var x = ui(18)
            for (label, choice) in [("Run Setup Again", Choice.runSetup), ("Open config.toml", .openConfig)] {
                let frame = IRect(x, buttonY, Onboarding.Layout.buttonWidth(label, scale: scale), buttonH)
                shapes += Onboarding.Layout.button(label, .plain, frame, hovered: lit(frame), scale: scale)
                buttons.append((frame, .choice(choice)))
                x = frame.right
            }
            let reset = "Restore Defaults"
            let resetW = Onboarding.Layout.buttonWidth(reset, scale: scale)
            let resetFrame = IRect(right - resetW, buttonY, resetW, buttonH)
            shapes += Onboarding.Layout.button(reset, .secondary, resetFrame, hovered: lit(resetFrame), scale: scale)
            buttons.append((resetFrame, .choice(.restoreDefaults)))

            size = CGSize(width: Settings.width, height: heightPoints)
        }

        /// The shortcut's field on the right of its row: its keys and a clear
        /// button, a prompt to record one, or, while recording, what is held.
        // swiftlint:disable:next function_parameter_count
        private mutating func placeField(
            _ action: Action, _ keys: Keys, session: Session, rowY: Int, rowH: Int, right: Int, scale: CGFloat, hover: Px?
        ) {
            func ui(_ points: CGFloat) -> Int { Onboarding.Layout.ui(points, scale) }
            let field = IRect(right - ui(148), rowY + (rowH - ui(26)) / 2, ui(148), ui(26))
            let recording = session.recording == action
            let radius = 7 * scale
            let edge = Chrome.hairline(scale: scale)
            let fill = !recording && (hover.map(field.contains) ?? false)
                ? Ink.blend(Colors.chip, Colors.white, alpha: 16) : Colors.chip

            let ring: UInt32? = recording ? Colors.accent : keys.isTaken ? Colors.orange : nil
            if recording {
                shapes.append(.round(field.inset(-ui(3)), radius: radius + 3 * scale, Ink.blend(Colors.panel, Colors.accent, alpha: 70)))
            }
            if let ring {
                shapes.append(.round(field, radius: radius, ring))
                shapes.append(.round(field.inset(edge), radius: radius - CGFloat(edge), fill))
            } else {
                shapes.append(.round(field, radius: radius, fill))
            }

            let (text, color): (String, UInt32) =
                if recording {
                    session.rejected.map { ($0, Colors.orange) }
                        ?? (session.held.isEmpty ? "Type Shortcut" : session.held.display + "…", Colors.hint)
                } else {
                    switch keys {
                    case .off: ("Record Shortcut", Colors.caption)
                    case .on(let s): (s.display, Colors.white)
                    case .taken(let s): (s.display, Colors.orange)
                    }
                }
            let px = 12.5 * scale
            let top = TextMetrics.centeredTop(boxY: field.y, boxH: field.h, px: px)
            shapes.append(.text(text, px: px, weight: .regular, x: field.x + ui(10), top: top, color))

            if !recording, keys != .off {
                let side = ui(16)
                let clear = IRect(field.right - ui(5) - side, field.y + (field.h - side) / 2, side, side)
                let lit = hover.map(clear.contains) ?? false
                shapes.append(.round(clear, radius: CGFloat(side) / 2, Ink.blend(fill, Colors.white, alpha: lit ? 90 : 40)))
                let glyphPx = 12 * scale
                let glyphX = clear.x + (clear.w - TextMetrics.width("×", px: glyphPx)) / 2
                let glyphTop = TextMetrics.centeredTop(boxY: clear.y, boxH: clear.h, px: glyphPx)
                shapes.append(.text("×", px: glyphPx, weight: .semibold, x: glyphX, top: glyphTop, Colors.panel))
                buttons.append((clear, .clear(action)))
            }
            buttons.append((field, .record(action)))
        }
    }
}

extension Settings.Keys {
    var isTaken: Bool {
        if case .taken = self { true } else { false }
    }
}
