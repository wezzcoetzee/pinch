import Foundation

/// Starting a fresh copy of Pinch, for the restart a new Screen Recording grant needs.
enum Relaunch {
    /// Starts a helper that waits for this process to exit, then opens Pinch again, so
    /// the new copy can take the shortcuts. The caller quits once this returns.
    static func start() throws {
        // Inside Pinch.app, reopen the bundle so the permission still belongs to it.
        let target = Bundle.main.bundleURL.pathExtension == "app"
            ? Bundle.main.bundleURL
            : (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [
            "-c",
            #"while kill -0 "$1" 2>/dev/null; do sleep 0.1; done; if [ -d "$0" ]; then open "$0"; else exec "$0"; fi"#,
            target.path,
            String(ProcessInfo.processInfo.processIdentifier),
        ]
        try helper.run()
    }
}
