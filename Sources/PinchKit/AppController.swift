import AppKit

/// A picture handed to a worker task. Nothing else touches it meanwhile.
private struct Handoff: @unchecked Sendable {
    let image: CGImage
}

/// The app: the tray, the global shortcuts, and the message on screen. Actions
/// from either are routed through `run`.
@MainActor
public final class AppController: NSObject, NSApplicationDelegate {
    /// A capture started from the tray menu waits this long, so the closing menu isn't in the snapshot.
    static let menuClose: Duration = .milliseconds(200)
    /// Background work shows its busy message only once it has taken this long, so a
    /// quick save is followed by one message, not two.
    static let busyDelay: Duration = .milliseconds(300)
    /// Quit waits at most this long for a save or text recognition to finish.
    static let quitLimit: Duration = .seconds(5)

    /// The background jobs in flight and the message that says so.
    private struct Busy {
        var jobs: Int
        var notice: Notice
        /// Shows the message once it is due; nil while it is up or a capture has cleared it.
        var due: Task<Void, Never>?
    }

    /// The open pins, whether they are hidden, and the last closed one.
    private let desk = PinDesk<Pin>(screens: .system)
    /// The message on screen, if any.
    private var hud: HUD?
    /// The capture overlay, while one is open.
    private var overlay: Overlay?
    /// Whether the screens are being read, before the overlay opens.
    private var snapshotting = false
    /// A capture is under way: the screens are being read or the overlay is open.
    private var capturing: Bool { overlay != nil || snapshotting }
    /// A tray capture waiting for the menu to close. A second click replaces it.
    private var pendingCapture: Task<Void, Never>?
    /// The last exported selection, for reusing its area in the next capture.
    private var lastArea: Frame?
    /// A background result that arrived while a capture was open, shown when it closes
    /// unless something newer replaces it.
    private var held: Notice?
    private var busy: Busy?
    /// The setup window, while it is open.
    private var setup: SetupWindow?
    /// The Settings window, while it is open.
    private var settings: SettingsWindow?
    /// Whether anything has ever been captured (kept across launches), for setup's last step.
    private var captured = Onboarding.capturedBefore()
    /// Set once Quit is waiting for the background jobs.
    private var quitWait: Task<Void, Never>?

    private lazy var hotKeys = HotKeys { [weak self] action in self?.run(action) }
    private lazy var tray = TrayMenu(
        state: { [unowned self] in trayState },
        onAction: { [unowned self] action in choose(action) }
    )

    private var trayState: TrayState {
        TrayState(
            pinCount: desk.pins.count,
            pinsHidden: desk.hidden,
            canRestore: desk.closed != nil,
            registered: hotKeys.registered,
            taken: hotKeys.taken
        )
    }

    /// Runs Pinch as a menu bar app: no Dock icon, no main menu. Returns when it quits.
    public static func run() {
        CrashLog.install()
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let controller = AppController()
        // `delegate` is weak: the controller lives for as long as the app runs.
        app.delegate = controller
        withExtendedLifetime(controller) { app.run() }
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        tray.install()
        loadShortcuts()
        if hotKeys.unavailable {
            // Setup's Shortcuts step is the one place to see what went wrong.
            notify(.problem("Shortcuts unavailable"))
            openSetup(at: .shortcuts)
        } else if let step = Onboarding.resume(screenRecording: Permissions.screenRecordingAllowed) {
            // First launch, or any launch without Screen Recording, opens setup.
            openSetup(at: step)
        }
        // `Pinch --capture`, `Pinch --pin-clipboard`, ...: run actions at launch.
        let requested = CommandLine.arguments.dropFirst().compactMap { argument in
            argument.hasPrefix("--") ? Action(rawValue: String(argument.dropFirst(2))) : nil
        }
        requested.forEach(run)
    }

    public func applicationWillTerminate(_ notification: Notification) {
        desk.closeEverything()
    }

    // MARK: Actions

    /// A tray click. Captures wait for the menu to close first.
    private func choose(_ action: Action) {
        guard action == .capture || action == .captureScreen else { return run(action) }
        pendingCapture?.cancel()
        pendingCapture = Task {
            try? await Task.sleep(for: Self.menuClose)
            guard !Task.isCancelled else { return }
            pendingCapture = nil
            // A shortcut may have opened a capture meanwhile; running again would step it back.
            guard !capturing else { return }
            run(action)
        }
    }

