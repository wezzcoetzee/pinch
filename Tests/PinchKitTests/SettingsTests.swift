import Carbon.HIToolbox
import Foundation
import Testing
@testable import PinchKit

@MainActor
@Suite struct SettingsTests {
    private func shortcut(_ text: String) throws -> Shortcut { try Shortcut(parsing: text) }

    // MARK: Recording

    @Test func aRecordedKeyNeedsControlOptionOrCommandUnlessItIsAFunctionKey() throws {
        func record(_ code: Int, _ modifiers: Shortcut.Modifiers) -> Settings.Recorded {
            Settings.recorded(keyCode: UInt32(code), modifiers: modifiers)
        }
        #expect(record(kVK_ANSI_1, [.control, .shift]) == .shortcut(try shortcut("ctrl+shift+1")))
        #expect(record(kVK_F5, []) == .shortcut(try shortcut("F5")))
        // Shift alone would take a capital letter away from typing.
        #expect(record(kVK_ANSI_A, [.shift]) == .rejected("Add ⌃, ⌥ or ⌘"))
        #expect(record(kVK_ANSI_A, []) == .rejected("Add ⌃, ⌥ or ⌘"))
        #expect(record(kVK_Escape, []) == .cancel)
        #expect(record(kVK_Delete, []) == .clear)
        // With a modifier, Esc and Delete are shortcuts like any other.
        #expect(record(kVK_Escape, [.control]) == .shortcut(try shortcut("ctrl+Escape")))
        // A key the config file has no name for.
        #expect(record(kVK_CapsLock, [.control]) == .rejected("Can't use that key"))
    }

    @Test func recordingStartsAndStopsOnceAndEndsWithTheNewShortcut() throws {
        var session = Settings.Session(status: ChromePreview.settingsStatus())
        #expect(session.activate(.record(.capture)) == [.startedRecording])
        // Moving to another row keeps recording without telling the app again.
        #expect(session.activate(.record(.pinClipboard)) == [])
        #expect(session.press(.rejected("Add ⌃, ⌥ or ⌘")) == [])
        #expect(session.recording == .pinClipboard && session.rejected != nil)
        let cmdP = try shortcut("cmd+P")
        #expect(session.press(.shortcut(cmdP)) == [.set(.pinClipboard, cmdP)])
        #expect(session.recording == nil)

        _ = session.activate(.record(.capture))
        #expect(session.press(.cancel) == [.stoppedRecording])
        _ = session.activate(.record(.capture))
        // Any other button stops the recording before it acts.
        #expect(session.activate(.choice(.restoreDefaults)) == [.stoppedRecording, .restoreDefaults])
        #expect(session.stop() == [])
    }

    // MARK: Writing

    @Test func aShortcutTakenFromAnotherActionTurnsThatOneOff() throws {
        let current = [
            Binding(action: .capture, shortcut: try shortcut("ctrl+1")),
            Binding(action: .pinClipboard, shortcut: try shortcut("ctrl+2")),
        ]
        let moved = Settings.changes(setting: .restorePin, to: try shortcut("ctrl+2"), current: current)
        #expect(moved.map(\.id) == ["restore-pin", "pin-clipboard"])
        #expect(moved[1].shortcut == nil)
        #expect(Settings.changes(setting: .capture, to: try shortcut("ctrl+1"), current: current).count == 1)
        #expect(Settings.changes(setting: .capture, to: nil, current: current).count == 1)
    }

    @Test func restoringDefaultsWritesEveryActionsDefault() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pinch-settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config.toml")
        try Config.setShortcuts([("capture", try shortcut("cmd+P")), ("close-pins", try shortcut("ctrl+4"))], at: file)
        try Config.setShortcuts(Settings.defaults, at: file)
        let (wanted, problems) = Binding.wanted(from: Config.load(from: file).config)
        #expect(problems.isEmpty)
        #expect(wanted.map(\.action) == [.capture, .captureScreen, .pinClipboard, .restorePin])
        #expect(wanted.first?.shortcut == (try shortcut("ctrl+1")))
    }

    // MARK: Layout

    @Test func clearSitsOverItsFieldAndWinsTheClick() throws {
        let layout = Settings.Layout.make(.init(status: ChromePreview.settingsStatus()), scale: 2, hover: nil)
        let clear = try #require(layout.buttons.first { $0.target == .clear(.capture) }?.frame)
        let field = try #require(layout.buttons.first { $0.target == .record(.capture) }?.frame)
        #expect(field.contains(Px(clear.x + 2, clear.y + 2)))
        #expect(Onboarding.buttonAt(layout.buttons, Px(clear.x + 2, clear.y + 2)) == .clear(.capture))
        #expect(Onboarding.buttonAt(layout.buttons, Px(field.x + 2, field.y + 2)) == .record(.capture))
        // A shortcut that's off has nothing to clear.
        #expect(!layout.buttons.contains { $0.target == .clear(.togglePins) })
    }

    @Test func theWindowGrowsToFitWhatItHasToSayAndKeepsClearOfTheFooter() {
        let plain = ChromePreview.settingsStates[0].session
        for scale in [CGFloat(1), 2] {
            var heights: [CGFloat] = []
            for state in ChromePreview.settingsStates {
                let layout = Settings.Layout.make(state.session, scale: scale, hover: nil)
                let room = Int((layout.size.height - Onboarding.footer) * scale)
                #expect(layout.contentBottom + Int(16 * scale) <= room, "\(state.name) at \(scale)x")
                #expect(layout.size.width == Settings.width)
                heights.append(layout.size.height)
            }
            let base = Settings.Layout.make(plain, scale: scale, hover: nil).size.height
            #expect(heights.dropFirst(2).allSatisfy { $0 > base }, "callouts add height")
        }
    }

    @Test func everyStateRendersAtItsSize() throws {
        for state in ChromePreview.settingsStates {
            let layout = Settings.Layout.make(state.session, scale: 2, hover: nil)
            let image = try ChromePreview.settings(state, scale: 2)
            #expect(image.width == Int(layout.size.width * 2) && image.height == Int(layout.size.height * 2))
            try Snapshot.writePNG(image, to: OnboardingTests.previews.appendingPathComponent("settings-\(state.name).png"))
        }
    }
}
