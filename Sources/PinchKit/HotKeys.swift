import Carbon.HIToolbox
import Foundation

// MARK: - Shortcut

/// A global shortcut: modifiers plus one key, written like `ctrl+shift+1`.
public struct Shortcut: Hashable, Sendable {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let control = Modifiers(rawValue: 1)
        public static let option = Modifiers(rawValue: 2)
        public static let shift = Modifiers(rawValue: 4)
        public static let command = Modifiers(rawValue: 8)

        /// Menu order, matching how macOS shows them.
        fileprivate static let symbols: [(Modifiers, symbol: String, word: String)] = [
            (.control, "⌃", "ctrl"), (.option, "⌥", "alt"), (.shift, "⇧", "shift"), (.command, "⌘", "cmd"),
        ]

        /// The way macOS menus show them, e.g. `⌃⇧`.
        public var display: String {
            Self.symbols.filter { contains($0.0) }.map(\.symbol).joined()
        }

        var carbon: UInt32 {
            var flags = 0
            if contains(.control) { flags |= controlKey }
            if contains(.option) { flags |= optionKey }
            if contains(.shift) { flags |= shiftKey }
            if contains(.command) { flags |= cmdKey }
            return UInt32(flags)
        }
    }

    public struct Key: Hashable, Sendable {
        /// How the key reads in the config file and in menus: `P`, `7`, `Space`, `Backquote`.
        public let name: String
        /// Carbon virtual key code (`kVK_*`).
        public let code: UInt32
    }

    public enum Mistake: Error, Equatable, Sendable, CustomStringConvertible {
        case emptyToken, unknownKey(String), extraKey(String), noKey

        public var description: String {
            switch self {
            case .emptyToken: "empty part in shortcut"
            case .unknownKey(let key): "unknown key \(key)"
            case .extraKey(let key): "more than one key (at \(key))"
            case .noKey: "no key, only modifiers"
            }
        }
    }

    public let modifiers: Modifiers
    public let key: Key

    public init(modifiers: Modifiers, key: Key) {
        self.modifiers = modifiers
        self.key = key
    }

    /// Reads `ctrl+shift+1`: modifiers `ctrl`/`control`, `shift`, `alt`/`option`,
    /// `cmd`/`command`/`super`, then one key. Case does not matter. Keys are the
    /// ones the global-hotkey syntax allows: letters (`P`, `KeyP`),
    /// digits (`1`, `Digit1`), F1-F20, `Space`, `Backquote`/`` ` ``, `Minus`/`-`...
    public init(parsing text: String) throws(Mistake) {
        var modifiers: Modifiers = []
        var key: Key?
        let parts = text.split(separator: "+", omittingEmptySubsequences: false)
        for raw in parts {
            let token = raw.trimmingCharacters(in: .whitespaces)
            if token.isEmpty { throw .emptyToken }
            if parts.count > 1, let modifier = Self.modifierNames[token.uppercased()] {
                modifiers.insert(modifier)
                continue
            }
            if key != nil { throw .extraKey(token) }
            guard let found = Self.keys[token.uppercased()] else { throw .unknownKey(token) }
            key = found
        }
        guard let key else { throw .noKey }
        self.init(modifiers: modifiers, key: key)
    }

    /// The config file spelling, which `init(parsing:)` reads back.
    public var text: String {
        (Modifiers.symbols.filter { modifiers.contains($0.0) }.map(\.word) + [key.name]).joined(separator: "+")
    }

    /// The way macOS menus show it, e.g. `⌃⇧1`.
    public var display: String { modifiers.display + key.name }

    private static let modifierNames: [String: Modifiers] = [
        "CONTROL": .control, "CTRL": .control,
        "OPTION": .option, "ALT": .option,
        "SHIFT": .shift,
        "COMMAND": .command, "CMD": .command, "SUPER": .command,
        "COMMANDORCONTROL": .command, "COMMANDORCTRL": .command, "CMDORCTRL": .command, "CMDORCONTROL": .command,
    ]

    /// Upper-cased spelling to key, built from Carbon's ANSI layout codes.
    private static let keys: [String: Key] = {
        var table: [String: Key] = [:]
        func add(_ name: String, _ code: Int, _ aliases: String...) {
            let key = Key(name: name, code: UInt32(code))
            for spelling in [name] + aliases { table[spelling.uppercased()] = key }
        }
        let letters: [(String, Int)] = [
            ("A", kVK_ANSI_A), ("B", kVK_ANSI_B), ("C", kVK_ANSI_C), ("D", kVK_ANSI_D), ("E", kVK_ANSI_E),
            ("F", kVK_ANSI_F), ("G", kVK_ANSI_G), ("H", kVK_ANSI_H), ("I", kVK_ANSI_I), ("J", kVK_ANSI_J),
            ("K", kVK_ANSI_K), ("L", kVK_ANSI_L), ("M", kVK_ANSI_M), ("N", kVK_ANSI_N), ("O", kVK_ANSI_O),
            ("P", kVK_ANSI_P), ("Q", kVK_ANSI_Q), ("R", kVK_ANSI_R), ("S", kVK_ANSI_S), ("T", kVK_ANSI_T),
            ("U", kVK_ANSI_U), ("V", kVK_ANSI_V), ("W", kVK_ANSI_W), ("X", kVK_ANSI_X), ("Y", kVK_ANSI_Y),
            ("Z", kVK_ANSI_Z),
        ]
        for (letter, code) in letters { add(letter, code, "Key\(letter)") }

        let digits = [
            kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4,
            kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9,
        ]
        for (digit, code) in digits.enumerated() {
            add("\(digit)", code, "Digit\(digit)")
            let pad = [
                kVK_ANSI_Keypad0, kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4,
                kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9,
            ]
            add("Numpad\(digit)", pad[digit])
        }

        let functionKeys = [
            kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
        ]
        for (index, code) in functionKeys.enumerated() { add("F\(index + 1)", code) }

        add("Backquote", kVK_ANSI_Grave, "`")
        add("Backslash", kVK_ANSI_Backslash, "\\")
        add("BracketLeft", kVK_ANSI_LeftBracket, "[")
        add("BracketRight", kVK_ANSI_RightBracket, "]")
        add("Comma", kVK_ANSI_Comma, ",")
        add("Equal", kVK_ANSI_Equal, "=")
        add("Minus", kVK_ANSI_Minus, "-")
        add("Period", kVK_ANSI_Period, ".")
        add("Quote", kVK_ANSI_Quote, "'")
        add("Semicolon", kVK_ANSI_Semicolon, ";")
        add("Slash", kVK_ANSI_Slash, "/")

        add("Enter", kVK_Return)
        add("Escape", kVK_Escape, "Esc")
        add("Space", kVK_Space)
        add("Tab", kVK_Tab)
        add("Backspace", kVK_Delete)
        add("Delete", kVK_ForwardDelete, "Del")
        add("Insert", kVK_Help, "Ins")
        add("Home", kVK_Home)
        add("End", kVK_End)
        add("PageUp", kVK_PageUp)
        add("PageDown", kVK_PageDown)
        add("ArrowUp", kVK_UpArrow, "Up")
        add("ArrowDown", kVK_DownArrow, "Down")
        add("ArrowLeft", kVK_LeftArrow, "Left")
        add("ArrowRight", kVK_RightArrow, "Right")

        add("NumpadAdd", kVK_ANSI_KeypadPlus, "NumpadPlus")
        add("NumpadSubtract", kVK_ANSI_KeypadMinus)
        add("NumpadMultiply", kVK_ANSI_KeypadMultiply)
        add("NumpadDivide", kVK_ANSI_KeypadDivide)
        add("NumpadDecimal", kVK_ANSI_KeypadDecimal)
        add("NumpadEnter", kVK_ANSI_KeypadEnter)
        add("NumpadEqual", kVK_ANSI_KeypadEquals)
        return table
    }()
}

