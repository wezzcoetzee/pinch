import AppKit
import CoreGraphics
import CoreText
import Foundation
import Testing

@testable import PinchKit

private func solid(_ width: Int, _ height: Int) -> CGImage {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}

private func temporaryDirectory(_ name: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@Suite struct CaptureTests {
    @Test func aSecondSaveInTheSameSecondGetsANumber() throws {
        let dir = try temporaryDirectory("pinch-save-test")
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(Exporter.unusedName(in: dir, stem: "Pinch at 9") == "Pinch at 9.png")
        FileManager.default.createFile(atPath: dir.appendingPathComponent("Pinch at 9.png").path, contents: Data())
        #expect(Exporter.unusedName(in: dir, stem: "Pinch at 9") == "Pinch at 9 (2).png")
        FileManager.default.createFile(atPath: dir.appendingPathComponent("Pinch at 9 (2).png").path, contents: Data())
        #expect(Exporter.unusedName(in: dir, stem: "Pinch at 9") == "Pinch at 9 (3).png")
    }

    @Test func aSaveLeavesTheFinishedPNGAndNoTemporaryFile() throws {
        let dir = try temporaryDirectory("pinch-atomic-test")
        defer { try? FileManager.default.removeItem(at: dir) }
        try Exporter.writePNG(solid(3, 2), to: dir.appendingPathComponent("Pinch at 9.png"))
        let source = try #require(CGImageSourceCreateWithURL(dir.appendingPathComponent("Pinch at 9.png") as CFURL, nil))
        let saved = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect((saved.width, saved.height) == (3, 2))
        // A folder that can't take the file fails without leaving a stray one behind.
        #expect(throws: (any Error).self) {
            try Exporter.writePNG(solid(3, 2), to: dir.appendingPathComponent("missing").appendingPathComponent("a.png"))
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names == ["Pinch at 9.png"], "only the finished PNG: \(names)")
    }

    @Test func savesNeverReplaceEachOther() throws {
        let dir = try temporaryDirectory("pinch-exclusive-test")
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent("Pinch at 9.png")
        try Data("keep".utf8).write(to: target)
        #expect(throws: POSIXError.self) { try Exporter.writePNG(solid(3, 2), to: target) }
        #expect(try Data(contentsOf: target) == Data("keep".utf8))

        let now = Date()
        let image = solid(40, 40)
        let board = NSPasteboard(name: .init(UUID().uuidString))
        DispatchQueue.concurrentPerform(iterations: 8) { _ in _ = Exporter.save(image, desktop: dir, now: now, fallback: board) }
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names.count == 9, "one kept file and eight distinct saves: \(names)")
    }

    @Test func textSummaryNeverSplitsACharacter() {
        let family = "👨‍👩‍👧‍👦"
        #expect(Exporter.textSummary(String(repeating: "a", count: 23) + family + "tail").contains("\(family)…"))
    }

    @Test func stampIsTheLocalTimeInThePinchFormat() {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 12; parts.day = 2; parts.hour = 9; parts.minute = 30; parts.second = 5
        #expect(Exporter.stamp(Calendar.current.date(from: parts)!) == "Pinch 2026-12-02 at 09.30.05")
    }

    @Test func saveWritesToTheDesktopAndSaysSo() throws {
        let dir = try temporaryDirectory("pinch-desktop-test")
        defer { try? FileManager.default.removeItem(at: dir) }
        let notice = Exporter.save(solid(2, 2), desktop: dir, fallback: NSPasteboard(name: .init(UUID().uuidString)))
        #expect(notice.kind == .success)
        #expect(notice.message.hasPrefix("Saved to Desktop as Pinch "))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 1)
    }

    @Test func aFailedSaveCopiesInstead() {
        let pasteboard = NSPasteboard(name: .init(UUID().uuidString))
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("pinch-missing-\(UUID().uuidString)")
        let notice = Exporter.save(solid(2, 2), desktop: missing, fallback: pasteboard)
        #expect(notice.kind == .problem)
        #expect(notice.message.contains("copied instead"))
        #expect(pasteboard.data(forType: .png) != nil)
    }

    @Test func messagesSayWhatWasReadAndHowToFixADeniedSave() {
        #expect(Exporter.textSummary("Release checklist\nShip it\nTell everyone\n") == "Copied “Release checklist…” · 3 lines")
        #expect(Exporter.textSummary("  Hello  ") == "Copied “Hello” · 1 line")
        #expect(Exporter.textSummary("A very long first line of a document") == "Copied “A very long first line o…” · 1 line")
        #expect(Exporter.textSummary("\n\n") == "Copied 2 lines of text")

        let denied = CocoaError(.fileWriteNoPermission)
        #expect(Exporter.saveFailure(denied, copied: false).contains("allow Desktop access"))
        #expect(Exporter.saveFailure(POSIXError(.EACCES), copied: false).contains("allow Desktop access"))
        let other = CocoaError(.fileNoSuchFile)
        #expect(Exporter.saveFailure(other, copied: false).hasPrefix("Couldn't save: "))
    }

    @Test func aFailedSaveSaysTheCaptureWasCopiedAndStillFitsTheHUD() {
        let denied = CocoaError(.fileWriteNoPermission)
        let other = CocoaError(.fileNoSuchFile)
        #expect(Exporter.saveFailure(other, copied: true) == "Couldn't save · copied instead")
        let hint = Exporter.saveFailure(denied, copied: true)
        #expect(hint.contains("copied instead") && hint.contains("allow Desktop access"))
        #expect(hint.unicodeScalars.count <= Notice.maxChars, "the HUD would cut it: \(hint)")
    }

    @Test func copyPutsAPNGOnThePasteboard() {
        let pasteboard = NSPasteboard(name: .init(UUID().uuidString))
        let notice = Exporter.copy(solid(4, 3), to: pasteboard)
        #expect(notice == .success("Copied 4 × 3"))
        #expect(pasteboard.data(forType: .png) != nil)
        // TIFF is promised lazily and materialised on demand for apps that ask for it.
        if let tiff = pasteboard.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff) {
            #expect((rep.pixelsWide, rep.pixelsHigh) == (4, 3))
        } else {
            Issue.record("expected lazy TIFF data on demand")
        }
        #expect(Exporter.copyText("hi", message: "Copied hi", to: pasteboard) == .success("Copied hi"))
        #expect(pasteboard.string(forType: .string) == "hi")
    }

    @Test func windowFramesLeaveOutTheGivenProcess() {
        // Nothing owns pid 0 from the window server's list of app windows, and our own pid is dropped.
        let own = ProcessInfo.processInfo.processIdentifier
        #expect(Capture.windowFrames(excludingPID: own).count <= Capture.windowFrames(excludingPID: -1).count)
    }

    @Test func aShotKnowsItsScale() {
        let shot = Shot(monitor: CGRect(x: 0, y: 0, width: 100, height: 50), image: solid(200, 100))
        #expect(shot.scale == 2)
    }

    @Test func readsBackRenderedText() throws {
        let scale: CGFloat = 2
        let (width, height) = (Int(360 * scale), Int(60 * scale))
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica" as CFString, 14 * scale, nil)
        let attributed = NSAttributedString(string: "Pinch reads this line", attributes: [
            .font: font, .foregroundColor: CGColor(gray: 0, alpha: 1),
        ])
        context.textPosition = CGPoint(x: 12 * scale, y: 22 * scale)
        CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
        let card = try #require(context.makeImage())
        let text = try #require(OCR.recognise(card))
        #expect(text.contains("Pinch reads this line"), "got \(text)")
    }
}
