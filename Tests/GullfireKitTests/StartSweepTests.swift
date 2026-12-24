import Foundation
import Testing
import simd
@testable import GullfireKit

/// F1a start sweep (D-0088): every kind of flight from fixed start spots, flown headless on real packages (Simulation + Autopilot
/// + the real obstacle grid). Gated by GULLFIRE_START_SWEEP=1, on the packages in GULLFIRE_PLANNER_DIRS (colon-separated; Chicago
/// by default). Prints one STARTFLIGHT line a flight, one STARTREFUSED line a refused spot and heading, and one STARTSUM a map.
/// GULLFIRE_START_ONLY=<map>:<spotIndex>:<headingDeg>:<kind> flies one flight (kind: free, plan, loop, endless, route:<name>).
///     GULLFIRE_START_SWEEP=1 swift test -c release -Xswiftc -enable-testing --filter StartSweepTests
@Suite("Start sweep (F1a)", .enabled(if: ProcessInfo.processInfo.environment["GULLFIRE_START_SWEEP"] == "1"))
struct StartSweepTests {
    /// What one flight did. The identity fields (kind, spot, east, north, headingDeg) are set by the caller.
    struct Flight {
        var kind = ""
        var spot = 0
        var east = 0.0
        var north = 0.0
        var headingDeg = 0
        var startAltitude = 0.0
        var raisedM = 0.0
        /// The way back settled on its route (within the settle window).
        var joined = false
        /// A way back was planned and the lead reached its J1, so the join was flown (settleS is then checked).
        var joinFlown = false
        var circled = false
        var noWayBack = false
        var failedLegs = 0
        var nudges = 0
        var minClearance = Double.infinity
        var outsideSeconds = 0.0
        var toRouteS = -1.0
        var settleS = -1.0
        var seconds = 0.0
        var handBackNeeded = false
        /// Every part of the start leg was flown: the lead reached its end (or J1), and a loop was closed.
        var plannedDone = true
        /// Plan and loop only, when the flight failed: the same plan flown from the planner check's begin ("-" when not flown).
        var control = "-"
        /// That control flight failed too: the plan is beyond the planner itself, not made unsafe by the start.
        var plannerLimited = false
    }

    enum Kind {
        case free, plan, loop, endless
        case route(Route)

        var label: String {
            switch self {
            case .free: return "free"
            case .plan: return "plan"
            case .loop: return "loop"
            case .endless: return "endless"
            case .route(let r): return "route:\(r.name)"
            }
        }
    }

    /// The start grid: fractions of the extent on each axis (east outer, north inner), and the four headings.
    static let fractions = [0.2, 0.5, 0.8]
    static let headingsDeg = [0, 90, 180, 270]
    static let spotCount = 9
    /// Free flight length: one turn radius at 85 knots.
    static let freeSeconds = 6.0
    /// How far inside the extent's edge the plan points are kept.
    static let inset = 500.0
    /// The longest a join is flown from J1 before the flight gives up, and the window a settle must meet.
    static let settleWindow = 180.0
    static let settleGate = 60.0
    /// Circling: how long the circle is flown after its entry.
    static let circleSeconds = 60.0
    /// The loop's lap is allowed 1.5 times its length at this speed (80 knots).
    static let lapSpeed = PlannedFlight.cruiseKnots * FlightTuning.knotsToMetresPerSecond
    static let leadCap = 3600.0

    static func bearing(_ a: Double) -> SIMD2<Double> { SIMD2(sin(a), cos(a)) }

    static func yn(_ b: Bool) -> String { b ? "yes" : "no" }

