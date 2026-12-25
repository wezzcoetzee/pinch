import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PinchKit

@Suite struct AppIconTests {
    static let previews = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".build/preview")

    /// RGBA of the pixel at (x, y) of the PNG, y down.
    static func pixel(_ png: Data, _ x: Int, _ y: Int) -> [UInt8]? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return nil }
        let offset = y * image.bytesPerRow + x * (image.bitsPerPixel / 8)
        return (0..<4).map { bytes[offset + $0] }
    }

    @Test func theIconsetCoversEverySizeMacOSAsksFor() {
        #expect(AppIcon.iconsetFiles.count == 10)
        #expect(AppIcon.iconsetFiles.contains { $0.name == "icon_16x16.png" && $0.pixels == 16 })
        #expect(AppIcon.iconsetFiles.contains { $0.name == "icon_512x512@2x.png" && $0.pixels == 1024 })
    }

    @Test func theBodyFillsEightyPercentAndLeavesTheMarginClear() throws {
        let png = try #require(AppIcon.png(pixels: 1024))
        #expect(Self.pixel(png, 20, 20)?[3] == 0, "the margin is transparent")
        #expect(Self.pixel(png, 1003, 512)?[3] == 0)
        #expect(Self.pixel(png, 512, 150)?[3] == 255, "the body is opaque")
    }

    @Test func thePinAndOutlineContrastWithTheYellowBodyAtSmallAndLargeSizes() throws {
        for size in [32, 1024] {
            let png = try #require(AppIcon.png(pixels: size))
            let mid = size / 2
            let head = try #require(Self.pixel(png, mid, mid))
            let paper = try #require(Self.pixel(png, mid, size / 5))
            let edge = try #require(Self.pixel(png, size * 12 / 100, mid))
            #expect(head[0] < 80 && edge[0] < 100)
            #expect(paper[0] > 230 && paper[1] > 180 && paper[2] < 90)
        }
    }

    /// Renders every iconset size for a look by eye. With `ICONSET_DIR` set, it writes the
    /// iconset there instead; `scripts/icon.sh` runs only this test.
    @Test func renderIconset() throws {
        let environment = ProcessInfo.processInfo.environment["ICONSET_DIR"]
        let folder = environment.map { URL(fileURLWithPath: $0) } ?? Self.previews
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, pixels) in AppIcon.iconsetFiles {
            let png = try #require(AppIcon.png(pixels: pixels))
            try png.write(to: folder.appendingPathComponent(name))
        }
    }
}
