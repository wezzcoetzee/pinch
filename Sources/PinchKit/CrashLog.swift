import Foundation

/// Launched from Finder there is no terminal, so uncaught exceptions and fatal
/// signals are appended to `~/Library/Logs/Pinch.log` to be found afterwards.
public enum CrashLog {
    public static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Pinch.log")

    private static let signals = [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP]

    /// Where the signal handler writes. A C string made up front: the handler
    /// may not allocate. Written once from the main thread, before any handler is set.
    nonisolated(unsafe) private static var signalPath: UnsafeMutablePointer<CChar>?

    public static func install() {
        signalPath = strdup(url.path)
        NSSetUncaughtExceptionHandler { exception in
            let stack = exception.callStackSymbols.joined(separator: "\n")
            CrashLog.append("uncaught exception \(exception.name.rawValue): \(exception.reason ?? "")\n\(stack)")
        }
        for number in signals {
            signal(number) { number in CrashLog.writeSignal(number) }
        }
    }

    /// One timestamped line (plus any detail lines) at the end of `file`.
    static func append(_ message: String, to file: URL = url, at date: Date = Date()) {
        let line = "\(timestamp(date)) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }

    static func timestamp(_ date: Date) -> String {
        var seconds = time_t(date.timeIntervalSince1970)
        var parts = tm()
        localtime_r(&seconds, &parts)
        func two(_ n: Int32) -> String { n < 10 ? "0\(n)" : "\(n)" }
        return "\(parts.tm_year + 1900)-\(two(parts.tm_mon + 1))-\(two(parts.tm_mday)) "
            + "\(two(parts.tm_hour)):\(two(parts.tm_min)):\(two(parts.tm_sec))"
    }

    /// Async-signal-safe: only open/write/close, a static string and single bytes,
    /// no allocation (the crash may be inside malloc). Then the default action
    /// runs, so the crash still ends the process (and gets a report).
    private static func writeSignal(_ number: Int32) {
        if let path = signalPath {
            let fd = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
            if fd >= 0 {
                let prefix: StaticString = "fatal signal "
                _ = write(fd, prefix.utf8Start, prefix.utf8CodeUnitCount)
                // Signal numbers are below 100.
                var byte = UInt8(ascii: "0") + UInt8(truncatingIfNeeded: number / 10 % 10)
                if number >= 10 { _ = write(fd, &byte, 1) }
                byte = UInt8(ascii: "0") + UInt8(truncatingIfNeeded: number % 10)
                _ = write(fd, &byte, 1)
                byte = UInt8(ascii: "\n")
                _ = write(fd, &byte, 1)
                close(fd)
            }
        }
        signal(number, SIG_DFL)
        raise(number)
    }
}
