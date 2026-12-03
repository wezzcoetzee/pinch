import Foundation

/// User settings, read from `~/.config/pinch/config.toml` (or
/// `$XDG_CONFIG_HOME/pinch/config.toml`). Today that is only the global
/// shortcuts, which the Settings window writes; anything the file leaves out
/// keeps its default.
public struct Config: Equatable, Sendable {
    /// Action id to shortcut, e.g. `capture = "ctrl+shift+2"`.
    /// An empty string turns that action's shortcut off.
    public var shortcuts: [String: String] = [:]

    public init(shortcuts: [String: String] = [:]) {
        self.shortcuts = shortcuts
    }
}

/// The 1-based line the config file went wrong on.
public struct ConfigMistake: Error, Equatable, Sendable {
    public let line: Int
}

// MARK: - Location

extension Config {
    /// Where Pinch keeps its config and onboarding progress.
    public static func dir(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let base: URL
        if let xdg = environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
            base = URL(fileURLWithPath: xdg, isDirectory: true)
        } else {
            let home = environment["HOME"] ?? NSHomeDirectory()
            base = URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent(".config", isDirectory: true)
        }
        return base.appendingPathComponent("pinch", isDirectory: true)
    }

    public static func path(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        dir(environment: environment).appendingPathComponent("config.toml")
    }
}

// MARK: - Loading and saving

extension Config {
    /// The config file, or the defaults when it is missing. An unreadable or
    /// invalid file also gives the defaults, plus a few words on what is wrong.
    public static func load(from url: URL = path()) -> (config: Config, problem: String?) {
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return (Config(), nil)
        } catch {
            logProblem("could not read \(url.path): \(error)")
            return (Config(), "can't read config.toml")
        }
        do {
            return (try parse(text), nil)
        } catch {
            logProblem("ignoring \(url.path): mistake on line \(error.line)")
            return (Config(), "config.toml has a mistake on line \(error.line)")
        }
    }

    /// Writes `template` to `url` unless a file is already there.
    @discardableResult
    public static func createIfMissing(template: String = Config.template, at url: URL = path()) throws -> URL {
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try template.write(to: url, atomically: true, encoding: .utf8)
        }
        return url
    }

    /// Sets one shortcut in the config file, keeping the rest of it (comments
    /// included) as the user wrote it. Nil turns the shortcut off.
    public static func setShortcut(
        _ id: String,
        to shortcut: Shortcut?,
        template: String = Config.template,
        at url: URL = path()
    ) throws {
        try setShortcuts([(id, shortcut)], template: template, at: url)
    }

    /// Sets several shortcuts in one write, as `setShortcut` does each.
    public static func setShortcuts(
        _ changes: [(id: String, shortcut: Shortcut?)],
        template: String = Config.template,
        at url: URL = path()
    ) throws {
        try createIfMissing(template: template, at: url)
        let text = try String(contentsOf: url, encoding: .utf8)
        _ = try parse(text)  // refuse to rewrite a file we can't read
        let edited = changes.reduce(text) { text, change in
            settingShortcut(change.id, to: change.shortcut?.text ?? "", in: text)
        }
        try edited.write(to: url, atomically: true, encoding: .utf8)
    }

    /// `text` with `id = "value"` set inside `[shortcuts]`: replaced in place, else
    /// added after the table's last entry.
    static func settingShortcut(_ id: String, to value: String, in text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        let entry = "\(id) = \"\(value)\""
        guard let header = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("[shortcuts]") }) else {
            while lines.last == "" { lines.removeLast() }
            return (lines + ["", "[shortcuts]", entry, ""]).joined(separator: "\n")
        }
        let end = lines[(header + 1)...].firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("[") } ?? lines.count
        var lastEntry = header
        for index in (header + 1)..<end {
            var line = TOMLLine(lines[index])
            guard line.skipBlanks(), line.peek != "#", let key = line.key() else { continue }
            if key == id {
                lines[index] = entry
                return lines.joined(separator: "\n")
            }
            lastEntry = index
        }
        lines.insert(entry, at: lastEntry + 1)
        return lines.joined(separator: "\n")
    }
}

// MARK: - Parsing

