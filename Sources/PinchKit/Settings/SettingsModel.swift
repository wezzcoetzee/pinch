import Carbon.HIToolbox
import Foundation

// What the Settings window shows and how recording a shortcut works. Nothing here
// draws or touches a window, so tests drive it directly; `SettingsLayout` places
// it and `SettingsWindow` shows it.

/// Pinch's Settings window: every global shortcut, recorded by pressing it, plus
/// Screen Recording and Launch at Login. Shortcuts are still kept in config.toml;
/// the window writes it, so the file and the window never disagree.
public enum Settings {
    /// The actions given a row. The rest (Set Up, Settings, Quit) are rarely
    /// bound; config.toml still takes a shortcut for them.
    static let actions: [Action] = [.capture, .captureScreen, .pinClipboard, .restorePin, .togglePins, .closeAllPins]

    /// One action's shortcut as the app has it now.
    public enum Keys: Equatable, Sendable {
        case off
        case on(Shortcut)
        /// Another app holds it.
        case taken(Shortcut)

        var shortcut: Shortcut? {
            switch self {
            case .off: nil
            case .on(let shortcut), .taken(let shortcut): shortcut
            }
        }
    }

    /// What the app currently knows, shown by the window.
    public struct Status: Equatable, Sendable {
        public var shortcuts: [Action: Keys]
        public var screenRecording: Bool
        /// Nil where it can't be set: a bare binary has no bundle to register.
        public var launchAtLogin: Bool?
        /// The app's version, when it runs from its bundle.
        public var version: String?
        /// What is wrong with config.toml, when Pinch ignored it.
        public var configProblem: String?

        public init(
            shortcuts: [Action: Keys], screenRecording: Bool, launchAtLogin: Bool?,
            version: String? = nil, configProblem: String? = nil
        ) {
            self.shortcuts = shortcuts
            self.screenRecording = screenRecording
            self.launchAtLogin = launchAtLogin
            self.version = version
            self.configProblem = configProblem
        }

        func keys(_ action: Action) -> Keys { shortcuts[action] ?? .off }

        /// The rows as setup describes them, to reuse its wording for clashes.
        var shortcutRows: [Onboarding.ShortcutRow] {
            Settings.actions.compactMap { action in
                switch keys(action) {
                case .off: nil
                case .on(let s): Onboarding.ShortcutRow(label: action.label, keys: s.display, ok: true)
                case .taken(let s): Onboarding.ShortcutRow(label: action.label, keys: s.display, ok: false)
                }
            }
        }
    }

    /// Something the window asks the app to do.
    public enum Choice: Equatable, Sendable {
        /// Give `Action` this shortcut, or none.
        case set(Action, Shortcut?)
        /// Recording began, so Pinch should let go of its shortcuts until it ends;
        /// it ends with `set` or `stoppedRecording`.
        case startedRecording
        case stoppedRecording
        case useAlternatives
        case openScreenRecording
        case toggleLaunchAtLogin
        case runSetup
        case openConfig
        case restoreDefaults
        /// The window regained focus, so the status may be stale.
        case refresh
        case close
    }

    /// What a click can land on.
    enum Target: Equatable {
        case record(Action)
        case clear(Action)
        case choice(Choice)
    }
}

// MARK: - Status from the app

extension Settings {
    /// Each action's shortcut, from what `HotKeys` registered and couldn't.
    public static func status(
        registered: [Binding], taken: [Binding], screenRecording: Bool, launchAtLogin: Bool?,
        version: String?, configProblem: String?
    ) -> Status {
        var shortcuts: [Action: Keys] = [:]
        for binding in registered { shortcuts[binding.action] = .on(binding.shortcut) }
        for binding in taken { shortcuts[binding.action] = .taken(binding.shortcut) }
        return Status(
            shortcuts: shortcuts, screenRecording: screenRecording, launchAtLogin: launchAtLogin,
            version: version, configProblem: configProblem)
    }
}

// MARK: - Writing shortcuts

extension Settings {
    /// The config writes that give `action` the shortcut `shortcut`. A shortcut
    /// belongs to one action, so another action that had it is turned off.
    static func changes(
        setting action: Action, to shortcut: Shortcut?, current: [Binding]
    ) -> [(id: String, shortcut: Shortcut?)] {
        let others = shortcut.map { s in current.filter { $0.shortcut == s && $0.action != action } } ?? []
        return [(action.rawValue, shortcut)] + others.map { ($0.action.rawValue, nil) }
    }

    /// The config writes that put every shortcut back to its default.
    static var defaults: [(id: String, shortcut: Shortcut?)] {
        Action.allCases.map { action in
            (action.rawValue, action.defaultShortcut.flatMap { try? Shortcut(parsing: $0) })
        }
    }
}

// MARK: - Recording

extension Settings {
    /// What a key pressed while recording means.
    enum Recorded: Equatable {
        case shortcut(Shortcut)
        /// Delete: no shortcut.
        case clear
        /// Esc: keep the old one.
        case cancel
        /// Not a shortcut Pinch takes, and why, in a few words.
        case rejected(String)
    }

    /// Reads a key press while recording. A global shortcut needs ⌃, ⌥ or ⌘ so it
    /// doesn't swallow typing; F1-F20 are the exception, as nothing types them.
    static func recorded(keyCode: UInt32, modifiers: Shortcut.Modifiers) -> Recorded {
        if modifiers.isEmpty {
            switch Int(keyCode) {
            case kVK_Escape: return .cancel
            case kVK_Delete, kVK_ForwardDelete: return .clear
            default: break
            }
        }
        guard let key = Shortcut.Key(code: keyCode) else { return .rejected("Can't use that key") }
        let isFunctionKey = key.name.count > 1 && key.name.hasPrefix("F") && Int(key.name.dropFirst()) != nil
        guard isFunctionKey || !modifiers.isDisjoint(with: [.control, .option, .command]) else {
            return .rejected("Add ⌃, ⌥ or ⌘")
        }
        return .shortcut(Shortcut(modifiers: modifiers, key: key))
    }

    /// The window's state: the status, and the shortcut being recorded, if any.
    /// Every change of state that the app needs to hear about comes back as choices.
    struct Session {
        var status: Status
        /// The action whose shortcut is being recorded.
        private(set) var recording: Action?
        /// The modifiers held down while recording, shown as they are pressed.
        var held: Shortcut.Modifiers = []
        /// Why the last key pressed while recording wasn't taken.
        private(set) var rejected: String?

        init(status: Status) {
            self.status = status
        }

        /// Does what a click asks. Clicking a shortcut starts recording it;
        /// anything else first stops a recording under way.
        mutating func activate(_ target: Target) -> [Choice] {
            switch target {
            case .record(let action):
                guard recording != action else { return [] }
                let started = recording == nil
                (recording, held, rejected) = (action, [], nil)
                return started ? [.startedRecording] : []
            case .clear(let action):
                recording = nil
                return [.set(action, nil)]
            case .choice(let choice):
                return stop() + [choice]
            }
        }

        /// Stops recording, if it was.
        mutating func stop() -> [Choice] {
            guard recording != nil else { return [] }
            recording = nil
            return [.stoppedRecording]
        }

        /// A key pressed while recording.
        mutating func press(_ recorded: Recorded) -> [Choice] {
            guard let action = recording else { return [] }
            switch recorded {
            case .shortcut(let shortcut):
                recording = nil
                return [.set(action, shortcut)]
            case .clear:
                recording = nil
                return [.set(action, nil)]
            case .cancel:
                return stop()
            case .rejected(let reason):
                (rejected, held) = (reason, [])
                return []
            }
        }
    }
}
