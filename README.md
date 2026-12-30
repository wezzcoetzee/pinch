# Pinch

<img src="assets/icon.png" width="96" alt="Pinch icon">

A lightweight macOS menu bar app for capturing the screen, marking it up and pinning pictures, text and colours above your windows. Press ⌃1, drag a region, draw on it, then copy, save or pin it.

<p>
  <img src="docs/appstore/1-capture.png" width="49%" alt="Capture and mark up: a selection with a box, an arrow, numbered steps and a label, and the toolbar beneath it">
  <img src="docs/appstore/2-pin.png" width="49%" alt="Pin anything above your windows: an image, a text card and a colour swatch pinned over other windows">
  <img src="docs/appstore/3-loupe.png" width="49%" alt="Pixel-precise selection: the loupe magnifying the pixels under the cursor, with their colour">
  <img src="docs/appstore/4-text.png" width="49%" alt="Copy text from anything: a selected paragraph and the message that its text was copied">
  <img src="docs/appstore/5-clipboard.png" width="49%" alt="Pin the clipboard: a text card, an image and a colour swatch pinned, with the Pinned message">
  <img src="docs/appstore/6-setup.png" width="49%" alt="Set up in a minute: two steps of the setup window, the shortcut check and the first capture">
</p>

## Features

- **Capture:** click a window or drag a region, with a loupe that shows the pixels and their colour under the cursor
- **Mark up:** rectangles, ovals, arrows, pen, highlighter, mosaic, numbered steps and text, with undo
- **Pin:** float a capture, the clipboard's image or text, or a `#RRGGBB` colour above every window and Space; zoom, fade, rotate and lock it
- **Copy text from anything:** ⇧T reads the text in a selection or a pin, on your Mac with Apple's Vision framework
- **Your shortcuts:** record any shortcut in Settings, which warns when another app holds one. They're kept in a small TOML file you can also edit by hand
- **Light:** plain AppKit and Core Animation, with no web view and no dependencies. Nothing animates while idle, and screenshots are freed as soon as a capture closes

The [guide](docs/guide.md) covers every key, the pins, the menu, Settings, the config file and how it is built. [ARCHITECTURE.md](ARCHITECTURE.md) covers how the parts fit together.

## Install

Download the DMG from [Releases](https://github.com/wezzcoetzee/pinch/releases) and drag Pinch to Applications. It needs macOS 14 or later.

The app is not notarized, so the first launch shows "Apple could not verify Pinch". Click Done, then open System Settings, Privacy & Security, and click Open Anyway next to Pinch. Or clear the quarantine flag:

```sh
xattr -dr com.apple.quarantine /Applications/Pinch.app
```

The first launch opens **Set Up Pinch**, which asks for Screen Recording (without it captures show only your wallpaper) and checks your shortcuts. Turn on **Launch at Login** in **Settings…** from the menu bar icon. New menu bar items appear on the far left, which can be behind the notch; ⌘-drag it where you want it.

## Shortcuts

| Shortcut | Action |
| --- | --- |
| ⌃1 | Capture |
| ⌃⇧1 | Capture the whole screen under the cursor |
| ⌃2 | Pin the clipboard (an image, text, or a `#RRGGBB` colour) |
| ⌃3 | Restore the last closed pin |

While capturing: **R O A D H M N T** pick a tool, **Return** copies, **⌘S** saves to the Desktop, **P** pins, **⇧T** copies the text, **Esc** backs out. The toolbar shows each tool's key, and the [guide](docs/guide.md#capturing) lists the rest. Change any shortcut in **Settings…** from the menu ([how](docs/guide.md#settings)).

## Build

Needs Xcode 16+ / Swift 6.

```sh
./scripts/setup-signing.sh               # optional, once per machine: keeps the Screen Recording grant across rebuilds
./scripts/bundle.sh                      # build/Pinch.app (debug: ./scripts/bundle.sh debug)
open build/Pinch.app
swift test
```

Build through `bundle.sh` rather than `swift run`: it stamps the real SDK version into the binary, without which AppKit draws its older compatibility look, and signs it with the hardened runtime. Without the local certificate from `setup-signing.sh` it signs ad hoc, and macOS asks for Screen Recording again after each build.

`./scripts/screenshots.sh` renders every screen offscreen into `build/screenshots/`, and `./scripts/appstore-screenshots.sh` regenerates the images above.

## Release

`./scripts/release.sh 0.2.0` builds `dist/Pinch-0.2.0.dmg` and `.zip`. Pushing a `v*` tag runs it in CI and attaches both to a GitHub release. CI runs `swift test` on pull requests, but skips it when every changed file is one the [shared workflow](https://github.com/wezzcoetzee/.github/blob/main/.github/workflows/macos-ci.yml) ignores, such as Markdown or `docs/`.

## Not built yet

Scrolling capture, screen recording and GIF export, auto-mosaic, editing annotations on a pin, and remapping the keys used while capturing.
