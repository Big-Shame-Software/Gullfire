import Foundation

/// One waypoint in a route file: metres east and north, altitude, and speed in knots.
public struct Waypoint: Codable, Sendable, Equatable {
    public var east: Double
    public var north: Double
    public var alt: Double
    public var speedKt: Double

    public init(east: Double, north: Double, alt: Double, speedKt: Double) {
        self.east = east
        self.north = north
        self.alt = alt
        self.speedKt = speedKt
    }
}

/// The route JSON file. The format is public; it is part of the SemVer surface.
public struct RouteFile: Codable, Sendable, Equatable {
    public var name: String
    public var closed: Bool
    public var waypoints: [Waypoint]

    public init(name: String, closed: Bool = true, waypoints: [Waypoint]) {
        self.name = name
        self.closed = closed
        self.waypoints = waypoints
    }
}

/// A closed loop flown as a centripetal Catmull-Rom spline. Samples every 10 m carry
/// position, altitude, speed, tangent and radius of curvature.
public struct Route: Sendable {
    public struct Sample: Sendable, Equatable {
        public var east: Double
        public var north: Double
        public var altitude: Double
        /// Target speed here, metres per second (the waypoint speed, interpolated).
        public var speed: Double
        public var tangentEast: Double
        public var tangentNorth: Double
        /// Radius of curvature, metres (large on straights).
        public var radius: Double
    }

    public let name: String
    public let samples: [Sample]
    public let spacing: Double
    /// The waypoints the route was built from.
    public let waypoints: [Waypoint]
    /// True for a loop (every route made by `init(file:)`); false for an open route made by `init(openFile:)`, which starts at
    /// its first waypoint and ends at its last: nothing in it wraps (`wrap`, `nearestIndex`).
    public let closed: Bool

    public var count: Int { samples.count }
    /// The length of the loop, or of the open route from its first sample to its last.
    public var length: Double { closed ? Double(samples.count) * spacing : Double(max(0, samples.count - 1)) * spacing }

    public init(file: RouteFile, spacing: Double = 10) {
        name = file.name
        self.spacing = spacing
        waypoints = file.waypoints
        closed = true
        samples = Route.build(file.waypoints, spacing: spacing, arcAltitude: Route.interpolatesAltitudeByArc(name))
    }

    /// An open route through the waypoints, in order: a Catmull-Rom spline from the first to the last, ending there (no
    /// closing leg, no wrap). Altitude and speed go with the arc length. `file.closed` is not read: the route files' `closed`
    /// flag has never changed how `init(file:)` builds (one test builds a `closed: false` file as a loop), so a flight plan is
    /// asked for as open here, by the caller. Needs two waypoints.
    public init(openFile file: RouteFile, spacing: Double = 10) {
        name = file.name
        self.spacing = spacing
        waypoints = file.waypoints
        closed = false
        samples = Route.buildOpen(file.waypoints, spacing: spacing)
    }

    /// A sample index brought into the route: wrapped round a loop, or held at the first and last sample of an open route.
    @inline(__always)
    public func wrap(_ index: Int) -> Int {
        if closed { return ((index % samples.count) + samples.count) % samples.count }
        return min(max(index, 0), samples.count - 1)
    }

    /// The route as the autopilot flies it: the same path with the altitude profile raised, never lowered, so that the avoidance
    /// layer stays quiet along it (`ProfileRepair`) and its corners are rounded for the vertical acceleration of the aircraft
    /// flying it (`ProfileSmoother`). Costs a fraction of a second; do it once per route, off the main thread for a new loop.
    public func prepared(obstacles: ObstacleSource) -> Route {
        // An open route (a flight plan) is made with its profile already planned; there is no loop to repair.
        guard closed else { return self }
        return Route(file: RouteFile(name: name, closed: true, waypoints: ProfileSmoother.smooth(waypoints: ProfileRepair.raise(waypoints: waypoints, obstacles: obstacles))), spacing: spacing)
    }

    public static func load(_ url: URL) throws -> Route {
        let file = try JSONDecoder().decode(RouteFile.self, from: Data(contentsOf: url))
        return Route(file: file)
    }

