import Foundation

/// A street stretch as the route uses it: its centre line, possibly walked backwards.
public struct PlannedStretch: Sendable, Equatable {
    public var stretch: StreetStretch
    public var reversed: Bool

    public init(stretch: StreetStretch, reversed: Bool) {
        self.stretch = stretch
        self.reversed = reversed
    }

    /// The centre line in the direction flown.
    public var points: [SIMD2<Double>] {
        let p = stretch.polyline
        return reversed ? Array(p.reversed()) : p
    }

    public var start: SIMD2<Double> { points.first ?? SIMD2(0, 0) }
    public var end: SIMD2<Double> { points.last ?? SIMD2(0, 0) }

    /// Direction at the start, from the first three metres of the line (as the generator does).
    public var startHeading: SIMD2<Double> {
        let p = points
        guard p.count >= 4 else { return unitVector(p.count < 2 ? SIMD2(0, 0) : p[1] - p[0]) }
        return unitVector(p[3] - p[0])
    }

    /// Direction at the end, from the last three metres of the line.
    public var endHeading: SIMD2<Double> {
        let p = points
        guard p.count >= 4 else { return unitVector(p.count < 2 ? SIMD2(0, 0) : p[p.count - 1] - p[p.count - 2]) }
        return unitVector(p[p.count - 1] - p[p.count - 4])
    }

    /// Polyline length in metres.
    public var length: Double {
        let p = points
        var total = 0.0
        for k in 1..<max(p.count, 1) {
            total += hypot(p[k].x - p[k - 1].x, p[k].y - p[k - 1].y)
        }
        return total
    }

    func unitVector(_ v: SIMD2<Double>) -> SIMD2<Double> {
        let l = hypot(v.x, v.y)
        return l > 0 ? v / l : SIMD2(0, 0)
    }
}

/// Where the ground is, for the endless walker. Cities are flat: the ground is the constant 0, and every rule that adds
/// the ground height adds the literal 0.0, so a city's arithmetic is exactly what it was. A terrain package's ground is its
/// obstacle grid (D-0095), read as the highest of the cell and its eight neighbours, so an altitude planned over a point
/// never dips into a cell the nearest-cell reader could pick instead.
public struct GroundModel: Sendable {
    private let source: (any ObstacleSource)?
    private let cell: Double

    private init(source: (any ObstacleSource)?, cell: Double) {
        self.source = source
        self.cell = cell
    }

    /// 0 everywhere. Every city, and the default.
    public static let flat = GroundModel(source: nil, cell: 0)

    /// The obstacle grid of a terrain package, with its cell size.
    public static func terrain(_ obstacles: ObstacleSource, cellSize: Double) -> GroundModel {
        GroundModel(source: obstacles, cell: cellSize)
    }

    public var isFlat: Bool { source == nil }

    /// Metres of ground at a point (0 when flat).
    public func height(east: Double, north: Double) -> Double {
        guard let source else { return 0.0 }
        var out = 0.0
        for dr in -1...1 {
            for dc in -1...1 {
                out = max(out, Double(source.height(east: east + Double(dc) * cell, north: north + Double(dr) * cell)))
            }
        }
        return out
    }

    public func height(_ p: SIMD2<Double>) -> Double { height(east: p.x, north: p.y) }
}

/// The speeds and altitudes the route is assembled with (the generator's command-line defaults).
public struct AssemblySettings: Sendable {
    /// Metres above ground for the stretches (on terrain, above the local ground; see `ground`).
    public var altitude: Double
    /// Knots flown along the stretches.
    public var speedKt: Double
    /// Knots flown along the joins.
    public var joinSpeedKt: Double
    /// Metres of clearance above the tallest obstacle beside a stretch.
    public var margin: Double
    /// Metres either side of the centre line that the corridor check covers.
    public var halfwidth: Double
    /// The ground the stretches are flown above. Flat (0) unless a terrain package says otherwise.
    public var ground: GroundModel

    public init(altitude: Double, speedKt: Double, joinSpeedKt: Double, margin: Double, halfwidth: Double,
                ground: GroundModel = .flat) {
        self.ground = ground
        self.altitude = altitude
        self.speedKt = speedKt
        self.joinSpeedKt = joinSpeedKt
        self.margin = margin
        self.halfwidth = halfwidth
    }

