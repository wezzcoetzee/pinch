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
        blend(at: offset(x, y), ink: ink, a: Int(a))
    }

    @inline(__always)
    private func blend(at i: Int, ink: (r: UInt8, g: UInt8, b: UInt8), a: Int) {
        let keep = 255 - a
        bytes[i] = UInt8((Int(ink.r) * a + Int(bytes[i]) * keep) / 255)
        bytes[i + 1] = UInt8((Int(ink.g) * a + Int(bytes[i + 1]) * keep) / 255)
        bytes[i + 2] = UInt8((Int(ink.b) * a + Int(bytes[i + 2]) * keep) / 255)
        bytes[i + 3] = UInt8(a + Int(bytes[i + 3]) * keep / 255)
    }

    /// `r` clipped to the bitmap.
    private func clip(_ r: IRect) -> IRect { r.intersect(IRect(0, 0, width, height)) }

    /// Paints `r` an opaque `color`.
    func fill(_ r: IRect, _ color: UInt32) {
        let r = clip(r)
        guard !r.isEmpty else { return }
        let c = Ink.channels(color)
        for y in r.y..<r.bottom {
            var i = offset(r.x, y)
            for _ in 0..<r.w {
                (bytes[i], bytes[i + 1], bytes[i + 2], bytes[i + 3]) = (c.r, c.g, c.b, 255)
                i += 4
            }
        }
    }

    /// Lays `color` over `r` at `alpha` (0-255).
    func tint(_ r: IRect, _ color: UInt32, alpha: Int) {
        let r = clip(r)
        guard !r.isEmpty, alpha > 0 else { return }
        let c = Ink.channels(color)
        for y in r.y..<r.bottom {
            var i = offset(r.x, y)
            for _ in 0..<r.w {
                blend(at: i, ink: c, a: alpha)
                i += 4
            }
        }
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
                var (sr, sg, sb, sa) = (0, 0, 0, 0)
                for y in by..<ey {
                    var i = pixels.offset(bx, y)
                    for _ in bx..<ex {
                        sr += Int(pixels.bytes[i])
                        sg += Int(pixels.bytes[i + 1])
                        sb += Int(pixels.bytes[i + 2])
                        sa += Int(pixels.bytes[i + 3])
                        i += 4
                    }
                }
                let n = (ex - bx) * (ey - by)
                let (r, g, b, a) = (UInt8(sr / n), UInt8(sg / n), UInt8(sb / n), UInt8(sa / n))
                for y in by..<ey {
                    var i = pixels.offset(bx, y)
                    for _ in bx..<ex {
                        pixels.bytes[i] = r
                        pixels.bytes[i + 1] = g
                        pixels.bytes[i + 2] = b
                        pixels.bytes[i + 3] = a
                        i += 4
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
