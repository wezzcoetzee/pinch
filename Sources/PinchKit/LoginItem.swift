import AppKit
import ServiceManagement

/// Why the login item couldn't be changed; `message` is shown to the person as is.
public struct LoginItemError: Error, Equatable, Sendable {
    public let message: String
}

/// Pinch's own login item (`SMAppService.mainApp`).
public enum LoginItem {
    /// Whether Pinch opens at login. nil where that can't be set: a bare binary
    /// (`swift run`) has no bundle to register.
    public static var isEnabled: Bool? {
        service.map { isEnabled(status: $0.status) }
    }

    /// Adds Pinch to the login items or removes it, or says why it couldn't.
    public static func setEnabled(_ on: Bool) throws(LoginItemError) {
        guard let service else { throw LoginItemError(message: "needs Pinch.app on macOS 13 or later") }
        do {
            if on { try service.register() } else { try service.unregister() }
        } catch {
            throw LoginItemError(message: error.localizedDescription)
        }
        // Turned off in System Settings before: registering again can't override that.
        if on, service.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            throw LoginItemError(message: "allow Pinch in Login Items")
        }
    }

    static func isEnabled(status: SMAppService.Status) -> Bool { status == .enabled }

    private static var service: SMAppService? {
        Bundle.main.bundleIdentifier == nil ? nil : .mainApp
    }
}
