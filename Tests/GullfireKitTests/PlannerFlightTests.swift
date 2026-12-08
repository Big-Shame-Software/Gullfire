import Foundation
import Testing
import simd
@testable import GullfireKit

/// Chunk check for C4a, multi-point flight plans, flown headless on real packages (Simulation + Autopilot + the real obstacle grid).
/// GULLFIRE_PLANNER=1 runs it, on the packages named by GULLFIRE_PLANNER_DIRS (colon-separated; Chicago by default). Print one
/// PLANNER line per flight and a PLANNERSUM per map. Run it in release:
///     GULLFIRE_PLANNER=1 swift test -c release -Xswiftc -enable-testing --filter PlannerFlightTests
@Suite("Planner flights", .enabled(if: ProcessInfo.processInfo.environment["GULLFIRE_PLANNER"] == "1"))
struct PlannerFlightTests {
    private struct Mix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    static let trace = ProcessInfo.processInfo.environment["GULLFIRE_PLANNER_TRACE"] == "1"
    static let only = ProcessInfo.processInfo.environment["GULLFIRE_PLANNER_ONLY"]
    struct Flight {
        var points = 0
        var reached = 0
        var failedLegs = 0
        var stopped = false
        var nudges = 0
        var clearance = Double.infinity
        var outsideSeconds = 0.0
        var laps = 0
        var seconds = 0.0
        var joined = false
        /// The plan ended in the circling loop (no route could be joined) and flew it for the rest of the window.
        var circled = false
        /// Seconds after E (the plan's end) at which the join was confirmed (-1: not joined).
        var joinS = -1.0
        /// What the plan ended with: "Scenic@300" (route and offset), "circle r=300", or "none".
        var via = "none"
        /// Seconds from E (the plan's end) to J1 (-1: never got there), and from J1 until "joined" (-1: never), and the length in
        /// kilometres of the way back from E to J1 (to the circle's entry, when circling).
        var toJ1S = -1.0
        var settleS = -1.0
        var wayKm = 0.0
        /// The way back's path length over the straight distance from E to J1 (1 is a straight line; a turn-around costs more).
        var detour = 0.0
        /// Seconds the plan and its way back took to fly to J1 (the lead route, from the start).
        var leadS = 0.0
        /// The way back needed the inward waypoint.
        var viaInward = false
        /// The first turn of the way back was tighter than the usual 250 m.
        var tightTurn = false
        /// The straight distance from E to J1 (m), and the milliseconds the way back took to build (its plan legs already cached).
        var straightM = 0.0
        var wayMs = 0.0
        /// A flight the sweep flags: a detour over 4, or a way back under 1 km (E to J1, straight) that takes over 90 s.
        var flagged: Bool { detour > 4 || (straightM > 0 && straightM < 1000 && toJ1S > 90) }
    }

    /// The longest the plan and its way back are flown before the flight gives up, and the time allowed after J1, seconds.
    static let leadCap = 3600.0
    static let afterJ1 = 180.0
    static let afterECap = 1800.0
    /// A flight settled on its route within this many seconds of J1 meets the join gate.
    static let settleGate = 60.0

    static func routes(in dir: URL, city: CityPackage) -> [Route] {
        let routesDir = dir.appendingPathComponent("routes")
        // The routes the app flies (CityCatalog.routeKeys: Scenic and River), as it prepares them.
        return CityCatalog.routeKeys(in: routesDir).compactMap {
            try? Route.load(routesDir.appendingPathComponent("\($0).json")).preparedIfStreet(obstacles: city)
        }
    }

