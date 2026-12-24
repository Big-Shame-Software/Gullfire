import Foundation
import Testing
import simd
@testable import GullfireKit

/// TM3 terrain flight sweep: Country (terrain) maps flown headless (Simulation + Autopilot + the real obstacle grid, which on a
/// Country map holds the ground, rebased so the lowest ground is 0). Measured only: no flight code is changed.
/// Gated by GULLFIRE_TERRAIN_SWEEP=1, on the package folders in GULLFIRE_TERRAIN_DIRS (colon-separated). Run in release:
///     env GULLFIRE_TERRAIN_SWEEP=1 GULLFIRE_TERRAIN_DIRS=<dir>:<dir> swift test -c release -Xswiftc -enable-testing --filter TerrainSweepTests
/// GULLFIRE_TERRAIN_ONLY=<map>:free:<spotIndex>:<headingDeg> or <map>:<main|basin>-<once|loop> flies one flight (a reproduction).
/// Prints a TERRAINSWEEP line a flight, a TERRAINSUM a map and five TERRAINSWEEPWORST lines (worst clearance) a map.
///
/// The free flights mirror the app's free-pilot start on a Country map (MetalView): `Pilot(mode: .manual)`, no route, so the
/// control is the pilot's input with neutral sticks (`ControlInput()`: pitch, roll and yaw 0, throttle 0.5 = 85 knots, the start
/// speed) with `manualResponse = true`; cruise is OFF and no altitude assist is set. Nothing else acts but what `Simulation.tick`
/// always applies: avoidance (it adds pitch and takes over roll while active), the boundary guard and the collision nudge.
///
/// "Ground" is the obstacle grid (`obstacleHeight`), an upper bound of the true mesh surface, so clearance is conservative.
/// There is no "below the ground" count: the collision nudge lifts the aircraft to ground + 5 m at the end of every step, so such a
/// count could never fire. The real signal is the nudge: `nudgeSteps` counts the steps in which `Simulation.nudges` went up.
/// A planned flight must have none and must stay inside the extent (the sweep fails otherwise); a free flight (neutral sticks, no
/// pilot) reports its nudges as a count and a rate and is not failed on them.
@Suite("Terrain sweep (TM3)", .enabled(if: ProcessInfo.processInfo.environment["GULLFIRE_TERRAIN_SWEEP"] == "1"))
struct TerrainSweepTests {
    struct Flight {
        var kind = ""
        var spot = -1
        var east = 0.0
        var north = 0.0
        var headingDeg = 0
        var startAltitude = 0.0
        var failedLegs = 0
        var nudges = 0
        var nudgeSteps = 0
        var lastNudges = 0
        var minClearance = Double.infinity
        var avoidanceSeconds = 0.0
        var boundarySeconds = 0.0
        var outsideSeconds = 0.0
        var seconds = 0.0
        var crashed = false
        var circled = false
        var noWayBack = false
        var plannedDone = true
        var handBackNeeded = false
        var repro = ""
    }

    static let freeSeconds = 120.0
    static let headingsDeg = [0, 90, 180, 270]
    static let circleSeconds = 60.0
    static let leadCap = 3600.0
    static let lapSpeed = PlannedFlight.cruiseKnots * FlightTuning.knotsToMetresPerSecond

    static func yn(_ b: Bool) -> String { b ? "yes" : "no" }

    /// Measures one step.
    static func observe(_ sim: Simulation, into out: inout Flight, city: CityPackage, extent: Manifest.Extent, tuning: FlightTuning) {
        let s = sim.current
        out.seconds += tuning.fixedStep
        guard s.east.isFinite, s.north.isFinite, s.altitude.isFinite, s.speed.isFinite, s.heading.isFinite else {
            out.crashed = true
            return
        }
        let ground = Double(city.obstacleHeight(east: s.east, north: s.north))
        out.minClearance = min(out.minClearance, s.altitude - ground)
        if sim.nudges > out.lastNudges { out.nudgeSteps += 1 }
        out.lastNudges = sim.nudges
        if sim.proximityWarning { out.avoidanceSeconds += tuning.fixedStep }
        if sim.boundaryWarning { out.boundarySeconds += tuning.fixedStep }
        if s.east < extent.minEast || s.east > extent.maxEast || s.north < extent.minNorth || s.north > extent.maxNorth {
            out.outsideSeconds += tuning.fixedStep
        }
    }

