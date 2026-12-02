import CoreGraphics

/// Direct access to a `PixelContext` bitmap's bytes (RGBA8 premultiplied, row 0 is
/// the top row). nil for a context without backing memory.
struct PixelBuffer {
    let bytes: UnsafeMutablePointer<UInt8>
    let width: Int
    let height: Int
    let stride: Int

    init?(_ context: CGContext) {
        guard let data = context.data else { return nil }
        bytes = data.assumingMemoryBound(to: UInt8.self)
        width = context.width
        height = context.height
        stride = context.bytesPerRow
    }

    func offset(_ x: Int, _ y: Int) -> Int { y * stride + x * 4 }

    /// Blends `ink` into one pixel with coverage `a`, ignoring pixels off the bitmap.
    func blend(x: Int, y: Int, ink: (r: UInt8, g: UInt8, b: UInt8), a: UInt8) {
        guard x >= 0, y >= 0, x < width, y < height else { return }
        let i = offset(x, y)
        let a = Int(a)
        let channels = [Int(ink.r), Int(ink.g), Int(ink.b)]
        for c in 0..<3 {
            bytes[i + c] = UInt8((channels[c] * a + Int(bytes[i + c]) * (255 - a)) / 255)
        }
        bytes[i + 3] = UInt8(a + Int(bytes[i + 3]) * (255 - a) / 255)
    }
}

enum Raster {
    /// Replaces each `block`-sized cell inside the rectangle spanned by `a` and `b`
    /// (bitmap pixels) with its average colour.
    static func pixelate(_ context: CGContext, from a: CGPoint, to b: CGPoint, block: Int) {
        guard block > 0, let pixels = PixelBuffer(context) else { return }
        func clamp(_ v: CGFloat, _ max: Int) -> Int { Int(min(Swift.max(v, 0), CGFloat(max))) }
        let (x0, x1) = (clamp(min(a.x, b.x), pixels.width), clamp(max(a.x, b.x), pixels.width))
        let (y0, y1) = (clamp(min(a.y, b.y), pixels.height), clamp(max(a.y, b.y), pixels.height))
        for by in stride(from: y0, to: y1, by: block) {
            for bx in stride(from: x0, to: x1, by: block) {
                let (ex, ey) = (min(bx + block, x1), min(by + block, y1))
                var sum = [Int](repeating: 0, count: 4)
                for y in by..<ey {
                    for x in bx..<ex {
                        let i = pixels.offset(x, y)
                        for c in 0..<4 { sum[c] += Int(pixels.bytes[i + c]) }
                    }
                }
                let n = (ex - bx) * (ey - by)
                for y in by..<ey {
                    for x in bx..<ex {
                        let i = pixels.offset(x, y)
                        for c in 0..<4 { pixels.bytes[i + c] = UInt8(sum[c] / n) }
                    }
                }
            }
        }
    }

    /// The share of `rect` of the bitmap that `ink` would blend into (contrast under
    /// 3:1), sampled every 1.5 points so 1x and 2x agree.
    static func clashingShare(_ context: CGContext, rect: IRect, ink: UInt32, scale: CGFloat) -> Double {
        guard let pixels = PixelBuffer(context) else { return 0 }
        let step = max(Int((1.5 * scale).rounded()), 1)
        var (clashing, n) = (0, 0)
        for sy in stride(from: max(rect.y, 0), to: min(rect.bottom, pixels.height), by: step) {
            for sx in stride(from: max(rect.x, 0), to: min(rect.right, pixels.width), by: step) {
                let i = pixels.offset(sx, sy)
                let under = Ink.luminance(Ink.rgb(Int(pixels.bytes[i]), Int(pixels.bytes[i + 1]), Int(pixels.bytes[i + 2])))
                if Ink.contrast(ink, under: under) < 3 { clashing += 1 }
                n += 1
            }
        }
        return n == 0 ? 0 : Double(clashing) / Double(n)
    }
}
