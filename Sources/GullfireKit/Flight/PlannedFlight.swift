import Foundation
import simd

// A planned flight (1.5, click to fly): an OPEN route from the aircraft through one or more ground points, flown once. The
// legs are straight (no street following) at roofline: the tallest roof within 30 m of the path plus 30 m, never below the
// floor. The planner (D-0015) builds its plans the same way, so this is the one place that makes them.
//
// An open plan does not end at its last point: it carries straight on along a PLANNED ROOFLINE LEG back to the nearest route (J1,
// `joinCandidates`), built by the same planner (250 m turn arcs, roofline profile) and assembled with the plan as one route, so
// the profile and the turns are continuous. When no route can be reached it ends in a circling loop instead (`Built.circling`).

public enum PlannedFlight {
    /// Metres between the samples the plan is built from (and the route's own sample spacing).
    static let spacing = 10.0
    /// The roofs that count are those within this many metres of the path, and the plan clears the tallest by `roofMargin`.
    static let roofRadius = 30.0
    static let roofMargin = 30.0
    /// The plan has ended when the aircraft is this close to its last point (or the nearest sample is the last).
    static let arriveRadius = 30.0
    /// Normal cruise speed of a plan, knots (the Scenic route flies 80 to 90).
    static let cruiseKnots = 80.0
    /// A last point nearer than this to where the aircraft is (or a point nearer than this to the one before) is no leg.
    static let minLeg = 20.0

    /// The plan as an open route: from the aircraft's position through `points` (east, north, metres), in order. Nil when
    /// the plan has no leg (every point within `minLeg` of the one before), or a point lies outside `extent`.
    ///
    /// The altitude profile starts from the aircraft's own altitude and is made in four steps, each only raising: the
    /// roofline need at each 10 m sample (`buildLeg`, one leg at a time); climbs started early enough to follow at the climb
    /// gradient the joins use (the `ProfileRepair` rule); the descent from the aircraft's altitude at that gradient; and
    /// `ProfileSmoother` on the open run, so the vertical acceleration and pitch rate of a climb stay inside the 1.2.1 ride
    /// limits (those three are `assemble`). The app builds the legs one at a time as points are clicked, and caches them; this
    /// is the same code for a whole plan at once.
    public static func plan(from state: FlightState, points: [SIMD2<Double>], obstacles: ObstacleSource,
                             extent: Manifest.Extent, tuning: FlightTuning = FlightTuning(), name: String = "Plan") -> Result<Route, PlanFailure> {
        // The legs: drop a point too near the one before it.
        var path = [SIMD2(state.east, state.north)]
        for p in points {
            guard inside(p, extent) else { return .failure(.offMap) }
            if simd_distance(p, path[path.count - 1]) >= minLeg { path.append(p) }
        }
        guard path.count >= 2 else { return .failure(.noLeg) }
        var legs: [Leg] = []
        var heading: Double? = nil   // the lead-in is straight, as C1 had it; the first arc is at the first point
        for k in 1..<path.count {
            switch buildLeg(from: path[k - 1], to: path[k], heading: heading, obstacles: obstacles, extent: extent, tuning: tuning) {
            case .success(let leg): legs.append(leg)
            case .failure(let why): return .failure(why)
            }
            let incoming = heading ?? atan2(path[k].x - path[k - 1].x, path[k].y - path[k - 1].y)
            heading = roundedHeading(turnPath(from: path[k - 1], heading: incoming, to: path[k]).endHeading)
        }
        guard let made = assemble(legs: legs, state: state, tuning: tuning, name: name) else { return .failure(.noLeg) }
        return .success(made.route)
    }

    static func inside(_ p: SIMD2<Double>, _ extent: Manifest.Extent) -> Bool {
        p.x >= extent.minEast && p.x <= extent.maxEast && p.y >= extent.minNorth && p.y <= extent.maxNorth
    }

    // MARK: Legs, built one at a time (1.5, flight plans)

    /// One straight leg between two ground points: its sample positions (from the start to the end, about `spacing` apart) and
    /// the roofline need at each (the tallest roof within `roofRadius` plus `roofMargin`, never below the floor). This is the
    /// expensive part of a plan; it does not depend on the aircraft, so it is cached by its two end points (`LegKey`).
    public struct Leg: Sendable, Equatable {
        public let from: SIMD2<Double>
        public let to: SIMD2<Double>
        public let positions: [SIMD2<Double>]
        public let need: [Double]
    }

    /// A leg's two end points, to the bit, and the heading it arrives at its start point with (tenths of a degree, see
    /// `headingTenths`), as a dictionary key. The heading shapes the leg (the arc at its start), so it is part of its identity.
    public struct LegKey: Hashable, Sendable {
        let fromEast: UInt64, fromNorth: UInt64, toEast: UInt64, toNorth: UInt64
        let heading: Int
        /// The radius the leg's first arc is on, in tenths of a metre (the usual `turnRadius` for all but the way back's first turn).
        let radius: Int
        public init(from: SIMD2<Double>, to: SIMD2<Double>, heading: Double? = nil, radius: Double = PlannedFlight.turnRadius) {
            fromEast = from.x.bitPattern; fromNorth = from.y.bitPattern; toEast = to.x.bitPattern; toNorth = to.y.bitPattern
            self.heading = heading.map { PlannedFlight.headingTenths($0) } ?? -1
            self.radius = Int((radius * 10).rounded())
        }
        /// The same two end points with no heading: how the map looks a leg's status up.
        public var endpoints: LegKey { LegKey(fromEast: fromEast, fromNorth: fromNorth, toEast: toEast, toNorth: toNorth) }
        private init(fromEast: UInt64, fromNorth: UInt64, toEast: UInt64, toNorth: UInt64) {
            self.fromEast = fromEast; self.fromNorth = fromNorth; self.toEast = toEast; self.toNorth = toNorth; heading = -1
            radius = Int((PlannedFlight.turnRadius * 10).rounded())
        }
    }

    // MARK: Turns at the points

    /// The radius of the arc a plan turns on at each point (and at the aircraft, for the lead-in), metres. At the plan's 80 kt
    /// (41 m/s) a 250 m turn needs v^2 / (g r) = 0.69, so about 34 degrees of bank, under the aircraft's 45 degree limit; a
    /// sharper turn would be one the aircraft cannot fly, and it swings wide of the roofline the plan was read along (seen on
    /// Chicago at a 176 degree reversal, 200 m wide into a 190 m tower).
    public static let turnRadius = 250.0
    /// A turn smaller than this many degrees is not worth an arc: the leg is straight.
    static let straightDegrees = 2.0