extension Shortcut.Key {
    /// The key at Carbon virtual key code `code` (an `NSEvent`'s `keyCode`), under
    /// its config-file name. Nil for keys a shortcut can't use.
    public init?(code: UInt32) {
        guard let key = Shortcut.byCode[code] else { return nil }
        self = key
    }
}

extension Shortcut {
    fileprivate static let byCode: [UInt32: Key] = Dictionary(keys.values.map { ($0.code, $0) }) { first, _ in first }
}

// MARK: - Binding

/// An action and the shortcut that runs it.
public struct Binding: Equatable, Sendable {
    public let action: Action
    public let shortcut: Shortcut

    public init(action: Action, shortcut: Shortcut) {
        self.action = action
        self.shortcut = shortcut
    }

    /// Each action's shortcut: the config's choice, else the default, in menu
    /// order. Unknown action ids and unreadable shortcuts are logged and skipped;
    /// `problems` says so in a few words, for the user.
    public static func wanted(from config: Config) -> (bindings: [Binding], problems: [String]) {
        var problems: [String] = []
        for id in config.shortcuts.keys.sorted() where Action(rawValue: id) == nil {
            logProblem("unknown action \"\(id)\"")
            problems.append("unknown action \(id)")
        }
        let bindings = Action.allCases.compactMap { action -> Binding? in
            guard let text = config.shortcuts[action.rawValue] ?? action.defaultShortcut,
                !text.trimmingCharacters(in: .whitespaces).isEmpty
            else { return nil }
            do {
                return Binding(action: action, shortcut: try Shortcut(parsing: text))
            } catch {
                logProblem("\(action.rawValue) = \"\(text)\": \(error)")
                problems.append("can't read the \(action.label) shortcut")
                return nil
            }
        }
        return (bindings, problems)
    }
}

