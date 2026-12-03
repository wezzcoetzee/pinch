import CoreGraphics
import Foundation
import Testing

@testable import PinchKit

/// Every surface of the app in the states a user meets, rendered light and dark into
/// `$SCREENSHOTS_DIR` with an `index.html` contact sheet. Everything is drawn offscreen, by
/// the same code the app uses, over a made-up desktop (`Desktop`): no window opens, no
/// permission is needed and nothing of yours is read. Skipped unless that variable is set;
/// run it with `scripts/screenshots.sh`.
@MainActor
@Suite struct ScreenshotCatalog {
    nonisolated static let outputDirectory = ProcessInfo.processInfo.environment["SCREENSHOTS_DIR"].map {
        URL(fileURLWithPath: $0, isDirectory: true)
    }

    /// What a scene is drawn on: the made-up desktop in one look, and the pictures pins are made from.
    struct Stage {
        let theme: PreviewTheme
        let desktop: Desktop
        let pictures: PinPreview.Pictures
    }

    struct Scene {
        let surface: String
        let id: String
        let caption: String
        /// The picture, and the whole screen it was cropped from when it was.
        let render: @MainActor (Stage) throws -> (image: CGImage, screen: CGImage?)

        init(
            _ surface: String, _ id: String, _ caption: String,
            render: @escaping @MainActor (Stage) throws -> (image: CGImage, screen: CGImage?)
        ) {
            (self.surface, self.id, self.caption, self.render) = (surface, id, caption, render)
        }

        /// A scene that is only its picture.
        init(
            _ surface: String, _ id: String, _ caption: String,
            image: @escaping @MainActor (Stage) throws -> CGImage
        ) {
            self.init(surface, id, caption) { (try image($0), nil) }
        }
    }

    /// One scene as it was written: file names are relative to the output folder.
    struct Entry {
        let scene: Scene
        let files: [PreviewTheme: String]
        let screens: [PreviewTheme: String]
    }

    @Test(.enabled(if: outputDirectory != nil))
    func renderCatalog() throws {
        let directory = try #require(Self.outputDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var files: [Int: [PreviewTheme: String]] = [:]
        var screens: [Int: [PreviewTheme: String]] = [:]
        for theme in PreviewTheme.allCases {
            let desktop = try #require(Desktop.make(theme, size: Self.screen, scale: 2))
            let pictures = try #require(PinPreview.pictures(on: desktop, dark: theme == .dark))
            let stage = Stage(theme: theme, desktop: desktop, pictures: pictures)
            for (index, scene) in Self.scenes.enumerated() {
                let stem = "\(scene.surface.slug)-\(scene.id)-\(theme.name)"
                let (image, screen) = try scene.render(stage)
                try Snapshot.writePNG(image, to: directory.appendingPathComponent("\(stem).png"))
                files[index, default: [:]][theme] = "\(stem).png"
                if let screen {
                    try Snapshot.writePNG(screen, to: directory.appendingPathComponent("\(stem)-screen.png"))
                    screens[index, default: [:]][theme] = "\(stem)-screen.png"
                }
            }
        }
        let entries = Self.scenes.enumerated().map {
            Entry(scene: $0.element, files: files[$0.offset] ?? [:], screens: screens[$0.offset] ?? [:])
        }
        try ContactSheet.html(for: entries).write(
            to: directory.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        #expect(entries.allSatisfy { $0.files.count == PreviewTheme.allCases.count })
    }

    /// The made-up desktop's size in points; it is rendered at 2x, like a Retina screen.
    static let screen = CGSize(width: 1440, height: 900)
}

// MARK: - Scenes

extension ScreenshotCatalog {
    static var scenes: [Scene] { overlayScenes + pinScenes + hudScenes + setupScenes + settingsScenes + iconScenes }

    /// The capture overlay's states, each as the crop where the detail is, with the whole screen beside it.
    static var overlayScenes: [Scene] {
        var scenes: [Scene] = []
        for state in OverlayPreview.states {
            scenes.append(Scene(state.surface, state.name, state.caption) { stage in
                let (full, zoom) = try OverlayPreview.render(state, on: stage.desktop)
                return (zoom ?? full, full)
            })
        }
        return scenes
    }

    static var pinScenes: [Scene] {
        var scenes: [Scene] = []
        for state in PinPreview.states {
            scenes.append(Scene("Pins", state.name, state.caption) {
                try PinPreview.render(state, on: $0.desktop, pictures: $0.pictures)
            })
        }
        scenes.append(Scene("Pins", "all", "Every kind of pin at once, over the windows") {
            try PinPreview.renderAll(on: $0.desktop, pictures: $0.pictures)
        })
        return scenes
    }

