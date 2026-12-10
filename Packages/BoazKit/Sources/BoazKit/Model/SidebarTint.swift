import Foundation

/// The Mac's glass sidebar tint: four vertical stops derived from one space color, drawn over the window's blur so
/// the space colors the whole sidebar. Light at the top, deepening toward the bottom.
public struct SidebarTint: Hashable, Sendable {
    public typealias RGBA = WindowTheme.RGBA

    public struct Stop: Hashable, Sendable {
        /// Straight (not premultiplied) sRGB with its own alpha.
        public var color: RGBA
        /// 0 at the top, 1 at the bottom.
        public var location: Double
    }

    public var stops: [Stop]

    /// The 1 pt edge highlight along the glass's top: white at this opacity.
    public static let highlightOpacity = 0.32

    public init(color: RGBA) {
        let base = Self.clamped(color)
        let gray = RGBA(red: 0.5, green: 0.5, blue: 0.5)
        let black = RGBA(red: 0, green: 0, blue: 0)
        stops = [
            Stop(color: Self.withAlpha(base, 0.24), location: 0),
            Stop(color: Self.withAlpha(Self.mix(base, gray, 0.4), 0.13), location: 0.30),
            Stop(color: Self.withAlpha(Self.mix(base, black, 0.7), 0.12), location: 0.62),
            Stop(color: Self.withAlpha(Self.mix(base, black, 0.85), 0.36), location: 1),
        ]
    }

    init(stops: [Stop]) { self.stops = stops }

    /// `amount` (0…1) of the way from this tint to `other`, stop by stop: a space switch moves the colors, it
    /// never cross-fades two images.
    public func interpolated(to other: SidebarTint, amount: Double) -> SidebarTint {
        let t = min(max(amount, 0), 1)
        if t == 0 { return self }
        if t == 1 { return other }
        guard stops.count == other.stops.count else { return t < 0.5 ? self : other }
        return SidebarTint(stops: zip(stops, other.stops).map { a, b in
            Stop(color: RGBA(red: a.color.red + (b.color.red - a.color.red) * t,
                             green: a.color.green + (b.color.green - a.color.green) * t,
                             blue: a.color.blue + (b.color.blue - a.color.blue) * t,
                             alpha: a.color.alpha + (b.color.alpha - a.color.alpha) * t),
                 location: a.location + (b.location - a.location) * t)
        })
    }

    /// Reduce Transparency: no glass, a solid sidebar `base` (the window's own background) moved 8% toward the
    /// space color.
    public static func solid(color: RGBA, over base: RGBA) -> RGBA {
        mix(clamped(base), clamped(color), 0.08)
    }

    // MARK: Arithmetic

    static func mix(_ a: RGBA, _ b: RGBA, _ amount: Double) -> RGBA {
        RGBA(red: a.red + (b.red - a.red) * amount, green: a.green + (b.green - a.green) * amount,
             blue: a.blue + (b.blue - a.blue) * amount, alpha: 1)
    }

    private static func withAlpha(_ c: RGBA, _ alpha: Double) -> RGBA {
        RGBA(red: c.red, green: c.green, blue: c.blue, alpha: alpha)
    }

    /// Arc's extended-sRGB components can fall outside 0…1; the tint works in plain sRGB.
    private static func clamped(_ c: RGBA) -> RGBA {
        func unit(_ v: Double) -> Double { min(max(v, 0), 1) }
        return RGBA(red: unit(c.red), green: unit(c.green), blue: unit(c.blue), alpha: 1)
    }
}