    /// The heading an arc is built with and a leg is cached by is a multiple of this many degrees. The arc's tangent then differs
    /// from the true arrival by at most half of it (1 degree, flyable), and an edit that moves the aircraft a little along its
    /// lead-in leaves every later leg's key as it was, so the legs after the lead-in are not built again.
    static let headingQuantum = 2.0

    /// A heading in tenths of a degree, 0 to 3599, quantised to `headingQuantum` (the cache key's, and what a leg is built with).
    static func headingTenths(_ heading: Double) -> Int {
        let deg = heading * 180 / .pi
        let t = Int(((deg / headingQuantum).rounded() * headingQuantum * 10).rounded())
        return ((t % 3600) + 3600) % 3600
    }

    /// `heading` quantised to `headingQuantum`, as radians.
    static func roundedHeading(_ heading: Double) -> Double { Double(headingTenths(heading)) / 10 * .pi / 180 }

    /// The path from `p`, leaving along `heading`, to `q`: an arc of `turnRadius` tangent at `p`, then a straight line to `q`.
    /// `arc` is nil for a straight path. `endHeading` is the heading the path arrives at `q` with.
    struct TurnPath {
        var arc: (centre: SIMD2<Double>, start: Double, sweep: Double, clockwise: Bool)?
        /// The radius the arc is on (`turnRadius`, or a tighter one for the way back's first turn).
        var radius = PlannedFlight.turnRadius
        var leave: SIMD2<Double>
        var endHeading: Double
    }

    static func turnPath(from p: SIMD2<Double>, heading: Double, to q: SIMD2<Double>, farSide: Bool = false, radius: Double = turnRadius) -> TurnPath {
        let v = q - p
        let bearing = atan2(v.x, v.y)
        var diff = bearing - heading
        diff = atan2(sin(diff), cos(diff))
        let straight = TurnPath(arc: nil, radius: radius, leave: p, endHeading: bearing)
        if abs(diff) < straightDegrees * .pi / 180 { return straight }
        let d = SIMD2(sin(heading), cos(heading))
        let right = SIMD2(d.y, -d.x)
        var clockwise = (diff > 0) != farSide   // Q's side: the shorter turn (`farSide`: the other, a longer turn)
        var centre = p + (clockwise ? right : -right) * radius
        if simd_distance(q, centre) < radius + 1 {
            clockwise.toggle()   // Q is inside that circle: the other side, the longer way round
            centre = p + (clockwise ? right : -right) * radius
            // (Inside both circles needs q within about 2 R of p and almost abreast of it: not a point 20 m or more from p.)
            if simd_distance(q, centre) < radius + 1 { return straight }
        }
        let start = atan2(p.y - centre.y, p.x - centre.x)
        let toQ = atan2(q.y - centre.y, q.x - centre.x)
        let alpha = acos(radius / simd_distance(q, centre))
        let leaveAngle = clockwise ? toQ + alpha : toQ - alpha
        var sweep = clockwise ? start - leaveAngle : leaveAngle - start
        sweep = sweep.truncatingRemainder(dividingBy: 2 * .pi)
        if sweep < 0 { sweep += 2 * .pi }
        if sweep > 2 * .pi - 1e-6 { sweep = 0 }
        if sweep < 1e-9 { return straight }
        let leave = centre + SIMD2(cos(leaveAngle), sin(leaveAngle)) * radius
        let w = q - leave
        return TurnPath(arc: (centre, start, sweep, clockwise), radius: radius, leave: leave, endHeading: atan2(w.x, w.y))
    }

    /// The headings a closed loop through `points` arrives at each point with, each point's turn flown on the arc the leg
    /// before it ends in: found by going round until they settle (each depends on the one before, and the first on the last).
    /// Rounded to a tenth of a degree. Needs two points or more.
    static func loopHeadings(points: [SIMD2<Double>]) -> [Double] {
        let n = points.count
        var h = (0..<n).map { j -> Double in
            let v = points[j] - points[(j + n - 1) % n]
            return atan2(v.x, v.y)
        }
        for _ in 0..<8 {
            var change = 0.0
            for j in 0..<n {
                let k = (j + 1) % n
                let end = turnPath(from: points[j], heading: roundedHeading(h[j]), to: points[k]).endHeading
                change = max(change, abs(atan2(sin(end - h[k]), cos(end - h[k]))))
                h[k] = end
            }
            if change < 0.0005 { break }
        }
        return h.map(roundedHeading)
    }

    /// The length, in kilometres, of the path the plan flies through `points`, from point 1: each leg's arc at its start point (the
    /// same turns `legRequests` builds, with `turnPath`) and the straight to the next point, and for a loop the closing leg too.
    /// Geometry only: no obstacle is read, so it says nothing of the roofline climbs, and nothing of the lead-in from the aircraft.
    /// The first leg of an open plan is straight (no heading to arrive with). Zero for fewer than two points.
    public static func pathLength(points: [SIMD2<Double>], loop: Bool) -> Double {
        let n = points.count
        guard n >= 2 else { return 0 }
        func leg(_ p: SIMD2<Double>, heading: Double?, _ q: SIMD2<Double>) -> (metres: Double, endHeading: Double) {
            let turn = turnPath(from: p, heading: heading ?? atan2(q.x - p.x, q.y - p.y), to: q)
            guard let arc = turn.arc else { return (simd_distance(p, q), turn.endHeading) }
            return (turnRadius * arc.sweep + simd_distance(turn.leave, q), turn.endHeading)
        }
        var metres = 0.0
        if loop {
            let headings = loopHeadings(points: points)
            for a in 0..<n { metres += leg(points[a], heading: headings[a], points[(a + 1) % n]).metres }
        } else {
            var h: Double? = nil
            for a in 0..<(n - 1) {
                let made = leg(points[a], heading: h, points[a + 1])
                metres += made.metres
                h = roundedHeading(made.endHeading)
            }
        }
        return metres / 1000
    }

    /// The samples of the arc of `turn` from `a`, in steps of at most `spacing` metres, then the straight to `b`, ending exactly on it.
    static func arcPath(from a: SIMD2<Double>, turn: TurnPath, to b: SIMD2<Double>) -> [SIMD2<Double>] {
        guard let arc = turn.arc else { return [a] }
        var positions = [a]
        let steps = max(1, Int((turn.radius * arc.sweep / spacing).rounded(.up)))
        for i in 1...steps {
            let angle = arc.clockwise ? arc.start - arc.sweep * Double(i) / Double(steps) : arc.start + arc.sweep * Double(i) / Double(steps)
            positions.append(arc.centre + SIMD2(cos(angle), sin(angle)) * turn.radius)
        }
        let leave = positions[positions.count - 1]
        let pieces = max(1, Int((simd_distance(leave, b) / spacing).rounded(.up)))
        for i in 1...pieces { positions.append(i == pieces ? b : leave + (b - leave) * (Double(i) / Double(pieces))) }
        return positions
    }