    /// The planner check's mixer (PlannerFlightTests), copied: the plan points are fixed by the spot and heading.
    struct Mix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Plan points drawn as the C4a planner check draws them (`plansOfSeveralPointsAreFlown`): the first 500 to 2,000 m from the
    /// start (1 to 3 km on the larger maps), each next one a hop of 500 to 2,000 m (1 to 4 km), in a random direction, kept 500 m
    /// inside the map. Seeded by the spot and heading, so every run draws the same points.
    static func planPoints(spot: Int, headingDeg: Int, count: Int, from start: SIMD2<Double>, map: String, extent e: Manifest.Extent) -> [SIMD2<Double>] {
        var rng = Mix(state: UInt64(41 + spot * 360 + headingDeg + count * 10_000))
        let small = map == "Chicago"
        let firstRange = small ? 500.0...2000.0 : 1000.0...3000.0
        let hopRange = small ? 500.0...2000.0 : 1000.0...4000.0
        func inside(_ p: SIMD2<Double>) -> Bool {
            p.x >= e.minEast + inset && p.x <= e.maxEast - inset && p.y >= e.minNorth + inset && p.y <= e.maxNorth - inset
        }
        func hop(from p: SIMD2<Double>, _ range: ClosedRange<Double>) -> SIMD2<Double> {
            for _ in 0..<1000 {
                let a = Double.random(in: 0..<(2 * .pi), using: &rng), d = Double.random(in: range, using: &rng)
                let q = p + SIMD2(sin(a), cos(a)) * d
                if inside(q) { return q }
            }
            return SIMD2((e.minEast + e.maxEast) / 2, (e.minNorth + e.maxNorth) / 2)
        }
        var pts: [SIMD2<Double>] = []
        var from = start
        for k in 0..<count { let q = hop(from: from, k == 0 ? firstRange : hopRange); pts.append(q); from = q }
        return pts
    }

    /// Records the clearance and the time outside the extent of one step.
    static func observe(_ s: FlightState, into out: inout Flight, city: CityPackage, extent: Manifest.Extent, tuning: FlightTuning) {
        out.minClearance = min(out.minClearance, s.altitude - Double(city.obstacleHeight(east: s.east, north: s.north)))
        if s.east < extent.minEast || s.east > extent.maxEast || s.north < extent.minNorth || s.north > extent.maxNorth {
            out.outsideSeconds += tuning.fixedStep
        }
    }

    /// A free flight: the start state, neutral control, for `freeSeconds`. No route.
    static func flyFree(_ start: FlightStart, city: CityPackage, extent: Manifest.Extent, tuning: FlightTuning) -> Flight {
        var out = Flight()
        var sim = Simulation(start: start.state, tuning: tuning)
        out.startAltitude = start.altitude
        out.handBackNeeded = Autopilot.startHandBack(start.state, obstacles: city) != nil
        let steps = Int((freeSeconds / tuning.fixedStep).rounded())
        for _ in 0..<steps {
            sim.advance(by: tuning.fixedStep, control: ControlInput(), obstacles: city, extent: extent)
            out.seconds += tuning.fixedStep
            observe(sim.current, into: &out, city: city, extent: extent, tuning: tuning)
        }
        out.nudges = sim.nudges
        return out
    }