    private func run(_ action: Action) {
        // Global shortcuts reach us while capturing too. Anything that opens a window
        // would take focus and cancel the capture, so only these act.
        // The screens are still being read: the screen read can't be interrupted here, so
        // nothing may open a window or a pin that the overlay's frames would miss.
        // Quit stays available while the screens are being read.
        if action == .quit { return quit() }
        guard !snapshotting else { return }
        let whileCapturing = action == .capture || action == .captureScreen || action == .pinClipboard
        if capturing, !whileCapturing {
            notify(.problem("Finish or cancel the capture first"))
            return
        }
        switch action {
        // While capturing, the shortcut that opened the capture steps back, like Esc.
        case .capture, .captureScreen:
            if let overlay {
                finishCapture(overlay.stepBack())
            } else {
                startCapture(selectingScreen: action == .captureScreen)
            }
        // ⌃2 is global, so while capturing it reaches us here rather than as a key press.
        case .pinClipboard:
            if let overlay {
                finishCapture(overlay.pin())
            } else {
                pinClipboard()
            }
        case .restorePin:
            let notice = desk.restore(make: makePin)
            tray.sync()
            notify(notice)
        case .togglePins:
            let notice = desk.toggleHidden(toggleKeys: { keys(for: .togglePins) })
            tray.sync()
            if let notice { notify(notice) }
        case .closeAllPins:
            let notice = desk.closeAll(restoreKeys: keys(for: .restorePin))
            tray.sync()
            notify(notice)
        case .setUp: openSetup()
        case .settings: openSettings()
        case .quit: quit()
        }
    }

    /// Quits once the background jobs in flight (a save, text recognition) have
    /// finished, so nothing is lost or left as a `.part` file, but not for more than
    /// `quitLimit`. Choosing Quit again doesn't wait.
    private func quit() {
        guard busy != nil, quitWait == nil else { return NSApp.terminate(nil) }
        busy?.notice = .busy("Finishing…")
        scheduleBusyMessage(after: Self.busyDelay)
        quitWait = Task {
            try? await Task.sleep(for: Self.quitLimit)
            if !Task.isCancelled { NSApp.terminate(nil) }
        }
    }

    // MARK: Capture

    /// Reads every screen and opens the overlay over them.
    private func startCapture(selectingScreen: Bool) {
        guard !snapshotting else { return }
        pendingCapture?.cancel()
        pendingCapture = nil
        // The app exits when the jobs finish, which would take the overlay with it.
        if quitWait != nil {
            notify(.problem("Quitting · finishing a save"))
            return
        }
        // Without the permission the capture would only show the wallpaper.
        guard Permissions.screenRecordingAllowed else {
            openSetup(at: .screenRecording)
            return
        }
        // Close any message first so it isn't frozen into the snapshot.
        closeMessage()
        busy?.due?.cancel()
        snapshotting = true
        Task {
            let snapshot = await Capture.snapshot()
            snapshotting = false
            openOverlay(over: snapshot, selectingScreen: selectingScreen)
        }
    }

    private func openOverlay(over snapshot: ScreenSnapshot, selectingScreen: Bool) {
        guard !snapshot.shots.isEmpty else {
            // The permission is on (checked above), so don't blame it.
            return notify(.problem("Capture failed: no screen could be read"))
        }
        // Pins first, the latest (topmost) first, so one can be hover-snapped; Pinch's
        // other windows aren't in `windowFrames`.
        let pinFrames = desk.frames
        do {
            overlay = try Overlay(
                shots: snapshot.shots, frames: pinFrames + Capture.windowFrames(),
                cursor: Capture.cursorPosition(), lastArea: lastArea
            ) { [weak self] in self?.finishCapture($0) }
        } catch {
            logProblem("capture failed: \(error.localizedDescription)")
            return notify(.problem("Capture failed: \(error.localizedDescription)"))
        }
        if selectingScreen { overlay?.selectScreen() }
        if snapshot.failed > 0 {
            let (noun, verb) = snapshot.failed == 1 ? ("screen", "wasn't") : ("screens", "weren't")
            notify(.problem("\(snapshot.failed) \(noun) \(verb) captured and stays uncovered"))
        }
    }