// MARK: - Registration

/// What actually claims a shortcut from the system. Split out so the
/// register-all-again logic can be tested without touching real shortcuts.
@MainActor
protocol HotKeyBackend: AnyObject {
    /// Called with the `id` a shortcut was registered under when it is pressed.
    var onPress: (@MainActor (UInt32) -> Void)? { get set }
    /// False when another app already holds the shortcut.
    func register(_ shortcut: Shortcut, id: UInt32) -> Bool
    func unregisterAll()
    /// Gets ready to receive presses. False when the system won't deliver any.
    func start() -> Bool
}

extension HotKeyBackend {
    func start() -> Bool { true }
}

/// Global shortcuts, claimed exclusively so one held by another app is reported
/// as taken rather than shared. A key held only by a switched-off macOS shortcut
/// is shared instead (see `SystemShortcut`). Make one per app: it lives as long
/// as the process.
@MainActor
public final class HotKeys {
    /// Shortcuts that are live.
    public private(set) var registered: [Binding] = []
    /// Shortcuts another app already holds.
    public private(set) var taken: [Binding] = []
    /// True when the system can't deliver shortcuts at all; none are registered then.
    public private(set) var unavailable = false

    private let backend: any HotKeyBackend
    private var actions: [UInt32: Action] = [:]

    /// `onPress` runs on the main actor each time a registered shortcut is pressed.
    public convenience init(onPress: @escaping @MainActor (Action) -> Void) {
        self.init(backend: CarbonBackend(), onPress: onPress)
    }

    init(backend: any HotKeyBackend, onPress: @escaping @MainActor (Action) -> Void) {
        self.backend = backend
        backend.onPress = { [weak self] id in
            if let action = self?.actions[id] { onPress(action) }
        }
    }

    /// Replaces every shortcut with `wanted`, then sorts them into `registered`
    /// and `taken`.
    public func register(_ wanted: [Binding]) {
        // Unregister everything first so swapping two shortcuts doesn't collide.
        backend.unregisterAll()
        registered = []
        taken = []
        actions = [:]
        unavailable = !backend.start()
        if unavailable {
            logProblem("global shortcuts unavailable")
            return
        }
        for (index, binding) in wanted.enumerated() {
            let id = UInt32(index)
            if backend.register(binding.shortcut, id: id) {
                actions[id] = binding.action
                registered.append(binding)
            } else {
                logProblem("could not register the \(binding.action.label) shortcut")
                taken.append(binding)
            }
        }
    }

    /// Lets go of every shortcut while keeping `registered` and `taken` as they
    /// are, so Settings can record keys Pinch itself holds. `register` or
    /// `reload` claims them again.
    public func pause() {
        backend.unregisterAll()
        actions = [:]
    }