extension Config {
    /// Reads the one shape of TOML the file may take: an optional `[shortcuts]`
    /// table of `"id" = "shortcut"` string entries, with `#` comments. Anything
    /// else (another table, a stray key, a non-string value, a repeated key)
    /// is a mistake, so a typo is reported rather than silently ignored. Inline
    /// tables, dotted keys and multi-line strings are valid TOML but not read here.
    public static func parse(_ text: String) throws(ConfigMistake) -> Config {
        var config = Config()
        var inShortcuts = false
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (index, raw) in lines.enumerated() {
            let mistake = ConfigMistake(line: index + 1)
            var line = TOMLLine(raw)
            if line.atEnd() { continue }

            if line.eat("[") {
                guard !inShortcuts, let name = line.tableName(), name == "shortcuts", line.atEnd() else { throw mistake }
                inShortcuts = true
                continue
            }

            guard inShortcuts, let key = line.key(), line.skipBlanks(), line.eat("="), line.skipBlanks(),
                let value = line.string(), line.atEnd(),
                config.shortcuts.updateValue(value, forKey: key) == nil
            else { throw mistake }
        }
        return config
    }
}

/// A cursor over one line of the config file.
private struct TOMLLine {
    private let chars: [Character]
    private var pos = 0

    init<S: Sequence>(_ line: S) where S.Element == Character {
        chars = Array(line)
    }

    var peek: Character? { pos < chars.count ? chars[pos] : nil }

    /// Skips spaces and tabs. Always true, so it chains inside a `guard`.
    @discardableResult
    mutating func skipBlanks() -> Bool {
        while let c = peek, c == " " || c == "\t" { pos += 1 }
        return true
    }

    mutating func eat(_ c: Character) -> Bool {
        guard peek == c else { return false }
        pos += 1
        return true
    }

    /// Nothing but blanks or a comment is left.
    mutating func atEnd() -> Bool {
        skipBlanks()
        return peek == nil || peek == "#"
    }

    /// The text up to `]`, after the opening `[` was eaten.
    mutating func tableName() -> String? {
        guard let close = chars[pos...].firstIndex(of: "]") else { return nil }
        let name = String(chars[pos..<close]).trimmingCharacters(in: .whitespaces)
        pos = close + 1
        return name
    }

    /// A bare key (letters, digits, `_`, `-`) or a quoted one.
    mutating func key() -> String? {
        if peek == "\"" || peek == "'" { return string() }
        let start = pos
        while let c = peek, c.isASCII, c.isLetter || c.isNumber || c == "_" || c == "-" { pos += 1 }
        return pos > start ? String(chars[start..<pos]) : nil
    }

    /// A single-line basic (`"..."`, with escapes) or literal (`'...'`) string.
    mutating func string() -> String? {
        guard let quote = peek, quote == "\"" || quote == "'" else { return nil }
        pos += 1
        var out = ""
        while let c = peek {
            pos += 1
            if c == quote { return out }
            if c == "\\", quote == "\"" {
                guard let scalar = escape() else { return nil }
                out.unicodeScalars.append(scalar)
            } else if c.unicodeScalars.contains(where: { ($0.value < 0x20 && $0 != "\t") || $0.value == 0x7F }) {
                return nil
            } else {
                out.append(c)
            }
        }
        return nil
    }

    /// The character after a backslash.
    private mutating func escape() -> Unicode.Scalar? {
        guard let c = peek else { return nil }
        pos += 1
        switch c {
        case "b": return "\u{8}"
        case "t": return "\t"
        case "n": return "\n"
        case "f": return "\u{C}"
        case "r": return "\r"
        case "\"": return "\""
        case "\\": return "\\"
        case "u": return hexScalar(digits: 4)
        case "U": return hexScalar(digits: 8)
        default: return nil
        }
    }

    private mutating func hexScalar(digits: Int) -> Unicode.Scalar? {
        guard pos + digits <= chars.count,
            let value = UInt32(String(chars[pos..<pos + digits]), radix: 16)
        else { return nil }
        pos += digits
        return Unicode.Scalar(value)
    }
}

/// Reports a config problem on standard error.
func logProblem(_ message: String) {
    FileHandle.standardError.write(Data("config: \(message)\n".utf8))
}