    /// Acts on what ended the capture: closes the overlay, then exports or says why it closed.
    private func finishCapture(_ outcome: Outcome) {
        switch outcome {
        case .continue:
            return
        case .cancel:
            closeOverlay()
        case let .closed(reason):
            // Closed for a reason the user should hear: cancel, then say why.
            closeOverlay()
            notify(.problem(reason))
        case let .export(export):
            if let area = overlay?.area { lastArea = area }
            // Close the overlay first so a new pin isn't created underneath it.
            closeOverlay()
            run(export)
        }
        showHeldIfIdle()
    }

    private func closeOverlay() {
        overlay?.close()
        overlay = nil
    }

    /// Does what the capture asked for. The slow exports run in the background and
    /// report on their own.
    private func run(_ export: Export) {
        // Nil for the background exports, which report on their own.
        let notice: Notice?
        switch export {
        case let .copy(image):
            copy(image)
            notice = nil
        case let .save(image):
            save(image)
            notice = nil
        case let .copyColor(text, color):
            var copied = Exporter.copyText(text, message: "Copied \(text)")
            if copied.kind == .success { copied.kind = .swatch(color) }
            notice = copied
        case let .recogniseText(image):
            recogniseText(image)
            notice = nil
        case let .pin(image, at, scale):
            notice = openPin(PinSeed(image: image, at: at, scale: scale))
        // The card opens at the cursor, which may be near the screen's edge.
        case let .pinColor(color, at, scale):
            if let card = Cards.swatch(color, scale: scale, dark: Self.darkMode) {
                notice = openPin(PinSeed(image: card, at: at, scale: scale, isCard: true), fitted: true)
            } else {
                notice = .problem("Couldn't pin")
            }
        }
        // Setup's "First capture done" waits for an export that worked (a background
        // one counts as soon as it starts: it can't be known yet).
        if !captured, notice?.kind != .problem {
            captured = true
            Onboarding.recordCapture()
            refreshSetup()
            // The overlay has closed and the user is in another app: bring the tick forward.
            setup?.show()
        }
        if let notice { notify(notice) }
    }

    /// Copies `image` to the clipboard in the background so encoding a large PNG doesn't stall the UI.
    private func copy(_ image: CGImage) {
        let job = Handoff(image: image)
        inBackground(.busy("Copying…")) { Exporter.copy(job.image) }
    }

    /// Saves `image` to the Desktop in the background.
    private func save(_ image: CGImage) {
        let job = Handoff(image: image)
        inBackground(.busy("Saving…")) { Exporter.save(job.image) }
    }

    /// Reads the text in `image` and copies it. Recognition takes up to a second.
    private func recogniseText(_ image: CGImage) {
        let job = Handoff(image: image)
        inBackground(.reading) {
            guard let text = OCR.recognise(job.image) else {
                logProblem("no text found")
                return .problem(Notice.noTextFound)
            }
            return Exporter.copyText(text, message: Exporter.textSummary(text))
        }
    }

    // MARK: Pins

    private static var darkMode: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// What runs `action`: its shortcut, else its menu item.
    private func keys(for action: Action) -> String {
        if let shortcut = hotKeys.registered.first(where: { $0.action == action })?.shortcut {
            return shortcut.display
        }
        return "\(action.menuText(pinsHidden: desk.hidden)) in the menu bar"
    }

    /// Pins the clipboard's image, text or colour at the pointer.
    private func pinClipboard() {
        let cursor = Capture.cursorPosition() ?? CGPoint(x: 100, y: 100)
        let scale = Capture.scale(at: cursor)
        guard let card = ClipboardContent.pinCard(scale: scale, dark: Self.darkMode) else {
            return notify(ClipboardContent.unsupported)
        }
        notify(openPin(PinSeed(image: card.image, at: cursor, scale: card.scale, isCard: card.isCard), fitted: true))
    }

    /// Opens a new pin and says so, or says it couldn't.
    private func openPin(_ seed: PinSeed, fitted: Bool = false) -> Notice {
        let notice = desk.open(fitted ? PinScreens.system.fit(seed) : seed, make: makePin)
        tray.sync()
        return notice ?? .problem("Couldn't pin")
    }

    /// A pin window for `seed`, wired to the app's commands.
    private func makePin(_ seed: PinSeed) -> Pin {
        let pin = Pin(seed: seed)
        pin.onCommand = { [weak self, weak pin] command in
            guard let self, let pin else { return }
            run(command, on: pin)
        }
        return pin
    }

