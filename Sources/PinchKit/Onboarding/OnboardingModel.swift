import Foundation

// What each setup step says and does, its saved
// progress, and the one-click move of Pinch's shortcuts to Option. Nothing here
// draws or touches a window, so tests drive it directly; `OnboardingLayout` places
// it and `SetupWindow` shows it.

/// First-run setup: a four-step window that walks through what Pinch needs.
///
/// Welcome, Screen Recording, Shortcuts, Try it. Progress is saved after every step,
/// because granting Screen Recording makes macOS restart Pinch, and setup should
/// carry on where it left off. The window only describes what it shows; the app does
/// the work behind each `Choice` and keeps the `Status` up to date.
public enum Onboarding {
    public enum Step: CaseIterable, Equatable, Sendable {
        case welcome, screenRecording, shortcuts, tryIt

        /// What the progress file holds while this step is the one to resume at.
        var id: String {
            switch self {
            case .welcome: "welcome"
            case .screenRecording: "screen-recording"
            case .shortcuts: "shortcuts"
            case .tryIt: "try-it"
            }
        }

        var index: Int { Self.allCases.firstIndex(of: self) ?? 0 }
        var canGoBack: Bool { self != .welcome }

        /// The step `by` places on, held to the first and last.
        func offset(_ by: Int) -> Step {
            Self.allCases[min(max(index + by, 0), Self.allCases.count - 1)]
        }
    }

    /// What the app currently knows, shown by the window.
    public struct Status: Equatable, Sendable {
        public var screenRecording: Bool
        public var shortcuts: [ShortcutRow]
        /// The first working capture shortcut, if any.
        public var capture: CaptureKeys?
        /// Whether a capture has ever been exported, as `capturedBefore` reports at
        /// launch and the app updates after each one.
        public var captured: Bool

        public init(screenRecording: Bool, shortcuts: [ShortcutRow], capture: CaptureKeys?, captured: Bool) {
            self.screenRecording = screenRecording
            self.shortcuts = shortcuts
            self.capture = capture
            self.captured = captured
        }
    }

    public struct CaptureKeys: Equatable, Sendable {
        public var keys: String
        /// Captures the whole screen rather than a dragged region.
        public var wholeScreen: Bool

        public init(keys: String, wholeScreen: Bool) {
            self.keys = keys
            self.wholeScreen = wholeScreen
        }
    }

    /// One shortcut in the list: its action's name and how its keys read ("⌃1").
    public struct ShortcutRow: Equatable, Sendable {
        public var label: String
        public var keys: String
        /// False when another app already holds it.
        public var ok: Bool

        public init(label: String, keys: String, ok: Bool) {
            self.label = label
            self.keys = keys
            self.ok = ok
        }
    }

    /// Something the window asks the app to do.
    public enum Choice: Equatable, Sendable {
        case openSettings
        case restart
        case useAlternatives
        /// Opens Pinch's Settings window, where shortcuts are recorded.
        case changeShortcuts
        /// The window regained focus, so the status may be stale.
        case refresh
        /// Setup is complete; don't show it again.
        case finish
        /// Closed part-way; setup resumes next launch.
        case close
    }
}

// MARK: - Status from the app

extension Onboarding {
    /// What setup shows: the permission, each shortcut in menu order and whether it
    /// works, and the first working capture shortcut.
    public static func status(
        registered: [Binding], taken: [Binding], screenRecording: Bool, captured: Bool
    ) -> Status {
        let shortcuts = Action.allCases.compactMap { action -> ShortcutRow? in
            if let binding = registered.first(where: { $0.action == action }) {
                return ShortcutRow(label: action.label, keys: binding.shortcut.display, ok: true)
            }
            if let binding = taken.first(where: { $0.action == action }) {
                return ShortcutRow(label: action.label, keys: binding.shortcut.display, ok: false)
            }
            return nil
        }
        let capture = [Action.capture, .captureScreen].lazy
            .compactMap { action in registered.first { $0.action == action } }
            .first
            .map { CaptureKeys(keys: $0.shortcut.display, wholeScreen: $0.action == .captureScreen) }
        return Status(screenRecording: screenRecording, shortcuts: shortcuts, capture: capture, captured: captured)
    }
}

