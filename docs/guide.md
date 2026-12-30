# Pinch guide

Everything Pinch does, every key, and how it is put together. The [README](../README.md) covers install and build.

- [First launch and setup](#first-launch-and-setup)
- [Global shortcuts](#global-shortcuts)
- [Capturing](#capturing)
- [Pins](#pins)
- [Menu bar menu](#menu-bar-menu)
- [Settings](#settings)
- [Shortcuts config](#shortcuts-config)
- [How it stays light](#how-it-stays-light)
- [Project layout](#project-layout)

## First launch and setup

The first launch opens **Set Up Pinch**, four short steps:

1. **Welcome.**
2. **Screen Recording.** The permission lets Pinch read the screen; without it captures only show your wallpaper. The step opens the right page of System Settings. macOS usually asks to quit and reopen Pinch once it is granted, and setup carries on from the same step. If you turned it on and the step still says off, use *Restart Pinch*.
3. **Shortcuts.** Shows each global shortcut and whether another app already holds it. A macOS shortcut that's switched off doesn't count: with two desktops, the hidden "Switch to Desktop 1" and "2" sit on ⌃1 and ⌃2, so Pinch shares those keys with macOS. If one is taken, *Use ⌥…* writes the ⌥ alternative into your config (⌃1 becomes ⌥1, ⌃⇧1 becomes ⌥⇧1, and so on) and reloads, and *Change Shortcuts…* opens [Settings](#settings) for anything else.
4. **Try it.** Press the capture shortcut and make a first capture. It lists the keys worth knowing while capturing.

<img src="appstore/6-setup.png" width="70%" alt="Two steps of the setup window: Your shortcuts, and Try it now">

Return takes the highlighted button, ← and → step back and forward, and Esc or ⌘W closes setup, which resumes where it left off next launch. Reopen it any time from the menu bar with **Set Up Pinch…**.

Run from the app bundle, the permission belongs to Pinch. Run from a terminal, it belongs to the terminal app. Pinch asks only for Screen Recording, though macOS may also ask to allow Desktop access the first time you save there.

## Global shortcuts

| Shortcut | Action |
| --- | --- |
| ⌃1 | Capture |
| ⌃⇧1 | Capture the whole screen under the cursor |
| ⌃2 | Pin the clipboard (an image, text, or a `#RRGGBB` colour) |
| ⌃3 | Restore the last closed pin |

They can all be changed in [Settings](#settings). Every copy, save, pin or failure is confirmed by a short message at the bottom of the screen. If a save fails, the capture is copied to the clipboard instead.

## Capturing

The top strip shows each tool’s key beneath its icon. The second strip holds Pin, Copy Text, Save, Copy and Cancel. Hover for the name and shortcut. When space is tight, the strips can collapse into one row to stay clear of the selection. Until you start, a hint along the bottom of the screen lists the main keys. A loupe follows the cursor, magnifying the pixels under it and labelling their colour as HEX and RGB.

<img src="appstore/3-loupe.png" width="70%" alt="The loupe showing the pixels under the cursor, with their HEX and RGB colour">

| While capturing | |
| --- | --- |
| Click | Select the window under the cursor |
| Drag | Select a region. Drag its edges to resize (with a tool on too) or its inside to move it. A press outside starts a new selection; with markup drawn the first one only warns |
| R O A D H M N T | Rect, Oval, Arrow, Pen (draw), Highlighter, Mosaic, Number step, Text. With nothing selected, a tool key first selects the window under the cursor. With Text on, click a label to edit it again |
| 1–6 | Pick a colour (the colour button shows it) |
| Scroll | Stroke or text size while a tool is active; the size shows above the selection |
| ⌘V | Paste text into a text label |
| ⌘Z / ⇧⌘Z | Undo / redo |
| Return / ⌘C / double-click | Copy and close (with nothing selected, Return and ⌘C copy the window under the cursor) |
| ⌘S | Save to the Desktop, as `Pinch YYYY-MM-DD at HH.MM.SS.png` (likewise the window under the cursor if nothing is selected) |
| P / ⌘2 / the Pin Clipboard shortcut (⌃2) | Pin the selection, or the colour under the cursor if nothing is selected |
| C / ⇧C | Copy the colour under the loupe as HEX / RGB (with markup drawn it asks you to copy or clear the markup first) |
| ⇧T | Copy the text in the selection, or in the window under the cursor (on-device text recognition with Apple's Vision framework; also a toolbar button) |
| L | Reselect the area of the last capture |
| Arrows (⇧ for 10 px) | Nudge the selection. With ⌥, grow or shrink it from the bottom-right corner |
| Esc / right-click / the Capture shortcut again | Back out one step: the text, the tool, then cancel (right-click clears the selection instead). With markup drawn, the first press only warns, so markup is never lost to one stray press |

<img src="appstore/1-capture.png" width="70%" alt="A selection marked up with a box, an arrow, numbered steps, a highlight and a label, with the toolbar under it">

<img src="appstore/4-text.png" width="70%" alt="A selected paragraph; after ⇧T the message says the first words and line count of the copied text">

## Pins

A pin is a picture in a window that floats above the others on every Space, over full-screen apps too. Pin a selection with **P**, the clipboard with **⌃2**, or the colour under the cursor with **P** when nothing is selected. Text becomes a card and a `#RRGGBB` colour a swatch with its HEX and RGB values.

<img src="appstore/2-pin.png" width="70%" alt="An image pin, a text card, a locked pin and a colour swatch above other windows">

| On a pin | |
| --- | --- |
| Drag | Move (a new pin doesn't take the keyboard until you click it) |
| Scroll, pinch, ⌘= / ⌘- | Zoom |
| ⌘ + scroll or ⌥ + scroll | Opacity. Zoom and opacity show their value for a moment |
| R | Rotate |
| L | Lock position (orange edge; a padlock shows on hover) |
| 0 / 1 / ⌘0 | Actual size and full opacity |
| ⌘C, ⌘S, ⇧T | Copy, save, copy the text in it (on-device text recognition) |
| Double-click, Esc, ⌘W | Close (⌃3 brings it back). A locked pin ignores these and says so; close it from its menu. Close All Pins keeps locked pins |
| Right-click | Menu, with each entry's key |

## Menu bar menu

| Item | What it does |
| --- | --- |
| Capture | Starts a capture (the menu closes first) |
| Capture Screen | Captures the whole screen under the cursor |
| Pin Clipboard | Pins what the clipboard holds |
| Restore Last Pin | Brings back the last pin you closed (greyed until there is one) |
| Hide Pins / Show Pins | Puts every pin aside for a moment, and back (`toggle-pins`, no default shortcut) |
| Close All Pins | Closes every pin except locked ones |
| Set Up Pinch… | Opens setup |
| Settings… | Opens [Settings](#settings): shortcuts, Screen Recording and Launch at Login |
| Quit Pinch | Quits. While pins are open it says how many it closes |

An item shows its shortcut as a key hint, and "(shortcut in use)" when another app holds it.

## Settings

**Settings…** in the menu opens one page with everything Pinch can be set to.

- **Shortcuts.** Each action's global shortcut, ticked when it works. Click a field and press the new shortcut: it saves and works straight away. Esc cancels, Delete turns the shortcut off, and the × in a field does the same. A shortcut needs ⌃, ⌥ or ⌘ (F1 to F20 can go bare). While you record, Pinch lets go of its own shortcuts, so pressing ⌃1 records ⌃1 rather than starting a capture. Giving one action a shortcut another action had moves it, and a message says so. A shortcut another app holds is shown in orange, with *Use ⌥…* to move every taken ⌃ shortcut to ⌥, as setup does.
- **Screen Recording.** Whether Pinch has it, and *Open System Settings* when it doesn't.
- **Launch at Login.** Opens Pinch when you log in. It needs the app bundle, so it is greyed out when run from a terminal. The switch follows System Settings → Login Items.
- **Run Setup Again**, **Open config.toml** and **Restore Defaults**, which puts every shortcut back to its default.

Settings reads config.toml again each time its window comes to the front, so a change made by hand shows up there, and a mistake in the file is shown at the top with a button to open it. Esc or ⌘W closes the window. Set Up, Settings and Quit can also take a shortcut, but only through the config file.

## Shortcuts config

Settings keeps the shortcuts in `~/.config/pinch/config.toml` (or `$XDG_CONFIG_HOME/pinch/config.toml`). It writes only the line it changes and keeps the rest of the file, comments included. **Open config.toml** in Settings creates the file with the defaults if needed and opens it. After saving it, bring Settings to the front again (or reopen it) to load it.

```toml
[shortcuts]
capture = "ctrl+1"
capture-screen = "ctrl+shift+1"
pin-clipboard = ""            # empty turns a shortcut off
restore-pin = "ctrl+3"
close-pins = "ctrl+4"         # no default: add one to get it
```

The file Pinch writes lists every action: the four with defaults as above (`pin-clipboard = "ctrl+2"`), the rest commented out.

The file has one shape: an optional `[shortcuts]` table of `id = "shortcut"` entries, with `#` comments. Keys may be bare (letters, digits, `_`, `-`) or quoted, and values are single-line `"…"` or `'…'` strings. Another table, a stray key, a value that isn't a string, a repeated key, dotted keys, inline tables and multi-line strings are all a mistake: the whole file is ignored, the defaults are used, and Pinch reports "config.toml has a mistake on line N".

Action ids: `capture`, `capture-screen`, `pin-clipboard`, `restore-pin`, `toggle-pins`, `close-pins`, `set-up`, `settings`, `quit`. Only the first four have a default shortcut.

A shortcut is modifiers joined with `+`, then one key, in any case:

- Modifiers: `ctrl` (`control`), `shift`, `alt` (`option`), `cmd` (`command`, `super`).
- Keys: letters (`P`, `KeyP`), digits (`1`, `Digit1`, `Numpad1`), `F1` to `F20`, `Space`, `Enter`, `Escape`, `Tab`, `Backspace`, `Delete`, `Insert`, `Home`, `End`, `PageUp`, `PageDown`, the arrows (`ArrowUp`, `Up`, …), punctuation (`Backquote` or `` ` ``, `Minus` or `-`, `Equal`, `Comma`, `Period`, `Slash`, `Semicolon`, `Quote`, `Backslash`, `BracketLeft`, `BracketRight`) and the numpad keys (`NumpadAdd`, `NumpadEnter`, …).

A shortcut another app holds shows in orange in Settings. An unknown action is skipped. An unreadable shortcut leaves its action with no shortcut, not even the default. The details go to stderr.

## How it stays light

```mermaid
flowchart LR
    hotkey[Global shortcut or menu] --> snap[ScreenCaptureKit: one frozen image per display]
    snap --> overlay[Overlay windows<br/>Core Animation layers]
    overlay -->|copy or save| out[(Clipboard or PNG)]
    overlay -->|pin| pin[Pin window<br/>one image layer]
    overlay -. closed .-> free[Snapshots released]
```

- **No web view and no UI framework.** Windows are plain AppKit, and everything on them is Core Animation layers, drawn only when their inputs change. Nothing animates continuously.
- **Memory is spent only while you use it.** The frozen screenshots belong to the capture overlay and are released when it closes. A pin keeps only its own picture.
- **Text recognition runs on your Mac** with Vision, and nothing is sent anywhere.

Pinch has not been profiled in this Swift version, so no memory figure is claimed here.

## Project layout

| Path | Role |
| --- | --- |
| `Sources/Pinch/main.swift` | Entry point |
| `Sources/PinchKit/` | The app: `AppController` (menu bar, shortcuts, routing), `HotKeys`, `Config`, `Action`, `TrayMenu`, `HUD`, `PinDesk`, `Theme`, `LoginItem`, `Permissions`, `CrashLog` |
| `Sources/PinchKit/Capture/` | Display screenshots and window frames for snapping, export, text recognition |
| `Sources/PinchKit/Overlay/` | Region selection: the scene, input, layers, loupe, hint |
| `Sources/PinchKit/Toolbar/` | Toolbar buttons, layout and line icons |
| `Sources/PinchKit/Annotate/` | Annotation shapes and their rasterisation |
| `Sources/PinchKit/Pin/` | Pin windows, clipboard content, text and colour cards |
| `Sources/PinchKit/Onboarding/` | The Set Up Pinch window and its saved progress, and the shapes and layers both painted windows are drawn from |
| `Sources/PinchKit/Settings/` | The Settings window: its model (rows, recording a shortcut), layout and window |
| `Sources/PinchKit/Panel/` | `PanelView`, the painted view with hover and click handling that setup and Settings share |
| `Sources/PinchKit/Preview/` | Offscreen rendering: a made-up desktop, the overlay, pins, HUD, setup, Settings and icons |
| `Tests/PinchKitTests/` | The tests; `Screenshots/` holds the two gated suites below |
| `scripts/` | `bundle.sh`, `release.sh`, `sign.sh`, `setup-signing.sh`, `icon.sh`, `screenshots.sh`, `appstore-screenshots.sh` |
| `Resources/` | `Info.plist` and `AppIcon.icns` |
| `assets/` | `icon.png`, the app icon for the README |
| `docs/appstore/` | The App Store images shown in the README |

`scripts/icon.sh` renders the icon set from `AppIcon.swift` into `AppIcon.icns`.

### Screenshots

```sh
./scripts/screenshots.sh            # writes build/screenshots/
./scripts/appstore-screenshots.sh   # App Store images (2880 x 1800) into docs/appstore/, shown in the README
open build/screenshots/index.html
```

`screenshots.sh` renders every surface in its main states, light and dark, plus a contact sheet: the capture overlay, toolbar, annotations, loupe, hint, each kind of pin, the HUD messages, every setup step, the menu bar icon and the app icon. Overlay states are saved as the crop where the detail is, with the whole screen beside it. It runs as a test over a made-up desktop, entirely offscreen, so no window opens, no permission is needed and none of your data is read. The scenes are in `Tests/PinchKitTests/Screenshots/ScreenshotCatalog.swift`, built from the code in `Sources/PinchKit/Preview/`; add a state there when you add one to the app. The App Store frames live beside it in `AppStoreScreenshots.swift`. A normal `swift test` skips both suites; the scripts switch them on with `SCREENSHOTS_DIR` and `APPSTORE_SCREENSHOTS_DIR`.

The menu bar menu itself is drawn by macOS, so it is not in the catalog.