    /// The commands a pin leaves to the app. The rest it does itself.
    private func run(_ command: PinCommand, on pin: Pin) {
        switch command {
        case .copy: copy(pin.image)
        case .copyText: recogniseText(pin.image)
        case .save: save(pin.image)
        case .close:
            let notice = desk.close(pin, restoreKeys: keys(for: .restorePin))
            tray.sync()
            if let notice { notify(notice) }
        case .rotate, .toggleLock, .actualSize: pin.perform(command)
        }
    }

    // MARK: Background work

    /// Runs `work` on a worker and shows the notice it returns. Slow work (recognition,
    /// encoding a big PNG) must not hold up the main thread. `busy` shows if the work
    /// takes longer than `busyDelay`, and stays while any job is running.
    private func inBackground(_ busyNotice: Notice, work: @escaping @Sendable () -> Notice) {
        busy = Busy(jobs: (busy?.jobs ?? 0) + 1, notice: busyNotice, due: busy?.due)
        scheduleBusyMessage(after: Self.busyDelay)
        Task {
            let notice = await Task.detached(priority: .userInitiated, operation: work).value
            finishedJob(notice)
        }
    }

    private func finishedJob(_ notice: Notice) {
        // The last result ends the busy message. Until then it returns once this
        // result has been up for its time, unless a capture is open.
        if let current = busy {
            if current.jobs > 1 {
                busy?.jobs -= 1
                if capturing {
                    busy?.due?.cancel()
                    busy?.due = nil
                } else {
                    scheduleBusyMessage(after: .seconds(Notice.lifetime(for: notice)))
                }
            } else {
                current.due?.cancel()
                busy = nil
            }
        }
        if quitWait != nil, busy == nil {
            NSApp.terminate(nil)
        } else if capturing {
            // It would sit on the capture's own hints; the newest waits.
            if held.map(notice.supersedes) ?? true { held = notice }
        } else {
            notify(notice)
        }
    }

