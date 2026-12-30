# Architecture

Pinch is a macOS menu bar app for capturing the screen, marking it up and pinning things above other windows. It is one AppKit process: a thin executable over the `PinchKit` library, with no dependencies beyond Apple's frameworks and no network code. What it does is in the [guide](docs/guide.md), which also covers [how it stays light](docs/guide.md#how-it-stays-light) and the [project layout](docs/guide.md#project-layout).

## Topology

```mermaid
flowchart LR
    keys["HotKeys and TrayMenu"] -->|"Action"| app["AppController"]
    win["Setup and Settings windows"] -->|"Choice"| app
    app -->|"status"| win
    app -->|"read screens"| capture["Capture"]
    capture -->|"screenshot each display"| sck["ScreenCaptureKit"]
    app -->|"snapshot"| overlay["Overlay and Scene"]
    overlay -->|"Outcome"| app
    app -->|"copy or save"| export["Exporter"]
    app -->|"copy text"| ocr["OCR (Vision)"]
    ocr -->|"recognised text"| export
    app -->|"pin"| desk["PinDesk and pin windows"]
    app -->|"Notice"| hud["HUD"]
    export --> out[("Clipboard or Desktop")]
    app -->|"read and write shortcuts"| files[("~/.config/pinch")]
```

| Part | Job | Where (under `Sources/PinchKit/`) |
| --- | --- | --- |
| `AppController` | Owns every other part and routes all actions and results | `AppController.swift` |
| `HotKeys`, `TrayMenu` | The two ways an `Action` starts: a Carbon global hot key, or the menu | `HotKeys.swift`, `TrayMenu.swift` |
| Setup, Settings | Painted windows that show a `Status` and send back a `Choice` | `Onboarding/`, `Settings/` |
| `Capture` | One frozen image per display, and window frames for snapping | `Capture/Capture.swift` |
| `Overlay`, `Scene` | A window per display (`Overlay`) over a window-free state machine (`Scene`) | `Overlay/` |
| `Exporter`, `OCR` | Clipboard, PNG files and on-device text recognition; each returns data or a `Notice`, never touches UI | `Capture/Export.swift`, `Capture/OCR.swift` |
| `PinDesk`, `Pin` | The open pins and the last closed one | `PinDesk.swift`, `Pin/` |
| `HUD` | The one message on screen | `HUD.swift`, `Notice.swift` |
| Config and state | `config.toml` (shortcuts), plus setup progress and the first-capture marker beside it | `Config.swift`, `Onboarding/OnboardingModel.swift` |

## Main flow

```mermaid
sequenceDiagram
    participant U as "User"
    participant A as "AppController"
    participant C as "Capture"
    participant O as "Overlay"
    participant E as "Exporter, OCR or PinDesk"
    U->>A: "shortcut or menu item"
    A->>A: "check Screen Recording, close the HUD"
    A->>C: "snapshot()"
    C-->>A: "one image per display"
    A->>O: "images, window and pin frames, last area"
    U->>O: "select, mark up, choose an export"
    O-->>A: "Outcome"
    A->>O: "close"
    A->>E: "Export"
    E-->>A: "Notice"
    A-->>U: "HUD message"
```

The overlay closes before the export runs, so a new pin is not created underneath it. Copy, save and text recognition run on detached tasks; pins and colour copies happen on the main actor.

## Lifecycle

`AppController` allows different actions depending on where a capture is.

```mermaid
stateDiagram-v2
    state "Idle" as idle
    state "Reading screens" as reading
    state "Overlay open" as open
    [*] --> idle
    idle --> reading: "capture, with Screen Recording granted"
    reading --> open: "at least one screen read"
    reading --> idle: "no screen read, or the overlay failed to open"
    open --> idle: "export, cancel, lost focus or display changed"
```

| State | What other actions do |
| --- | --- |
| Reading screens | All dropped except Quit: a new window or pin would be missing from the frames given to the overlay |
| Overlay open | The capture shortcuts step back like Esc, Pin Clipboard pins the selection, Quit quits, the rest are refused with a message |

## Boundaries and constraints

- **Three coordinate spaces.** `Scene`, annotations and toolbar use per-screen device pixels, top-left origin. Window frames and pin positions use global points, top-left origin. AppKit's bottom-left space is converted only at the AppKit edge. Mixing them puts selections and pins in the wrong place, mostly on multi-display or Retina setups. The convention is written out in [`Scene.swift`](Sources/PinchKit/Overlay/Scene.swift).
- **What is in the snapshot.** Pins are captured on purpose, so they can be snapped to and copied. The HUD is closed first, and a capture started from the menu waits for the menu to close, so neither is frozen into the picture.
- **Results never cover a capture.** A background result that arrives while a capture is under way is held and shown after it closes.
- **A save must not be lost or truncated.** PNGs are written to a hidden `.part` file and renamed without replacing anything. If a save fails, the image goes to the clipboard. Quit waits for background jobs, for at most 5 seconds.
- **Logic stays testable without a screen.** `Scene`, `PinDesk`, `Exporter` and the Onboarding and Settings models run headlessly; windows are layered on top. `Preview/` renders the UI offscreen for tests and [screenshots](docs/guide.md#screenshots).
- **Idle memory.** Full-screen images live only as long as the overlay, and the last closed pin is kept as PNG bytes rather than raw pixels.
- **Build through `bundle.sh`.** A plain SwiftPM binary records the wrong SDK version, so AppKit draws its older look. A stable signing identity also keeps the Screen Recording grant across rebuilds, see the [README](README.md#build).
- **CI and releases are defined elsewhere.** Both workflows call reusable workflows in [`wezzcoetzee/.github`](https://github.com/wezzcoetzee/.github) at `main`, so a change there applies here without a commit. CI runs on pull requests only; a `v*` tag releases through `scripts/release.sh`.

## Key decisions

| Chosen | Instead of | Why |
| --- | --- | --- |
| Carbon `RegisterEventHotKey`, claimed exclusively | A shared claim | A shortcut another app holds is reported rather than shared, and no Accessibility permission is needed. It is shared only when the sole holder is a switched-off macOS shortcut, which would otherwise block ⌃1 and ⌃2 |
| Settings writes `config.toml` ([#2](https://github.com/wezzcoetzee/pinch/pull/2)) | Editing the file and reloading by hand | Shortcuts can be recorded by pressing them, and the window and file never disagree. Only the changed lines are rewritten, so comments survive |
| A parser for one shape of TOML | Accepting and ignoring anything else | A typo is reported instead of silently doing nothing |
| Keep the captured `CGImage` and crop on demand ([#3](https://github.com/wezzcoetzee/pinch/pull/3)) | A full CPU bitmap per display | Saves about 59 MB per 5K display |
| CI on pull requests only ([#4](https://github.com/wezzcoetzee/pinch/pull/4)) | Also on every push to `main` | The merge run repeated the pull request's tests and gated nothing |