    public static let standard = AssemblySettings(altitude: 15, speedKt: 40, joinSpeedKt: 60, margin: 10, halfwidth: 6)

    /// Metres above the ground a stretch is flown on terrain: well clear of the 25 m cells' small features, and of the 15 m floor.
    public static let terrainHeight = 100.0

    /// A terrain package's stretches: `terrainHeight` above the ground (the obstacle grid), the same speeds, margin and corridor.
    public static func terrain(for city: CityPackage) -> AssemblySettings {
        AssemblySettings(altitude: terrainHeight, speedKt: 40, joinSpeedKt: 60, margin: 10, halfwidth: 6,
                         ground: .terrain(city, cellSize: city.manifest.obstacleGrid.cellSizeM))
    }
}

/// What a waypoint belongs to: a stretch (by its index in the sequence) or a join after it.
public enum AssemblyOwner: Sendable, Equatable {
    case run(Int)
    case join(Int)
}

/// The waypoints of a closed loop, with the owner of each.
public struct Assembly: Sendable, Equatable {
    public var waypoints: [Waypoint]
    public var owners: [AssemblyOwner]

    public init(waypoints: [Waypoint], owners: [AssemblyOwner]) {
        self.waypoints = waypoints
        self.owners = owners
    }
}

/// A planned loop: the stretches in flying order, the joins (`joins[i]` from stretch i to stretch i+1, the last one
/// closing the loop) and the assembled waypoints.
public struct RoutePlan: Sendable {
    public var stretches: [PlannedStretch]
    public var joins: [Join]
    public var assembly: Assembly

    public init(stretches: [PlannedStretch], joins: [Join], assembly: Assembly) {
        self.stretches = stretches
        self.joins = joins
        self.assembly = assembly
    }
}

/// Port of `assemble` in Tools/make_street_routes.py.
public enum RouteAssembler {
    /// Waypoints every 25 m along each stretch; the join path points between them.
    static let waypointSpacing = 25.0
    /// The steepest step the terrain profile is smoothed to: 75 percent of the plan gradient, so the route's samples (the spline
    /// between waypoints is not straight, and its altitude goes with the spline parameter) stay under the checker's limit.
    static let terrainGradient = 0.75 * JoinBuilder.planGradient

    public static func assemble(_ seq: [PlannedStretch], joins: [Join], settings s: AssemblySettings) -> Assembly {
        var out = Assembly(waypoints: [], owners: [])
        let k = seq.count
        guard k > 0, joins.count == k else { return out }
        let planGradient = JoinBuilder.planGradient
        for i in 0..<k {
            let pts = seq[i].points
            let xs = pts.map { $0.x }, ys = pts.map { $0.y }
            let d = cumulativeDistance(pts)
            let length = d.last ?? 0
            let joinIn = joins[(i - 1 + k) % k], joinOut = joins[i]
            let climb = (joinOut.startAlt - s.altitude) / planGradient      // metres of street used to climb before the end
            let descend = (joinIn.endAlt - s.altitude) / planGradient       // metres of street used to descend after the start

            var t: [Double] = []
            var n = 0
            while Double(n) * waypointSpacing < length {
                t.append(Double(n) * waypointSpacing)
                n += 1
            }
            if let last = t.last, length - last > 1.0 { t.append(length) }

            let profile = s.ground.isFlat ? [] : terrainProfile(t, xs: xs, ys: ys, d: d, settings: s)
            for (k, s0) in t.enumerated() {
                let east = interpolate(s0, d, xs)
                let north = interpolate(s0, d, ys)
                var alt = s.altitude
                if !s.ground.isFlat {
                    // On terrain: the ground-following profile. The joins and the stretches meet at different heights, so the whole
                    // loop is smoothed (raise only) after it is assembled; see below.
                    alt = profile[k]
                } else {
                if descend > 0 && s0 < descend {
                    alt = s.altitude + (joinIn.endAlt - s.altitude) * (1 - s0 / descend)
                }
                if climb > 0 && s0 > length - climb {
                    alt = max(alt, s.altitude + (joinOut.startAlt - s.altitude) * (s0 - (length - climb)) / climb)
                }
                }
                out.waypoints.append(Waypoint(east: east, north: north, alt: alt, speedKt: s.speedKt))
                out.owners.append(.run(i))
            }

            // The join to the next stretch: its path points without the two ends (those are the stretches' own points).
            let j = joinOut
            if j.path.count > 2 {
                for m in 1..<(j.path.count - 1) {
                    out.waypoints.append(Waypoint(east: j.path[m].x, north: j.path[m].y, alt: j.alt[m], speedKt: s.joinSpeedKt))
                    out.owners.append(.join(i))
                }
            }
        }
        // On terrain a stretch's profile follows the ground and a join's follows its own path, so they need not meet at one height.
        // Raise (never lower) every waypoint round the closed loop until each step is within the plan gradient: a join's end is
        // lifted to the stretch it lands on, or the stretch's start to the join, and the climb begins early enough to be flown.
        if !s.ground.isFlat && out.waypoints.count >= 2 {
            ProfileRepair.smoothWaypoints(&out.waypoints, gradient: terrainGradient)
        }
        return out
    }