    /// A free-pilot start flown by hand: the start state, neutral control with the manual response, no route.
    static func flyFree(_ start: FlightStart, city: CityPackage, extent: Manifest.Extent, tuning: FlightTuning) -> Flight {
        var out = Flight()
        out.startAltitude = start.altitude
        out.handBackNeeded = Autopilot.startHandBack(start.state, obstacles: city) != nil
        var sim = Simulation(start: start.state, tuning: tuning)
        var hand = ControlInput()
        hand.manualResponse = true
        let steps = Int((freeSeconds / tuning.fixedStep).rounded())
        for _ in 0..<steps {
            sim.advance(by: tuning.fixedStep, control: hand, obstacles: city, extent: extent)
            observe(sim, into: &out, city: city, extent: extent, tuning: tuning)
            if out.crashed { break }
        }
        out.nudges = sim.nudges
        return out
    }

    /// A plan from a start: the lead, then the circle (an open plan with no routes to join) or one lap of the loop.
    static func flyPlan(_ leg: FlightStart.FirstLeg, loopPoint: SIMD2<Double>?, city: CityPackage, extent: Manifest.Extent,
                        tuning: FlightTuning) -> Flight {
        var out = Flight()
        let built = leg.built
        out.startAltitude = leg.state.altitude
        out.noWayBack = built.noWayBack
        out.failedLegs = built.legStatuses.filter { $0.failure != nil }.count
        out.handBackNeeded = Autopilot.startHandBack(leg.state, obstacles: city) != nil
        var sim = Simulation(start: leg.state, tuning: tuning)

        func flyRoute(_ route: Route, limit: Double, startHint: Int?, done: (FlightState, Int) -> Bool) {
            var time = 0.0
            var hint = startHint
            let roofs = RoofCache(count: route.count)
            while time < limit, !out.crashed {
                sim.advance(by: tuning.fixedStep, obstacles: city, extent: extent) { s, _ in
                    let r = Autopilot.control(for: s, route: route, hint: hint, tuning: tuning, obstacles: city, roofs: roofs)
                    hint = r.index
                    return r.control
                }
                time += tuning.fixedStep
                observe(sim, into: &out, city: city, extent: extent, tuning: tuning)
                if done(sim.current, hint ?? 0) { return }
            }
        }

        var leadReached = built.route == nil
        if let lead = built.route {
            flyRoute(lead, limit: leadCap, startHint: nil) { s, i in
                leadReached = PlannedFlight.isFinished(route: lead, east: s.east, north: s.north, index: i)
                return leadReached
            }
            if leadReached, let circle = built.circling {
                out.circled = true
                flyRoute(circle.route, limit: circleSeconds, startHint: circle.entrySample) { _, _ in false }
            }
        }
        var loopClosed = built.loop == nil
        if let loopRoute = built.loop, let p1 = loopPoint {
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
        out.plannedDone = leadReached && loopClosed && !built.noWayBack && built.stop == nil
        return out
    }

    /// A route flown from its first sample (heading to the second) by the autopilot: one lap at the first sample's speed plus
    /// `extra` seconds. Not capped (`DryRun` stops at 400 s, a valley lap may be longer). Counts the collision nudges.
    static func flyLap(_ route: Route, extra: Double, city: CityPackage, extent: Manifest.Extent, tuning: FlightTuning) -> Flight {
        var out = Flight()
        guard route.count >= 2 else { out.failedLegs = 1; return out }
        let a = route.samples[0], b = route.samples[1]
        out.startAltitude = a.altitude
        let start = FlightState(east: a.east, north: a.north, altitude: a.altitude, heading: atan2(b.east - a.east, b.north - a.north), speed: a.speed)
        var sim = Simulation(start: start, tuning: tuning)
        var hint: Int? = 0
        let roofs = RoofCache(count: route.count)
        let steps = Int(((route.length / max(a.speed, 1) + extra) / tuning.fixedStep).rounded())
        for _ in 0..<steps where !out.crashed {
            sim.advance(by: tuning.fixedStep, obstacles: city, extent: extent) { s, _ in
                let r = Autopilot.control(for: s, route: route, hint: hint, tuning: tuning, obstacles: city, roofs: roofs)
                hint = r.index
                return r.control
            }
            observe(sim, into: &out, city: city, extent: extent, tuning: tuning)
        }
        out.nudges = sim.nudges
        return out
    }

    /// The hand-back entry into `route` (the Country endless fallback), flown as the app flies it: from the sample `from` of the
    /// loop just left, heading along it, a hand-back, then the route with the entry boost, for 70 s after the hand-back ends
    /// (the hand-back itself is capped at 600 s). Counts the collision nudges.
    /// The longest a fallback's hand-back may run before the sweep calls it failed: a fresh loop can be across the map
    /// (Grand Canyon's is 28 km away, about 11 minutes at 80 kt). The app has no cap.
    static let entryCapS = 1800.0

    static func flyEntry(from: Route, at index: Int, into route: Route, city: CityPackage, extent: Manifest.Extent, tuning: FlightTuning) -> Flight {
        var out = Flight()
        guard from.count >= 2, route.count >= 2 else { out.failedLegs = 1; return out }
        let a = from.samples[index % from.count], b = from.samples[(index + 1) % from.count]
        out.startAltitude = a.altitude
        let start = FlightState(east: a.east, north: a.north, altitude: a.altitude, heading: atan2(b.east - a.east, b.north - a.north), speed: a.speed)
        var sim = Simulation(start: start, tuning: tuning)
        var hb: HandBack? = HandBack(heading: start.heading)
        var hint: Int?
        var sinceEnd: Double?
        var time = 0.0
        let roofs = RoofCache(count: route.count)
        let nearRoofs = NearRoofCache(count: route.count)
        while !out.crashed, sinceEnd.map({ $0 < 70 }) ?? (time < Self.entryCapS) {
            sim.advance(by: tuning.fixedStep, obstacles: city, extent: extent) { s, dt in
                if hb != nil, let r = Autopilot.handBackControl(for: s, route: route, obstacles: city, state: &hb, tuning: tuning, roofs: nearRoofs) {
                    hint = r.index
                    return r.control
                }
                if sinceEnd == nil { sinceEnd = 0 }
                let boost = Autopilot.entryBoost(secondsSinceHandBack: sinceEnd ?? 0)
                sinceEnd = (sinceEnd ?? 0) + dt
                let r = Autopilot.control(for: s, route: route, hint: hint, tuning: tuning, heightOffset: boost, obstacles: city, roofs: roofs)
                hint = r.index
                return r.control
            }
            time += tuning.fixedStep
            observe(sim, into: &out, city: city, extent: extent, tuning: tuning)
        }
        out.nudges = sim.nudges
        // A hand-back still running at the cap never reached the loop: the app has no such cap, so the sweep says so.
        if sinceEnd == nil, !out.crashed {
            out.failedLegs = 1
            Issue.record("endless entry: the hand-back into the new loop had not ended after \(Int(time)) s")
        }
        return out
    }

    /// The packaged routes of a Country map, in the manifest's order, as the app loads them.
    static func packagedRoutes(_ dir: URL, _ city: CityPackage) -> [Route] {
        (city.manifest.routes ?? []).compactMap { try? Route.load(dir.appendingPathComponent("routes/\($0.key).json")) }
    }

    /// The fields of a start-sweep flight that this sweep reports.
    static func converted(_ g: StartSweepTests.Flight) -> Flight {
        var f = Flight()
        f.startAltitude = g.startAltitude
        f.failedLegs = g.failedLegs
        f.nudges = g.nudges
        f.minClearance = g.minClearance
        f.outsideSeconds = g.outsideSeconds
        f.seconds = g.seconds
        f.circled = g.circled
        f.noWayBack = g.noWayBack
        f.handBackNeeded = g.handBackNeeded
        f.crashed = !g.minClearance.isFinite
        return f
    }

    // MARK: The spots and the plans

    /// The grid inside the map, 10% in from each edge, 4 x 4.
    static func gridSpots(_ e: Manifest.Extent) -> [SIMD2<Double>] {
        let f = (0..<4).map { 0.1 + Double($0) * 0.8 / 3 }
        var out: [SIMD2<Double>] = []
        for fe in f {
            for fn in f { out.append(SIMD2(e.minEast + fe * (e.maxEast - e.minEast), e.minNorth + fn * (e.maxNorth - e.minNorth))) }
        }
        return out
    }

    /// The steepest 4 places (the largest slope over 25 or 50 m in the four compass directions), 10% in from the edges, at
    /// least 1 km apart; deterministic (ties fall to the lower east then north).
    static func steepest(_ city: CityPackage, count: Int = 4) -> [SIMD2<Double>] {
        let e = city.manifest.extentM
        let g = city.manifest.obstacleGrid
        let ix = 0.1 * (e.maxEast - e.minEast), iy = 0.1 * (e.maxNorth - e.minNorth)
        var scored: [(slope: Double, p: SIMD2<Double>)] = []
        let cell = g.cellSizeM
        var east = e.minEast + ix
        while east <= e.maxEast - ix {
            var north = e.minNorth + iy
            while north <= e.maxNorth - iy {
                let h = Double(city.obstacleHeight(east: east, north: north))
                var best = 0.0
                for d in [25.0, 50.0] {
                    for (de, dn) in [(d, 0.0), (-d, 0.0), (0.0, d), (0.0, -d)] {
                        best = max(best, abs(Double(city.obstacleHeight(east: east + de, north: north + dn)) - h) / d)
                    }
                }
                scored.append((best, SIMD2(east, north)))
                north += cell
            }
            east += cell
        }
        scored.sort { a, b in
            a.slope != b.slope ? a.slope > b.slope : (a.p.x != b.p.x ? a.p.x < b.p.x : a.p.y < b.p.y)
        }
        var chosen: [SIMD2<Double>] = []
        for s in scored where chosen.count < count {
            if chosen.allSatisfy({ simd_distance($0, s.p) >= 1000 }) { chosen.append(s.p) }
        }
        return chosen
    }

    /// Coarse scan (250 m steps) inside `inset` of the edges, with the height smoothed over +-500 m.
    static func scan(_ city: CityPackage, inset: Double = 0.12) -> [(p: SIMD2<Double>, h: Double)] {
        let e = city.manifest.extentM
        let ix = inset * (e.maxEast - e.minEast), iy = inset * (e.maxNorth - e.minNorth)
        var out: [(SIMD2<Double>, Double)] = []
        var east = e.minEast + ix
        while east <= e.maxEast - ix {
            var north = e.minNorth + iy
            while north <= e.maxNorth - iy {
                var sum = 0.0, n = 0.0
                var dx = -500.0
                while dx <= 500 {
                    var dy = -500.0
                    while dy <= 500 {
                        sum += Double(city.obstacleHeight(east: east + dx, north: north + dy)); n += 1
                        dy += 250
                    }
                    dx += 250
                }
                out.append((SIMD2(east, north), sum / n))
                north += 250
            }
            east += 250
        }
        return out
    }

    struct Plan {
        var name: String
        var start: SIMD2<Double>
        var points: [SIMD2<Double>]
    }

    /// The two fixed plans: across the main range (low ground in the west, the highest ground of the middle third, low ground in
    /// the east, then back to a second low place in the west), and over the basin (three points 1.5 km round the lowest region).
    static func plans(_ city: CityPackage) -> [Plan] {
        let e = city.manifest.extentM
        let cells = scan(city)
        let third = (e.maxEast - e.minEast) / 3
        let west = cells.filter { $0.p.x < e.minEast + third }
        let mid = cells.filter { $0.p.x >= e.minEast + third && $0.p.x <= e.minEast + 2 * third }
        let east = cells.filter { $0.p.x > e.minEast + 2 * third }
        func lowest(_ a: [(p: SIMD2<Double>, h: Double)]) -> SIMD2<Double>? {
            a.min { $0.h != $1.h ? $0.h < $1.h : ($0.p.x != $1.p.x ? $0.p.x < $1.p.x : $0.p.y < $1.p.y) }?.p
        }
        var out: [Plan] = []
        if let l = lowest(west), let r = lowest(east),
           let h = mid.max(by: { $0.h != $1.h ? $0.h < $1.h : ($0.p.x != $1.p.x ? $0.p.x > $1.p.x : $0.p.y > $1.p.y) })?.p {
            let l2 = lowest(west.filter { simd_distance($0.p, l) >= 2000 }) ?? l
            out.append(Plan(name: "main", start: l, points: [h, r, l2]))
        }
        if let b = lowest(cells) {
            let ix = 0.12 * (e.maxEast - e.minEast), iy = 0.12 * (e.maxNorth - e.minNorth)
            let pts = [0.0, 120.0, 240.0].map { a -> SIMD2<Double> in
                let r = a * .pi / 180
                let p = b + SIMD2(sin(r), cos(r)) * 1500
                return SIMD2(min(max(p.x, e.minEast + ix), e.maxEast - ix), min(max(p.y, e.minNorth + iy), e.maxNorth - iy))
            }
            out.append(Plan(name: "basin", start: b, points: pts))
        }
        return out
    }

    @Test func countryFlightsAreFlownSafely() throws {
        try Self.sweep()
    }

    static func sweep() throws {
        let env = ProcessInfo.processInfo.environment
        let dirs = (env["GULLFIRE_TERRAIN_DIRS"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0), isDirectory: true) }
        guard !dirs.isEmpty else {
            Issue.record("GULLFIRE_TERRAIN_DIRS names no package folder")
            return
        }
        let only = env["GULLFIRE_TERRAIN_ONLY"]?.split(separator: ":", omittingEmptySubsequences: false).map(String.init)

        for dir in dirs {
            let city = try CityPackage.openMap(directory: dir)
            let e = city.manifest.extentM
            let map = dir.lastPathComponent
            let tuning = FlightTuning.forMap(city.manifest)
            let legFor = FlightStart.directLegs(obstacles: city, extent: e, tuning: tuning)

            var flights: [Flight] = []
            var refusals = 0
            var spotCount = 0

            func record(_ f: Flight, tag: String) {
                flights.append(f)
                print(String(format: "TERRAINSWEEP map=%@ kind=%@ spot=%d e=%.0f n=%.0f hdg=%d alt=%.0f failedLegs=%d nudges=%d nudgeSteps=%d nudgesPerMin=%.2f minClearanceM=%.1f avoidanceS=%.1f boundaryS=%.1f outsideS=%.1f seconds=%.0f circled=%@ noWay=%@ done=%@ handBack=%@ crashed=%@ repro=\"%@\"",
                             map, f.kind, f.spot, f.east, f.north, f.headingDeg, f.startAltitude, f.failedLegs, f.nudges, f.nudgeSteps, f.seconds > 0 ? Double(f.nudges) * 60 / f.seconds : 0,
                             f.minClearance.isFinite ? f.minClearance : 0, f.avoidanceSeconds, f.boundarySeconds, f.outsideSeconds, f.seconds,
                             yn(f.circled), yn(f.noWayBack), yn(f.plannedDone), yn(f.handBackNeeded), yn(f.crashed), f.repro))
                #expect(f.failedLegs == 0, "\(tag): \(f.failedLegs) failed legs. Reproduce: \(f.repro)")
                if ["plan-", "planjoin-", "route-", "endless-", "leg-"].contains(where: { f.kind.hasPrefix($0) }) {
                    #expect(f.nudges == 0, "\(tag): \(f.nudges) collision nudges in a planned flight. Reproduce: \(f.repro)")
                    #expect(f.outsideSeconds == 0, "\(tag): \(f.outsideSeconds) s outside the map in a planned flight. Reproduce: \(f.repro)")
                }
                #expect(!f.crashed, "\(tag): not a finite state. Reproduce: \(f.repro)")
            }

            // 1. Free-flight starts.
            var spots: [(label: String, p: SIMD2<Double>?)] = gridSpots(e).enumerated().map { ("grid", $0.element) }
            spots += steepest(city).map { ("steep", $0) }
            spots.append(("centre", nil))
            for (spot, entry) in spots.enumerated() {
                spotCount += 1
                var east = 0.0, north = 0.0
                var fixedAltitude: Double?
                if let p = entry.p {
                    east = p.x; north = p.y
                } else {
                    let c = FlightStart.countryDefault(package: city, tuning: tuning)
                    east = c.east; north = c.north; fixedAltitude = c.altitude
                }
                for deg in headingsDeg {
                    var f: Flight
                    let result = StartSpot(east: east, north: north, headingDeg: deg).check(obstacles: city, extent: e, tuning: tuning)
                    guard case .success(var start) = result else {
                        if case .failure(let why) = result {
                            refusals += 1
                            print(String(format: "TERRAINREFUSED map=%@ spot=%d kind=%@ e=%.0f n=%.0f hdg=%d reason=%@", map, spot, entry.label, east, north, deg, why.reason))
                        }
                        continue
                    }
                    if let fixedAltitude {
                        start = FlightStart(east: east, north: north, heading: Double(deg) * .pi / 180, altitude: fixedAltitude)
                    }
                    if let only, !(only.count >= 4 && only[0] == map && only[1] == "free" && only[2] == String(spot) && only[3] == String(deg)) { continue }
                    f = flyFree(start, city: city, extent: e, tuning: tuning)
                    f.kind = "free-\(entry.label)"
                    f.spot = spot; f.east = east; f.north = north; f.headingDeg = deg
                    f.repro = "GULLFIRE_TERRAIN_SWEEP=1 GULLFIRE_TERRAIN_DIRS=\(dir.path) GULLFIRE_TERRAIN_ONLY=\(map):free:\(spot):\(deg)"
                    record(f, tag: "\(map) spot \(spot) hdg \(deg)")
                }
            }

            // 2. Planned flights, once and as a loop, with no join routes (they end by circling). The way back to a packaged route is section 2b.
            for plan in plans(city) {
                for looping in [false, true] {
                    let label = "\(plan.name)-\(looping ? "loop" : "once")"
                    if let only, !(only.count == 2 && only[0] == map && only[1] == label) { continue }
                    let facing = atan2(plan.points[0].x - plan.start.x, plan.points[0].y - plan.start.y)
                    let deg = Int((facing * 180 / .pi).rounded())
                    let repro = "GULLFIRE_TERRAIN_SWEEP=1 GULLFIRE_TERRAIN_DIRS=\(dir.path) GULLFIRE_TERRAIN_ONLY=\(map):\(label)"
                    guard case .success(let start) = FlightStart.check(east: plan.start.x, north: plan.start.y, heading: facing,
                                                                       obstacles: city, extent: e, tuning: tuning) else {
                        refusals += 1
                        print(String(format: "TERRAINREFUSED map=%@ kind=%@ e=%.0f n=%.0f", map, label, plan.start.x, plan.start.y))
                        continue
                    }
                    let leg = start.plan(points: plan.points, loop: looping, obstacles: city, joinRoutes: [], extent: e,
                                         tuning: tuning, legFor: legFor)
                    var f = flyPlan(leg, loopPoint: looping ? plan.points[0] : nil, city: city, extent: e, tuning: tuning)
                    f.kind = "plan-\(label)"
                    f.east = plan.start.x; f.north = plan.start.y; f.headingDeg = deg
                    f.repro = repro
                    record(f, tag: "\(map) \(label)")
                    print(String(format: "TERRAINPLAN map=%@ plan=%@ points=%@ ends=%@", map, label,
                                 plan.points.map { String(format: "(%.0f,%.0f h=%.0f)", $0.x, $0.y, Double(city.obstacleHeight(east: $0.x, north: $0.y))) }.joined(separator: ","),
                                 looping ? "loop-lap" : (f.circled ? "circling" : (f.noWayBack ? "no-way-back" : "plan-stopped-or-flown-only"))))
                }
            }

            // 2b. The way back: the two once-plans again with the map's packaged routes as join routes, flown until the way back has
            // joined a route and settled (StartSweepTests.fly: within 30 m and 20 degrees of it for 2 s, at most 180 s), or circled.
            let routes = packagedRoutes(dir, city)
            var joinFlights = 0, joinsJoined = 0
            if only == nil {
                for plan in plans(city) {
                    let facing = atan2(plan.points[0].x - plan.start.x, plan.points[0].y - plan.start.y)
                    guard case .success(let start) = FlightStart.check(east: plan.start.x, north: plan.start.y, heading: facing,
                                                                       obstacles: city, extent: e, tuning: tuning) else { continue }
                    let leg = start.plan(points: plan.points, loop: false, obstacles: city, joinRoutes: routes, extent: e,
                                         tuning: tuning, legFor: legFor)
                    let g = StartSweepTests.fly(leg, joinRoutes: routes, loopPoint: nil, city: city, extent: e, tuning: tuning)
                    var f = converted(g)
                    f.kind = "planjoin-\(plan.name)"
                    f.east = plan.start.x; f.north = plan.start.y
                    f.failedLegs = max(g.failedLegs, leg.built.noWayBack ? 1 : 0, leg.built.route == nil ? 1 : 0)
                    f.repro = "way-back plan \(plan.name) of \(dir.path)"
                    joinFlights += 1
                    if g.joined { joinsJoined += 1 }
                    record(f, tag: "\(map) way-back \(plan.name)")
                    print("TERRAINJOIN map=\(map) plan=\(plan.name) joined=\(yn(g.joined)) circled=\(yn(g.circled)) noWay=\(yn(f.noWayBack)) failedLegs=\(f.failedLegs) nudges=\(f.nudges) outsideS=\(f.outsideSeconds) seconds=\(Int(f.seconds)) minClearanceM=\(String(format: "%.1f", f.minClearance))")
                }
            }

            // 3. Packaged routes: one lap plus 60 s each, with the map's tuning. Zero nudges.
            if only == nil {
                for (k, route) in routes.enumerated() {
                    var f = flyLap(route, extra: 60, city: city, extent: e, tuning: tuning)
                    f.kind = "route-\(k + 1)"
                    f.spot = k
                    f.east = route.samples.first?.east ?? 0; f.north = route.samples.first?.north ?? 0
                    f.repro = "route \(k + 1) of \(dir.path)"
                    record(f, tag: "\(map) route \(k + 1)")
                }
                #expect(!routes.isEmpty, "\(map): no packaged routes")
            }

            // 4. Endless: three seeds, three chained loops each.
            var seedsRun = 0, loopsBuilt = 0, loopsFailed = 0, fallbacks = 0
            var failures: [String] = []
            let graph = try? StreetGraph.load(from: dir)
            if only == nil {
                for seed in 1...3 {
                    seedsRun += 1
                    guard let g = graph, var flight = EndlessFlight(city: city, seed: UInt64(seed), graph: g) else {
                        loopsFailed += 3
                        failures.append("seed \(seed): no graph or no EndlessFlight")
                        continue
                    }
                    var previous: (route: Route, plan: RoutePlan)?
                    for loop in 1...3 {
                        var chained = true
                        let made: (route: Route, plan: RoutePlan)?
                        if let previous {
                            // The app's endless on a Country map: a fresh loop when no loop can be chained.
                            let m = flight.nextLoopOrFresh(after: previous.plan)
                            chained = m?.chained ?? true
                            made = m.map { ($0.route, $0.plan) }
                        } else {
                            made = flight.nextLoop()
                        }
                        guard let m = made else {
                            loopsFailed += 1
                            failures.append("seed \(seed) loop \(loop): no loop could be built")
                            break
                        }
                        loopsBuilt += 1
                        var entry: Flight?
                        if !chained, let previous {
                            fallbacks += 1
                            var e2 = flyEntry(from: previous.route, at: EndlessFlight.swapIndex(route: previous.route, plan: previous.plan),
                                              into: m.route, city: city, extent: e, tuning: tuning)
                            e2.kind = "endless-\(seed)-\(loop)"
                            e2.spot = seed
                            e2.east = m.route.samples.first?.east ?? 0; e2.north = m.route.samples.first?.north ?? 0
                            e2.repro = "endless fallback entry seed \(seed) loop \(loop) of \(dir.path)"
                            entry = e2
                        }
                        previous = m
                        var f = flyLap(m.route, extra: 10, city: city, extent: e, tuning: tuning)
                        f.kind = "endless-\(seed)-\(loop)"
                        f.spot = seed
                        f.east = m.route.samples.first?.east ?? 0; f.north = m.route.samples.first?.north ?? 0
                        f.repro = "endless seed \(seed) loop \(loop) of \(dir.path)"
                        record(f, tag: "\(map) endless seed \(seed) loop \(loop)")
                        if let entry { record(entry, tag: "\(map) endless seed \(seed) loop \(loop) fallback entry") }
                    }
                }
                #expect(loopsFailed == 0, "\(map): endless loops failed: \(failures)")
            }
            for line in failures { print("TERRAINENDLESSFAIL map=\(map) \(line)") }

            // 5. Start-spot legs: to a route from 4 spots, to endless from 2.
            var legCount = 0, legFailed = 0, legNudges = 0, legJoined = 0
            if only == nil {
                let grid = gridSpots(e)
                var cache: [PlannedFlight.LegKey: Result<PlannedFlight.Leg, PlannedFlight.PlanFailure>] = [:]
                func cachedLeg(_ r: PlannedFlight.LegRequest) -> Result<PlannedFlight.Leg, PlannedFlight.PlanFailure> {
                    if let hit = cache[r.key] { return hit }
                    let made = legFor(r)
                    cache[r.key] = made
                    return made
                }
                var jobs: [(label: String, spot: Int, deg: Int)] = []
                for (n, idx) in [5, 6, 9, 10].enumerated() { jobs.append(("route", idx, n * 90)) }
                for (n, idx) in [5, 10].enumerated() { jobs.append(("endless", idx, 90 + n * 180)) }
                for job in jobs {
                    let p = grid[job.spot]
                    legCount += 1
                    guard case .success(let start) = StartSpot(east: p.x, north: p.y, headingDeg: job.deg).check(obstacles: city, extent: e, tuning: tuning) else {
                        legFailed += 1
                        print("TERRAINLEG map=\(map) kind=\(job.label) spot=\(job.spot) hdg=\(job.deg) refused")
                        #expect(Bool(false), "\(map) leg \(job.label) spot \(job.spot): the start was refused")
                        continue
                    }
                    var g = StartSweepTests.Flight()
                    if job.label == "route", !routes.isEmpty {
                        let route = routes[(job.spot + job.deg / 90) % routes.count]
                        let leg = start.toRoute([route], obstacles: city, extent: e, tuning: tuning, legFor: cachedLeg)
                        g = StartSweepTests.fly(leg, joinRoutes: [route], loopPoint: nil, city: city, extent: e, tuning: tuning)
                        g.failedLegs = max(g.failedLegs, leg.built.noWayBack ? 1 : 0, leg.built.route == nil ? 1 : 0)
                    } else if job.label == "endless", let g0 = graph, var flight = EndlessFlight(city: city, seed: 1, graph: g0),
                              let made = start.toEndless(&flight, obstacles: city, extent: e, tuning: tuning, legFor: cachedLeg) {
                        g = StartSweepTests.fly(made.leg, joinRoutes: [made.route], loopPoint: nil, city: city, extent: e, tuning: tuning)
                        g.failedLegs = max(g.failedLegs, made.leg.built.noWayBack ? 1 : 0, made.leg.built.route == nil ? 1 : 0)
                    } else {
                        g.failedLegs = 1
                    }
                    var f = converted(g)
                    f.kind = "leg-\(job.label)"
                    f.spot = job.spot; f.east = p.x; f.north = p.y; f.headingDeg = job.deg
                    f.repro = "leg \(job.label) spot \(job.spot) hdg \(job.deg) of \(dir.path)"
                    if f.failedLegs > 0 { legFailed += 1 }
                    legNudges += f.nudges
                    if g.joined { legJoined += 1 }
                    record(f, tag: "\(map) leg \(job.label) spot \(job.spot) hdg \(job.deg)")
                    print("TERRAINLEG map=\(map) kind=\(job.label) spot=\(job.spot) hdg=\(job.deg) alt=\(Int(f.startAltitude)) joined=\(yn(g.joined)) circled=\(yn(g.circled)) noWay=\(yn(f.noWayBack)) nudges=\(f.nudges) minClearanceM=\(String(format: "%.1f", f.minClearance))")
                }
            }

            // The summary: five fixed groups, one line a map.
            func worst(_ list: [Flight]) -> Double { list.filter { $0.seconds > 0 }.map(\.minClearance).min() ?? 0 }
            let free = flights.filter { $0.kind.hasPrefix("free-") }
            let plansF = flights.filter { $0.kind.hasPrefix("plan-") }
            let routeF = flights.filter { $0.kind.hasPrefix("route-") }
            let endlessF = flights.filter { $0.kind.hasPrefix("endless-") }
            let legF = flights.filter { $0.kind.hasPrefix("leg-") }
            let flown = flights.filter { $0.seconds > 0 }
            print(String(format: "TERRAINSUM map=%@ free:[spots=%d refusals=%d flights=%d nudgedFlights=%d nudgeSteps=%d worstClearanceM=%.1f] plans:[flights=%d failedLegs=%d nudges=%d outsideS=%.1f worstClearanceM=%.1f] routes:[n=%d flights=%d nudges=%d worstClearanceM=%.1f] endless:[seeds=%d loopsBuilt=%d loopsFailed=%d nudges=%d worstClearanceM=%.1f fallbacks=%d] legs:[n=%d failed=%d nudges=%d joined=%d] wayback:[flights=%d joined=%d failedLegs=%d nudges=%d outsideS=%.1f] crashes=%d",
                         map, spotCount, refusals, free.count, free.filter { $0.nudges > 0 }.count, free.map(\.nudgeSteps).reduce(0, +), worst(free),
                         plansF.count, plansF.map(\.failedLegs).reduce(0, +), plansF.map(\.nudges).reduce(0, +), plansF.map(\.outsideSeconds).reduce(0, +), worst(plansF),
                         routes.count, routeF.count, routeF.map(\.nudges).reduce(0, +), worst(routeF),
                         seedsRun, loopsBuilt, loopsFailed, endlessF.map(\.nudges).reduce(0, +), worst(endlessF), fallbacks,
                         legCount, legFailed, legNudges, legJoined, joinFlights, joinsJoined, flights.filter { $0.kind.hasPrefix("planjoin-") }.map(\.failedLegs).reduce(0, +), flights.filter { $0.kind.hasPrefix("planjoin-") }.map(\.nudges).reduce(0, +), flights.filter { $0.kind.hasPrefix("planjoin-") }.map(\.outsideSeconds).reduce(0, +), flights.filter(\.crashed).count))
            for (rank, f) in flown.sorted(by: { $0.minClearance < $1.minClearance }).prefix(5).enumerated() {
                print(String(format: "TERRAINSWEEPWORST map=%@ rank=%d kind=%@ spot=%d e=%.0f n=%.0f hdg=%d minClearanceM=%.1f nudges=%d avoidanceS=%.1f repro=\"%@\"",
                             map, rank + 1, f.kind, f.spot, f.east, f.north, f.headingDeg, f.minClearance, f.nudges, f.avoidanceSeconds, f.repro))
            }
        }
    }
}
