import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Provides uncompressed TIFF data lazily on demand from already-encoded PNG bytes,
/// so copying a large capture doesn't eagerly allocate and push ~50+ MB of TIFF to pboard
/// when the receiving app only reads PNG.
private final class LazyTIFFProvider: NSObject, NSPasteboardItemDataProvider {
    private let png: Data

    init(png: Data) {
        self.png = png
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .tiff else { return }
        autoreleasepool {
            if let tiff = NSBitmapImageRep(data: png)?.tiffRepresentation {
                item.setData(tiff, forType: .tiff)
            }
        }
    }
}

/// Getting a finished capture out: the clipboard and the Desktop. Every method returns the `Notice` the HUD shows; none touches UI,
/// so all are testable against a private `NSPasteboard` and a temp directory.
public enum Exporter {
    /// Puts `image` on the pasteboard as PNG, with TIFF promised lazily for apps that want it.
    /// "Copied W × H" on success, problem "Couldn't copy" otherwise.
    public static func copy(_ image: CGImage, to pasteboard: NSPasteboard = .general) -> Notice {
        guard let png = pngData(image) else { return .problem("Couldn't copy") }
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        item.setDataProvider(LazyTIFFProvider(png: png), forTypes: [.tiff])
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else {
            return .problem("Couldn't copy")
        }
        return .success("Copied \(image.width) × \(image.height)")
    }

    /// Puts `text` on the pasteboard; `message` is what the HUD says when that works.
    public static func copyText(_ text: String, message: String, to pasteboard: NSPasteboard = .general) -> Notice {
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string) ? .success(message) : .problem("Couldn't copy")
    }

    /// Writes `image` to `desktop` as "Pinch YYYY-MM-DD at HH.MM.SS.png" (local time; " (2)", " (3)"
    /// before the extension when taken), via `writePNG`. Success: "Saved to Desktop as <name>".
    /// On failure the image is copied to the pasteboard instead and the problem says so
    /// (`saveFailure`). Blocking: call off the main thread.
    public static func save(
        _ image: CGImage,
        desktop: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop"),
        now: Date = Date(),
        fallback pasteboard: NSPasteboard = .general
    ) -> Notice {
        do {
            // Another save may claim the name between the check and the write; `writePNG`
            // refuses to replace it, so take the next free one.
            var name = unusedName(in: desktop, stem: stamp(now))
            while true {
                do {
                    try writePNG(image, to: desktop.appendingPathComponent(name))
                    return .success("Saved to Desktop as \(name)")
                } catch let error as POSIXError where error.code == .EEXIST {
                    name = unusedName(in: desktop, stem: stamp(now))
                }
            }
        } catch {
            // The overlay is gone, so the capture goes to the clipboard rather than being lost.
            fputs("save failed: \(error)\n", stderr)
            let copied = copy(image, to: pasteboard).kind == .success
            return .problem(saveFailure(error, copied: copied))
        }
    }

    /// `stem.png` in `dir`, or `stem (2).png`, `stem (3).png`... when that file exists.
    static func unusedName(in dir: URL, stem: String) -> String {
        var name = "\(stem).png"
        var n = 1
        while FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path) {
            n += 1
            name = "\(stem) (\(n)).png"
        }
        return name
    }

    /// "Pinch 2026-12-02 at 09.30.05" for `date`, local time.
    static func stamp(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "Pinch %04d-%02d-%02d at %02d.%02d.%02d",
            c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0
        )
    }

    /// Writes `image` as PNG through a uniquely named hidden temporary file beside `url`,
    /// renamed into place once complete, so quitting mid-save never leaves a truncated PNG;
    /// the temporary file is removed on failure. Never replaces an existing file: that
    /// throws `EEXIST`, so concurrent saves can't overwrite each other.
    static func writePNG(_ image: CGImage, to url: URL) throws {
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).part")
        // Create the temp file first so permission/missing-directory errors surface with
        // their real Cocoa/POSIX error code before streaming the PNG directly to disk.
        try Data().write(to: temp, options: .withoutOverwriting)
        do {
            guard let destination = CGImageDestinationCreateWithURL(
                temp as CFURL, UTType.png.identifier as CFString, 1, nil
            ) else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
            guard renamex_np(temp.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    /// Why a save failed in a few words, and that the image was `copied` instead; a
    /// permission error (Desktop access) gets the "allow Desktop access" hint. At most
    /// 70 characters, which the HUD would cut.
    static func saveFailure(_ error: Error, copied: Bool) -> String {
        switch (copied, isPermissionDenied(error)) {
        case (true, true): "Couldn't save · copied instead · allow Desktop access in Settings"
        case (true, false): "Couldn't save · copied instead"
        case (false, true): "Couldn't save: allow Desktop access for Pinch in System Settings"
        case (false, false): "Couldn't save: \(error.localizedDescription)"
        }
    }

    /// What the HUD says after copying recognised `text`: `Copied “Release checklist…” · 3 lines`.
    public static func textSummary(_ text: String) -> String {
        let quoted = 24
        // A final line break doesn't start another line.
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        if lines.last?.isEmpty == true { lines.removeLast() }
        let unit = lines.count == 1 ? "line" : "lines"
        let blank = CharacterSet.whitespacesAndNewlines
        guard let first = lines.lazy.map({ $0.trimmingCharacters(in: blank) }).first(where: { !$0.isEmpty }) else {
            return "Copied \(lines.count) \(unit) of text"
        }
        let cut = first.index(first.startIndex, offsetBy: quoted, limitedBy: first.endIndex)
            .flatMap { $0 == first.endIndex ? nil : $0 }
        let quote = cut.map { String(first[..<$0]) } ?? first
        let more = cut != nil || lines.count > 1 ? "…" : ""
        let trimmed = quote.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        return "Copied “\(trimmed)\(more)” · \(lines.count) \(unit)"
    }

    static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private static func isPermissionDenied(_ error: Error) -> Bool {
        if let cocoa = error as? CocoaError, cocoa.code == .fileWriteNoPermission || cocoa.code == .fileReadNoPermission {
            return true
        }
        if let posix = error as? POSIXError, posix.code == .EACCES || posix.code == .EPERM { return true }
        return false
    }
}
