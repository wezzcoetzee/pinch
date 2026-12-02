/// Everything the tray menu and the global shortcuts can run.
public enum Action: String, CaseIterable, Sendable {
    // Declared in tray menu order. Raw values are the ids used by the config
    // file, menu items and `--id` launch flags.
    case capture
    case captureScreen = "capture-screen"
    case pinClipboard = "pin-clipboard"
    case restorePin = "restore-pin"
    case togglePins = "toggle-pins"
    case closeAllPins = "close-pins"
    case setUp = "set-up"
    case editShortcuts = "edit-shortcuts"
    case reloadShortcuts = "reload-shortcuts"
    case quit

    public var label: String {
        switch self {
        case .capture: "Capture"
        case .captureScreen: "Capture Screen"
        case .pinClipboard: "Pin Clipboard"
        case .restorePin: "Restore Last Pin"
        case .togglePins: "Hide Pins"
        case .closeAllPins: "Close All Pins"
        case .setUp: "Set Up Pinch…"
        case .editShortcuts: "Edit Shortcuts…"
        case .reloadShortcuts: "Reload Shortcuts"
        case .quit: "Quit Pinch"
        }
    }

    /// The menu item's text: `label`, except that Hide Pins reads Show Pins while they are hidden.
    public func menuText(pinsHidden: Bool) -> String {
        self == .togglePins && pinsHidden ? "Show Pins" : label
    }

    /// Global shortcut when the config file doesn't set one (PixPin's defaults).
    public var defaultShortcut: String? {
        switch self {
        case .capture: "ctrl+1"
        case .captureScreen: "ctrl+shift+1"
        case .pinClipboard: "ctrl+2"
        case .restorePin: "ctrl+3"
        default: nil
        }
    }

    /// Whether a separator goes above this action in the tray menu.
    public var startsGroup: Bool {
        self == .togglePins || self == .setUp || self == .quit
    }
}