    private func scheduleBusyMessage(after delay: Duration) {
        busy?.due?.cancel()
        busy?.due = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, let notice = busy?.notice else { return }
            busy?.due = nil
            notify(notice)
        }
    }

    // MARK: Shortcuts

    /// (Re)registers the configured shortcuts and shows them in the tray menu, setup
    /// and Settings. Returns what went wrong, in a few words each.
    @discardableResult
    private func loadShortcuts() -> [String] {
        let problems = hotKeys.reload()
        tray.rebuild()
        refreshSetup()
        refreshSettings()
        return problems
    }

    /// Opens the config file in the default text editor, creating it first if
    /// needed, or says why it couldn't.
    private func openConfig() {
        do {
            let url = try Config.createIfMissing()
            let open = Process()
            open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            open.arguments = ["-t", url.path]
            try open.run()
            open.waitUntilExit()
            if open.terminationStatus != 0 { throw CocoaError(.fileReadUnknown) }
        } catch {
            logProblem("could not open \(Config.path().path): \(error)")
            notify(.problem("Couldn't open config.toml"))
        }
    }

    /// Writes shortcut changes into the config file and loads them, or says why it couldn't.
    @discardableResult
    private func write(_ changes: [(id: String, shortcut: Shortcut?)]) -> Bool {
        defer { loadShortcuts() }
        do {
            try Config.setShortcuts(changes)
            return true
        } catch {
            logProblem("could not update \(Config.path().path): \(error)")
            notify(.problem("Couldn't save config.toml"))
            return false
        }
    }

    /// Writes the ⌥ alternative of every taken ⌃ shortcut, for setup and Settings.
    private func useAlternatives() {
        let wroteAll = Onboarding.useAlternatives(for: hotKeys.taken)
        loadShortcuts()
        if let notice = Onboarding.alternativesNotice(wroteAll: wroteAll, stillTaken: hotKeys.taken) {
            notify(notice)
        }
    }

    private func openScreenRecordingSettings() {
        if !Permissions.openScreenRecordingSettings() {
            notify(.problem("Couldn't open System Settings · open it from the Apple menu"))
        }
    }

    // MARK: Settings

    private var settingsStatus: Settings.Status {
        Settings.status(
            registered: hotKeys.registered, taken: hotKeys.taken,
            screenRecording: Permissions.screenRecordingAllowed, launchAtLogin: LoginItem.isEnabled,
            version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
            configProblem: Config.load().problem)
    }

    private func refreshSettings() {
        settings?.update(settingsStatus)
    }

    private func openSettings() {
        if let settings { return settings.show() }
        settings = SettingsWindow(status: settingsStatus) { [weak self] in self?.onSettings($0) }
    }

    private func onSettings(_ choice: Settings.Choice) {
        switch choice {
        case let .set(action, shortcut):
            let changes = Settings.changes(setting: action, to: shortcut, current: hotKeys.registered + hotKeys.taken)
            let moved = changes.dropFirst().compactMap { Action(rawValue: $0.id)?.label }
            if write(changes), let shortcut, !moved.isEmpty {
                notify(.success("\(shortcut.display) moved from \(moved.joined(separator: ", "))"))
            }
        // Pinch lets go of its shortcuts while one is recorded, so pressing ⌃1 records
        // ⌃1 instead of starting a capture.
        case .startedRecording: hotKeys.pause()
        case .stoppedRecording: loadShortcuts()
        case .useAlternatives: useAlternatives()
        case .openScreenRecording: openScreenRecordingSettings()
        case .toggleLaunchAtLogin: toggleLaunchAtLogin()
        case .runSetup: openSetup(at: .welcome)
        case .openConfig: openConfig()
        case .restoreDefaults: write(Settings.defaults)
        // Back from System Settings or the config file: read both again.
        case .refresh: loadShortcuts()
        case .close: settings = nil
        }
    }

    // MARK: Setup

    /// What setup shows: the permission, each shortcut and whether it works.
    private var setupStatus: Onboarding.Status {
        Onboarding.status(
            registered: hotKeys.registered, taken: hotKeys.taken,
            screenRecording: Permissions.screenRecordingAllowed, captured: captured
        )
    }

    private func refreshSetup() {
        setup?.update(setupStatus)
    }

    /// Shows setup, at `step` or wherever it last stopped.
    private func openSetup(at step: Onboarding.Step? = nil) {
        if let setup {
            setup.show(step: step)
            return
        }
        let step = step ?? Onboarding.resume(screenRecording: Permissions.screenRecordingAllowed) ?? .welcome
        setup = SetupWindow(step: step, status: setupStatus) { [weak self] in self?.onSetup($0) }
    }

    private func onSetup(_ choice: Onboarding.Choice) {
        switch choice {
        case .openSettings: openScreenRecordingSettings()
        case .restart:
            // Quit only once the new copy is on its way: otherwise nothing would be left running.
            do {
                try Relaunch.start()
                NSApp.terminate(nil)
            } catch {
                logProblem("could not restart: \(error)")
                notify(.problem("Couldn't restart · reopen Pinch from Applications"))
            }
        case .useAlternatives: useAlternatives()
        case .changeShortcuts: openSettings()
        // Back from System Settings or the config file: re-check both.
        case .refresh: loadShortcuts()
        case .finish:
            Onboarding.finish()
            setup = nil
        case .close: setup = nil
        }
    }

    // MARK: Login item

    /// Adds Pinch to the login items or takes it off, from whatever the system says
    /// now. The switch in Settings shows it worked; only a failure gets a message.
    private func toggleLaunchAtLogin() {
        do {
            try LoginItem.setEnabled(LoginItem.isEnabled != true)
        } catch {
            notify(.problem("Launch at Login: \(error.message)"))
        }
        // Put the switch back to the truth.
        refreshSettings()
    }

    // MARK: Messages

    /// Shows `notice` at the bottom of the screen the pointer is on, replacing any message still up.
    private func notify(_ notice: Notice) {
        // Newer than a result held for the capture, unless that capture is still open or
        // the held result is a problem this one doesn't supersede.
        if !capturing, held.map(notice.supersedes) ?? true { held = nil }
        closeMessage()
        let message = HUD(notice, at: .screen(under: NSEvent.mouseLocation))
        message.onClose = { [weak self, weak message] in
            guard let self, hud === message else { return }
            hud = nil
            showHeldIfIdle()
        }
        hud = message
    }

    private func closeMessage() {
        hud?.onClose = nil
        hud?.close()
        hud = nil
    }

    /// The capture closed without a message of its own: shows what it held back, once
    /// any message that kept a held problem waiting has gone.
    private func showHeldIfIdle() {
        guard !capturing, hud == nil, let notice = held else { return }
        held = nil
        notify(notice)
    }
}