// MARK: - Moving to Option

extension Onboarding {
    /// ⌃1 becomes ⌥1: the same key, with Option in place of Control. Nil for a
    /// shortcut without ⌃, which has nothing to swap; Settings is its way out.
    public static func alternative(to shortcut: Shortcut) -> Shortcut? {
        guard shortcut.modifiers.contains(.control) else { return nil }
        return Shortcut(modifiers: shortcut.modifiers.subtracting(.control).union(.option), key: shortcut.key)
    }

    /// Writes the ⌥ alternative of every taken ⌃ shortcut into the config file,
    /// keeping the rest of it. False if any write failed. The app reloads its
    /// shortcuts afterwards.
    @discardableResult
    public static func useAlternatives(
        for taken: [Binding], template: String = Config.template, at url: URL = Config.path()
    ) -> Bool {
        var wroteAll = true
        for binding in taken {
            guard let alternative = alternative(to: binding.shortcut) else { continue }
            do {
                try Config.setShortcut(binding.action.rawValue, to: alternative, template: template, at: url)
            } catch {
                logProblem("could not update \(url.path): \(error)")
                wroteAll = false
            }
        }
        return wroteAll
    }

    /// What to tell the user once the shortcuts were reloaded after `useAlternatives`.
    /// The ⌥ keys may be held too: say so instead of repeating the same offer.
    public static func alternativesNotice(wroteAll: Bool, stillTaken: [Binding]) -> Notice? {
        if !wroteAll { return .problem("Couldn't write config.toml") }
        guard !stillTaken.isEmpty else { return nil }
        let verb = stillTaken.count == 1 ? "is" : "are"
        return .problem("\(stillTaken.map(\.shortcut.display).joined(separator: ", ")) \(verb) in use too")
    }

    /// The label for switching clashing shortcuts to Option, naming the keys it
    /// sets ("Use ⌥1 and ⌥2"). Past two keys it stays short rather than wide. Only
    /// ⌃ shortcuts count, since those are what the app rewrites; with none there is
    /// nothing to offer.
    static func alternativesLabel(_ shortcuts: [ShortcutRow]) -> String? {
        let keys = shortcuts
            .filter { !$0.ok && $0.keys.contains("⌃") }
            .map { $0.keys.replacingOccurrences(of: "⌃", with: "⌥") }
        switch keys.count {
        case 0: return nil
        case 1: return "Use \(keys[0])"
        case 2: return "Use \(keys[0]) and \(keys[1])"
        default: return "Use ⌥ Instead"
        }
    }
}

// MARK: - Saved progress

extension Onboarding {
    // Kept beside the config so setup survives restarts. Every function takes the
    // directory so tests can use a scratch one.

    private static func progressURL(_ dir: URL) -> URL { dir.appendingPathComponent("onboarding") }

    /// Marks that a capture has been exported, so setup can tell a returning user
    /// from a new one.
    private static func capturedURL(_ dir: URL) -> URL { dir.appendingPathComponent("captured") }