    /// The leg from `a` to `b` (step 1 of a plan). Fails `.offMap` when `b` (or `a`, with `checkStart`) is outside `extent`,
    /// `.tooTall` when a roof's need is above the ceiling clamp (roof + 30 m cannot be flown), `.noLeg` under `minLeg` (or
    /// when `isCancelled` says so; the caller drops it). Pure and thread-safe: the app builds it off the main thread.
    /// With a `heading` (radians, 0 north, clockwise) the leg is the arc at `a` that turns the aircraft's way round to face `b`
    /// (`turnPath`), then the straight to `b`; without one, or when `b` is within 2 degrees of dead ahead, it is straight.
    public static func buildLeg(from a: SIMD2<Double>, to b: SIMD2<Double>, heading: Double? = nil, radius: Double = turnRadius, obstacles: ObstacleSource,
                                extent: Manifest.Extent, tuning: FlightTuning = FlightTuning(), checkStart: Bool = false,
                                isCancelled: () -> Bool = { false }) -> Result<Leg, PlanFailure> {
        guard inside(b, extent), !checkStart || inside(a, extent) else { return .failure(.offMap) }
        guard simd_distance(a, b) >= minLeg else { return .failure(.noLeg) }
        var positions = [a]
        if let heading {
            let near = turnPath(from: a, heading: roundedHeading(heading), to: b, radius: radius)
            if near.arc != nil {
                var arcPositions = arcPath(from: a, turn: near, to: b)
                if !arcPositions.allSatisfy({ inside($0, extent) }) {
                    // The arc leaves the map: the other side (the longer turn), or no leg.
                    let far = turnPath(from: a, heading: roundedHeading(heading), to: b, farSide: true, radius: radius)
                    guard far.arc != nil else { return .failure(.offMap) }
                    arcPositions = arcPath(from: a, turn: far, to: b)
                    guard arcPositions.allSatisfy({ inside($0, extent) }) else { return .failure(.offMap) }
                }
                positions = arcPositions
            }
        }
        if positions.count == 1 {
            // Sample every `spacing` metres (a leg is cut into equal pieces of about that length, so each leg ends on its point).
            let pieces = max(1, Int((simd_distance(a, b) / spacing).rounded()))
            for i in 1...pieces { positions.append(a + (b - a) * (Double(i) / Double(pieces))) }
        }
        let top = tuning.ceiling - 5   // the plan never flies above this
        var need = [Double](repeating: 0, count: positions.count)
        for i in 0..<positions.count {
            if i % 16 == 0, isCancelled() { return .failure(.noLeg) }
            let roof = tallestRoof(near: positions[i], radius: roofRadius, obstacles: obstacles)
            need[i] = max(tuning.floor, roof + roofMargin)
            if need[i] > top { return .failure(.tooTall) }   // a roof the clamp would put the plan under
        }
        return .success(Leg(from: a, to: b, positions: positions, need: need))
    }

    /// Steps 2 to 4 of a plan, on legs in order (each starting where the one before ended): the early climb, the descent from
    /// the aircraft's altitude, `ProfileSmoother` on the open run, the ceiling clamp, and the open route through the lot.
    /// `legEnds` are the sample indices (in the route) at which each leg ends. Cheap. Nil when there is nothing to fly.
    static func assemble(legs: [Leg], state: FlightState, tuning: FlightTuning, name: String) -> (route: Route, legEnds: [Int])? {
        guard let first = legs.first else { return nil }
        var positions = first.positions
        var alt = first.need
        var ends = [positions.count - 1]
        for leg in legs.dropFirst() {
            positions += leg.positions.dropFirst()
            alt += leg.need.dropFirst()
            ends.append(positions.count - 1)
        }
        let n = positions.count
        let top = tuning.ceiling - 5
        // Distances along the path (the samples are not exactly `spacing` apart on a leg's last piece).
        var along = [Double](repeating: 0, count: n)
        for i in 1..<n { along[i] = along[i - 1] + simd_distance(positions[i - 1], positions[i]) }
        let gradient = ProfileSmoother.Settings().gradient
        // 2. A climb starts early enough to follow: each sample is at least the next one less the gradient over the gap.
        for i in stride(from: n - 2, through: 0, by: -1) {
            alt[i] = max(alt[i], alt[i + 1] - gradient * (along[i + 1] - along[i]))
        }
        // 3. The descent from where the aircraft is: no lower than the glide from its altitude at the same gradient.
        for i in 0..<n {
            alt[i] = max(alt[i], state.altitude - gradient * along[i])
        }
        // 4. Round the corners of the profile for the aircraft's vertical acceleration (raise only, an open run).
        let speed = cruiseKnots * FlightTuning.knotsToMetresPerSecond
        alt = ProfileSmoother.smooth(altitudes: alt, speeds: [Double](repeating: speed, count: n), spacing: spacing, closed: false)
        for i in 0..<n { alt[i] = min(alt[i], top) }

        let waypoints = (0..<n).map { Waypoint(east: positions[$0].x, north: positions[$0].y, alt: alt[$0], speedKt: cruiseKnots) }
        let route = Route(openFile: RouteFile(name: name, closed: false, waypoints: waypoints), spacing: spacing)
        guard route.count >= 2 else { return nil }
        return (route, ends.map { min(route.count - 1, Int((along[$0] / spacing).rounded())) })
    }

