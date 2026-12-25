import CoreGraphics

/// Everything needed to (re)create a pin, so a closed pin can be restored.
/// Positions are global points with the origin at the top-left of the primary display
/// and y down, like `Frame`.
public struct PinSeed: @unchecked Sendable {
    public var image: CGImage
    /// The pin's top-left corner.
    public var at: CGPoint
    /// Image pixels per point at 100% zoom.
    public var scale: CGFloat
    public var isCard: Bool
    public var zoom: CGFloat
    public var locked: Bool
    public var opacity: CGFloat

    /// A new pin at 100%, unlocked and fully opaque.
    public init(
        image: CGImage, at: CGPoint, scale: CGFloat,
        isCard: Bool = false, zoom: CGFloat = 1, locked: Bool = false, opacity: CGFloat = 1
    ) {
        self.image = image
        self.at = at
        self.scale = scale
        self.isCard = isCard
        self.zoom = zoom
        self.locked = locked
        self.opacity = opacity
    }

    /// The pin's size in points at 100% zoom.
    public var naturalSize: CGSize {
        PinGeometry.naturalSize(pixels: CGSize(width: image.width, height: image.height), scale: scale)
    }

    /// The seed moved inside `area` (global points), zoomed out first if it is bigger.
    public func fitted(in area: Frame) -> PinSeed {
        var seed = self
        (seed.zoom, seed.at) = PinGeometry.fitIn(area, size: naturalSize, zoom: zoom, at: at)
        return seed
    }
}

/// Where a pin may sit: the pure placement rules behind `PinSeed` and `Pin.recover`.
public enum PinGeometry {
    /// The size in points of an image of `pixels` at `scale` pixels per point.
    public static func naturalSize(pixels: CGSize, scale: CGFloat) -> CGSize {
        CGSize(width: pixels.width / scale, height: pixels.height / scale)
    }

    /// The zoom and top-left corner that put a pin of `size` points at 100% (shown
    /// at `zoom`, with its top-left at `at`) inside `area`: zoomed out first if it
    /// is bigger, then moved the shortest way.
    public static func fitIn(_ area: Frame, size: CGSize, zoom: CGFloat, at: CGPoint) -> (zoom: CGFloat, at: CGPoint) {
        // Never below the zoom the pin itself allows, or its first zoom would jump up to it.
        let zoom = max(min(zoom, area.width / size.width, area.height / size.height), PinModel.minZoom(naturalSize: size))
        // `max` first: a pin that still doesn't fit starts at the area's top-left.
        let right = max(area.minX + area.width - size.width * zoom, area.minX)
        let bottom = max(area.minY + area.height - size.height * zoom, area.minY)
        return (zoom, CGPoint(x: min(max(at.x, area.minX), right), y: min(max(at.y, area.minY), bottom)))
    }

    /// Whether two frames share any area. Frames that only touch don't.
    public static func overlaps(_ a: Frame, _ b: Frame) -> Bool {
        a.minX < b.maxX && b.minX < a.maxX && a.minY < b.maxY && b.minY < a.maxY
    }

    /// Where a pin showing `frame` should go if none of `areas` (the screens' free
    /// parts) shows any of it, for a pin left off-screen by a drag or an unplugged
    /// display: back inside `home`. nil if it is visible, or no screen is known.
    public static func recovery(
        of frame: Frame, areas: [Frame], home: Frame, natural: CGSize, zoom: CGFloat
    ) -> (zoom: CGFloat, at: CGPoint)? {
        guard !areas.isEmpty, !areas.contains(where: { overlaps($0, frame) }) else { return nil }
        return fitIn(home, size: natural, zoom: zoom, at: frame.origin)
    }
}