    /// Flies a first leg the way PlannerFlightTests.fly does: the lead (to J1 when there is a way back, else to the end of the
    /// plan), then the way back's route until settled, or the circle, or one lap of a loop.
    static func fly(_ leg: FlightStart.FirstLeg, joinRoutes: [Route], loopPoint: SIMD2<Double>?, city: CityPackage,
                    extent: Manifest.Extent, tuning: FlightTuning) -> Flight {
        var out = Flight()
        let built = leg.built
        out.startAltitude = leg.state.altitude
        out.noWayBack = built.noWayBack
        out.failedLegs = built.legStatuses.filter { $0.failure != nil }.count
        out.handBackNeeded = Autopilot.startHandBack(leg.state, obstacles: city) != nil
        var sim = Simulation(start: leg.state, tuning: tuning)

        /// Flies `route` from `startHint` until `done` returns true, or for `limit` seconds.
        func flyRoute(_ route: Route, limit: Double, startHint: Int?, done: (FlightState, Int) -> Bool) {
            var time = 0.0
            var hint = startHint
            let roofs = RoofCache(count: route.count)
            while time < limit {
                sim.advance(by: tuning.fixedStep, obstacles: city, extent: extent) { s, _ in
                    let r = Autopilot.control(for: s, route: route, hint: hint, tuning: tuning, obstacles: city, roofs: roofs)
                    hint = r.index
                    return r.control
                }
                time += tuning.fixedStep
                out.seconds += tuning.fixedStep
                observe(sim.current, into: &out, city: city, extent: extent, tuning: tuning)
                if done(sim.current, hint ?? 0) { return }
            }
        }

        var leadReached = built.route == nil
        if let lead = built.route {
            let joining = built.join != nil
            flyRoute(lead, limit: leadCap, startHint: nil) { s, i in
                leadReached = joining ? PlannedFlight.isJoinReached(route: lead, east: s.east, north: s.north, index: i)
                                      : PlannedFlight.isFinished(route: lead, east: s.east, north: s.north, index: i)
                return leadReached
            }
            if leadReached, let join = built.join {
                out.joinFlown = true
                out.toRouteS = out.seconds
                let route = joinRoutes[join.routeIndex]
                let atJ1 = out.seconds
                var steady = 0.0
                // Joined: within 30 m of the route and within 20 degrees of its heading for 2 s.
                flyRoute(route, limit: settleWindow, startHint: join.j1Sample) { s, _ in
                    let m = route.samples[route.nearestIndex(east: s.east, north: s.north)]
                    let off = hypot(s.east - m.east, s.north - m.north)
                    let along = atan2(m.tangentEast, m.tangentNorth)
                    let turn = abs(atan2(sin(s.heading - along), cos(s.heading - along)))
                    if off <= 30, turn <= 20 * .pi / 180 { steady += tuning.fixedStep } else { steady = 0 }
                    if steady >= 2 {
                        out.joined = true
                        out.settleS = out.seconds - atJ1
                        return true
                    }
                    return false
                }
            } else if leadReached, let circle = built.circling {
                out.circled = true
                flyRoute(circle.route, limit: circleSeconds, startHint: circle.entrySample) { _, _ in false }
            }
        }

        var loopClosed = built.loop == nil
        if let loopRoute = built.loop, let p1 = loopPoint {
            // One lap: back within 30 m of point 1 after having been 100 m or more away from it.
            var wasAway = false
            let limit = 1.5 * loopRoute.length / lapSpeed
            flyRoute(loopRoute, limit: limit, startHint: built.loopIndices.first) { s, _ in
                let d = hypot(s.east - p1.x, s.north - p1.y)
                if d > 100 { wasAway = true } else if d <= 30 && wasAway { return true }
                return false
            }
            loopClosed = wasAway && hypot(sim.current.east - p1.x, sim.current.north - p1.y) <= 30
        }

        out.nudges = sim.nudges
        out.plannedDone = leadReached && loopClosed && !built.noWayBack
        return out
    }

    @Test func startsFlySafely() throws {
        try Self.sweep()
    }

