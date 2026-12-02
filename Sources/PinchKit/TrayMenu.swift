import AppKit

/// What the tray menu reads from the app each time it syncs.
struct TrayState: Equatable {
    var pinCount = 0
    var pinsHidden = false
    /// Whether a closed pin is waiting for Restore Last Pin.
    var canRestore = false
    var registered: [Binding] = []
    var taken: [Binding] = []
}

/// The menu bar icon and its menu: every action in tray order, then Launch at Login above Quit.
@MainActor
final class TrayMenu: NSObject, NSMenuDelegate {
    /// The tooltip when the icon has nothing to say.
    static let tooltip = "Pinch"

    let menu = NSMenu()
    private var statusItem: NSStatusItem?
    private var items: [Action: NSMenuItem] = [:]
    private var loginItem = NSMenuItem()

    private let state: () -> TrayState
    private let onAction: (Action) -> Void
    private let onToggleLogin: () -> Void

    init(
        state: @escaping () -> TrayState,
        onAction: @escaping (Action) -> Void,
        onToggleLogin: @escaping () -> Void
    ) {
        self.state = state
        self.onAction = onAction
        self.onToggleLogin = onToggleLogin
        super.init()
        // Items are enabled by `sync`, not by whether a target responds.
        menu.autoenablesItems = false
        menu.delegate = self
    }

    /// Puts the icon in the menu bar. Separate from `init` so tests can build the menu headless.
    func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = MenuBarIcon.image()
        item.button?.toolTip = Self.tooltip
        item.menu = menu
        statusItem = item
    }

    /// Builds the menu again, for new shortcuts.
    func rebuild() {
        menu.removeAllItems()
        items = [:]
        for action in Action.allCases {
            // Last in the settings group, above Quit.
            if action == .quit {
                loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
                loginItem.target = self
                menu.addItem(loginItem)
            }
            if action.startsGroup { menu.addItem(.separator()) }
            let item = NSMenuItem(title: "", action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action
            if let shortcut = state().registered.first(where: { $0.action == action })?.shortcut {
                Self.setKeyEquivalent(of: item, to: shortcut)
            }
            menu.addItem(item)
            items[action] = item
        }
        sync()
    }

    /// Greys out the entries that have nothing to act on, words them, and ticks
    /// Launch at Login from what the system says now (Settings can change it any time).
    func sync() {
        let state = state()
        for (action, item) in items {
            item.title = Self.title(for: action, in: state)
            switch action {
            case .restorePin: item.isEnabled = state.canRestore
            case .togglePins, .closeAllPins: item.isEnabled = state.pinCount > 0
            default: item.isEnabled = true
            }
        }
        let launches = LoginItem.isEnabled
        loginItem.isEnabled = launches != nil
        loginItem.state = launches == true ? .on : .off
    }

    func menuWillOpen(_ menu: NSMenu) {
        sync()
    }

    @objc private func choose(_ sender: NSMenuItem) {
        if let action = sender.representedObject as? Action { onAction(action) }
    }

    @objc private func toggleLogin() {
        onToggleLogin()
    }

    // MARK: Wording

    /// What the tray shows for `action`, noting open pins that Quit would close
    /// and a shortcut another app holds.
    static func title(for action: Action, in state: TrayState) -> String {
        let label =
            if action == .quit, state.pinCount > 0 {
                "\(action.label) (closes \(state.pinCount) \(pinNoun(state.pinCount)))"
            } else {
                action.menuText(pinsHidden: state.pinsHidden)
            }
        return state.taken.contains { $0.action == action } ? "\(label) (shortcut in use)" : label
    }

    /// What an `NSMenuItem` calls each key that is not a letter or digit.
    private static let menuCharacters: [String: String] = {
        var table = [
            "Space": " ", "Backquote": "`", "Backslash": "\\", "BracketLeft": "[", "BracketRight": "]",
            "Comma": ",", "Equal": "=", "Minus": "-", "Period": ".", "Quote": "'", "Semicolon": ";", "Slash": "/",
            "Enter": "\r", "Escape": "\u{1B}", "Tab": "\t", "Backspace": "\u{8}",
        ]
        let functionKeys: [(String, Int)] = [
            ("Delete", NSDeleteFunctionKey), ("Home", NSHomeFunctionKey), ("End", NSEndFunctionKey),
            ("PageUp", NSPageUpFunctionKey), ("PageDown", NSPageDownFunctionKey),
            ("ArrowUp", NSUpArrowFunctionKey), ("ArrowDown", NSDownArrowFunctionKey),
            ("ArrowLeft", NSLeftArrowFunctionKey), ("ArrowRight", NSRightArrowFunctionKey),
        ] + (0..<20).map { ("F\($0 + 1)", NSF1FunctionKey + $0) }
        for (name, code) in functionKeys {
            table[name] = Unicode.Scalar(UInt32(code)).map { String(Character($0)) }
        }
        return table
    }()

    /// The menu's key hint for `shortcut`. Keys with no menu spelling (numpad,
    /// Insert) are left out: the global shortcut works all the same.
    private static func setKeyEquivalent(of item: NSMenuItem, to shortcut: Shortcut) {
        let name = shortcut.key.name
        if name.count == 1 {
            item.keyEquivalent = name.lowercased()
        } else if let character = menuCharacters[name] {
            item.keyEquivalent = character
        } else {
            return
        }
        var mask: NSEvent.ModifierFlags = []
        if shortcut.modifiers.contains(.control) { mask.insert(.control) }
        if shortcut.modifiers.contains(.option) { mask.insert(.option) }
        if shortcut.modifiers.contains(.shift) { mask.insert(.shift) }
        if shortcut.modifiers.contains(.command) { mask.insert(.command) }
        item.keyEquivalentModifierMask = mask
    }
}