    /// `prepared(obstacles:)` for the street routes, which fly between buildings and are the ones the avoidance layer trips on; Scenic
    /// and River are hand-authored cruises over open ground, and raising their valleys would change what they are.
    public func preparedIfStreet(obstacles: ObstacleSource) -> Route {
        name.hasPrefix("Street") ? prepared(obstacles: obstacles) : self
    }

    /// The index of the sample nearest `east`/`north`. With a `hint`, searches a window around it
    /// Without a hint, it searches the whole route.
    ///
    /// The window is a number of samples either side of the hint (10 m each). The autopilot passes a narrow one: a route can
    /// pass over itself (Scenic's 450 m leg crosses 6 m above its own 70 m leg, 221 samples along), and an aircraft just 20 m
    /// to one side of its own leg is horizontally nearer the leg overhead. With the whole of a 3 km window to choose from the
    /// search jumped there, the autopilot aimed at the other leg's altitude and pitched hard up until it jumped back.
    public func nearestIndex(east: Double, north: Double, hint: Int? = nil, window: Int = 300) -> Int {
        var best = 0
        var bestD = Double.infinity
        let range: Range<Int>
        if let hint, count > 0 {
            if closed {
                range = (hint - window)..<(hint + window)
            } else {
                // An open route has no samples beyond its ends: the window is cut there instead of wrapping.
                let lo = min(max(hint - window, 0), count - 1)
                range = lo..<min(count, max(hint + window, lo + 1))
            }
        } else {
            range = 0..<count
        }
        for raw in range {
            let i = closed ? ((raw % count) + count) % count : raw
            let s = samples[i]
            let d = (s.east - east) * (s.east - east) + (s.north - north) * (s.north - north)
            if d < bestD {
                bestD = d
                best = i
            }
        }
        return best
    }

    // MARK: - Construction

    /// Scenic and River are written with every waypoint's altitude set for a gradient along the line between waypoints, so they
    /// are flown with the altitude linear in arc length. Street and endless loops keep the spline-parameter interpolation their
    /// profile repair and smoothing were tuned and soaked with (changing it made their smoothness numbers worse).
    public static func interpolatesAltitudeByArc(_ name: String) -> Bool { name == "Scenic" || name == "River" }