    static func sweep() throws {
        let env = ProcessInfo.processInfo.environment
        let dirs = (env["GULLFIRE_PLANNER_DIRS"] ?? PackageTests.chicago.path)
            .split(separator: ":").map { URL(fileURLWithPath: String($0), isDirectory: true) }
        var only: (map: String, spot: Int, heading: Int, kind: String)?
        if let text = env["GULLFIRE_START_ONLY"] {
            let parts = text.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 4, let spot = Int(parts[1]), let heading = Int(parts[2]) else {
                Issue.record("GULLFIRE_START_ONLY must be map:spotIndex:headingDeg:kind, got \(text)")
                return
            }
            only = (parts[0], spot, heading, parts[3])
        }

        for dir in dirs {
            let city = try CityPackage.open(directory: dir)
            let e = city.manifest.extentM
            let map = dir.lastPathComponent
            let tuning = FlightTuning()
            let graph = try StreetGraph.load(from: dir)
            let routes = PlannerFlightTests.routes(in: dir, city: city)
            let kinds: [Kind] = [.free, .plan, .loop] + routes.map { Kind.route($0) } + [.endless]
            let direct = FlightStart.directLegs(obstacles: city, extent: e, tuning: tuning)
            var cache: [PlannedFlight.LegKey: Result<PlannedFlight.Leg, PlannedFlight.PlanFailure>] = [:]
            func legFor(_ r: PlannedFlight.LegRequest) -> Result<PlannedFlight.Leg, PlannedFlight.PlanFailure> {
                if let hit = cache[r.key] { return hit }
                let made = direct(r)
                cache[r.key] = made
                return made
            }

            var flights: [Flight] = []
            var refusals = 0
            var accepted = 0
            for (ei, fracE) in fractions.enumerated() {
                for (ni, fracN) in fractions.enumerated() {
                    let spot = ei * 3 + ni
                    let east = e.minEast + fracE * (e.maxEast - e.minEast)
                    let north = e.minNorth + fracN * (e.maxNorth - e.minNorth)
                    var starts: [(deg: Int, start: FlightStart)] = []
                    for deg in headingsDeg {
                        switch FlightStart.check(east: east, north: north, heading: Double(deg) * .pi / 180, obstacles: city,
                                                 extent: e, tuning: tuning) {
                        case .success(let start):
                            starts.append((deg, start))
                        case .failure(let why):
                            refusals += 1
                            print(String(format: "STARTREFUSED map=%@ spot=%d e=%.0f n=%.0f hdg=%d reason=%@",
                                         map, spot, east, north, deg, why.reason))
                        }
                    }
                    if starts.count == headingsDeg.count { accepted += 1 }

                    for (deg, start) in starts {
                        for kind in kinds {
                            if let only, only.map != map || only.spot != spot || only.heading != deg || only.kind != kind.label {
                                continue
                            }
                            var f = Flight()
                            let h = start.heading
                            switch kind {
                            case .free:
                                f = flyFree(start, city: city, extent: e, tuning: tuning)
                            case .plan, .loop:
                                let looping = kind.label == "loop"
                                let pts = planPoints(spot: spot, headingDeg: deg, count: looping ? 3 : 2, from: start.position, map: map, extent: e)
                                let leg = start.plan(points: pts, loop: looping, obstacles: city, joinRoutes: routes,
                                                     extent: e, tuning: tuning, legFor: legFor)
                                f = fly(leg, joinRoutes: routes, loopPoint: looping ? pts[0] : nil, city: city, extent: e, tuning: tuning)
                                f.raisedM = leg.state.altitude - start.altitude
                                // A plan flight that fails is flown again from the planner check's own begin (300 m, facing point 1). When
                                // that fails too, the plan itself is beyond the planner, whatever the start: counted apart (plannerLimited).
                                if f.nudges > 0 || f.minClearance < 15 || !f.plannedDone {
                                    let begin = FlightState(east: start.east, north: start.north, altitude: 300,
                                                            heading: atan2(pts[0].x - start.east, pts[0].y - start.north), speed: 41)
                                    let c = PlannerFlightTests.fly(dir: dir, city: city, begin: begin, points: pts, loop: looping, laps: 1)
                                    f.control = String(format: "nudges=%d,minClr=%.1f", c.nudges, c.clearance)
                                    // Excused only when the control failed too AND this flight is no worse than it (no more nudges,
                                    // clearance no more than 1 m lower): a start that adds its own failure is never excused.
                                    f.plannerLimited = (c.nudges > 0 || c.clearance < 15) && f.nudges <= c.nudges && f.minClearance >= c.clearance - 1
                                }
                            case .route(let route):
                                let leg = start.toRoute([route], obstacles: city, extent: e, tuning: tuning, legFor: legFor)
                                f = fly(leg, joinRoutes: [route], loopPoint: nil, city: city, extent: e, tuning: tuning)
                                f.raisedM = leg.state.altitude - start.altitude
                                f.failedLegs = leg.built.noWayBack ? 1 : 0
                            case .endless:
                                guard var endless = EndlessFlight(city: city, seed: 1, graph: graph) else {
                                    f.failedLegs = 1
                                    break
                                }
                                if let made = start.toEndless(&endless, obstacles: city, extent: e, tuning: tuning, legFor: legFor) {
                                    f = fly(made.leg, joinRoutes: [made.route], loopPoint: nil, city: city, extent: e, tuning: tuning)
                                    f.raisedM = made.leg.state.altitude - start.altitude
                                    f.failedLegs = made.leg.built.noWayBack ? 1 : 0
                                } else {
                                    f.failedLegs = 1
                                }
                            }
                            f.kind = kind.label
                            f.spot = spot
                            f.east = east
                            f.north = north
                            f.headingDeg = deg
                            flights.append(f)

                            print(String(format: "STARTFLIGHT map=%@ spot=%d e=%.0f n=%.0f hdg=%d kind=%@ alt=%.0f raisedM=%.0f joined=%@ circled=%@ noWay=%@ failedLegs=%d nudges=%d minClearanceM=%.1f outsideS=%.1f toRouteS=%.0f settleS=%.0f seconds=%.0f handBack=%@ control=%@ plannerLimited=%@",
                                         map, spot, east, north, deg, f.kind, f.startAltitude, f.raisedM, yn(f.joined), yn(f.circled),
                                         yn(f.noWayBack), f.failedLegs, f.nudges, f.minClearance.isFinite ? f.minClearance : 0,
                                         f.outsideSeconds, f.toRouteS, f.settleS, f.seconds, yn(f.handBackNeeded), f.control, yn(f.plannerLimited)))

                            let tag = "\(map) spot \(spot) hdg \(deg) \(kind.label)"
                            // A plan the planner itself cannot fly safely from its own check's begin is reported (STARTSUM
                            // plannerLimited), not counted against the start.
                            if !f.plannerLimited {
                                #expect(f.nudges == 0, "\(tag): \(f.nudges) nudges")
                                #expect(f.minClearance >= 15, "\(tag): clearance \(f.minClearance) m")
                            }
                            // A start is above the roofs by construction, so no flight starts with a climb-out (the hand-back).
                            #expect(!f.handBackNeeded, "\(tag): the start needed a hand-back")
                            #expect(f.outsideSeconds == 0, "\(tag): \(f.outsideSeconds) s outside the map")
                            #expect(f.failedLegs == 0, "\(tag): \(f.failedLegs) failed legs")
                            #expect(f.plannedDone, "\(tag): the start leg was not flown to its end (no way back or loop closed)")
                            if f.joinFlown {
                                #expect((0...settleGate).contains(f.settleS), "\(tag): settleS \(f.settleS)")
                            }
                        }
                    }
                }
            }

            let flown = flights.filter { $0.seconds > 0 }
            print(String(format: "STARTSUM map=%@ spots=%d acceptedSpots=%d refusals=%d flights=%d failedLegs=%d nudgedFlights=%d worstClearanceM=%.1f longestToRouteS=%.0f joined=%d circled=%d noWayBack=%d notSettled=%d raisedStarts=%d outsideS=%.1f plannerLimited=%d nudgedByStart=%d worstClearanceByStartM=%.1f handBacks=%d",
                         map, spotCount, accepted, refusals, flights.count, flights.map(\.failedLegs).reduce(0, +),
                         flights.filter { $0.nudges > 0 }.count, flown.map(\.minClearance).min() ?? 0,
                         flights.map(\.toRouteS).max() ?? -1, flights.filter(\.joined).count, flights.filter(\.circled).count,
                         flights.filter(\.noWayBack).count,
                         flights.filter { $0.joinFlown && !(0...settleGate).contains($0.settleS) }.count,
                         flights.filter { $0.raisedM > 0.5 }.count, flights.map(\.outsideSeconds).reduce(0, +),
                         flights.filter(\.plannerLimited).count, flights.filter { !$0.plannerLimited && $0.nudges > 0 }.count,
                         flown.filter { !$0.plannerLimited }.map(\.minClearance).min() ?? 0, flights.filter(\.handBackNeeded).count))
            #expect(accepted >= 8, "\(map): only \(accepted) of \(spotCount) spots accepted at every heading")
        }
    }
}