    static func fly(dir: URL, city: CityPackage, begin: FlightState, points: [SIMD2<Double>], loop: Bool, laps: Int) -> Flight {
        let extent = city.manifest.extentM
        let tuning = FlightTuning()
        let routes = Self.routes(in: dir, city: city)
        var out = Flight(points: points.count)
        var cache: [PlannedFlight.LegKey: Result<PlannedFlight.Leg, PlannedFlight.PlanFailure>] = [:]
        func legFor(_ r: PlannedFlight.LegRequest) -> Result<PlannedFlight.Leg, PlannedFlight.PlanFailure> {
            if let hit = cache[r.key] { return hit }
            let made = PlannedFlight.buildLeg(from: r.from, to: r.to, heading: r.heading, radius: r.radius, obstacles: city, extent: extent, tuning: tuning, checkStart: r.fromPoint >= 0)
            cache[r.key] = made
            return made
        }
        // The plan's own legs first, so the time below is the way back's (the app caches the plan's legs before it asks for the build).
        _ = PlannedFlight.build(from: begin, points: points, next: 0, loop: loop, obstacles: city, joinRoutes: routes, extent: extent, wayBack: false, tuning: tuning, name: "Plan", legFor: legFor)
        let buildStart = Date()
        let built = PlannedFlight.build(from: begin, points: points, next: 0, loop: loop, obstacles: city, joinRoutes: routes, extent: extent, tuning: tuning, name: "Plan", legFor: legFor)
        out.wayMs = Date().timeIntervalSince(buildStart) * 1000
        // Every leg that failed, as the map would know it.
        out.failedLegs = cache.values.filter { if case .failure(let why) = $0 { return why != .noLeg }; return false }.count
        out.stopped = built.stop != nil

        var sim = Simulation(start: begin, tuning: tuning)
        var hint: Int? = nil
        var handBack = Autopilot.startHandBack(begin, obstacles: city)
        var reachedFlags = [Bool](repeating: false, count: points.count)
        func record(_ s: FlightState) {
            out.clearance = min(out.clearance, s.altitude - Double(city.obstacleHeight(east: s.east, north: s.north)))
            if s.east < extent.minEast || s.east > extent.maxEast || s.north < extent.minNorth || s.north > extent.maxNorth {
                out.outsideSeconds += tuning.fixedStep
            }
            for (k, p) in points.enumerated() where hypot(s.east - p.x, s.north - p.y) <= 40 { reachedFlags[k] = true }
        }
        /// Flies `route` until `done` (or `limit` seconds); the hand-back first when below the roofs.
        func flyRoute(_ route: Route, limit: Double, startHint: Int? = nil, done: (FlightState, Int) -> Bool) {
            var time = 0.0
            hint = startHint
            let roofs = RoofCache(count: route.count)
            let near = NearRoofCache(count: route.count)
            while time < limit {
                sim.advance(by: tuning.fixedStep, obstacles: city, extent: extent) { s, _ in
                    if handBack != nil,
                       let r = Autopilot.handBackControl(for: s, route: route, obstacles: city, state: &handBack, tuning: tuning, roofs: near) {
                        hint = r.index
                        return r.control
                    }
                    let r = Autopilot.control(for: s, route: route, hint: hint, tuning: tuning, obstacles: city, roofs: roofs)
                    hint = r.index
                    return r.control
                }
                time += tuning.fixedStep
                out.seconds += tuning.fixedStep
                record(sim.current)
                if Self.trace, Int(time * 120) % 120 == 0 {
                    let c = sim.current
                    let r = route.samples[min(max(0, hint ?? 0), route.count - 1)]
                    print(String(format: "TRACE t=%.0f e=%.0f n=%.0f alt=%.0f clr=%.1f bank=%.0f hdg=%.0f idx=%d/%d nudges=%d route@idx=(%.0f,%.0f alt %.0f hdg %.0f) off=%.0f", out.seconds, c.east, c.north, c.altitude,
                                 c.altitude - Double(city.obstacleHeight(east: c.east, north: c.north)), c.bank * 180 / .pi, c.heading * 180 / .pi, hint ?? -1, route.count, sim.nudges,
                                 r.east, r.north, r.altitude, atan2(r.tangentEast, r.tangentNorth) * 180 / .pi, hypot(c.east - r.east, c.north - r.north)))
                }
                if done(sim.current, hint ?? 0) { return }
            }
        }

        // E: the plan's end, where the planned way back begins (a sample of the combined route).
        let beginSample = built.join?.beginSample ?? built.circling?.beginSample
        var eAt: Double?
        var leadDone = false
        if let lead = built.route {
            flyRoute(lead, limit: Self.leadCap) { s, i in
                if eAt == nil, let beginSample, i >= beginSample { eAt = out.seconds }
                leadDone = built.join != nil ? PlannedFlight.isJoinReached(route: lead, east: s.east, north: s.north, index: i)
                                             : PlannedFlight.isFinished(route: lead, east: s.east, north: s.north, index: i)
                return leadDone
            }
            out.leadS = out.seconds
            // The way back from E to J1 (or to the circle's entry), in kilometres.
            if let beginSample {
                var metres = 0.0
                for k in max(1, beginSample + 1)..<max(1, lead.count) { metres += hypot(lead.samples[k].east - lead.samples[k - 1].east, lead.samples[k].north - lead.samples[k - 1].north) }
                out.wayKm = metres / 1000
                if let j = built.join { out.detour = metres / max(1, hypot(j.j1.x - j.end.x, j.j1.y - j.end.y)) }
            }
        }
        if let loopRoute = built.loop {
            handBack = nil
            // Laps: a pass within 30 m of point 1, after being 100 m or more away from it.
            var away = true
            var passes = 0
            let p1 = points[0]
            let limit = Double(laps + 2) * loopRoute.length / (PlannedFlight.cruiseKnots * FlightTuning.knotsToMetresPerSecond) * 1.5
            flyRoute(loopRoute, limit: limit, startHint: built.loopIndices[0]) { s, _ in
                let d = hypot(s.east - p1.x, s.north - p1.y)
                if d > 100 { away = true } else if d <= 30, away { away = false; passes += 1 }
                return passes > laps   // the first pass is the start of the loop itself
            }
            out.laps = max(0, passes - 1)
            out.nudges = sim.nudges
            out.reached = reachedFlags.filter { $0 }.count
            return out
        }
        out.reached = reachedFlags.filter { $0 }.count
        let planNudges = sim.nudges

        // The plan has ended (or stopped), and its planned way back with it: J1 on a route, then the usual autopilot on that route
        // until the join settles or 180 s after J1 (all of it within 1,800 s of E); or the circling loop, flown the same time.
        let reachedE = eAt ?? out.seconds
        out.viaInward = built.join?.via != nil
        out.tightTurn = (built.join?.radius ?? PlannedFlight.turnRadius) != PlannedFlight.turnRadius
        if let j = built.join { out.straightM = hypot(j.j1.x - j.end.x, j.j1.y - j.end.y) }
        if Self.trace, leadDone || built.join != nil || built.circling != nil {
            if let j = built.join { print(String(format: "JOINCHOICE route=%@ offset=%.0f firstTurnM=%.0f j1Sample=%d end=%.0f,%.0f via=%@ j0=%.0f,%.0f j1=%.0f,%.0f", routes[j.routeIndex].name, j.offset, j.radius, j.j1Sample, j.end.x, j.end.y, j.via.map { String(format: "%.0f,%.0f", $0.x, $0.y) } ?? "-", j.j0.x, j.j0.y, j.j1.x, j.j1.y)) }
            else if let c = built.circling { print(String(format: "JOINCHOICE circling radius=%.0f centre=%.0f,%.0f entryHeading=%.0f loopHeading=%.0f", c.radius, c.centre.x, c.centre.y, c.entryHeading * 180 / .pi, c.loopHeading * 180 / .pi)) }
        }
        if leadDone, let j = built.join {
            let route = routes[j.routeIndex]
            out.via = "\(route.name)@\(Int(j.offset))" + (j.via != nil ? "+W" : "") + (j.radius != PlannedFlight.turnRadius ? "/r\(Int(j.radius))" : "")
            handBack = nil
            var steady = 0.0
            out.toJ1S = out.seconds - reachedE
            let atJ1 = out.seconds
            // Joined: within 30 m of the route and within 20 degrees of its heading for 2 s.
            flyRoute(route, limit: min(Self.afterJ1, max(0, Self.afterECap - out.toJ1S)), startHint: j.j1Sample) { s, _ in
                let m = route.samples[route.nearestIndex(east: s.east, north: s.north)]
                let off = hypot(s.east - m.east, s.north - m.north)
                let along = atan2(m.tangentEast, m.tangentNorth)
                let turn = abs(atan2(sin(s.heading - along), cos(s.heading - along)))
                if off <= 30, turn <= 20 * .pi / 180 { steady += tuning.fixedStep } else { steady = 0 }
                if steady >= 2 { out.joined = true; out.settleS = out.seconds - atJ1; out.joinS = out.seconds - reachedE; return true }
                return false
            }
        } else if leadDone, let c = built.circling {
            out.circled = true
            out.via = String(format: "circle r=%.0f", c.radius)
            handBack = nil
            out.toJ1S = out.seconds - reachedE
            flyRoute(c.route, limit: min(Self.afterJ1, max(0, Self.afterECap - out.toJ1S)), startHint: c.entrySample) { _, _ in false }
        }
        out.nudges = sim.nudges
        if Self.trace { print("PLANNUDGES \(planNudges) total \(sim.nudges)") }
        return out
    }