    /// Writes `contents` into the config dir; failures are only logged, as nothing
    /// here is worth interrupting the user for.
    private static func save(_ contents: String, to url: URL, what: String) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: url, atomically: false, encoding: .utf8)
        } catch {
            logProblem("could not save \(what): \(error)")
        }
    }

    static func saveProgress(_ step: Step, in dir: URL = Config.dir()) {
        save(step.id, to: progressURL(dir), what: "setup progress")
    }

    /// Setup is complete.
    public static func finish(in dir: URL = Config.dir()) {
        save("done", to: progressURL(dir), what: "setup progress")
    }

    /// Whether a capture was ever exported, in this launch or an earlier one.
    public static func capturedBefore(in dir: URL = Config.dir()) -> Bool {
        FileManager.default.fileExists(atPath: capturedURL(dir).path)
    }

    /// Remembers the first exported capture; later calls do nothing.
    public static func recordCapture(in dir: URL = Config.dir()) {
        if !capturedBefore(in: dir) { save("yes", to: capturedURL(dir), what: "first capture") }
    }

    /// The step to open at launch, or nil when setup is done and still holds.
    public static func resume(screenRecording: Bool, in dir: URL = Config.dir()) -> Step? {
        let progress = try? String(contentsOf: progressURL(dir), encoding: .utf8)
        return resume(from: progress?.trimmingCharacters(in: .whitespacesAndNewlines), screenRecording: screenRecording)
    }

    static func resume(from progress: String?, screenRecording: Bool) -> Step? {
        switch progress {
        // A rebuild or reset can revoke the permission after setup finished.
        case "done": screenRecording ? nil : .screenRecording
        case let id?: Step.allCases.first { $0.id == id } ?? .welcome
        case nil: .welcome
        }
    }
}

// MARK: - What each step says

extension Onboarding {
    enum Mark: Equatable {
        case done, problem, waiting
        /// A neutral pointer to something worth knowing, not a status.
        case tip
    }

    struct Row: Equatable {
        var mark: Mark
        var title: String
        var detail: String?
        var keys: String?

        init(_ mark: Mark, _ title: String, detail: String? = nil, keys: String? = nil) {
            self.mark = mark
            self.title = title
            self.detail = detail
            self.keys = keys
        }
    }

    enum Target: Equatable {
        case next, back
        case step(Step)
        case choice(Choice)
    }

    enum Style: Equatable {
        case primary, secondary, plain
    }

    struct Button: Equatable {
        var label: String
        var style: Style
        var target: Target

        init(_ label: String, _ style: Style, _ target: Target) {
            self.label = label
            self.style = style
            self.target = target
        }
    }

    /// What to try after the first capture. The first two keys only work inside a
    /// capture (the caption says so); the restore row is the exception, so it says
    /// it works any time, naming the working Restore Last Pin shortcut or pointing
    /// at the menu when it has none.
    static func tipRows(_ shortcuts: [ShortcutRow]) -> [Row] {
        let restore: Row
        if let keys = shortcuts.first(where: { $0.label == Action.restorePin.label && $0.ok })?.keys {
            restore = Row(.tip, "Bring back a closed pin, any time", keys: keys)
        } else {
            restore = Row(.tip, "Bring back a closed pin from the menu bar")
        }
        return [
            Row(.tip, "Pin it instead of copying", keys: "P"),
            Row(.tip, "Copy the text in it", keys: "⇧T"),
            restore,
        ]
    }

    /// The Try It row for shortcuts that are taken, naming up to two of them
    /// ("⌃1 and ⌃2 belong to another app") so the user needn't go back to find out.
    static func clashTitle(_ shortcuts: [ShortcutRow]) -> String {
        let taken = shortcuts.filter { !$0.ok }.map(\.keys)
        switch taken.count {
        case 1: return "\(taken[0]) belongs to another app"
        case 2: return "\(taken[0]) and \(taken[1]) belong to another app"
        default: return "Some shortcuts belong to another app"
        }
    }

    /// One step as the window shows it.
    struct Page: Equatable {
        var title: String
        var body: String
        var rows: [Row] = []
        var callout: String?
        /// Right-aligned footer buttons, in drawing order.
        var buttons: [Button]

        /// What Return does: the primary button, which is drawn last. A step without
        /// one (Try It before the first capture, with working shortcuts) ignores
        /// Return, so a stray key can't end setup.
        var defaultTarget: Target? {
            buttons.last.flatMap { $0.style == .primary ? $0.target : nil }
        }

