import AppKit
import CoreGraphics

/// The Screen Recording permission.
public enum Permissions {
    static let screenRecordingPane = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")

    /// Whether macOS lets Pinch read the screen. Without it, captures only show
    /// the wallpaper. macOS may not report a new grant until Pinch restarts.
    public static var screenRecordingAllowed: Bool { CGPreflightScreenCaptureAccess() }

    /// Adds Pinch to the Screen Recording list (showing the system prompt the
    /// first time) and opens that page of System Settings, or says why it couldn't.
    @discardableResult
    public static func openScreenRecordingSettings() -> Bool {
        _ = CGRequestScreenCaptureAccess()
        guard let pane = screenRecordingPane else { return false }
        return NSWorkspace.shared.open(pane)
    }
}