    static func build(_ wp: [Waypoint], spacing: Double, arcAltitude: Bool = false) -> [Sample] {
        let n = wp.count
        guard n >= 4 else { return [] }
        // Dense points along each closed segment, with altitude and speed interpolated.
        var dense: [(e: Double, n: Double, alt: Double, spd: Double)] = []
        let perSegment = 200
        for i in 0..<n {
            let p0 = wp[(i - 1 + n) % n], p1 = wp[i], p2 = wp[(i + 1) % n], p3 = wp[(i + 2) % n]
            // Altitude and speed go linearly with the spline parameter, or (arcAltitude) with the arc length along the segment.
            // The centripetal spline moves unevenly in its parameter where a long segment meets short ones, and a parameter-linear
            // altitude then climbs several times faster than the waypoints say (the River fork junction: 1.17 against 0.27).
            var pts: [(e: Double, n: Double)] = []
            pts.reserveCapacity(perSegment + 1)
            for k in 0...perSegment { pts.append(catmullRom(p0, p1, p2, p3, Double(k) / Double(perSegment))) }
            var arc = [0.0]
            for k in 1...perSegment {
                let a = pts[k - 1], b = pts[k]
                arc.append(arc[k - 1] + ((b.e - a.e) * (b.e - a.e) + (b.n - a.n) * (b.n - a.n)).squareRoot())
            }
            let segmentLength = arc[perSegment]
            for k in 0..<perSegment {
                let linear = Double(k) / Double(perSegment)
                let u = arcAltitude && segmentLength > 0 ? arc[k] / segmentLength : linear
                let alt = p1.alt + (p2.alt - p1.alt) * u
                let spd = (p1.speedKt + (p2.speedKt - p1.speedKt) * u) * FlightTuning.knotsToMetresPerSecond
                dense.append((pts[k].e, pts[k].n, alt, spd))
            }
        }
        // Arc length along the dense points, then resample every `spacing` metres.
        var cum = [0.0]
        for i in 1..<(dense.count + 1) {
            let a = dense[i - 1], b = dense[i % dense.count]
            cum.append(cum[i - 1] + ((b.e - a.e) * (b.e - a.e) + (b.n - a.n) * (b.n - a.n)).squareRoot())
        }
        let total = cum.last ?? 0
        let count = Int(total / spacing)
        var out: [Sample] = []
        out.reserveCapacity(count)
        var j = 0
        for k in 0..<count {
            let s = Double(k) * spacing
            while j < dense.count - 1 && cum[j + 1] < s { j += 1 }
            let a = dense[j], b = dense[(j + 1) % dense.count]
            let seg = cum[j + 1] - cum[j]
            let f = seg > 0 ? (s - cum[j]) / seg : 0
            out.append(Sample(east: a.e + (b.e - a.e) * f, north: a.n + (b.n - a.n) * f,
                              altitude: a.alt + (b.alt - a.alt) * f, speed: a.spd + (b.spd - a.spd) * f,
                              tangentEast: 0, tangentNorth: 0, radius: 1e6))
        }
        // Tangents and radius of curvature from neighbouring samples.
        let m = out.count
        for i in 0..<m {
            let prev = out[(i - 1 + m) % m], next = out[(i + 1) % m]
            let te = next.east - prev.east, tn = next.north - prev.north
            let len = (te * te + tn * tn).squareRoot()
            out[i].tangentEast = len > 0 ? te / len : 0
            out[i].tangentNorth = len > 0 ? tn / len : 0
        }
        for i in 0..<m {
            let a = out[(i - 1 + m) % m], b = out[(i + 1) % m]
            let turn = atan2(a.tangentEast * b.tangentNorth - a.tangentNorth * b.tangentEast,
                             a.tangentEast * b.tangentEast + a.tangentNorth * b.tangentNorth)
            let arc = 2 * spacing
            out[i].radius = abs(turn) > 1e-6 ? min(1e6, arc / abs(turn)) : 1e6
        }
        return out
    }

