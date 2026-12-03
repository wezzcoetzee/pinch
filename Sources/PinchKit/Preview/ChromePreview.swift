import AppKit
import CoreGraphics

// Renders the small surfaces without opening a window: the HUD's messages, each step of the
// setup and Settings windows, the menu bar icon and the app icon. Like `OverlayPreview` and `PinPreview`,
// everything goes through the layer trees and drawing code the app itself uses, so what is
// rendered cannot drift from what is shown.

@MainActor
enum ChromePreview {
    /// A plain RGBA bitmap, y up, so images draw the way up they are. (`PixelContext` is flipped,
    /// for the app's pixel drawing.)
    static func bitmap(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    // MARK: HUD

    /// One message of the HUD, as the app words it where it can (`Notice`, `Exporter`,
    /// `PinDesk` and `ClipboardContent` supply the text), so the pictures follow the app.
    struct HUDState {
        let name: String
        let caption: String
        let notice: Notice
    }

    static let hudStates: [HUDState] = [
        HUDState(name: "copied", caption: "A copy: the capture's size", notice: .success("Copied 710 × 210")),
        HUDState(name: "pinned", caption: "The first pin explains how to zoom", notice: .success(Notice.firstPin)),
        HUDState(
            name: "text", caption: "Recognised text copied: its first words and the line count",
            notice: .success(Exporter.textSummary("Meeting moved to Thursday, 3pm\nRoom 4B · bring the printed mocks"))),
        HUDState(
            name: "colour", caption: "A colour copied: a swatch of it",
            notice: .swatch("Copied #0A84FF", color: 0x0A84FF)),
        HUDState(name: "plain", caption: "A plain readout, no mark", notice: .plain("Pin closed · ⌃3 brings it back")),
        HUDState(name: "busy", caption: "Work in progress", notice: .busy("Saving…")),
        HUDState(name: "reading", caption: "Reading text with on-device recognition", notice: .reading),
        HUDState(name: "problem", caption: "A problem: orange mark", notice: ClipboardContent.unsupported),
        HUDState(name: "no-text", caption: "Nothing to read in the selection", notice: .problem(Notice.noTextFound)),
        HUDState(name: "chip", caption: "A pin's readout chip", notice: .chip("150% · 0 resets")),
    ]

    /// Width and height, in points, of the strip of desktop a message is shown on.
    static let hudStrip = CGSize(width: 560, height: 120)

    /// `notice` over the bottom of `desktop`, where the app puts it: centred, above the Dock.
    static func hud(_ notice: Notice, on desktop: Desktop) throws -> CGImage {
        let scale = desktop.scale
        let strip = CGRect(
            x: (desktop.size.width - hudStrip.width) / 2,
            y: desktop.size.height - Desktop.dock - hudStrip.height,
            width: hudStrip.width, height: hudStrip.height + Desktop.dock)
        guard let background = OverlayPreview.crop(desktop.image, to: strip, scale: scale) else {
            throw Snapshot.Failure(reason: "no desktop under the message")
        }
        let card = try Snapshot.image(of: HUDCard.layer(for: notice, scale: scale), scale: scale)
        let (w, h) = (background.width, background.height)
        guard let context = bitmap(width: w, height: h) else { throw Snapshot.Failure(reason: "no bitmap") }
        context.draw(background, in: CGRect(x: 0, y: 0, width: w, height: h))
        // The card sits its margin above the visible bottom, which is the Dock's height up.
        context.draw(card, in: CGRect(
            x: ((CGFloat(w) - CGFloat(card.width)) / 2).rounded(),
            y: ((Desktop.dock + Theme.hudBottomMargin) * scale).rounded(),
            width: CGFloat(card.width), height: CGFloat(card.height)))
        guard let image = context.makeImage() else { throw Snapshot.Failure(reason: "no image") }
        return image
    }

    // MARK: Setup

    /// One step of the setup window with the status that makes it interesting.
    struct SetupState {
        let name: String
        let caption: String
        let step: Onboarding.Step
        let status: Onboarding.Status
    }

    /// What the app would report: the permission, four shortcuts (the capture ones held by
    /// another app when `free` is false) and whether a capture has been made.
    static func setupStatus(screenRecording: Bool, free: Bool = true, captured: Bool = false) -> Onboarding.Status {
        Onboarding.Status(
            screenRecording: screenRecording,
            shortcuts: [
                .init(label: "Capture", keys: "⌃1", ok: free),
                .init(label: "Capture Screen", keys: "⌃⇧1", ok: true),
                .init(label: "Pin Clipboard", keys: "⌃2", ok: free),
                .init(label: "Restore Last Pin", keys: "⌃3", ok: true),
            ],
            capture: free ? .init(keys: "⌃1", wholeScreen: false) : .init(keys: "⌃⇧1", wholeScreen: true),
            captured: captured)
    }

    static let setupStates: [SetupState] = [
        SetupState(
            name: "1-welcome", caption: "Step 1: welcome", step: .welcome, status: setupStatus(screenRecording: false)),
        SetupState(
            name: "2-screen-recording-off", caption: "Step 2: Screen Recording not granted yet",
            step: .screenRecording, status: setupStatus(screenRecording: false)),
        SetupState(
            name: "2-screen-recording-on", caption: "Step 2: Screen Recording granted",
            step: .screenRecording, status: setupStatus(screenRecording: true)),
        SetupState(
            name: "3-shortcuts-free", caption: "Step 3: every shortcut is free",
            step: .shortcuts, status: setupStatus(screenRecording: true)),
        SetupState(
            name: "3-shortcuts-taken", caption: "Step 3: another app holds two shortcuts",
            step: .shortcuts, status: setupStatus(screenRecording: true, free: false)),
        SetupState(
            name: "4-try-it", caption: "Step 4: try a first capture",
            step: .tryIt, status: setupStatus(screenRecording: true)),
        SetupState(
            name: "4-done", caption: "Step 4: after the first capture",
            step: .tryIt, status: setupStatus(screenRecording: true, captured: true)),
    ]

    /// The setup window for `state` at `scale` pixels per point, `Onboarding.width` x `Onboarding.height` points.
    static func setup(_ state: SetupState, scale: CGFloat) throws -> CGImage {
        let layout = Onboarding.Layout.make(state.step, Onboarding.Page.make(state.step, state.status), scale: scale, hover: nil)
        return try Snapshot.image(of: Onboarding.Layers.make(layout, scale: scale), scale: scale)
    }

    // MARK: Settings

    /// The Settings window in a state worth looking at.
    struct SettingsState {
        let name: String
        let caption: String
        let session: Settings.Session
    }

    /// What the app would report with the default shortcuts, ⌃2 held by another app
    /// when `clash` is set.
    static func settingsStatus(
        clash: Bool = false, screenRecording: Bool = true, launchAtLogin: Bool? = true, configProblem: String? = nil
    ) -> Settings.Status {
        var shortcuts: [Action: Settings.Keys] = [:]
        for action in Action.allCases {
            guard let text = action.defaultShortcut, let shortcut = try? Shortcut(parsing: text) else { continue }
            shortcuts[action] = clash && action == .pinClipboard ? .taken(shortcut) : .on(shortcut)
        }
        return Settings.Status(
            shortcuts: shortcuts, screenRecording: screenRecording, launchAtLogin: launchAtLogin,
            version: "0.2.0", configProblem: configProblem)
    }

    static var settingsStates: [SettingsState] {
        var recording = Settings.Session(status: settingsStatus())
        _ = recording.activate(.record(.restorePin))
        recording.held = [.control, .shift]
        return [
            SettingsState(name: "1-defaults", caption: "The default shortcuts", session: .init(status: settingsStatus())),
            SettingsState(name: "2-recording", caption: "Recording a shortcut, ⌃⇧ held", session: recording),
            SettingsState(
                name: "3-clash", caption: "Another app holds ⌃2", session: .init(status: settingsStatus(clash: true))),
            SettingsState(
                name: "4-needs-attention", caption: "No Screen Recording, a config mistake, run outside the bundle",
                session: .init(status: settingsStatus(
                    screenRecording: false, launchAtLogin: nil, configProblem: "config.toml has a mistake on line 4"))),
        ]
    }

    /// The Settings window for `state` at `scale` pixels per point, as tall as its content.
    static func settings(_ state: SettingsState, scale: CGFloat) throws -> CGImage {
        let layout = Settings.Layout.make(state.session, scale: scale, hover: nil)
        return try Snapshot.image(of: Onboarding.Layers.make(layout.shapes, size: layout.size, scale: scale), scale: scale)
    }

    // MARK: Icons

    /// The menu bar icon at `zoom` times its size, tinted as the menu bar tints a template
    /// image (black on a light bar, white on a dark one), on a strip of that bar.
    static func menuBarIcon(dark: Bool, scale: CGFloat, zoom: CGFloat = 4) throws -> CGImage {
        let side = Int((MenuBarIcon.size * scale * zoom).rounded())
        let pad = side / 4
        guard let mark = bitmap(width: side, height: side),
              let strip = bitmap(width: side * 3, height: side + 2 * pad)
        else { throw Snapshot.Failure(reason: "no bitmap for the icon") }
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: mark, flipped: false)
        MenuBarIcon.image().draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.current = previous
        if dark {
            // Keep the mark's coverage, swap its colour.
            mark.setBlendMode(.sourceIn)
            mark.setFillColor(Theme.white)
            mark.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
        guard let tinted = mark.makeImage() else { throw Snapshot.Failure(reason: "no icon image") }
        strip.setFillColor(dark ? Theme.rgb(40, 40, 44) : Theme.rgb(236, 236, 238))
        strip.fill(CGRect(x: 0, y: 0, width: side * 3, height: side + 2 * pad))
        strip.draw(tinted, in: CGRect(x: side, y: pad, width: side, height: side))
        guard let image = strip.makeImage() else { throw Snapshot.Failure(reason: "no icon image") }
        return image
    }

    /// The app icon `pixels` square, on a flat tile of the theme's window colour so its shape reads.
    static func appIcon(dark: Bool, pixels: Int = 512) throws -> CGImage {
        guard let context = bitmap(width: pixels, height: pixels) else {
            throw Snapshot.Failure(reason: "no bitmap for the icon")
        }
        context.setFillColor(dark ? Theme.rgb(30, 30, 32) : Theme.rgb(236, 236, 238))
        context.fill(CGRect(x: 0, y: 0, width: pixels, height: pixels))
        AppIcon.draw(in: context, size: CGFloat(pixels))
        guard let image = context.makeImage() else { throw Snapshot.Failure(reason: "no icon image") }
        return image
    }
}