    /// Reads the config file and registers what it asks for. Returns what went
    /// wrong, in a few words each: the file's own problem first, as it explains
    /// the ones after it.
    @discardableResult
    public func reload(from url: URL = Config.path()) -> [String] {
        let (config, unreadable) = Config.load(from: url)
        let (wanted, shortcutProblems) = Binding.wanted(from: config)
        register(wanted)
        return (unreadable.map { [$0] } ?? []) + shortcutProblems + taken.map { "\($0.action.label) shortcut in use" }
    }
}

// MARK: - macOS's own shortcuts

/// One of macOS's own shortcuts, as `CopySymbolicHotKeys` lists them. That
/// includes ones System Settings hides: on a Mac with two desktops, the
/// switched-off "Switch to Desktop 1" and "2" still hold ⌃1 and ⌃2, which blocks
/// an exclusive claim even though pressing them does nothing.
struct SystemShortcut: Equatable {
    let code: UInt32
    /// Carbon modifier flags.
    let modifiers: UInt32
    let enabled: Bool

    private static let modifierMask = UInt32(cmdKey | shiftKey | optionKey | controlKey)

    static func all() -> [SystemShortcut] {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let entries = list?.takeRetainedValue() as? [[String: Any]] else {
            return []
        }
        return entries.compactMap { entry in
            guard let code = entry[kHISymbolicHotKeyCode as String] as? Int,
                let modifiers = entry[kHISymbolicHotKeyModifiers as String] as? Int
            else { return nil }
            return SystemShortcut(
                code: UInt32(code), modifiers: UInt32(modifiers),
                enabled: entry[kHISymbolicHotKeyEnabled as String] as? Bool ?? true)
        }
    }

    /// True when a switched-off macOS shortcut uses `shortcut` and no switched-on
    /// one does, so sharing the key with macOS takes nothing away from it. An app
    /// holding the key isn't listed here, so it's still reported as taken.
    static func onlyDormant(holding shortcut: Shortcut, in list: [SystemShortcut]) -> Bool {
        let matches = list.filter {
            $0.code == shortcut.key.code && $0.modifiers & modifierMask == shortcut.modifiers.carbon
        }
        return !matches.isEmpty && matches.allSatisfy { !$0.enabled }
    }
}

// MARK: - Carbon

/// `RegisterEventHotKey` with `kEventHotKeyExclusive`, falling back to a shared
/// claim when only a switched-off macOS shortcut holds the key. It needs no
/// Accessibility permission, and its events arrive on the main thread's run loop.
@MainActor
private final class CarbonBackend: HotKeyBackend {
    var onPress: (@MainActor (UInt32) -> Void)?

    private var refs: [EventHotKeyRef] = []
    private var handlerInstalled = false
    private let signature: OSType = 0x5043_4831  // 'PCH1'

    func start() -> Bool { installHandler() }

    func register(_ shortcut: Shortcut, id: UInt32) -> Bool {
        if claim(shortcut, id: id, exclusive: true) { return true }
        return SystemShortcut.onlyDormant(holding: shortcut, in: SystemShortcut.all())
            && claim(shortcut, id: id, exclusive: false)
    }

    private func claim(_ shortcut: Shortcut, id: UInt32, exclusive: Bool) -> Bool {
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            shortcut.key.code, shortcut.modifiers.carbon,
            EventHotKeyID(signature: signature, id: id),
            GetApplicationEventTarget(), OptionBits(exclusive ? kEventHotKeyExclusive : 0), &ref)
        guard status == noErr, let ref else { return false }
        refs.append(ref)
        return true
    }

    func unregisterAll() {
        for ref in refs { UnregisterEventHotKey(ref) }
        refs = []
    }

    /// Installs the press handler once. A failure is retried on the next call.
    private func installHandler() -> Bool {
        guard !handlerInstalled else { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        // Retained for good: the handler is never removed, so it must never dangle.
        let me = Unmanaged.passRetained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKey = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                    nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
                guard status == noErr else { return status }
                let id = hotKey.id
                let backend = Unmanaged<CarbonBackend>.fromOpaque(userData)
                MainActor.assumeIsolated { backend.takeUnretainedValue().onPress?(id) }
                return noErr
            },
            1, &spec, me, nil)
        guard status == noErr else {
            Unmanaged<CarbonBackend>.fromOpaque(me).release()
            return false
        }
        handlerInstalled = true
        return true
    }
}
