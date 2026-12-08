import simd

/// The boundary globe (B1; D-0071, D-0083): a shell of separate points you fly inside, shown only near the edge.
///
/// The look is the owner's approved sketch (`renders/b1-points/10-point-lattice-dense.png`): points on a 2° latitude and
/// longitude lattice, each fading in by the eye's distance to it, from 1.02 radii (nothing) to 0.54 radii (full strength).
/// Only the upper half is drawn: the lower half is under the ground, and there is no ground surface to hide it.
///
/// The globe is visual only. The flight's boundary is still the package rectangle (`BoundaryGuardState`, the clamp in
/// `Simulation.tick`), on or off.
public struct BoundaryGlobe: Sendable, Equatable {
    /// Lattice spacing, degrees of latitude and of longitude.
    public static let spacingDegrees = 2
    /// The highest ring, degrees. The sketch's lattice stops at 84°, with no point at the pole.
    public static let topLatitudeDegrees = 84
    /// Where a point starts to show and where it reaches full strength: the eye's distance to it, in globe radii.
    public static let fadeStartRadii: Float = 1.02
    public static let fadeFullRadii: Float = 0.54
    /// The radius is never less than this many times the flight ceiling, so a tiny map can't be climbed out of.
    public static let minimumRadiusOverCeiling = 1.25
    /// A point nearer the eye than this (metres) is not drawn, so nothing fills the screen at a corner.
    public static let nearestDrawnMetres: Float = 5
    /// The sketch's ink, #80DCB4, and its peak strength (210 of 255).
    public static let ink = SIMD3<Float>(128, 220, 180) / 255
    public static let peak: Float = 210.0 / 255
    /// The sketch's base dot radius (2 px on its 900 picture rows), in pixels on a 1440-pixel-tall drawable. As in the sketch,
    /// a point is drawn at this × (0.6 + 0.8 × strength): nearer, stronger points are a little larger.
    public static let radiusPx1440: Float = 2.0 * 1440 / 900

    /// The globe's centre in render space (x east, y up, z = -north): the package rectangle's centre at altitude 0.
    public let centre: SIMD3<Float>
    /// Metres: the rectangle's half-diagonal, but at least `minimumRadiusOverCeiling` × the ceiling.
    public let radius: Float
    /// An option for the owner's pole question, not the approved look: rings keep only every k-th 2° meridian, where k is
    /// about 1 / cos(latitude), so points high on the globe stay about 2° of arc apart and still lie on the lattice's meridians.
    public var thinsTop = false

    public init(centre: SIMD3<Float>, radius: Float, thinsTop: Bool = false) {
        self.centre = centre
        self.radius = radius
        self.thinsTop = thinsTop
    }

    /// The globe for a package: centred on its rectangle, at ground level, with every corner of the rectangle inside it.
    public init(extent e: Manifest.Extent, ceiling: Double, thinsTop: Bool = false) {
        self.thinsTop = thinsTop
        let halfEast = (e.maxEast - e.minEast) / 2, halfNorth = (e.maxNorth - e.minNorth) / 2
        let east = (e.minEast + e.maxEast) / 2, north = (e.minNorth + e.maxNorth) / 2
        centre = SIMD3(Float(east), 0, Float(-north))
        radius = Float(max((halfEast * halfEast + halfNorth * halfNorth).squareRoot(), Self.minimumRadiusOverCeiling * ceiling))
    }

    /// Metres: the distance at which a point starts to show, and the distance at which it is at full strength.
    public var fadeStart: Float { Self.fadeStartRadii * radius }
    public var fadeFull: Float { Self.fadeFullRadii * radius }

    /// The lattice's unit directions, upper half only: rings from the equator to `topLatitudeDegrees`, each with a point every
    /// `spacingDegrees` of longitude. y is up.
    public static func directions(thinsTop: Bool = false) -> [SIMD3<Float>] {
        var out: [SIMD3<Float>] = []
        let meridians = 360 / spacingDegrees
        for lat in stride(from: 0, through: topLatitudeDegrees, by: spacingDegrees) {
            let phi = Float(lat) * .pi / 180
            let k = thinsTop ? Self.ringStride(latitudeDegrees: lat, meridians: meridians) : 1
            for lon in stride(from: 0, to: 360, by: spacingDegrees * k) {
                let lambda = Float(lon) * .pi / 180
                out.append(SIMD3(cos(phi) * cos(lambda), sin(phi), cos(phi) * sin(lambda)))
            }
        }
        return out
    }

    /// For `thinsTop`: the largest divisor of `meridians` no greater than 1 / cos(latitude), so a ring's points stay on the
    /// lattice's meridians and spread evenly round it.
    static func ringStride(latitudeDegrees lat: Int, meridians: Int) -> Int {
        let wanted = 1 / cos(Double(lat) * .pi / 180)
        return (1...meridians).filter { meridians % $0 == 0 && Double($0) <= wanted + 1e-9 }.max() ?? 1
    }

    /// The points in render space, three floats each (the GPU reads them as `packed_float3`).
    public func points() -> [Float] {
        var out: [Float] = []
        let dirs = Self.directions(thinsTop: thinsTop)
        out.reserveCapacity(dirs.count * 3)
        for d in dirs {
            let p = centre + radius * d
            out += [p.x, p.y, p.z]
        }
        return out
    }

    /// A point's strength (0...1) at `distance` metres from the eye: the sketch's smoothstep, nothing at `fadeStart` and
    /// beyond, full at `fadeFull` and nearer. The shader `pointV` computes the same curve.
    public func strength(distance: Float) -> Float {
        Self.strength(distance: distance, start: fadeStart, full: fadeFull)
    }

    public static func strength(distance: Float, start: Float, full: Float) -> Float {
        guard start > full else { return distance <= full ? 1 : 0 }
        let t = min(1, max(0, (start - distance) / (start - full)))
        return t * t * (3 - 2 * t)
    }
}