        /// What right arrow does: go to the next step (Next, or the Skip that does
        /// so). The last step has none, so it never finishes setup by accident.
        var forwardTarget: Target? {
            buttons.contains { $0.target == .next } ? .next : nil
        }

        static func make(_ step: Step, _ status: Status) -> Page {
            let allShortcutsOK = status.shortcuts.allSatisfy(\.ok)
            // The window is a fixed height, so a long list shows its first rows only.
            let shownShortcuts = status.shortcuts.count > Onboarding.maxShortcutRows ? Onboarding.maxShortcutRows - 1 : status.shortcuts.count
            let hiddenShortcuts = status.shortcuts.count - shownShortcuts
            let recordingRow = status.screenRecording
                ? Row(.done, "Screen Recording is on")
                : Row(.problem, "Screen Recording is off", detail: "Until it is, captures only show your wallpaper.")
            switch step {
            case .welcome:
                return Page(
                    title: "Welcome to Pinch",
                    body: "Capture, mark up and pin screenshots from your menu bar. Setup takes about a minute: "
                        + "one permission, a quick check of your shortcuts, then your first capture.",
                    callout: "Pinch lives in the menu bar, near the clock. You can come back here any time "
                        + "with Set Up Pinch… in its menu.",
                    buttons: [Button("Get Started", .primary, .next)])

            case .screenRecording:
                return Page(
                    title: "Let Pinch see your screen",
                    body: "macOS calls this Screen Recording. Pinch only looks at the screen when you take a "
                        + "capture, and nothing leaves your Mac.",
                    rows: [recordingRow],
                    callout: status.screenRecording
                        ? nil
                        : "In System Settings, turn on Pinch. macOS then asks to quit and reopen it, and setup "
                            + "carries on from here. If you've turned it on and this still says off, use Restart Pinch.",
                    buttons: status.screenRecording
                        ? [Button("Continue", .primary, .next)]
                        // macOS may only report a new grant after a restart, so offer
                        // one. Skip lets setup go on without it (captures then show
                        // only the wallpaper, which the next steps say).
                        : [
                            Button("Skip", .plain, .next),
                            Button("Restart Pinch", .secondary, .choice(.restart)),
                            Button("Open System Settings", .primary, .choice(.openSettings)),
                        ])

            case .shortcuts:
                let alternatives = alternativesLabel(status.shortcuts)
                return Page(
                    title: "Your shortcuts",
                    body: allShortcutsOK
                        ? "These work in any app. Settings… in the menu changes them any time."
                        : "Some of these already belong to another app, so pressing them reaches it instead of "
                            + "Pinch. PixPin, for one, uses the same defaults.",
                    rows: status.shortcuts.prefix(shownShortcuts).map {
                        Row(
                            $0.ok ? .done : .problem, $0.label,
                            detail: $0.ok ? nil : "In use by another app", keys: $0.keys)
                    },
                    callout: hiddenShortcuts > 0
                        ? "\(hiddenShortcuts) more shortcuts are in Settings… in the menu." : nil,
                    buttons: allShortcutsOK
                        ? [
                            Button("Change Shortcuts…", .secondary, .choice(.changeShortcuts)),
                            Button("Continue", .primary, .next),
                        ]
                        // Without ⌃ keys to swap, editing is the only fix, so it leads.
                        : [
                            Button("Skip", .plain, .next),
                            Button("Change Shortcuts…", alternatives == nil ? .primary : .secondary, .choice(.changeShortcuts)),
                        ] + (alternatives.map { [Button($0, .primary, .choice(.useAlternatives))] } ?? []))

            case .tryIt:
                let body: String
                switch status.capture {
                case let capture? where !capture.wholeScreen:
                    body = "Press \(capture.keys), click a window or drag over anything, then press Return to copy it."
                case let capture?:
                    body = "Press \(capture.keys) to capture the screen, then press Return to copy it."
                case nil:
                    body = "Choose Capture from the menu bar icon, click a window or drag over anything, "
                        + "then press Return to copy it."
                }
                let finish = Target.choice(.finish)
                var buttons: [Button] = []
                if !status.captured { buttons.append(Button("Skip", .plain, finish)) }
                if !allShortcutsOK {
                    // Until the first capture works, fixing the clash is the next
                    // move; afterwards Done is.
                    buttons.append(Button("Review Shortcuts", status.captured ? .secondary : .primary, .step(.shortcuts)))
                }
                if status.captured { buttons.append(Button("Done", .primary, finish)) }
                return Page(
                    title: "Try it now",
                    body: body,
                    rows: [
                        recordingRow,
                        allShortcutsOK
                            ? Row(.done, "Shortcuts are ready")
                            : Row(.problem, clashTitle(status.shortcuts)),
                        status.captured
                            ? Row(.done, "First capture done")
                            : Row(.waiting, "Waiting for your first capture"),
                    ] + tipRows(status.shortcuts),
                    buttons: buttons)
            }
        }
    }
}