    static var hudScenes: [Scene] {
        var scenes: [Scene] = []
        for state in ChromePreview.hudStates {
            scenes.append(Scene("HUD messages", state.name, state.caption) {
                try ChromePreview.hud(state.notice, on: $0.desktop)
            })
        }
        return scenes
    }

    static var setupScenes: [Scene] {
        var scenes: [Scene] = []
        for state in ChromePreview.setupStates {
            scenes.append(Scene("Setup window", state.name, state.caption) { _ in
                try ChromePreview.setup(state, scale: 2)
            })
        }
        return scenes
    }

    static var settingsScenes: [Scene] {
        ChromePreview.settingsStates.map { state in
            Scene("Settings window", state.name, state.caption) { _ in try ChromePreview.settings(state, scale: 2) }
        }
    }

    static var iconScenes: [Scene] = [
        Scene("Menu bar icon", "template", "The template mark, tinted by the menu bar") {
            try ChromePreview.menuBarIcon(dark: $0.theme == .dark, scale: 2)
        },
        Scene("App icon", "icon", "The app icon on Apple's icon grid") {
            try ChromePreview.appIcon(dark: $0.theme == .dark)
        },
    ]
}

// MARK: - Contact sheet

private extension String {
    var slug: String {
        lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: "-")
    }
}

private enum ContactSheet {
    static func html(for entries: [ScreenshotCatalog.Entry]) -> String {
        var surfaces: [String] = []
        for entry in entries where !surfaces.contains(entry.scene.surface) { surfaces.append(entry.scene.surface) }

        var out = """
            <!doctype html>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>Pinch screenshots</title>
            <style>
            :root { color-scheme: light dark; --bg: #f5f5f7; --card: #fff; --ink: #1d1d1f; --soft: #6e6e73; --rule: #d2d2d7; }
            @media (prefers-color-scheme: dark) { :root { --bg: #111; --card: #1c1c1e; --ink: #f5f5f7; --soft: #98989d; --rule: #38383a; } }
            body { margin: 0 auto; max-width: 1400px; padding: 32px 16px 64px; background: var(--bg); color: var(--ink); font: 15px/1.45 -apple-system, system-ui, sans-serif; }
            h1 { margin: 0 0 8px; font-size: 28px; }
            h2 { margin: 48px 0 12px; font-size: 20px; border-bottom: 1px solid var(--rule); padding-bottom: 6px; }
            nav a { margin-right: 14px; color: var(--soft); }
            article { margin: 0 0 24px; }
            h3 { margin: 0 0 2px; font-size: 14px; font-weight: 600; }
            p { margin: 0 0 8px; color: var(--soft); }
            .pair { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; }
            figure { margin: 0; padding: 8px; background: var(--card); border: 1px solid var(--rule); border-radius: 10px; }
            figure img { display: block; max-width: 100%; height: auto; margin: 0 auto; }
            figcaption { margin-top: 6px; font-size: 12px; color: var(--soft); }
            @media (max-width: 800px) { .pair { grid-template-columns: 1fr; } }
            </style>
            <h1>Pinch screenshots</h1>
            <p>Every surface in its main states, light and dark, rendered offscreen. Click a picture for the whole screen where there is one.</p>
            <nav>
            """
        out += surfaces.map { "<a href=\"#\($0.slug)\">\($0)</a>" }.joined(separator: "\n")
        out += "</nav>\n"
        for surface in surfaces {
            out += "<h2 id=\"\(surface.slug)\">\(surface)</h2>\n"
            for entry in entries where entry.scene.surface == surface {
                out += "<article>\n<h3>\(entry.scene.id)</h3>\n<p>\(escaped(entry.scene.caption))</p>\n<div class=\"pair\">\n"
                for theme in PreviewTheme.allCases {
                    guard let file = entry.files[theme] else { continue }
                    let image = "<img src=\"\(file)\" alt=\"\(escaped(entry.scene.caption)), \(theme.name)\" loading=\"lazy\">"
                    let link = entry.screens[theme].map { "<a href=\"\($0)\">\(image)</a>" } ?? image
                    out += "<figure>\(link)<figcaption>\(theme.name)</figcaption></figure>\n"
                }
                out += "</div>\n</article>\n"
            }
        }
        return out
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
