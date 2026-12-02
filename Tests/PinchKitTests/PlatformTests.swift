import AppKit
import ServiceManagement
import Testing
@testable import PinchKit

@Suite struct PlatformTests {
    @Test func onlyAnEnabledServiceCountsAsLaunchingAtLogin() {
        #expect(LoginItem.isEnabled(status: .enabled))
        #expect(!LoginItem.isEnabled(status: .requiresApproval))
        #expect(!LoginItem.isEnabled(status: .notRegistered))
    }

    @Test func settingsPaneURLIsValid() {
        #expect(Permissions.screenRecordingPane?.scheme == "x-apple.systempreferences")
    }

    @Test func crashLogAppendsTimestampedLines() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("pinch-crashlog-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: file) }
        CrashLog.append("first", to: file)
        CrashLog.append("second", to: file)
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines[0].hasSuffix(" first"))
        #expect(lines[1].hasSuffix(" second"))
        #expect(lines[0].wholeMatch(of: /\d{4}-\d\d-\d\d \d\d:\d\d:\d\d first/) != nil)
    }

    @Test @MainActor func menuBarIconIsATemplateWithInk() throws {
        let image = MenuBarIcon.image()
        #expect(image.isTemplate)
        #expect(image.size == NSSize(width: 22, height: 22))

        // Render at 2x like the menu bar, keep it for a look, and check the
        // mark has ink in the corners' arms but leaves the far corners clear.
        let px = 44
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
        NSGraphicsContext.restoreGraphicsState()

        func alpha(_ x: Int, _ y: Int) -> CGFloat { rep.colorAt(x: x, y: y)?.alphaComponent ?? 0 }
        #expect(alpha(22, 22) > 0.9)        // pin head
        #expect(alpha(5, 5) > 0.5)          // top-left corner of the crop mark
        #expect(alpha(0, 0) == 0)           // inset keeps the canvas edge clear
        #expect(alpha(38, 6) == 0)          // top-right has no arm

        let dir = PreviewTests.previews
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try #require(rep.representation(using: .png, properties: [:]))
            .write(to: dir.appendingPathComponent("menubar-icon.png"))
    }
}
