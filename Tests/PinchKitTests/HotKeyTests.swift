import Foundation
import Carbon.HIToolbox
import Testing
@testable import PinchKit

/// Stands in for the system: like an exclusive Carbon registration, a shortcut
/// that is already registered cannot be registered again.
@MainActor
private final class FakeBackend: HotKeyBackend {
    var onPress: (@MainActor (UInt32) -> Void)?
    var held: Set<Shortcut> = []
    var heldElsewhere: Set<Shortcut> = []
    var canStart = true

    func start() -> Bool { canStart }

    func register(_ shortcut: Shortcut, id: UInt32) -> Bool {
        guard !held.contains(shortcut), !heldElsewhere.contains(shortcut) else { return false }
        held.insert(shortcut)
        return true
    }

    func unregisterAll() { held = [] }
}

@Suite struct HotKeyTests {
    private func shortcut(_ text: String) throws -> Shortcut { try Shortcut(parsing: text) }

    @Test func sharesOnlyKeysThatSwitchedOffMacOSShortcutsHold() throws {
        let ctrl = UInt32(controlKey)
        let ctrl1 = try shortcut("ctrl+1")
        let desktop1 = SystemShortcut(code: UInt32(kVK_ANSI_1), modifiers: ctrl, enabled: false)
        // macOS adds bits beyond the four modifiers to some entries.
        let desktop1WithExtraBits = SystemShortcut(code: desktop1.code, modifiers: ctrl | 0x80_0000, enabled: false)

        #expect(SystemShortcut.onlyDormant(holding: ctrl1, in: [desktop1]))
        #expect(SystemShortcut.onlyDormant(holding: ctrl1, in: [desktop1WithExtraBits]))
        #expect(!SystemShortcut.onlyDormant(holding: ctrl1, in: []))
        #expect(!SystemShortcut.onlyDormant(holding: ctrl1, in: [SystemShortcut(code: desktop1.code, modifiers: ctrl, enabled: true)]))
        #expect(!SystemShortcut.onlyDormant(holding: try shortcut("ctrl+shift+1"), in: [desktop1]))
    }

    @Test func parsesTheDocumentedSpellings() throws {
        let ctrlShift1 = try shortcut("ctrl+shift+1")
        #expect(ctrlShift1.modifiers == [.control, .shift])
        #expect(ctrlShift1.key.code == UInt32(kVK_ANSI_1))
        #expect(try shortcut("SHIFT + Control + Digit1") == ctrlShift1)
        #expect(try shortcut("option+KeyP") == shortcut("alt+p"))
        #expect(try shortcut("command+Backquote") == shortcut("cmd+`"))
        #expect(try shortcut("super+minus").key.code == UInt32(kVK_ANSI_Minus))
        #expect(try shortcut("ctrl+F12").key.code == UInt32(kVK_F12))
        #expect(try shortcut("ctrl+space").key.code == UInt32(kVK_Space))
        #expect(try shortcut("f5").modifiers.isEmpty)
    }

    @Test func rejectsMalformedShortcuts() {
        func mistake(_ text: String) -> Shortcut.Mistake? {
            do {
                _ = try Shortcut(parsing: text)
                return nil
            } catch {
                return error
            }
        }
        #expect(mistake("ctrl+") == .emptyToken)
        #expect(mistake("ctrl++1") == .emptyToken)
        #expect(mistake("ctrl+shift") == .noKey)
        #expect(mistake("shift") == .unknownKey("shift"), "a lone modifier is not a key")
        #expect(mistake("ctrl+a+b") == .extraKey("b"))
        #expect(mistake("ctrl+banana") == .unknownKey("banana"))
        #expect(mistake("") == .emptyToken)
    }

    @Test func carbonModifiersMatchTheirBits() throws {
        #expect(try shortcut("ctrl+alt+shift+cmd+a").modifiers.carbon == UInt32(controlKey | optionKey | shiftKey | cmdKey))
    }

    @Test func displayReadsLikeMacOSMenusAndTextRoundTrips() throws {
        #expect(try shortcut("shift+ctrl+1").display == "⌃⇧1")
        #expect(try shortcut("cmd+alt+KeyP").display == "⌥⌘P")
        #expect(try shortcut("ctrl+Backquote").display == "⌃Backquote")
        for text in ["shift+ctrl+1", "cmd+alt+KeyP", "ctrl+Backquote", "f5", "alt+NumpadPlus"] {
            let parsed = try shortcut(text)
            #expect(try shortcut(parsed.text) == parsed)
        }
        #expect(try shortcut("shift+ctrl+1").text == "ctrl+shift+1")
    }

    @MainActor
    @Test func swappingTwoShortcutsDoesNotCollide() throws {
        let backend = FakeBackend()
        let hotKeys = HotKeys(backend: backend, onPress: { _ in })
        let one = try shortcut("ctrl+1"), two = try shortcut("ctrl+2")

        hotKeys.register([Binding(action: .capture, shortcut: one), Binding(action: .pinClipboard, shortcut: two)])
        hotKeys.register([Binding(action: .capture, shortcut: two), Binding(action: .pinClipboard, shortcut: one)])

        #expect(hotKeys.taken.isEmpty)
        #expect(hotKeys.registered.map(\.shortcut) == [two, one])
    }

    @MainActor
    @Test func aBackendThatCannotStartMakesShortcutsUnavailableNotRegistered() throws {
        let backend = FakeBackend()
        backend.canStart = false
        let hotKeys = HotKeys(backend: backend, onPress: { _ in })
        hotKeys.register([Binding(action: .capture, shortcut: try shortcut("ctrl+1"))])
        #expect(hotKeys.unavailable)
        #expect(hotKeys.registered.isEmpty && hotKeys.taken.isEmpty)
    }

    @MainActor
    @Test func shortcutsHeldElsewhereAreReportedAndPressesReachTheCallback() throws {
        let backend = FakeBackend()
        var pressed: [Action] = []
        let hotKeys = HotKeys(backend: backend, onPress: { pressed.append($0) })
        let one = try shortcut("ctrl+1"), two = try shortcut("ctrl+2")
        backend.heldElsewhere = [one]

        hotKeys.register([Binding(action: .capture, shortcut: one), Binding(action: .pinClipboard, shortcut: two)])
        #expect(hotKeys.taken.map(\.action) == [.capture])
        #expect(hotKeys.registered.map(\.action) == [.pinClipboard])

        backend.onPress?(1)  // ids follow the order the bindings were offered in
        backend.onPress?(0)  // the taken one never fires
        #expect(pressed == [.pinClipboard])

        hotKeys.register([Binding(action: .restorePin, shortcut: two)])
        backend.onPress?(0)
        #expect(pressed == [.pinClipboard, .restorePin], "ids are reassigned on each register")
    }

    @MainActor
    @Test func reloadLeadsWithTheFilesProblemThenTakenShortcuts() throws {
        let backend = FakeBackend()
        let hotKeys = HotKeys(backend: backend, onPress: { _ in })
        backend.heldElsewhere = [try shortcut("ctrl+2")]
        let missing = URL(fileURLWithPath: "/nonexistent/pinch/config.toml")

        #expect(hotKeys.reload(from: missing) == ["Pin Clipboard shortcut in use"])
        #expect(hotKeys.registered.map(\.action) == [.capture, .captureScreen, .restorePin])
    }
}