    /// The open-route twin of `build`: the spline runs from the first waypoint to the last, the end waypoints take a mirrored
    /// ghost neighbour for their tangent, the last sample is the last waypoint itself, and the tangents there are one-sided.
    static func buildOpen(_ wp: [Waypoint], spacing: Double) -> [Sample] {
        let n = wp.count
        guard n >= 2 else { return [] }
        func ghost(_ a: Waypoint, _ b: Waypoint) -> Waypoint {
            Waypoint(east: 2 * a.east - b.east, north: 2 * a.north - b.north, alt: a.alt, speedKt: a.speedKt)
        }
        var dense: [(e: Double, n: Double, alt: Double, spd: Double)] = []
        for i in 0..<(n - 1) {
            let p1 = wp[i], p2 = wp[i + 1]
            let p0 = i > 0 ? wp[i - 1] : ghost(p1, p2)
            let p3 = i + 2 < n ? wp[i + 2] : ghost(p2, p1)
            let chord = ((p2.east - p1.east) * (p2.east - p1.east) + (p2.north - p1.north) * (p2.north - p1.north)).squareRoot()
            let perSegment = min(200, max(8, Int(chord / 2)))
            var pts: [(e: Double, n: Double)] = []
            pts.reserveCapacity(perSegment + 1)
            for k in 0...perSegment { pts.append(catmullRom(p0, p1, p2, p3, Double(k) / Double(perSegment))) }
            var arc = [0.0]
            for k in 1...perSegment {
                let a = pts[k - 1], b = pts[k]
                arc.append(arc[k - 1] + ((b.e - a.e) * (b.e - a.e) + (b.n - a.n) * (b.n - a.n)).squareRoot())
            }
            let segmentLength = arc[perSegment]
            for k in 0..<perSegment {
                let u = segmentLength > 0 ? arc[k] / segmentLength : Double(k) / Double(perSegment)
                dense.append((pts[k].e, pts[k].n, p1.alt + (p2.alt - p1.alt) * u,
                              (p1.speedKt + (p2.speedKt - p1.speedKt) * u) * FlightTuning.knotsToMetresPerSecond))
            }
        }
        let last = wp[n - 1]
        dense.append((last.east, last.north, last.alt, last.speedKt * FlightTuning.knotsToMetresPerSecond))
        var cum = [0.0]
        for i in 1..<dense.count {
            let a = dense[i - 1], b = dense[i]
            cum.append(cum[i - 1] + ((b.e - a.e) * (b.e - a.e) + (b.n - a.n) * (b.n - a.n)).squareRoot())
        }
        let total = cum.last ?? 0
        let count = Int(total / spacing) + 1
        var out: [Sample] = []
        out.reserveCapacity(count + 1)
        var j = 0
        for k in 0..<count {
            let s = Double(k) * spacing
            while j < dense.count - 2 && cum[j + 1] < s { j += 1 }
            let a = dense[j], b = dense[j + 1]
            let seg = cum[j + 1] - cum[j]
            let f = seg > 0 ? min(1, (s - cum[j]) / seg) : 0
            out.append(Sample(east: a.e + (b.e - a.e) * f, north: a.n + (b.n - a.n) * f,
                              altitude: a.alt + (b.alt - a.alt) * f, speed: a.spd + (b.spd - a.spd) * f,
                              tangentEast: 0, tangentNorth: 0, radius: 1e6))
        }
        // The route ends exactly on its last waypoint (the samples above stop short of it by up to one spacing).
        if total - Double(count - 1) * spacing > 0.5, let d = dense.last {
            out.append(Sample(east: d.e, north: d.n, altitude: d.alt, speed: d.spd, tangentEast: 0, tangentNorth: 0, radius: 1e6))
        }
        let m = out.count
        guard m >= 2 else { return out }
        for i in 0..<m {
            let prev = out[max(i - 1, 0)], next = out[min(i + 1, m - 1)]
            let te = next.east - prev.east, tn = next.north - prev.north
            let len = (te * te + tn * tn).squareRoot()
            out[i].tangentEast = len > 0 ? te / len : 0
            out[i].tangentNorth = len > 0 ? tn / len : 0
        }
        if m >= 3 {
            for i in 1..<(m - 1) {
                let a = out[i - 1], b = out[i + 1]
                let turn = atan2(a.tangentEast * b.tangentNorth - a.tangentNorth * b.tangentEast,
                                 a.tangentEast * b.tangentEast + a.tangentNorth * b.tangentNorth)
                out[i].radius = abs(turn) > 1e-6 ? min(1e6, 2 * spacing / abs(turn)) : 1e6
            }
        }
        return out
    }

    /// Centripetal Catmull-Rom (alpha 0.5) between p1 and p2 at parameter t in [0, 1].
    static func catmullRom(_ p0: Waypoint, _ p1: Waypoint, _ p2: Waypoint, _ p3: Waypoint, _ t: Double) -> (e: Double, n: Double) {
        func dist(_ a: Waypoint, _ b: Waypoint) -> Double {
            ((a.east - b.east) * (a.east - b.east) + (a.north - b.north) * (a.north - b.north)).squareRoot()
        }
        let t0 = 0.0
        let t1 = t0 + max(1e-6, dist(p0, p1).squareRoot())
        let t2 = t1 + max(1e-6, dist(p1, p2).squareRoot())
        let t3 = t2 + max(1e-6, dist(p2, p3).squareRoot())
        let u = t1 + (t2 - t1) * t
        func lerp(_ a: (e: Double, n: Double), _ b: (e: Double, n: Double), _ ta: Double, _ tb: Double) -> (e: Double, n: Double) {
            let f = (u - ta) / (tb - ta)
            return (a.e + (b.e - a.e) * f, a.n + (b.n - a.n) * f)
        }
        let a1 = (e: p0.east, n: p0.north), a2 = (e: p1.east, n: p1.north)
        let a3 = (e: p2.east, n: p2.north), a4 = (e: p3.east, n: p3.north)
        let b1 = lerp(a1, a2, t0, t1), b2 = lerp(a2, a3, t1, t2), b3 = lerp(a3, a4, t2, t3)
        let c1 = lerp(b1, b2, t0, t2), c2 = lerp(b2, b3, t1, t3)
        return lerp(c1, c2, t1, t2)
    }
}