// MARK: - Keys and pointer

extension Onboarding {
    /// The keys setup reacts to; the window maps key events onto these.
    enum Key: Equatable {
        case enter, left, right, escape
        /// A letter key, lower case.
        case character(String)
    }

    /// What a key does: Return takes the primary button, ← and → step through
    /// setup, and Esc or ⌘W close it like the close button.
    static func keyTarget(_ step: Step, _ page: Page, key: Key, command: Bool) -> Target? {
        switch key {
        case .enter: page.defaultTarget
        case .left: step.canGoBack ? .back : nil
        case .right: page.forwardTarget
        case .escape: .choice(.close)
        case .character(let c) where command && c.lowercased() == "w": .choice(.close)
        case .character: nil
        }
    }

    typealias Placed = (frame: IRect, target: Target)

    // Generic over the target so the Settings window's buttons work the same way.

    /// The button under `at`; the first one listed wins where they overlap.
    static func buttonAt<T: Equatable>(_ buttons: [(frame: IRect, target: T)], _ at: Px?) -> T? {
        guard let at else { return nil }
        return buttons.first { $0.frame.contains(at) }?.target
    }

    /// Where hover shows. While a button is held only it lights up, so sliding off
    /// it shows that releasing will do nothing.
    static func litCursor<T: Equatable>(_ buttons: [(frame: IRect, target: T)], cursor: Px?, armed: T?) -> Px? {
        guard let cursor else { return nil }
        guard let armed else { return cursor }
        return buttonAt(buttons, cursor) == armed ? cursor : nil
    }

    /// The target a release acts on: the armed button, if the pointer is still over it.
    static func releasedOn<T: Equatable>(_ buttons: [(frame: IRect, target: T)], cursor: Px?, armed: T?) -> T? {
        guard let armed, buttonAt(buttons, cursor) == armed else { return nil }
        return armed
    }
}

// MARK: - A setup in progress

extension Onboarding {
    /// Where setup stands: the step shown and what the app last told it. Moving
    /// between steps saves progress, unless setup was finished; opening setup on
    /// demand doesn't, so it never undoes a finished setup.
    struct Session {
        var step: Step
        var status: Status
        var dir: URL = Config.dir()

        /// Moves to `step` and remembers it, unless setup was already finished.
        mutating func go(_ step: Step) {
            self.step = step
            let saved = try? String(contentsOf: progressURL(dir), encoding: .utf8)
            if saved?.trimmingCharacters(in: .whitespacesAndNewlines) != "done" { saveProgress(step, in: dir) }
        }

        /// Does what a button or key asks: moves between steps, or hands back the
        /// `Choice` for the app to carry out.
        mutating func activate(_ target: Target) -> Choice? {
            switch target {
            case .next: go(step.offset(1))
            case .back: go(step.offset(-1))
            case .step(let step): go(step)
            case .choice(let choice): return choice
            }
            return nil
        }

        var page: Page { .make(step, status) }
    }
}