    /// The plan-end join sweep (M2a′, D-0074): `GULLFIRE_JOIN_SWEEP=1`, on the packages in `GULLFIRE_PLANNER_DIRS`, seeds 41 to 45,
    /// plans of 1 to 3 points, each seed and size twice: once with points as the planner check draws them, and once ending LOW
    /// among buildings (the last point where the roofs within 30 m are under 30 m but a roof within 300 m is 100 m or more).
    /// Every flight is the plan and 180 s from its end, on the planned way back (J1) and then the route, or circling. Prints one JOINSWEEP line a flight and a JOINSWEEPSUM per map.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GULLFIRE_JOIN_SWEEP"] == "1")) func plansEndingAnywhereJoinSafely() throws {
        let dirs = (ProcessInfo.processInfo.environment["GULLFIRE_PLANNER_DIRS"]
                    ?? PackageTests.chicago.path).split(separator: ":").map { URL(fileURLWithPath: String($0), isDirectory: true) }
        for dir in dirs {
            let city = try CityPackage.open(directory: dir)
            let e = city.manifest.extentM
            let map = dir.lastPathComponent
            let small = map == "Chicago"
            let firstRange = small ? 500.0...2000.0 : 1000.0...3000.0
            let hopRange = small ? 500.0...2000.0 : 1000.0...4000.0
            let inset = 500.0
            var flights: [Flight] = []
            var labels: [String] = []
            var lowFound = 0
            for seed in 41...45 {
                var rng = Mix(state: UInt64(seed))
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
                /// A point within `range` of `p` with low roofs right there and a 100 m roof within 300 m, or nil.
                func lowAmongTowers(near p: SIMD2<Double>, _ range: ClosedRange<Double>) -> SIMD2<Double>? {
                    for _ in 0..<3000 {
                        let q = hop(from: p, range)
                        guard Autopilot.roofHeight(east: q.x, north: q.y, radius: 30, obstacles: city) < 30 else { continue }
                        var tall = false
                        var dx = -300.0
                        while dx <= 300, !tall {
                            var dy = -300.0
                            while dy <= 300 {
                                if dx * dx + dy * dy <= 90_000, city.obstacleHeight(east: q.x + dx, north: q.y + dy) >= 100 { tall = true; break }
                                dy += 25
                            }
                            dx += 25
                        }
                        if tall { return q }
                    }
                    return nil
                }
                for size in 1...3 {
                    for low in [false, true] {
                        let start = SIMD2(Double.random(in: (e.minEast + inset)...(e.maxEast - inset), using: &rng),
                                          Double.random(in: (e.minNorth + inset)...(e.maxNorth - inset), using: &rng))
                        var pts: [SIMD2<Double>] = []
                        var from = start
                        for k in 0..<size {
                            let range = k == 0 ? firstRange : hopRange
                            let q = (low && k == size - 1) ? lowAmongTowers(near: from, range) : hop(from: from, range)
                            guard let q else { break }
                            pts.append(q); from = q
                        }
                        guard pts.count == size else { print("JOINSWEEP map=\(map) seed=\(seed) points=\(size) low=yes SKIPPED: no low point found"); continue }
                        if low { lowFound += 1 }
                        let begin = FlightState(east: start.x, north: start.y, altitude: 300, heading: atan2(pts[0].x - start.x, pts[0].y - start.y), speed: 41)
                        // GULLFIRE_JOIN_SWEEP_ONLY=Chicago:42:1:no runs one flight (map:seed:points:low), for traces.
                        if let only = ProcessInfo.processInfo.environment["GULLFIRE_JOIN_SWEEP_ONLY"], only != "\(map):\(seed):\(size):\(low ? "yes" : "no")" { continue }
                        let f = Self.fly(dir: dir, city: city, begin: begin, points: pts, loop: false, laps: 0)
                        flights.append(f)
                        labels.append("seed=\(seed) points=\(size) low=\(low ? "yes" : "no")")
                        print(String(format: "JOINSWEEP map=%@ seed=%d points=%d low=%@ reached=%d/%d nudges=%d minClearanceM=%.1f outsideS=%.1f seconds=%.0f leadS=%.0f joined=%@ circled=%@ toJ1S=%.0f settleS=%.0f joinS=%.0f wayKm=%.1f detour=%.1f straightM=%.0f wayMs=%.0f via=%@ end=%.0f,%.0f",
                                     map, seed, size, low ? "yes" : "no", f.reached, f.points, f.nudges, f.clearance, f.outsideSeconds, f.seconds, f.leadS,
                                     f.joined ? "yes" : "no", f.circled ? "yes" : "no", f.toJ1S, f.settleS, f.joinS, f.wayKm, f.detour, f.straightM, f.wayMs, f.via, pts[size - 1].x, pts[size - 1].y))
                        #expect(f.circled || (f.settleS >= 0 && f.settleS <= Self.settleGate), "\(map) seed \(seed), \(size) points, low \(low): neither settled within \(Self.settleGate) s of J1 nor circling (settleS \(f.settleS))")
                        #expect(f.nudges == 0, "\(map) seed \(seed), \(size) points, low \(low): \(f.nudges) nudges")
                        #expect(f.clearance >= 15, "\(map) seed \(seed), \(size) points, low \(low): clearance \(f.clearance) m")
                        #expect(f.outsideSeconds == 0, "\(map) seed \(seed), \(size) points, low \(low): outside the map")
                    }
                }
            }
            let times = flights.map(\.wayMs).sorted()
            print(String(format: "JOINSWEEPSUM map=%@ flights=%d lowEnding=%d nudgedFlights=%d worstClearanceM=%.1f worstDetour=%.1f worstToJ1S=%.0f flagged=%d joined180FromE=%d settled60AfterJ1=%d circled=%d neither=%d worstSettleS=%.0f leadOver900s=%d inward=%d tightTurn=%d wayBuildMsWorst=%.0f wayBuildMsMedian=%.0f outsideS=%.1f",
                         map, flights.count, lowFound, flights.filter { $0.nudges > 0 }.count, flights.map(\.clearance).min() ?? 0,
                         flights.map(\.detour).max() ?? 0, flights.map(\.toJ1S).max() ?? 0, flights.filter(\.flagged).count,
                         flights.filter { $0.joinS >= 0 && $0.joinS <= 180 }.count, flights.filter { $0.settleS >= 0 && $0.settleS <= Self.settleGate }.count,
                         flights.filter(\.circled).count, flights.filter { !$0.joined && !$0.circled }.count, flights.map(\.settleS).max() ?? -1,
                         flights.filter { $0.leadS > 900 }.count, flights.filter(\.viaInward).count, flights.filter(\.tightTurn).count,
                         times.last ?? 0, times.isEmpty ? 0 : times[times.count / 2], flights.map(\.outsideSeconds).reduce(0, +)))
            // The five worst by detour (the flagged ones are among them when there are any).
            for (rank, k) in flights.indices.sorted(by: { flights[$0].detour > flights[$1].detour }).prefix(5).enumerated() {
                let f = flights[k]
                print(String(format: "JOINSWEEPWORST map=%@ rank=%d %@ detour=%.1f toJ1S=%.0f straightM=%.0f wayKm=%.1f flagged=%@ via=%@",
                             map, rank + 1, labels[k], f.detour, f.toJ1S, f.straightM, f.wayKm, f.flagged ? "yes" : "no", f.via))
            }
        }
    }

    @Test func plansOfSeveralPointsAreFlown() throws {
        let dirs = (ProcessInfo.processInfo.environment["GULLFIRE_PLANNER_DIRS"]
                    ?? PackageTests.chicago.path).split(separator: ":").map { URL(fileURLWithPath: String($0), isDirectory: true) }
        for dir in dirs {
            let city = try CityPackage.open(directory: dir)
            let e = city.manifest.extentM
            let map = dir.lastPathComponent
            let small = map == "Chicago"
            let firstRange = small ? 500.0...2000.0 : 1000.0...3000.0
            let hopRange = small ? 500.0...2000.0 : 1000.0...4000.0
            let inset = 500.0
            var rng = Mix(state: 41)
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
            var flights: [Flight] = []
            var runs: [(size: Int, loop: Bool)] = (2...10).map { ($0, false) }
            runs += [3, 5, 10].map { ($0, true) }
            for run in runs {
                let start = SIMD2(Double.random(in: (e.minEast + inset)...(e.maxEast - inset), using: &rng),
                                  Double.random(in: (e.minNorth + inset)...(e.maxNorth - inset), using: &rng))
                var pts: [SIMD2<Double>] = []
                var from = start
                for k in 0..<run.size { let q = hop(from: from, k == 0 ? firstRange : hopRange); pts.append(q); from = q }
                if let only = Self.only, only != "\(run.size):\(run.loop ? "on" : "off")" { _ = pts; continue }
                for (k, p) in pts.enumerated() {
                    let a = k == 0 ? start : pts[k - 1]; let b = p
                    let c = k + 1 < pts.count ? pts[k + 1] : (run.loop ? pts[0] : nil)
                    if Self.trace, let c { let h1 = atan2(b.x - a.x, b.y - a.y), h2 = atan2(c.x - b.x, c.y - b.y)
                        print(String(format: "POINT %d e=%.0f n=%.0f turn=%.0f deg", k + 1, b.x, b.y, abs(remainder(h2 - h1, 2 * .pi)) * 180 / .pi)) }
                }
                let begin = FlightState(east: start.x, north: start.y, altitude: 300, heading: atan2(pts[0].x - start.x, pts[0].y - start.y), speed: 41)
                let f = Self.fly(dir: dir, city: city, begin: begin, points: pts, loop: run.loop, laps: 3)
                flights.append(f)
                print(String(format: "PLANNER map=%@ points=%d loop=%@ reached=%d/%d failedLegs=%d stopped=%@ nudges=%d minClearanceM=%.1f outsideS=%.1f laps=%d seconds=%.0f leadS=%.0f joined=%@ circled=%@ toJ1S=%.0f settleS=%.0f joinS=%.0f wayKm=%.1f via=%@",
                             map, run.size, run.loop ? "on" : "off", f.reached, f.points, f.failedLegs, f.stopped ? "yes" : "no", f.nudges,
                             f.clearance, f.outsideSeconds, f.laps, f.seconds, f.leadS, f.joined ? "yes" : "no", f.circled ? "yes" : "no",
                             f.toJ1S, f.settleS, f.joinS, f.wayKm, f.via))
                #expect(f.nudges == 0, "\(map) \(run.size) points, loop \(run.loop): \(f.nudges) nudges")
                if !run.loop { #expect(f.circled || (f.settleS >= 0 && f.settleS <= Self.settleGate), "\(map) \(run.size) points: neither settled within \(Self.settleGate) s of J1 nor circling (settleS \(f.settleS))") }
                #expect(f.outsideSeconds == 0, "\(map) \(run.size) points, loop \(run.loop): \(f.outsideSeconds) s outside the map")
                #expect(f.clearance >= 15, "\(map) \(run.size) points, loop \(run.loop): clearance \(f.clearance) m")
                if run.loop && !f.stopped {
                    #expect(f.laps >= 3, "\(map) loop of \(run.size): \(f.laps) laps")
                }
            }
            print(String(format: "PLANNERSUM map=%@ flights=%d pointsReached=%d/%d failedLegs=%d stopped=%d nudgedFlights=%d worstClearanceM=%.1f outsideS=%.1f",
                         map, flights.count, flights.map(\.reached).reduce(0, +), flights.map(\.points).reduce(0, +),
                         flights.map(\.failedLegs).reduce(0, +), flights.filter(\.stopped).count, flights.filter { $0.nudges > 0 }.count,
                         flights.map(\.clearance).min() ?? 0, flights.map(\.outsideSeconds).reduce(0, +)))
        }
    }
}
