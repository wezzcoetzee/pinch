import AppKit
import Testing
@testable import PinchKit

@MainActor
@Suite struct PanelViewTests {
    /// The setup and Settings windows paint through `[unowned self]`, and their
    /// NSWindow can outlive them in the autorelease pool. Painting as the view
    /// leaves that window would reach a freed owner and abort the app.
    @Test func leavingTheWindowDoesNotPaint() {
        let size = CGSize(width: 100, height: 50)
        var painted = 0
        let view = PanelView<Int>(size: size) { _, _ in
            painted += 1
            return Painting(shapes: [], buttons: [], size: size)
        }
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        let attached = painted
        #expect(attached > 0)

        window.contentView = nil
        #expect(painted == attached)
    }
}
