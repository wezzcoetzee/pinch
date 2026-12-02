import Foundation
import Testing
@testable import PinchKit

@Suite struct ConfigTests {
    private func mistakeLine(_ text: String) -> Int? {
        do {
            _ = try Config.parse(text)
            return nil
        } catch {
            return error.line
        }
    }

    @Test func readsTheShortcutsTableWithCommentsAndStringForms() throws {
        let config = try Config.parse(
            """
            # top comment
            [shortcuts]   # trailing
            capture = "cmd+shift+2"   # why not
            "pin-clipboard" = ""
            restore-pin = 'ctrl+\\3'
            capture-screen = "ctrl+\\u0073"
            """)
        #expect(
            config.shortcuts == [
                "capture": "cmd+shift+2", "pin-clipboard": "", "restore-pin": "ctrl+\\3", "capture-screen": "ctrl+s",
            ])
        #expect(try Config.parse("[shortcuts]\r\ncapture = \"a\"\r\n").shortcuts == ["capture": "a"])
        #expect(try Config.parse("") == Config())
    }

    @Test func mistakesAreReportedOnTheirLine() {
        #expect(mistakeLine("[shortcut]\ncapture = \"ctrl+1\"") == 1, "a misspelled table")
        #expect(mistakeLine("capture = \"ctrl+1\"") == 1, "a key outside the table")
        #expect(mistakeLine("[shortcuts]\n\ncapture = ctrl+1") == 3, "an unquoted value")
        #expect(mistakeLine("[shortcuts]\ncapture = 5") == 2, "a non-string value")
        #expect(mistakeLine("[shortcuts]\ncapture = \"a\"\ncapture = \"b\"") == 3, "a repeated key")
        #expect(mistakeLine("[shortcuts]\ncapture = \"a") == 2, "an unterminated string")
        #expect(mistakeLine("[shortcuts]\ncapture = \"a\" junk") == 2, "text after the value")
        #expect(mistakeLine("[shortcuts]\n[shortcuts]") == 2, "a repeated table")
        #expect(mistakeLine("[[shortcuts]]") == 1, "an array of tables")
    }

    @Test func theTemplateParsesBackToTheDefaults() throws {
        let config = try Config.parse(Config.template)
        #expect(Binding.wanted(from: config).bindings == Binding.wanted(from: Config()).bindings)
        #expect(Binding.wanted(from: Config()).bindings.count == 4)
        #expect(Config.template.contains("# set-up = \"\"\n"))
        #expect(Config.template.contains("\ncapture = \"ctrl+1\"\n"))
    }

    @Test func configOverridesDisablesAndReportsProblems() throws {
        let config = try Config.parse(
            """
            [shortcuts]
            capture = "cmd+shift+2"
            pin-clipboard = ""
            restore-pin = "ctrl+nonsense"
            captur = "ctrl+9"
            """)
        let (bindings, problems) = Binding.wanted(from: config)
        #expect(bindings.map(\.action) == [.capture, .captureScreen])
        #expect(bindings[0].shortcut == (try Shortcut(parsing: "cmd+shift+2")))
        #expect(problems == ["unknown action captur", "can't read the Restore Last Pin shortcut"])
    }

    @Test func loadGivesDefaultsPlusAFewWordsOnWhatIsWrong() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pinch-config-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("config.toml")

        #expect(Config.load(from: file) == (Config(), nil))

        try "[shortcuts]\ncapture = \"ctrl+7\"\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(Config.load(from: file).config.shortcuts == ["capture": "ctrl+7"])

        try "\n[nope]".write(to: file, atomically: true, encoding: .utf8)
        #expect(Config.load(from: file) == (Config(), "config.toml has a mistake on line 2"))

        try Data([0xFF, 0xFE]).write(to: file)
        #expect(Config.load(from: file) == (Config(), "can't read config.toml"))
    }

    @Test func settingAShortcutKeepsTheUsersFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pinch-config-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config.toml")
        let cmdP = try Shortcut(parsing: "cmd+p")

        // No file yet: the template is written first, then the entry replaces its line.
        try Config.setShortcut("capture", to: cmdP, at: file)
        let written = try String(contentsOf: file, encoding: .utf8)
        #expect(written.contains("capture = \"cmd+P\"\n"))
        #expect(written.hasPrefix("# Pinch global shortcuts."))
        #expect(Config.load(from: file).config.shortcuts["capture"] == "cmd+P")

        // An entry that is only commented out is added, not uncommented; comments stay.
        try Config.setShortcut("set-up", to: cmdP, at: file)
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lines.contains("# set-up = \"\""))
        #expect(lines.firstIndex(of: "set-up = \"cmd+P\"") == lines.firstIndex(of: "restore-pin = \"ctrl+3\"").map { $0 + 1 })
        #expect(lines.filter { $0.hasPrefix("capture = ") }.count == 1)

        // A file we can't read is left alone.
        try "oops".write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: ConfigMistake.self) { try Config.setShortcut("capture", to: cmdP, at: file) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "oops")
    }

    @Test func configLivesUnderXDGOrHome() {
        #expect(Config.path(environment: ["XDG_CONFIG_HOME": "/x", "HOME": "/h"]).path == "/x/pinch/config.toml")
        #expect(Config.path(environment: ["HOME": "/h"]).path == "/h/.config/pinch/config.toml")
    }
}
