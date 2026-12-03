import AppKit
import CoreGraphics
import ScreenCaptureKit

// One frozen image per display, plus the frames of visible
// windows for snapping. Global coordinates: points, origin at the top-left of the
// primary display, y down (CoreGraphics display space, what CGWindowList and
// SCDisplay.frame report). NOT AppKit's bottom-left space; convert at the AppKit edge.

/// A rectangle in global desktop points (top-left origin).
public typealias Frame = CGRect

/// One display's frozen picture.
public struct Shot: @unchecked Sendable {
    /// The display's frame in global points.
    public var monitor: Frame
    /// The display's pixels, at its backing resolution (so `image.width` / `monitor.width` is the scale).
    public let image: CGImage
    /// `image` redrawn as the overlay reads it; nil for an empty image. Made here, so a
    /// capture converts each display on its own worker rather than on the main thread
    /// while the overlay opens.
    public let pixels: Pixels?

    public init(monitor: Frame, image: CGImage) {
        self.monitor = monitor
        self.image = image
        pixels = Pixels(image)
    }

    /// Backing scale: image pixels per point.
    public var scale: CGFloat { CGFloat(image.width) / monitor.width }
}

/// Every display's `Shot`. (not called `Snapshot`, which is the offscreen-render helper).
public struct ScreenSnapshot: @unchecked Sendable {
    public var shots: [Shot]
    /// How many displays could not be captured; their screens stay uncovered.
    public var failed: Int

    public init(shots: [Shot], failed: Int) {
        self.shots = shots
        self.failed = failed
    }
}

public enum Capture {
    /// Captures every display concurrently with `SCScreenshotManager.captureImage`
    /// (a filter that leaves every window in, Pinch's pins included, `width`/`height`
    /// set to the display's pixel size, no cursor).
    public static func snapshot() async -> ScreenSnapshot {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            // Can't even list the displays (usually: no Screen Recording permission).
            log("listing displays failed: \(error)")
            return ScreenSnapshot(shots: [], failed: Int(activeDisplayCount()))
        }
        let displays = content.displays
        let jobs = displays.map { Job(display: $0) }
        // Results keep display order, so the primary display stays first.
        let shots = await withTaskGroup(of: (Int, Shot?).self) { group in
            for (index, job) in jobs.enumerated() {
                group.addTask { (index, await shoot(job)) }
            }
            var done: [(Int, Shot?)] = []
            for await result in group { done.append(result) }
            return done.sorted { $0.0 < $1.0 }.compactMap(\.1)
        }
        return ScreenSnapshot(shots: shots, failed: displays.count - shots.count)
    }

    /// ScreenCaptureKit's objects are immutable once listed, so handing them to a task is safe.
    private struct Job: @unchecked Sendable {
        let display: SCDisplay
    }

    private static func shoot(_ job: Job) async -> Shot? {
        let display = job.display
        // Nothing is excluded: open pins belong in the shot (they can be snapped to,
        // copied, saved or pinned again). The message
        // window is closed before the snapshot, so none of Pinch's own is in the way.
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        let scale = pixelScale(of: display.displayID, points: CGFloat(display.width))
        config.width = Int((CGFloat(display.width) * scale).rounded())
        config.height = Int((CGFloat(display.height) * scale).rounded())
        config.showsCursor = false
        do {
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return Shot(monitor: display.frame, image: image)
        } catch {
            log("display \(display.displayID) failed: \(error)")
            return nil
        }
    }

    /// The user only hears how many screens failed; the reason goes to stderr.
    private static func log(_ message: String) {
        FileHandle.standardError.write(Data("capture: \(message)\n".utf8))
    }

    /// Frames of ordinary application windows, topmost first: `CGWindowListCopyWindowInfo`
    /// with `.optionOnScreenOnly` + `.excludeDesktopElements`, keeping layer 0, alpha > 0,
    /// and owner pid != `excludingPID`.
    public static func windowFrames(excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier) -> [Frame] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { window in
            // Layer 0 is normal app windows; this skips menu bars, docks and
            // invisible overlays that would otherwise swallow every hover.
            guard (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let alpha = (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha > 0,
                  let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid != excludingPID,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary
            else { return nil }
            return CGRect(dictionaryRepresentation: bounds)
        }
    }

    /// Backing scale of the display containing a global point (1 if none).
    public static func scale(at point: CGPoint) -> CGFloat {
        var id = CGDirectDisplayID()
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &id, &count) == .success, count > 0 else { return 1 }
        return pixelScale(of: id, points: CGDisplayBounds(id).width)
    }

    /// What the menu bar and Dock leave free of `monitor`, in global top-left points
    /// (NSScreen.visibleFrame flipped); nil when no screen matches.
    public static func visibleFrame(of monitor: Frame) -> Frame? {
        onMain {
            // Cocoa measures up from the primary screen's bottom-left corner.
            guard let primary = NSScreen.screens.first?.frame else { return nil }
            func topLeft(_ r: CGRect) -> CGRect {
                CGRect(x: r.minX, y: primary.height - r.maxY, width: r.width, height: r.height)
            }
            return NSScreen.screens.lazy.compactMap { screen -> Frame? in
                let frame = topLeft(screen.frame)
                guard abs(frame.minX - monitor.minX) <= 1, abs(frame.minY - monitor.minY) <= 1 else { return nil }
                return topLeft(screen.visibleFrame)
            }.first
        }
    }

    /// The pointer in global top-left points.
    public static func cursorPosition() -> CGPoint? {
        CGEvent(source: nil)?.location
    }

    /// Pixels per point of a display, from its current mode (1 if it can't be read).
    private static func pixelScale(of id: CGDirectDisplayID, points: CGFloat) -> CGFloat {
        guard points > 0, let mode = CGDisplayCopyDisplayMode(id) else { return 1 }
        return CGFloat(mode.pixelWidth) / points
    }

    private static func activeDisplayCount() -> UInt32 {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        return count
    }

    /// AppKit's screen list is main-thread state; callers here may be on a worker.
    private static func onMain<T: Sendable>(_ work: @MainActor () -> T) -> T {
        if Thread.isMainThread { return MainActor.assumeIsolated(work) }
        return DispatchQueue.main.sync { MainActor.assumeIsolated(work) }
    }
}
