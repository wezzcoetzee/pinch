import AppKit
import Testing
@testable import PinchKit

@MainActor
@Suite struct OnboardingTests {
    typealias Step = Onboarding.Step
    typealias Status = Onboarding.Status
    typealias Target = Onboarding.Target
    typealias Page = Onboarding.Page
    typealias ShortcutRow = Onboarding.ShortcutRow

    /// Where `swift test` writes the setup window in each step, for looking at.
    static let previews = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".build/preview")

    static func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pinch-onboarding-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func status(_ screenRecording: Bool, _ shortcutOK: Bool) -> Status {
        Status(
            screenRecording: screenRecording,
            shortcuts: [
                ShortcutRow(label: "Capture", keys: "⌃1", ok: shortcutOK),
                ShortcutRow(label: "Capture Screen", keys: "⌃⇧1", ok: true),
                ShortcutRow(label: "Pin Clipboard", keys: "⌃2", ok: shortcutOK),
                ShortcutRow(label: "Restore Last Pin", keys: "⌃3", ok: true),
            ],
            // As the app reports it: the first capture shortcut that works.
            capture: shortcutOK
                ? .init(keys: "⌃1", wholeScreen: false)
                : .init(keys: "⌃⇧1", wholeScreen: true),
            captured: false)
    }

    func defaultAction(_ step: Step, _ status: Status) throws -> Target {
        try #require(Page.make(step, status).defaultTarget)
    }

    // MARK: What each step offers

    @Test func eachStepDefaultsToFixingWhatIsMissing() throws {
        let missing = status(false, false)
        let ready = status(true, true)
        #expect(try defaultAction(.screenRecording, missing) == .choice(.openSettings))
        #expect(try defaultAction(.screenRecording, ready) == .next)
        #expect(try defaultAction(.shortcuts, missing) == .choice(.useAlternatives))
        #expect(try defaultAction(.shortcuts, ready) == .next)
        #expect(Page.make(.screenRecording, missing).buttons.contains { $0.target == .choice(.restart) })
    }

    @Test func theAlternativesButtonNamesTheKeysItSets() {
        let label = Onboarding.alternativesLabel
        let clashes = status(true, false).shortcuts
        #expect(label(clashes) == "Use ⌥1 and ⌥2")
        #expect(label(Array(clashes[..<1])) == "Use ⌥1")
        let many = clashes.map { ShortcutRow(label: $0.label, keys: $0.keys, ok: false) }
        #expect(label(many) == "Use ⌥ Instead")
    }

    @Test func onlyControlShortcutsCanSwitchToOption() throws {
        var taken = status(true, false)
        taken.shortcuts[0].keys = "⌘⇧4"
        taken.shortcuts[2].keys = "⌘⇧5"
        #expect(Onboarding.alternativesLabel(taken.shortcuts) == nil)
        #expect(try defaultAction(.shortcuts, taken) == .choice(.changeShortcuts))
        // A mix counts only the ⌃ key: ⌘⇧4 isn't rewritten.
        taken.shortcuts[2].keys = "⌃2"
        #expect(Onboarding.alternativesLabel(taken.shortcuts) == "Use ⌥2")
    }

    @Test func tryItNamesTheClashingKeys() {
        var shortcuts = status(true, false).shortcuts
        #expect(Onboarding.clashTitle(shortcuts) == "⌃1 and ⌃2 belong to another app")
        shortcuts[2].ok = true
        #expect(Onboarding.clashTitle(shortcuts) == "⌃1 belongs to another app")
        for i in shortcuts.indices { shortcuts[i].ok = false }
        #expect(Onboarding.clashTitle(shortcuts) == "Some shortcuts belong to another app")
    }

    @Test func theRestoreTipNamesTheWorkingKeyOrTheMenu() {
        var shortcuts = status(true, true).shortcuts
        #expect(Onboarding.tipRows(shortcuts)[0].keys == "P")
        #expect(Onboarding.tipRows(shortcuts)[2].keys == "⌃3")
        shortcuts[3].ok = false
        let restore = Onboarding.tipRows(shortcuts)[2]
        #expect(restore.keys == nil)
        #expect(restore.title.contains("menu bar"))
    }

    @Test func returnOnlyFinishesTryItAfterACapture() throws {
        var ready = status(true, true)
        #expect(Page.make(.tryIt, ready).defaultTarget == nil)
        ready.captured = true
        #expect(try defaultAction(.tryIt, ready) == .choice(.finish))
        // A clash makes Review Shortcuts the Return action until the first capture
        // works; after that Done is.
        var clash = status(true, false)
        #expect(try defaultAction(.tryIt, clash) == .step(.shortcuts))
        clash.captured = true
        #expect(try defaultAction(.tryIt, clash) == .choice(.finish))
    }

    @Test func tryItOffersAWayBackToFixShortcuts() {
        func goesBack(_ status: Status) -> Bool {
            Page.make(.tryIt, status).buttons.contains { $0.target == .step(.shortcuts) }
        }
        #expect(goesBack(status(true, false)))
        #expect(!goesBack(status(true, true)))
    }

    @Test func tryItSaysWhichKeysToPress() {
        #expect(Page.make(.tryIt, status(true, true)).body
            == "Press ⌃1, click a window or drag over anything, then press Return to copy it.")
        #expect(Page.make(.tryIt, status(true, false)).body
            == "Press ⌃⇧1 to capture the screen, then press Return to copy it.")
        var none = status(true, true)
        none.capture = nil
        #expect(Page.make(.tryIt, none).body.hasPrefix("Choose Capture from the menu bar icon"))
    }

    @Test func skipIsAlwaysPlain() {
        for status in [status(true, false), status(true, true)] {
            for step in Step.allCases {
                for button in Page.make(step, status).buttons where button.label == "Skip" {
                    #expect(button.style == .plain, "\(step)")
                }
            }
        }
    }

    // MARK: Keys

    @Test func arrowsStepThroughSetupAndCommandWCloses() {
        func press(_ step: Step, _ status: Status, _ key: Onboarding.Key, command: Bool = false) -> Target? {
            Onboarding.keyTarget(step, Page.make(step, status), key: key, command: command)
        }
        let ready = status(true, true)
        let clash = status(true, false)

        #expect(press(.welcome, ready, .left) == nil)
        #expect(press(.shortcuts, ready, .left) == .back)
        #expect(press(.welcome, ready, .right) == .next)
        // Skip is the way forward when shortcuts clash, and on Screen Recording
        // while it is off.
        #expect(press(.shortcuts, clash, .right) == .next)
        #expect(press(.screenRecording, status(false, true), .right) == .next)
        #expect(press(.tryIt, ready, .right) == nil)
        #expect(press(.tryIt, ready, .character("w"), command: true) == .choice(.close))
        #expect(press(.tryIt, ready, .character("w")) == nil)
        #expect(press(.tryIt, ready, .escape) == .choice(.close))
        #expect(press(.welcome, ready, .enter) == .next)
    }

    // MARK: Buttons

    @Test func aButtonActsOnlyOnReleaseOverTheButtonItWasPressedOn() {
        let buttons: [Onboarding.Placed] = [
            (IRect(0, 0, 40, 20), .back),
            (IRect(50, 0, 40, 20), .next),
        ]
        let (onBack, onNext, off) = (Px(10, 10), Px(60, 10), Px(200, 10))
        let armed = Onboarding.buttonAt(buttons, onBack)
        #expect(armed == .back)
        #expect(Onboarding.releasedOn(buttons, cursor: onBack, armed: armed) == .back)
        // Sliding off the button, onto another, or out of the window aborts.
        #expect(Onboarding.releasedOn(buttons, cursor: off, armed: armed) == nil)
        #expect(Onboarding.releasedOn(buttons, cursor: onNext, armed: armed) == nil)
        #expect(Onboarding.releasedOn(buttons, cursor: nil, armed: armed) == nil)
        // A press that missed every button arms nothing.
        #expect(Onboarding.releasedOn(buttons, cursor: onBack, armed: Onboarding.buttonAt(buttons, off)) == nil)
        // Only the held button lights up, and only while the pointer is on it.
        #expect(Onboarding.litCursor(buttons, cursor: onBack, armed: armed) == onBack)
        #expect(Onboarding.litCursor(buttons, cursor: onNext, armed: armed) == nil)
        #expect(Onboarding.litCursor(buttons, cursor: onNext, armed: nil) == onNext)
    }

    @Test func theLayoutPlacesTheFooterButtonsRightToLeft() throws {
        let page = Page.make(.screenRecording, status(false, true))
        let layout = Onboarding.Layout.make(.screenRecording, page, scale: 1, hover: nil)
        let targets = layout.buttons.map(\.target)
        #expect(targets == [.back, .choice(.openSettings), .choice(.restart), .next])
        let frames = layout.buttons.map(\.frame)
        #expect(frames[1].x > frames[2].x && frames[2].x > frames[3].x)
        // The default sits on the content margin.
        #expect(frames[1].right == Int(Onboarding.width - Onboarding.pad))
        #expect(Onboarding.buttonAt(layout.buttons, Px(frames[3].x + 2, frames[3].y + 2)) == .next)
    }

    // MARK: Fit

    @Test func everyStepFitsTheWindow() {
        var noRestore = status(true, true)
        noRestore.shortcuts[3].ok = false
        let limit = Int(Onboarding.height - Onboarding.footer)
        // At 1x the system font is set wider per pixel than at 2x, so a
        // Try It sentence can wrap there; it keeps clear of the footer but not the full gap.
        for (scale, gap) in [(CGFloat(2), Onboarding.minGap), (1, 0)] {
            for step in Step.allCases {
                for status in [status(false, false), status(true, false), status(true, true), noRestore] {
                    let layout = Onboarding.Layout.make(step, Page.make(step, status), scale: scale, hover: nil)
                    let room = Int(CGFloat(limit) * scale)
                    #expect(
                        layout.contentBottom + Int(gap * scale) <= room, "\(step) ends at \(layout.contentBottom) of \(room)")
                }
            }
        }
    }

    @Test func aLongShortcutListStaysAboveTheFooter() {
        var long = status(true, false)
        long.shortcuts = (0..<10).map { ShortcutRow(label: "Action \($0)", keys: "⌃\($0)", ok: false) }
        let page = Page.make(.shortcuts, long)
        #expect(page.rows.count < 10 && page.callout != nil)
        let layout = Onboarding.Layout.make(.shortcuts, page, scale: 2, hover: nil)
        #expect(layout.contentBottom + Int(Onboarding.minGap * 2) <= Int((Onboarding.height - Onboarding.footer) * 2))
    }

    @Test func navigatingAfterSetupIsDoneKeepsItDone() throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        Onboarding.finish(in: dir)
        var session = Onboarding.Session(step: .welcome, status: status(true, true), dir: dir)
        session.go(.screenRecording)
        #expect(Onboarding.resume(screenRecording: true, in: dir) == nil)
    }

    // MARK: Progress

    @Test func setupResumesWhereItStoppedAndReturnsIfPermissionIsLost() {
        #expect(Onboarding.resume(from: nil, screenRecording: false) == .welcome)
        #expect(Onboarding.resume(from: "shortcuts", screenRecording: true) == .shortcuts)
        #expect(Onboarding.resume(from: "done", screenRecording: true) == nil)
        #expect(Onboarding.resume(from: "done", screenRecording: false) == .screenRecording)
        #expect(Onboarding.resume(from: "garbage", screenRecording: true) == .welcome)
    }

    @Test func progressIsKeptOnDiskForTheNextLaunch() throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(Onboarding.resume(screenRecording: true, in: dir) == .welcome)

        var session = Onboarding.Session(step: .welcome, status: status(true, true), dir: dir)
        // Opening saves nothing; moving does, using the established file name and ids.
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("onboarding").path))
        #expect(session.activate(.next) == nil)
        #expect(session.step == .screenRecording)
        #expect(try String(contentsOf: dir.appendingPathComponent("onboarding"), encoding: .utf8) == "screen-recording")
        #expect(Onboarding.resume(screenRecording: true, in: dir) == .screenRecording)

        #expect(session.activate(.step(.tryIt)) == nil)
        #expect(session.activate(.next) == nil, "the last step has nowhere to go")
        #expect(session.step == .tryIt)
        #expect(session.activate(.back) == nil)
        #expect(session.step == .shortcuts)
        #expect(session.activate(.choice(.restart)) == .restart)
        #expect(session.step == .shortcuts)

        Onboarding.finish(in: dir)
        #expect(Onboarding.resume(screenRecording: true, in: dir) == nil)
        #expect(Onboarding.resume(screenRecording: false, in: dir) == .screenRecording)
    }

    @Test func aFirstCaptureIsRemembered() throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(!Onboarding.capturedBefore(in: dir))
        Onboarding.recordCapture(in: dir)
        Onboarding.recordCapture(in: dir)
        #expect(Onboarding.capturedBefore(in: dir))
        #expect(try String(contentsOf: dir.appendingPathComponent("captured"), encoding: .utf8) == "yes")
    }

    // MARK: The app's side

    func binding(_ action: Action, _ text: String) throws -> Binding {
        Binding(action: action, shortcut: try Shortcut(parsing: text))
    }

    @Test func theStatusListsEveryShortcutInMenuOrderAndTheFirstWorkingCapture() throws {
        let registered = [try binding(.restorePin, "ctrl+3"), try binding(.captureScreen, "ctrl+shift+1")]
        let taken = [try binding(.pinClipboard, "ctrl+2"), try binding(.capture, "ctrl+1")]
        let status = Onboarding.status(registered: registered, taken: taken, screenRecording: true, captured: false)
        #expect(status.shortcuts == [
            ShortcutRow(label: "Capture", keys: "⌃1", ok: false),
            ShortcutRow(label: "Capture Screen", keys: "⌃⇧1", ok: true),
            ShortcutRow(label: "Pin Clipboard", keys: "⌃2", ok: false),
            ShortcutRow(label: "Restore Last Pin", keys: "⌃3", ok: true),
        ])
        #expect(status.capture == .init(keys: "⌃⇧1", wholeScreen: true))
        #expect(Onboarding.status(registered: [], taken: taken, screenRecording: false, captured: true).capture == nil)
    }

    @Test func takenControlShortcutsMoveToOptionInTheConfigFile() throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.toml")
        let taken = [try binding(.capture, "ctrl+1"), try binding(.pinClipboard, "ctrl+shift+2"), try binding(.restorePin, "cmd+shift+4")]
        #expect(Onboarding.useAlternatives(for: taken, at: url))

        let config = try Config.parse(String(contentsOf: url, encoding: .utf8))
        #expect(config.shortcuts["capture"] == "alt+1")
        #expect(config.shortcuts["pin-clipboard"] == "alt+shift+2")
        #expect(config.shortcuts["restore-pin"] != "cmd+shift+4", "a shortcut without ⌃ is left alone")
        #expect(Onboarding.alternative(to: taken[2].shortcut) == nil)

        // A file that can't be read is left alone.
        try "garbage".write(to: url, atomically: true, encoding: .utf8)
        #expect(!Onboarding.useAlternatives(for: taken, at: url))
        #expect(try String(contentsOf: url, encoding: .utf8) == "garbage")
    }

    @Test func theAlternativesNoticeSaysWhatIsStillTaken() throws {
        let one = [try binding(.capture, "alt+1")]
        let two = one + [try binding(.pinClipboard, "alt+2")]
        #expect(Onboarding.alternativesNotice(wroteAll: true, stillTaken: []) == nil)
        #expect(Onboarding.alternativesNotice(wroteAll: true, stillTaken: one) == .problem("⌥1 is in use too"))
        #expect(Onboarding.alternativesNotice(wroteAll: true, stillTaken: two) == .problem("⌥1, ⌥2 are in use too"))
        #expect(Onboarding.alternativesNotice(wroteAll: false, stillTaken: two) == .problem("Couldn't write config.toml"))
    }

    // MARK: Drawing

    /// Every step, as images in `.build/preview/setup-*.png`, so the layout can be
    /// checked without opening a window.
    @Test func everyStepRendersToAPicture() throws {
        let scale: CGFloat = 2
        var captured = status(true, true)
        captured.captured = true
        var noRestore = status(true, true)
        noRestore.shortcuts[3].ok = false
        let cases: [(name: String, step: Step, status: Status)] = [
            ("1-welcome", .welcome, status(false, false)),
            ("2-screen-recording", .screenRecording, status(false, false)),
            ("2-screen-recording-on", .screenRecording, status(true, false)),
            ("3-shortcuts-clash", .shortcuts, status(true, false)),
            ("3-shortcuts-ok", .shortcuts, status(true, true)),
            ("4-try-it", .tryIt, status(true, true)),
            // A clash leaves only the whole-screen shortcut working.
            ("4-try-it-clash", .tryIt, status(true, false)),
            ("4-try-it-captured", .tryIt, captured),
            ("4-try-it-no-restore", .tryIt, noRestore),
        ]
        for (name, step, status) in cases {
            let layout = Onboarding.Layout.make(step, Page.make(step, status), scale: scale, hover: nil)
            let layer = Onboarding.Layers.make(layout, scale: scale)
            let image = try Snapshot.image(of: layer, scale: scale)
            #expect(image.width == Int(Onboarding.width * scale) && image.height == Int(Onboarding.height * scale))
            try Snapshot.writePNG(image, to: Self.previews.appendingPathComponent("setup-\(name).png"))
        }
    }
}
