# Pinch

A lightweight screenshot-and-pin tool in Rust, modelled on [PixPin](https://pixpin.com/).
It idles at about **13 MB** of memory (macOS `phys_footprint`). On the same
machine, PixPin was measured at **1.29 GB**, peaking at 2.1 GB.

## Requirements

- macOS 11+ (Launch at Login needs macOS 13+)
- A Rust toolchain with edition 2024 support (Rust 1.85+)

## Run

```sh
./scripts/setup-signing.sh           # once per machine
./scripts/bundle.sh                  # builds and signs target/release/Pinch.app
open target/release/Pinch.app        # lives in the menu bar

cargo run --release                  # or run it straight from the terminal
cargo run --release -- --capture     # run any menu action at launch by its id
```

The first launch opens **Set Up Pinch**, four short steps: a welcome, the
**Screen Recording** permission, a check that each shortcut isn't already held
by another app (PixPin uses the same defaults; one click moves Pinch's to ⌥),
and a first capture. Granting the permission makes macOS restart Pinch, and
setup carries on from the same step. Return takes the highlighted button, ← and
→ step back and forward, and Esc or ⌘W closes setup. Reopen it from the menu bar with
**Set Up Pinch…**.

Run from the app bundle, the permission belongs to Pinch. Run from a terminal,
it belongs to the terminal app. Pinch never asks for Accessibility, the
microphone or network access.

### Signing

`bundle.sh` signs the app with the hardened runtime via `scripts/sign.sh`.
`setup-signing.sh` creates a self-signed "Pinch Local Signing" certificate in the
login keychain. Every build signed with it gets the same designated requirement
(bundle id plus certificate), so macOS keeps the Screen Recording grant across
rebuilds. Without it, `sign.sh` falls back to ad-hoc signing, which ties the
grant to the binary hash: a rebuild loses it, and setup reopens at that step.
Override the identity with `SIGN_IDENTITY="..."`. The certificate is only meant
for local builds: other Macs still need a Developer ID signature and
notarization.

### Release

```sh
./scripts/release.sh 0.2.0           # dist/Pinch-0.2.0.zip and dist/Pinch-0.2.0.dmg
```

The version defaults to the one in `Cargo.toml`. Pushing a `v*` tag runs the same
script in GitHub Actions and attaches the zip and DMG to a GitHub release. CI has
no local certificate, so those builds are signed ad hoc.

Crashes are appended to `~/Library/Logs/Pinch.log`.

## Shortcuts

| Global | |
| --- | --- |
| ⌃1 | Capture |
| ⌃⇧1 | Capture the whole screen under the cursor |
| ⌃2 | Pin the clipboard (image, text, or a `#RRGGBB` colour) |
| ⌃3 | Restore the last closed pin |

The menu bar menu also has **Hide Pins** / **Show Pins** to put every pin aside
for a moment (`toggle-pins`, no default shortcut), and **Launch at Login** to
open Pinch when you log in. That needs macOS 13 or later and the app bundle; run
from a terminal, the item is greyed out. Its tick follows System Settings → Login
Items, so turning Pinch off there shows here too.

All of these can be changed, see [Shortcuts config](#shortcuts-config).

The toolbar under the selection shows each tool's shortcut under its icon and
names the tool when you hover it, and a hint along the bottom of the screen
lists the main keys until you start.
Every copy, save, pin or failure is confirmed by a short message at the bottom
of the screen. If a save fails, the capture is copied to the clipboard instead.

| While capturing | |
| --- | --- |
| Click | Select the window under the cursor |
| Drag | Select a region; drag its edges to resize (with a tool on too) or its inside to move it. A press outside starts a new selection; with markup drawn the first one only warns |
| R O A D H M N T | Rect, Oval, Arrow, Pen (draw), Highlighter, Mosaic, Number step, Text (with nothing selected, first selects the window under the cursor). With Text on, click a label to edit it again |
| 1–6 | Pick a colour (the colour button shows it) |
| Scroll | Stroke or text size while a tool is active; the size shows above the selection |
| ⌘V | Paste text into a text label (input methods work too) |
| ⌘Z / ⇧⌘Z | Undo / redo |
| Enter / ⌘C / double-click | Copy and close (with nothing selected, Enter and ⌘C copy the window under the cursor) |
| ⌘S | Save to the Desktop (likewise the window under the cursor if nothing is selected) |
| P / ⌃2 | Pin the selection, or the colour under the cursor if nothing is selected |
| C / ⇧C | Copy the colour under the loupe as HEX or RGB (the loupe labels both rows; with markup drawn it asks you to copy or clear the markup first) |
| ⇧T | Copy the text in the selection, or in the window under the cursor (on-device OCR; also a toolbar button) |
| L | Reselect the area of the last capture |
| Arrows (⇧ for 10 px) | Nudge the selection; with ⌥, grow or shrink it from the bottom-right corner |
| Esc / right-click | Back out one step: the text, the tool, then cancel (right-click clears the selection instead). With markup drawn, the first press only warns, so markup is never lost to one stray press |

| On a pin | |
| --- | --- |
| Drag | Move (a new pin doesn't take the keyboard until you click it) |
| Scroll / pinch, ⌘= / ⌘- | Zoom |
| ⌘/⌥ + scroll | Opacity (zoom and opacity show their value for a second; 0 resets both) |
| R, L, 0 / 1 / ⌘0 | Rotate, lock position (orange edge; a padlock shows on hover), actual size and full opacity |
| ⌘C, ⌘S, ⇧T | Copy, save, copy the text in it (on-device OCR) |
| Double-click / Esc | Close (⌃3 brings it back). A locked pin ignores both and says so; close it from its menu. Close All Pins keeps locked pins |
| Right-click | Menu, with each entry's key |

## Shortcuts config

Choose **Edit Shortcuts…** from the menu bar icon. It creates
`~/.config/pinch/config.toml` with the defaults and opens it. Save, then
choose **Reload Shortcuts**.

```toml
[shortcuts]
capture = "ctrl+1"
capture-screen = "cmd+shift+1"
pin-clipboard = ""            # empty turns a shortcut off
close-pins = "ctrl+4"
```

Keys are action ids: `capture`, `capture-screen`, `pin-clipboard`,
`restore-pin`, `toggle-pins`, `close-pins`, `set-up`, `edit-shortcuts`, `reload-shortcuts`,
`quit`.
Modifiers are `ctrl`, `shift`, `alt`/`option` and `cmd`. After **Reload
Shortcuts**, a message says whether everything loaded or names what didn't
(an unknown action, an unreadable shortcut, a line with a mistake, a shortcut
another app holds); the default is kept for anything that failed. The full
error is also printed to stderr.

## How it stays small

```mermaid
flowchart LR
    hotkey[Global hotkey / tray] --> snap[xcap: one frozen image per monitor]
    snap --> overlay[Overlay windows<br/>softbuffer + CPU drawing]
    overlay -->|copy / save| out[(Clipboard / PNG)]
    overlay -->|pin| pin[Pin window<br/>image + resized cache]
    overlay -. closed .-> trim[malloc_zone_pressure_relief]
```

- **No browser engine and no GPU context.** Windows come from winit. Pixels are
  drawn on the CPU into a softbuffer, and shapes are drawn with tiny-skia.
- **Memory is spent only while you use it.** The screenshots are freed when the
  overlay closes, and the heap is trimmed so macOS gets the pages back.
- **The font is memory-mapped** with ab_glyph. Parsing SF Pro up front with
  fontdue cost about 19 MB.

## Layout

| File | Role |
| --- | --- |
| `main.rs` | Tray, global shortcuts, routing between the overlay and pins |
| `config.rs` | Reads `~/.config/pinch/config.toml` |
| `ocr.rs` | Text recognition with Apple Vision |
| `onboarding.rs` | The Set Up Pinch window and its saved progress |
| `capture.rs` | Monitor screenshots and window frames for snapping |
| `overlay.rs` | Region selection, magnifier, export |
| `toolbar.rs` | Toolbar buttons, layout and line icons |
| `annotate.rs` | Annotation shapes and their rasterisation |
| `pin.rs` | Always-on-top image windows |
| `hud.rs` | The short confirmation and error messages |
| `gfx.rs` | Frame-buffer drawing, text, text and colour cards |
| `icon.rs` | The mark: menu bar template and app icon |
| `platform.rs` | macOS-specific calls: window levels, opacity, cursor, menus, login item, heap trim |
| `preview.rs` | Test-only: renders the overlay and pins headlessly to PNG |
| `examples/icon.rs`, `scripts/bundle.sh` | Render the icon set and build `Pinch.app` |
| `scripts/sign.sh`, `scripts/setup-signing.sh` | Sign the app; create the local signing certificate once |
| `scripts/release.sh` | Package the signed app as a zip and DMG in `dist/` |

To check how Pinch looks without opening anything on screen, render the capture
overlay in each state, pins and every setup step to `target/preview/` with
`cargo test --release -- --ignored preview`. The overlay states are driven
through the same input methods as the real windows, over a made-up desktop.

## Not built yet

Scrolling capture, screen recording and GIF export, auto-mosaic, editing
annotations on a pin, and remapping the keys used while capturing.
