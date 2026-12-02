import Foundation

/// What to tell the user, in the feedback HUD.
public struct Notice: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// A green check.
        case success
        /// An orange exclamation mark.
        case problem
        /// No mark: a plain readout.
        case plain
        /// No mark: work in progress ("Saving…"). Stays until the result replaces
        /// it, up to `Notice.busyLifetime`.
        case busy
        /// Work in progress with a static grey mark holding the Copy Text glyph
        /// ("Reading text…"), so the text stays put when the result's mark replaces it.
        case reading
        /// A swatch of this colour (0xRRGGBB), for a copied colour.
        case swatch(UInt32)
        /// The small label chip instead of the capsule: a pin's readout, shown here
        /// when the pin is faded so the readout isn't.
        case chip
    }

    public var message: String
    public var kind: Kind

    public init(_ message: String, kind: Kind) {
        self.message = message
        self.kind = kind
    }

    public static func plain(_ message: String) -> Notice { Notice(message, kind: .plain) }
    public static func success(_ message: String) -> Notice { Notice(message, kind: .success) }
    public static func problem(_ message: String) -> Notice { Notice(message, kind: .problem) }
    public static func busy(_ message: String) -> Notice { Notice(message, kind: .busy) }
    public static func chip(_ message: String) -> Notice { Notice(message, kind: .chip) }
    public static func swatch(_ message: String, color: UInt32) -> Notice {
        Notice(message, kind: .swatch(color))
    }

    /// Text recognition under way: `readingText` with its mark.
    public static var reading: Notice { Notice(readingText, kind: .reading) }

    // Messages the app shows and the preview renders, so the two can't drift apart.
    public static let noTextFound = "No text found · clipboard unchanged"
    public static let firstPin = "Pinned · scroll to zoom, right-click for more"
    public static let readingText = "Reading text…"

    /// Every message stays at least this long, then ~55 ms per character for the
    /// longer ones; problems get `problemLifetime` at least. Text is cut at
    /// `maxChars`, so nothing but a busy message stays longer than about 4 s.
    public static let minLifetime: TimeInterval = 1.5
    public static let perChar: TimeInterval = 0.055
    public static let problemLifetime: TimeInterval = 3
    /// A busy message waits for its result to replace it; this only keeps it from
    /// staying forever if the result never comes.
    public static let busyLifetime: TimeInterval = 15
    /// Longer messages (error text) are cut so the card stays on screen.
    public static let maxChars = 70

    /// The message as the card shows it: cut at `maxChars` characters and "…".
    /// Counts characters as the user sees them, so an emoji or accent is never cut in half.
    public var shortened: String {
        guard message.count > Self.maxChars else { return message }
        var cut = String(message.prefix(Self.maxChars))
        while let last = cut.unicodeScalars.last, last.properties.isWhitespace {
            cut.unicodeScalars.removeLast()
        }
        return cut + "…"
    }

    /// How long `notice` should stay up: long enough to read what is shown of it.
    public static func lifetime(for notice: Notice) -> TimeInterval {
        let chars = Double(notice.shortened.count)
        let floor: TimeInterval
        switch notice.kind {
        case .busy, .reading: return busyLifetime
        case .problem: floor = problemLifetime
        default: floor = minLifetime
        }
        return max(perChar * chars, floor)
    }

    /// Whether `self` replaces the result `held` for a capture: a held problem is
    /// only replaced by another problem, so a later success can't bury it.
    public func supersedes(_ held: Notice) -> Bool {
        kind == .problem || held.kind != .problem
    }
}
