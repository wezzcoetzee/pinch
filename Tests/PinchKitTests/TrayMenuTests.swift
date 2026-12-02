import AppKit
import Testing
@testable import PinchKit

@MainActor
@Suite struct TrayMenuTests {
    private func binding(_ action: Action, _ text: String) throws -> Binding {
        Binding(action: action, shortcut: try Shortcut(parsing: text))
    }

    private func tray(_ state: TrayState) -> TrayMenu {
        let tray = TrayMenu(state: { state }, onAction: { _ in }, onToggleLogin: {})
        tray.rebuild()
        return tray
    }

    @Test func menuFollowsTrayOrderWithLoginAboveQuit() {
        let titles = tray(TrayState()).menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
        #expect(titles == [
            "Capture", "Capture Screen", "Pin Clipboard", "Restore Last Pin",
            "-", "Hide Pins", "Close All Pins",
            "-", "Set Up Pinch…", "Edit Shortcuts…", "Reload Shortcuts", "Launch at Login",
            "-", "Quit Pinch",
        ])
    }

    @Test func entriesWithNothingToActOnAreGreyedOut() {
        func enabled(_ state: TrayState) -> [Bool] {
            let items = tray(state).menu.items.filter { !$0.isSeparatorItem }
            return [3, 4, 5].map { items[$0].isEnabled }
        }
        #expect(enabled(TrayState()) == [false, false, false])
        #expect(enabled(TrayState(pinCount: 2, canRestore: true)) == [true, true, true])
    }

    @Test func wordingNotesHiddenPinsOpenPinsAndTakenShortcuts() throws {
        let state = TrayState(pinCount: 1, pinsHidden: true, taken: [try binding(.capture, "ctrl+1")])
        #expect(TrayMenu.title(for: .togglePins, in: state) == "Show Pins")
        #expect(TrayMenu.title(for: .quit, in: state) == "Quit Pinch (closes 1 pin)")
        #expect(TrayMenu.title(for: .quit, in: TrayState(pinCount: 3)) == "Quit Pinch (closes 3 pins)")
        #expect(TrayMenu.title(for: .capture, in: state) == "Capture (shortcut in use)")
    }

    @Test func registeredShortcutsShowAsKeyEquivalents() throws {
        let state = TrayState(registered: [try binding(.capture, "ctrl+shift+1"), try binding(.restorePin, "F5")])
        let items = tray(state).menu.items
        #expect(items[0].keyEquivalent == "1")
        #expect(items[0].keyEquivalentModifierMask == [.control, .shift])
        #expect(items[1].keyEquivalent == "")
        #expect(items[3].keyEquivalent == String(UnicodeScalar(UInt32(NSF5FunctionKey))!))
    }
}