    /// The closed roofline route through `legs` (leg k runs from point k to point k + 1, the last back to point 0), flown as
    /// an ordinary loop: it wraps and never finishes. Its profile: the roofline need per sample, the early climb applied round
    /// the loop (wrapping), the ceiling clamp, then `ProfileRepair` and the closed `ProfileSmoother` (`Route.prepared`).
    /// Returns the route and the sample index of each point on it (where each leg starts).
    static func assembleLoop(legs: [Leg], obstacles: ObstacleSource, tuning: FlightTuning, name: String) -> (route: Route, pointIndices: [Int])? {
        guard legs.count >= 2 else { return nil }
        var positions: [SIMD2<Double>] = []
        var alt: [Double] = []
        var starts: [Int] = []
        for leg in legs {
            starts.append(positions.count)
            positions += leg.positions.dropLast()   // the last position is the next leg's first
            alt += leg.need.dropLast()
        }
        let n = positions.count
        guard n >= 4 else { return nil }
        let top = tuning.ceiling - 5
        let gradient = ProfileSmoother.Settings().gradient
        var gap = [Double](repeating: 0, count: n)
        for i in 0..<n { gap[i] = simd_distance(positions[i], positions[(i + 1) % n]) }
        // The early climb, round the loop: two sweeps, so a climb that starts before the first sample is carried through.
        for _ in 0..<2 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                alt[i] = max(alt[i], alt[(i + 1) % n] - gradient * gap[i])
            }
        }
        for i in 0..<n { alt[i] = min(alt[i], top) }
        let waypoints = (0..<n).map { Waypoint(east: positions[$0].x, north: positions[$0].y, alt: alt[$0], speedKt: cruiseKnots) }
        let route = Route(file: RouteFile(name: name, closed: true, waypoints: waypoints), spacing: spacing).prepared(obstacles: obstacles)
        guard route.count >= 4 else { return nil }
        var arc = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { arc[i + 1] = arc[i] + gap[i] }
        return (route, starts.map { min(route.count - 1, Int((arc[$0] / arc[n] * Double(route.count)).rounded())) })
    }

    /// A leg a plan needs: from `from` to `to` (`toPoint` is the plan point it ends at, for the progress line), and whether the
    /// start is to be checked against the map (a plan point is; the aircraft is not, as `plan` has always done).
    public struct LegRequest: Sendable, Equatable {
        public let from: SIMD2<Double>
        public let to: SIMD2<Double>
        /// The heading (radians) the aircraft arrives at `from` with, to `headingQuantum`: the arc at `from` is tangent to it.
        /// Nil for the lead-in from the aircraft, which is straight (as click to fly always was).
        public let heading: Double?
        public let fromPoint: Int   // the plan point it starts at, -1 for the aircraft
        public let toPoint: Int
        /// One of the closed loop's legs, as against the lead-in (an open route, the lap that leads into the loop).
        public let loopLeg: Bool
        /// The radius of the arc at `from`: `turnRadius`, except for the way back's first turn at the map's edge.
        public var radius = PlannedFlight.turnRadius
        public var key: LegKey { LegKey(from: from, to: to, heading: heading, radius: radius) }
    }

    /// What a leg turned out to be, for the map: from point `from` (-1 the aircraft) to point `to`; nil `failure` is a good leg.
    public struct LegStatus: Sendable, Equatable {
        public let from: Int
        public let to: Int
        public let failure: PlanFailure?
    }

    /// The legs a plan needs, in the order they are flown. The lead-in: straight from the aircraft to the next point (left out
    /// when the aircraft is within `minLeg` of it), then the legs between points, each leaving the heading the one before
    /// arrived with (a point within `minLeg` of the one before is dropped). Open, it stops at the last point. With Loop on (and
    /// 2 points or more) the lead-in carries on to point 1, one open lap that arrives along the closing leg, and then come the
    /// closed loop's own legs, from `next` round, with the loop's headings (`loopHeadings`, which do not depend on the aircraft).
    public static func legRequests(aircraft: SIMD2<Double>, points: [SIMD2<Double>], next: Int, loop: Bool) -> [LegRequest] {
        let n = points.count
        guard n > 0, next >= 0, next < n else { return [] }
        let looping = loop && n >= 2
        var out: [LegRequest] = []
        var current = aircraft, currentIndex = -1
        var h: Double? = nil
        for j in (Array(next..<n) + (looping ? [0] : [])) where simd_distance(points[j], current) >= minLeg {
            out.append(LegRequest(from: current, to: points[j], heading: h, fromPoint: currentIndex, toPoint: j, loopLeg: false))
            // The arc at the first point is tangent to the lead-in's own direction; after that, to the turn before it.
            h = roundedHeading(turnPath(from: current, heading: h ?? atan2(points[j].x - current.x, points[j].y - current.y), to: points[j]).endHeading)
            current = points[j]
            currentIndex = j
        }
        if looping {
            let headings = loopHeadings(points: points)
            for t in 0..<n {
                let a = (next + t) % n, b = (next + t + 1) % n
                out.append(LegRequest(from: points[a], to: points[b], heading: headings[a], fromPoint: a, toPoint: b, loopLeg: true))
            }
        }
        return out
    }

    /// The leg a plan could not fly: the plan point it starts at (an index into the plan's points; -1 is the lead-in from the
    /// aircraft; the closing leg of a loop starts at the last point; -2 is a loop that could not be put together), and why.
    public struct Stop: Sendable, Equatable {
        public let leg: Int
        public let failure: PlanFailure
    }

    /// What a plan is flown as (`build`).
    public struct Built: Sendable {
        /// The open route to fly now: from the aircraft through the legs that can be flown. With Loop on and every leg good it
        /// is the lead-in lap, which ends at point 1 where the loop takes over. Nil when there is none.
        public var route: Route?
        /// For each plan point, the sample of `route` at which it is first reached; nil when `route` never gets there.
        public var reached: [Int?]
        /// The plan point each leg of `route` ends at, and the sample it ends at, in order (a loop's lap passes point 1 twice).
        public var leadSteps: [(point: Int, sample: Int)] = []
        /// A loop, when Loop is on and every leg of it can be flown: the closed route, and each plan point's sample on it.
        public var loop: Route?
        public var loopIndices: [Int] = []
        /// The first leg that failed; the plan stops before it.
        public var stop: Stop?
        /// Every leg asked for, good or not (the map draws X marks for the failed ones).
        public var legStatuses: [LegStatus] = []
        /// At least one leg of the plan itself (not of its way back) can be flown.
        public var hasPlanLegs = false
        /// The way back to a route, flown as the end of `route` (an open plan, or one that has stopped): the two join points are
        /// not plan points, and `reached`, `leadSteps` and the plan's numbering are as they would be without it.
        public var join: JoinPlan?
        /// No route could be joined: `route` ends by entering this circling loop (`Circling`).
        public var circling: Circling?
        /// A way back was asked for and neither a join nor a circle could be built. `stop` keeps the plan's own reason when it has
        /// one (a plan that stopped); otherwise it is `Stop(leg: -3)`.
        public var noWayBack = false
    }

    /// The way back to a route that an open plan ends with (J1): the route it joins (an index into the `joinRoutes` given to
    /// `build`), and the planned leg to it. The leg runs from E (the plan's end) to J0, then to J1, both samples of the route
    /// `joinLead` metres apart along its own direction, so the route is taken up flying along it.
    public struct JoinPlan: Sendable, Equatable {
        public let routeIndex: Int
        /// How far ahead of the route's nearest sample to E (metres, along the route) J1 is.
        public let offset: Double
        public let j0Sample: Int
        public let j1Sample: Int
        /// E, the plan's end point, and the two join points (east, north).
        public let end: SIMD2<Double>
        /// The radius of the first turn, at E: `turnRadius`, or a tighter one when the 250 m arc left the map. Every turn after it
        /// (at W, at J0) is on `turnRadius`.
        public let radius: Double
        /// The one extra waypoint the join is flown through when it could not be built straight from E (the inward retry); not a
        /// plan point. Nil for a direct join.
        public let via: SIMD2<Double>?
        public let j0: SIMD2<Double>
        public let j1: SIMD2<Double>
        /// The sample of `Built.route` at which the join begins (at E).
        public let beginSample: Int
    }

    /// The circling loop that ends an open plan when no route can be joined: a closed roofline loop round E (`centre`), of
    /// `radius` metres. `Built.route` leads to its first point, `entrySample` on `route`.
    public struct Circling: Sendable {
        public let route: Route
        public let entrySample: Int
        public let centre: SIMD2<Double>
        public let radius: Double
        /// The heading the entry leg arrives at the loop's first point with, and the loop's own heading there (`loopHeadings`): within
        /// `circleEntryTolerance` of each other, so the turn onto the loop is the planned one.
        public let entryHeading: Double
        public let loopHeading: Double
        /// The sample of `Built.route` at which circling begins (at E).
        public let beginSample: Int
    }

    /// The plan as it is flown, from the legs (`legFor` supplies each one, built or cached): the lead-in and the open legs as
    /// an open route (`assemble`), or, with Loop on and every leg good, that route as one open lap and then the closed loop
    /// (`assembleLoop`). A failed leg ends the open route before it and is reported in `stop`; the legs after it are not flown.
    ///
    /// An open route (a plan with Loop off, or one that stops) is carried on from E, where its last good leg ends (the aircraft,
    /// when none is), by the way back: the first of `joinCandidates` whose legs can be built, assembled with the plan's own legs
    /// as one route (`Built.join`); and when none builds, a circling loop (`Built.circling`). `legFor` is asked for those legs too.
    /// A stop at `leg` -3 is a plan that cannot end at all. `wayBack` false leaves it out (tests of the plan's own legs).
    public static func build(from state: FlightState, points: [SIMD2<Double>], next: Int, loop: Bool, obstacles: ObstacleSource,
                             joinRoutes: [Route] = [], extent: Manifest.Extent? = nil, wayBack: Bool = true, tuning: FlightTuning = FlightTuning(), name: String = "Plan",
                             legFor: (LegRequest) -> Result<Leg, PlanFailure>) -> Built {
        var out = Built(route: nil, reached: [Int?](repeating: nil, count: points.count))
        let n = points.count
        guard n > 0, next >= 0, next < n else { return out }
        let aircraft = SIMD2(state.east, state.north)
        let requests = legRequests(aircraft: aircraft, points: points, next: next, loop: loop)
        let looping = loop && n >= 2
        var good: [(request: LegRequest, leg: Leg)] = []
        var leadStop: Stop?, loopStop: Stop?
        var loopLegs = [Int: Leg]()
        // Every leg is asked for (the map wants the status of those after a failed one too), but only those before the first
        // failure are flown.
        for request in requests {
            let made = legFor(request)
            var failure: PlanFailure?
            if case .failure(let why) = made { failure = why }
            out.legStatuses.append(LegStatus(from: request.fromPoint, to: request.toPoint, failure: failure == .noLeg ? nil : failure))
            if request.loopLeg {
                switch made {
                case .success(let leg): loopLegs[request.fromPoint] = leg
                case .failure(let why): if loopStop == nil { loopStop = Stop(leg: request.fromPoint, failure: why) }
                }
            } else if leadStop == nil {
                switch made {
                case .success(let leg): good.append((request, leg))
                case .failure(let why): leadStop = Stop(leg: request.fromPoint, failure: why)
                }
            }
        }
        out.stop = leadStop ?? (looping ? loopStop : nil)
        out.hasPlanLegs = !good.isEmpty
        let base = good.map(\.leg)
        var made = assemble(legs: base, state: state, tuning: tuning, name: name)
        // The way back (an open plan, or one that stops): legs from where the plan ends to the nearest route that can be reached.
        // A loop that is flown (below) has none.
        let loopFlown = looping && out.stop == nil
        if wayBack, !loopFlown, !good.isEmpty || out.stop != nil {
            let end = good.last?.leg.to ?? aircraft
            let endIndex = good.last?.request.toPoint ?? -1
            // The heading at E is the one the last good leg really ends with.
            let heading = good.last.map { roundedHeading(finalHeading($0.leg)) } ?? roundedHeading(state.heading)
            let beginSample = good.isEmpty ? 0 : (made?.legEnds[good.count - 1] ?? 0)
            func legs(_ requests: [LegRequest]) -> [Leg]? {
                var legs: [Leg] = []
                for r in requests {
                    guard case .success(let leg) = legFor(r) else { return nil }
                    legs.append(leg)
                }
                return legs.isEmpty ? nil : legs
            }
            var joined = false
            let candidates = joinCandidates(from: end, routes: joinRoutes, obstacles: obstacles)
            /// Every candidate is built, chained through `waypoint` (the inward retry) when there is one, at `radius` for the first turn;
            /// of those that build, arrive at J1 along the route (within `joinArrivalTolerance`, by the built leg's last samples) and
            /// do not double back on the last leg, the one with the shortest path from E to J1 is taken. A tie goes to the smaller
            /// offset, then to the nearer route.
            func attempt(via waypoint: SIMD2<Double>?, radius: Double = turnRadius) {
                var routeRank: [Int: Int] = [:]
                for c in candidates where routeRank[c.routeIndex] == nil { routeRank[c.routeIndex] = routeRank.count }
                var best: (c: JoinCandidate, legs: [Leg], length: Double)?
                for c in candidates {
                    guard let joinLegs = chain(from: end, index: endIndex, heading: heading, to: (waypoint.map { [$0] } ?? []) + [c.j0, c.j1], firstIndex: n,
                                               firstRadius: radius, legFor: legFor) else { continue }
                    let last = joinLegs[joinLegs.count - 1]
                    guard headingGap(finalHeading(last), c.j1Heading) <= joinArrivalTolerance * .pi / 180, !doublesBack(last) else { continue }
                    let length = (joinLegs.map(pathLength(of:)).reduce(0, +) * 10).rounded() / 10
                    if let b = best {
                        let better = length != b.length ? length < b.length
                            : c.offset != b.c.offset ? c.offset < b.c.offset
                            : (routeRank[c.routeIndex] ?? 0) < (routeRank[b.c.routeIndex] ?? 0)
                        if !better { continue }
                    }
                    best = (c, joinLegs, length)
                }
                guard let (c, chosen, _) = best else { return }
                var joinLegs = chosen
                joinLegs[joinLegs.count - 1] = raised(joinLegs[joinLegs.count - 1], toAtLeast: c.j1Altitude)
                guard let combined = assemble(legs: base + joinLegs, state: state, tuning: tuning, name: name) else { return }
                made = combined
                out.join = JoinPlan(routeIndex: c.routeIndex, offset: c.offset, j0Sample: c.j0Sample, j1Sample: c.j1Sample,
                                    end: end, radius: radius, via: waypoint, j0: c.j0, j1: c.j1, beginSample: beginSample)
                joined = true
            }
            attempt(via: nil)
            // (a) Inward retry: one extra waypoint 500 m from E toward the middle of the map, kept off the edge.
            let inward = extent.flatMap { inwardPoint(from: end, extent: $0) }
            if !joined, !candidates.isEmpty, let inward { attempt(via: inward) }
            // The same candidates again with a tighter first turn (200 m, then the bank-limit radius), for an E at the map's edge where
            // the 250 m arc leaves the map; the turns after the first stay 250 m.
            if !joined, !candidates.isEmpty {
                for r in tightRadii(tuning: tuning) {
                    attempt(via: nil, radius: r)
                    if !joined, let inward { attempt(via: inward, radius: r) }
                    if joined { break }
                }
            }
            // (b) Circling: a loop of 4 points on a circle, entered tangentially (the entry leg arrives within `circleEntryTolerance` of
            // the loop's own heading at its first point), for each radius in turn.
            if !joined {
                search: for radius in circleRadii {
                    for ring in circleRings(near: end, heading: heading, radius: radius, extent: extent) {
                        let pts = ring.points
                        guard let entry = chain(from: end, index: endIndex, heading: heading, to: [pts[0]], firstIndex: n, legFor: legFor) else { continue }
                        let arrival = finalHeading(entry[entry.count - 1])
                        let headings = loopHeadings(points: pts)
                        guard headingGap(arrival, headings[0]) <= circleEntryTolerance * .pi / 180 else { continue }
                        let loopRequests = (0..<4).map {
                            LegRequest(from: pts[$0], to: pts[($0 + 1) % 4], heading: headings[$0], fromPoint: n + $0, toPoint: n + ($0 + 1) % 4, loopLeg: true)
                        }
                        guard let loopLegs = legs(loopRequests), loopLegs.count == 4,
                              let circle = assembleLoop(legs: loopLegs, obstacles: obstacles, tuning: tuning, name: name + " circle"),
                              let combined = assemble(legs: base + entry, state: state, tuning: tuning, name: name) else { continue }
                        made = combined
                        out.circling = Circling(route: circle.route, entrySample: circle.pointIndices[0], centre: ring.centre, radius: radius,
                                                entryHeading: arrival, loopHeading: headings[0], beginSample: beginSample)
                        joined = true
                        break search
                    }
                }
            }
            out.noWayBack = !joined
            // Not even a circle can be built (an end at the edge of the map, say): the plan stops at its end.
            if !joined, out.stop == nil { out.stop = Stop(leg: -3, failure: .noLeg) }
        }
        if let made {
            out.route = made.route
            for (k, item) in good.enumerated() {
                out.leadSteps.append((item.request.toPoint, made.legEnds[k]))
                if out.reached[item.request.toPoint] == nil { out.reached[item.request.toPoint] = made.legEnds[k] }
            }
            // A point dropped as too near the one before it is reached where that one is (or at the start).
            if !looping {
                var last = 0
                for j in next..<n {
                    if let r = out.reached[j] { last = r } else if out.stop == nil || j <= (good.last?.request.toPoint ?? -1) { out.reached[j] = last }
                }
            }
        } else if !looping, out.stop == nil {
            // Every point within `minLeg` of the aircraft or of the one before it: nothing to fly, all of them reached.
            for j in next..<n { out.reached[j] = 0 }
        }
        if looping, out.stop == nil {
            let ordered = (0..<n).compactMap { loopLegs[$0] }
            // (A loop of points 20 m apart or more always has the legs; this is the guard for one that cannot be put together.)
            if ordered.count == n, let made = assembleLoop(legs: ordered, obstacles: obstacles, tuning: tuning, name: name + " loop") {
                out.loop = made.route
                out.loopIndices = made.pointIndices
            } else {
                out.stop = Stop(leg: -2, failure: .noLeg)
            }
        }
        return out
    }

    /// Why no plan was made: no leg (every point too near the one before), a point off the map, or a roof within the plan's
    /// reach so tall that roof + 30 m is above the ceiling.
    public enum PlanFailure: Error, Equatable { case noLeg, offMap, tooTall }

    /// `plan(...)` as an optional route, for callers that do not need the reason.
    public static func route(from state: FlightState, points: [SIMD2<Double>], obstacles: ObstacleSource,
                             extent: Manifest.Extent, tuning: FlightTuning = FlightTuning(), name: String = "Plan") -> Route? {
        try? plan(from: state, points: points, obstacles: obstacles, extent: extent, tuning: tuning, name: name).get()
    }

    /// The tallest obstacle within `radius` of `p`, read on a 5 m grid.
    static func tallestRoof(near p: SIMD2<Double>, radius: Double, obstacles: ObstacleSource) -> Double {
        var tallest = 0.0
        var dx = -radius
        while dx <= radius {
            var dy = -radius
            while dy <= radius {
                if dx * dx + dy * dy <= radius * radius {
                    tallest = max(tallest, Double(obstacles.height(east: p.x + dx, north: p.y + dy)))
                }
                dy += 5
            }
            dx += 5
        }
        return tallest
    }

    /// The distance rule of `isFinished` counts only in the last this many samples (200 m) of the route: a plan that crosses
    /// itself near its last point passes within `arriveRadius` of it halfway along, and must not end there (seen on Chicago, a
    /// 6-point plan, seed 41, ended with two points unflown).
    static let finishWindow = 20

    /// Whether the plan is flown: the aircraft is within `arriveRadius` of the route's last sample, or the nearest sample
    /// to it (`index`, as the autopilot reports it) is the last.
    public static func isFinished(route: Route, east: Double, north: Double, index: Int) -> Bool {
        guard let last = route.samples.last else { return true }
        if index >= route.count - 1 { return true }
        guard index >= route.count - 1 - finishWindow else { return false }
        let dx = last.east - east, dy = last.north - north
        return (dx * dx + dy * dy).squareRoot() <= arriveRadius
    }

    // MARK: The way back to a route (J1)

    /// The way back hands over to its route this many samples before J1 (80 m), once the aircraft is within `joinHandoverRadius` of
    /// J1. Near J1 the avoidance layer can keep an aircraft off a tower beside it (the sweep's Chicago seed 42, one point: an orbit
    /// at the bank limit 60 to 160 m from J1 for an hour), so the 30 m of `isFinished` is not asked of a join.
    public static let joinHandoverSamples = 8
    public static let joinHandoverRadius = 150.0

    /// Whether the way back has reached its route: `isFinished`, or the aircraft is on the last `joinHandoverSamples` of the combined
    /// route (the nearest sample, `index`, as the autopilot reports it) and within `joinHandoverRadius` of J1, its last sample.
    public static func isJoinReached(route: Route, east: Double, north: Double, index: Int) -> Bool {
        if isFinished(route: route, east: east, north: north, index: index) { return true }
        guard let last = route.samples.last, index >= route.count - 1 - joinHandoverSamples else { return false }
        return hypot(last.east - east, last.north - north) <= joinHandoverRadius
    }

    /// The offsets (metres ahead along the route, from its sample nearest to E) tried for J1. All are built; the shortest wins.
    public static let joinOffsets: [Double] = [150, 300, 450, 600, 900, 1200, 1600, 2000, 2500]
    /// J0 is this many metres before J1 along the route, so the join arrives flying along it: 2.5 turn radii, so J1 is never inside
    /// the turn circle at J0.
    public static let joinLead = 2.5 * turnRadius
    /// How many routes (the nearest first) the way back is tried on.
    public static let joinRouteLimit = 2
    /// A leg whose built path is longer than this many times the straight line between its ends doubles back.
    public static let maxDetour = 1.3

    /// Whether `leg` doubles back: its path is more than `maxDetour` times the distance between its end points (a turn the long way
    /// round to a point inside the turn circle).
    static func doublesBack(_ leg: Leg) -> Bool {
        let chord = simd_distance(leg.from, leg.to)
        return chord > 1e-6 && pathLength(of: leg) > maxDetour * chord
    }

    /// The length of the path a built leg flies, metres.
    static func pathLength(of leg: Leg) -> Double {
        var path = 0.0
        for k in 1..<max(1, leg.positions.count) { path += simd_distance(leg.positions[k - 1], leg.positions[k]) }
        return path
    }
    /// A join point is elevated when the route is at least this far above the tallest roof within 30 m (`Autopilot.elevatedAim`).
    public static let joinClearance = 30.0
    /// A join is rejected when its built leg arrives at J1 more than this many degrees off the route's heading there.
    public static let joinArrivalTolerance = 25.0
    /// The circling entry must arrive at the loop's first point within this many degrees of the loop's own heading there.
    public static let circleEntryTolerance = 15.0
    /// The radii tried for the circling loop, metres, in this order.
    public static let circleRadii: [Double] = [300, 250, 400]

    /// A way back to a route that has not been built yet: J1 on route `routeIndex` (an index into the routes given), `offset`
    /// metres ahead of the route's nearest sample, and J0 `joinLead` before it. Both samples are elevated.
    public struct JoinCandidate: Sendable, Equatable {
        public let routeIndex: Int
        public let offset: Double
        public let j0Sample: Int
        public let j1Sample: Int
        public let j0: SIMD2<Double>
        public let j1: SIMD2<Double>
        /// The route's own altitude at J1: the join arrives at least this high.
        public let j1Altitude: Double
        /// The route's heading at J1 (radians, 0 north): the built leg must arrive along it, within `joinArrivalTolerance`.
        public let j1Heading: Double
    }

    /// The candidate joins from `end`: the `joinRouteLimit` nearest routes by the horizontal distance of their nearest sample from
    /// `end` (nearest first, a tie to the lower index), and for each the `joinOffsets` in order. A candidate is
    /// left out unless J0 and J1 are both elevated (`joinClearance`); on an open route, one whose samples are not on the route.
    public static func joinCandidates(from end: SIMD2<Double>, routes: [Route], obstacles: ObstacleSource) -> [JoinCandidate] {
        var ranked: [(index: Int, distance: Double, nearest: Int)] = []
        for (k, route) in routes.enumerated() where route.count > 1 {
            let n = route.nearestIndex(east: end.x, north: end.y)
            let s = route.samples[n]
            ranked.append((k, hypot(s.east - end.x, s.north - end.y), n))
        }
        ranked.sort { $0.distance != $1.distance ? $0.distance < $1.distance : $0.index < $1.index }
        var out: [JoinCandidate] = []
        for r in ranked.prefix(joinRouteLimit) {
            let route = routes[r.index]
            let lead = max(1, Int((joinLead / route.spacing).rounded()))
            var elevated: [Int: Bool] = [:]
            func isElevated(_ k: Int) -> Bool {
                if let known = elevated[k] { return known }
                let sm = route.samples[k]
                let value = sm.altitude - Autopilot.roofHeight(east: sm.east, north: sm.north, radius: 30, obstacles: obstacles) >= joinClearance
                elevated[k] = value
                return value
            }
            for offset in joinOffsets {
                let j1 = r.nearest + Int((offset / route.spacing).rounded()), j0 = j1 - lead
                if !route.closed, j0 < 0 || j1 >= route.count { continue }
                let k0 = route.wrap(j0), k1 = route.wrap(j1)
                guard k0 != k1, isElevated(k0), isElevated(k1) else { continue }
                let a = route.samples[k0], b = route.samples[k1]
                out.append(JoinCandidate(routeIndex: r.index, offset: offset, j0Sample: k0, j1Sample: k1,
                                         j0: SIMD2(a.east, a.north), j1: SIMD2(b.east, b.north), j1Altitude: b.altitude,
                                         j1Heading: atan2(b.tangentEast, b.tangentNorth)))
            }
        }
        return out
    }

    /// The tighter radii the way back's first turn is tried on after 250 m: 200 m, then the radius of a turn at the bank limit at the
    /// plan's speed (v squared over g tan of the roll limit, up to a multiple of 5 m: 175 m at 80 kt and 45 degrees).
    public static func tightRadii(tuning: FlightTuning = FlightTuning()) -> [Double] {
        let v = cruiseKnots * FlightTuning.knotsToMetresPerSecond
        let limit = (v * v / (tuning.gravity * tan(tuning.rollLimit)) / 5).rounded(.up) * 5
        return [200, limit].filter { $0 < turnRadius }.reduce(into: [Double]()) { if !$0.contains($1) { $0.append($1) } }
    }

    /// How far inside the extent the inward waypoint and the circling loop are kept from its edge.
    public static let edgeInset = 300.0
    /// The inward retry's waypoint lies this far from E toward the middle of the map.
    public static let inwardStep = 500.0

    /// W: `inwardStep` metres from `end` toward the middle of `extent`, clamped inside it with `edgeInset` to spare. Nil when the
    /// extent is too small for that.
    public static func inwardPoint(from end: SIMD2<Double>, extent: Manifest.Extent) -> SIMD2<Double>? {
        guard extent.maxEast - extent.minEast > 2 * edgeInset, extent.maxNorth - extent.minNorth > 2 * edgeInset else { return nil }
        let centre = SIMD2((extent.minEast + extent.maxEast) / 2, (extent.minNorth + extent.maxNorth) / 2)
        let v = centre - end
        let d = simd_length(v)
        let w = d > 1e-6 ? end + v / d * inwardStep : end
        return SIMD2(min(max(w.x, extent.minEast + edgeInset), extent.maxEast - edgeInset),
                     min(max(w.y, extent.minNorth + edgeInset), extent.maxNorth - edgeInset))
    }

    /// The centre of a circling loop of `radius`: E itself, or E moved inward just enough that the whole circle and `edgeInset`
    /// more lie inside `extent`. Nil when the extent is too small to hold it. Without an extent, E.
    public static func circleCentre(near end: SIMD2<Double>, radius: Double, extent: Manifest.Extent?) -> SIMD2<Double>? {
        guard let extent else { return end }
        let margin = radius + edgeInset
        guard extent.maxEast - extent.minEast >= 2 * margin, extent.maxNorth - extent.minNorth >= 2 * margin else { return nil }
        return SIMD2(min(max(end.x, extent.minEast + margin), extent.maxEast - margin),
                     min(max(end.y, extent.minNorth + margin), extent.maxNorth - margin))
    }

    /// The heading a built leg actually ends with (radians, 0 north): along its last two distinct samples. This is the flown heading
    /// whichever way the leg was turned (a leg that fell back to the far-side arc ends differently from the near-side one).
    static func finalHeading(_ leg: Leg) -> Double {
        let p = leg.positions
        guard let last = p.last else { return 0 }
        var i = p.count - 2
        while i > 0, simd_distance(p[i], last) < 0.5 { i -= 1 }
        guard i >= 0 else { return 0 }
        return atan2(last.x - p[i].x, last.y - p[i].y)
    }

    /// The smallest angle between two headings, radians (0 to pi).
    static func headingGap(_ a: Double, _ b: Double) -> Double { abs(atan2(sin(a - b), cos(a - b))) }

    /// The way back's legs, built one after another from `current` (plan point `index`, -1 for the aircraft) through `points`, leaving
    /// along `heading`: a point within `minLeg` of the one before is no leg. Each leg's heading is that of the BUILT leg before it
    /// (`finalHeading`, quantised as every key is), so a leg that fell back to the far-side arc is followed by one tangent to where
    /// it really ended. Only the first leg's arc is on `firstRadius`; the rest are on `turnRadius`. `firstIndex` numbers the
    /// points. Nil when any leg fails or there is none.
    static func chain(from current: SIMD2<Double>, index: Int, heading: Double, to points: [SIMD2<Double>], firstIndex: Int,
                      firstRadius: Double = turnRadius, legFor: (LegRequest) -> Result<Leg, PlanFailure>) -> [Leg]? {
        var out: [Leg] = []
        var from = current, fromIndex = index, h = heading
        for (k, p) in points.enumerated() where simd_distance(p, from) >= minLeg {
            var request = LegRequest(from: from, to: p, heading: h, fromPoint: fromIndex, toPoint: firstIndex + k, loopLeg: false)
            request.radius = out.isEmpty ? firstRadius : turnRadius
            guard case .success(let leg) = legFor(request) else { return nil }
            out.append(leg)
            h = roundedHeading(finalHeading(leg))
            from = p
            fromIndex = firstIndex + k
        }
        return out.isEmpty ? nil : out
    }

    /// The rings tried for the circling loop of `radius`, each as its four corners in flying order, the first being the entry point.
    /// First, for each direction, a ring placed so that E lies on one of its sides, in the direction E is flying: the aircraft flies
    /// straight in along that side and the entry is tangent to the loop (as built, when the centre fits inside the map; moved
    /// inward just enough when it does not). Then the ring centred on E (moved inward as needed), entered at each corner in turn,
    /// nearest E first (a tie to the lower corner). `extent` nil: no inward move.
    static func circleRings(near end: SIMD2<Double>, heading: Double, radius: Double, extent: Manifest.Extent?) -> [(centre: SIMD2<Double>, points: [SIMD2<Double>])] {
        let f = SIMD2(sin(heading), cos(heading)), right = SIMD2(cos(heading), -sin(heading))
        let a = radius / 2.0.squareRoot()
        /// The corners as (across, ahead) signs: clockwise from the bottom left, and anticlockwise from the bottom right.
        func corners(_ c: SIMD2<Double>, clockwise: Bool) -> [SIMD2<Double>] {
            let signs: [(Double, Double)] = clockwise ? [(-1, -1), (-1, 1), (1, 1), (1, -1)] : [(1, -1), (1, 1), (-1, 1), (-1, -1)]
            return signs.map { c + right * (a * $0.0) + f * (a * $0.1) }
        }
        var out: [(SIMD2<Double>, [SIMD2<Double>])] = []
        for clockwise in [true, false] {
            // E on the left side (clockwise) or the right side (anticlockwise), half a side from each end: the entry is the corner ahead.
            let ideal = end + right * (clockwise ? a : -a)
            if let fitted = circleCentre(near: ideal, radius: radius, extent: extent) {
                let ring = corners(fitted, clockwise: clockwise)
                let entry = fitted == ideal ? 1 : nearestCorner(ring, to: end)   // 1: the corner ahead of E in either direction
                out.append((fitted, (0..<4).map { ring[(entry + $0) % 4] }))
            }
        }
        if let centre = circleCentre(near: end, radius: radius, extent: extent) {
            for clockwise in [true, false] {
                let ring = corners(centre, clockwise: clockwise)
                for first in (0..<4).sorted(by: { (simd_distance(ring[$0], end), $0) < (simd_distance(ring[$1], end), $1) }) {
                    out.append((centre, (0..<4).map { ring[(first + $0) % 4] }))
                }
            }
        }
        return out
    }

    /// The index of the corner nearest `p` (a tie to the lower index).
    static func nearestCorner(_ ring: [SIMD2<Double>], to p: SIMD2<Double>) -> Int {
        (0..<ring.count).min { (simd_distance(ring[$0], p), $0) < (simd_distance(ring[$1], p), $1) } ?? 0
    }

    /// `leg` with every sample's need raised to at least `altitude` (never lowered): a join arrives at the route's own height.
    static func raised(_ leg: Leg, toAtLeast altitude: Double) -> Leg {
        Leg(from: leg.from, to: leg.to, positions: leg.positions, need: leg.need.map { max($0, altitude) })
    }

    /// The index in `routes` of the route nearest to the aircraft: the smallest horizontal distance to any of its samples.
    /// Nil when there are no routes. A tie keeps the lower index.
    public static func nearestRoute(east: Double, north: Double, routes: [Route]) -> Int? {
        var best: (index: Int, distance: Double)?
        for (k, route) in routes.enumerated() where route.count > 0 {
            let i = route.nearestIndex(east: east, north: north)
            let s = route.samples[i]
            let d = (s.east - east) * (s.east - east) + (s.north - north) * (s.north - north)
            if best == nil || d < best!.distance { best = (k, d) }
        }
        return best?.index
    }
}