    /// The altitude a stretch is flown at on terrain, at each station `t` (metres along it): the ground there plus the stretch
    /// height, raised (never lowered) so that no step between stations is steeper than the plan gradient. A climb therefore
    /// starts early enough to be flown, and a descent is no faster than the aircraft descends.
    static func terrainProfile(_ t: [Double], xs: [Double], ys: [Double], d: [Double], settings s: AssemblySettings) -> [Double] {
        var alt = t.map { s0 in
            s.ground.height(east: interpolate(s0, d, xs), north: interpolate(s0, d, ys)) + s.altitude
        }
        let n = alt.count
        guard n > 1 else { return alt }
        let g = terrainGradient
        for k in 1..<n { alt[k] = max(alt[k], alt[k - 1] - g * (t[k] - t[k - 1])) }
        for k in stride(from: n - 2, through: 0, by: -1) { alt[k] = max(alt[k], alt[k + 1] - g * (t[k + 1] - t[k])) }
        return alt
    }

    /// Cumulative distance along a polyline, starting at 0.
    static func cumulativeDistance(_ p: [SIMD2<Double>]) -> [Double] {
        var d = [Double](repeating: 0, count: p.count)
        if p.count > 1 {
            for k in 1..<p.count {
                d[k] = d[k - 1] + hypot(p[k].x - p[k - 1].x, p[k].y - p[k - 1].y)
            }
        }
        return d
    }

    /// np.interp(x, xp, fp) for increasing xp: clamped at the ends, linear between.
    static func interpolate(_ x: Double, _ xp: [Double], _ fp: [Double]) -> Double {
        guard let first = xp.first, let last = xp.last else { return 0 }
        if x <= first { return fp[0] }
        if x >= last { return fp[fp.count - 1] }
        var lo = 0, hi = xp.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if xp[mid] <= x { lo = mid } else { hi = mid }
        }
        let span = xp[hi] - xp[lo]
        guard span > 0 else { return fp[lo] }
        return fp[lo] + (fp[hi] - fp[lo]) * ((x - xp[lo]) / span)
    }
}

extension JoinSettings {
    /// The settings the generator builds joins with, for a package: the allowed box is the package extent inset by
    /// 600 m (the generator's BOUNDARY_MARGIN) on every side.
    public static func standard(for manifest: Manifest) -> JoinSettings {
        let e = manifest.extentM
        let margin = 600.0
        return JoinSettings(altitude: 15, joinSpeedKt: 60, maxJoin: 2500, maxClimb: 400, maxTop: 450,
                            cellSize: manifest.obstacleGrid.cellSizeM,
                            minEast: e.minEast + margin, maxEast: e.maxEast - margin,
                            minNorth: e.minNorth + margin, maxNorth: e.maxNorth - margin)
    }
}

extension JoinSettings {
    /// The settings for a terrain package: the same box as `standard(for:)`, joins flown `AssemblySettings.terrainHeight` above
    /// the ground at least, no more than 300 m above it, a climb out of the stretch height of 400 m of street (as on cities),
    /// and the map's own ceiling (`FlightTuning.forMap`) as the top.
    public static func terrain(for city: CityPackage) -> JoinSettings {
        var s = standard(for: city.manifest)
        s.altitude = AssemblySettings.terrainHeight
        s.maxTop = 300
        s.ground = .terrain(city, cellSize: city.manifest.obstacleGrid.cellSizeM)
        s.ceiling = FlightTuning.forMap(city.manifest).ceiling
        return s
    }
}
