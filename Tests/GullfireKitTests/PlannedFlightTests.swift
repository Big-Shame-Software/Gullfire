import CoreGraphics
import Foundation
import Testing
import simd
@testable import GullfireKit

/// Click to fly (1.5): open routes, the planned flight built on them, the snap cap, and a headless flight on Chicago.

/// Boxes of given height on flat ground: (minEast, maxEast, minNorth, maxNorth, height).
struct PlanBoxField: ObstacleSource {
    var boxes: [(Double, Double, Double, Double, Float)]
    func height(east: Double, north: Double) -> Float {
        var h: Float = 0
        for b in boxes where east >= b.0 && east <= b.1 && north >= b.2 && north <= b.3 { h = max(h, b.4) }
        return h
    }
}

private func failure(_ r: Result<Route, PlannedFlight.PlanFailure>) -> PlannedFlight.PlanFailure? {
    if case .failure(let e) = r { return e }
    return nil
}

private let wideExtent = Manifest.Extent(minEast: -20_000, maxEast: 20_000, minNorth: -20_000, maxNorth: 20_000)

private func straightOpen() -> Route {
    Route(openFile: RouteFile(name: "Open", closed: false, waypoints: [
        Waypoint(east: 0, north: 0, alt: 80, speedKt: 80),
        Waypoint(east: 500, north: 0, alt: 80, speedKt: 80),
        Waypoint(east: 1000, north: 0, alt: 80, speedKt: 80),
    ]))
}

@Suite("Open routes")
struct OpenRouteTests {
    @Test func anOpenRouteStartsAtItsFirstWaypointAndEndsOnItsLast() {
        let r = straightOpen()
        #expect(!r.closed)
        #expect(r.samples.first!.east == 0 && r.samples.first!.north == 0)
        #expect(abs(r.samples.last!.east - 1000) < 1e-6 && abs(r.samples.last!.north) < 1e-6)
        #expect(r.count == 101)
        #expect(abs(r.length - 1000) < 1e-6)
        // Straight, so every tangent points east and there is no curve.
        for s in r.samples { #expect(abs(s.tangentEast - 1) < 1e-9 && abs(s.radius - 1e6) < 1) }
    }

    /// A route longer than the search window (901 samples against a window of 100), so a wrap would show.
    @Test func theWindowedSearchOfALongOpenRouteStopsAtTheEnds() {
        let r = Route(openFile: RouteFile(name: "Long", closed: false, waypoints: stride(from: 0.0, through: 9000.0, by: 500).map {
            Waypoint(east: $0, north: 0, alt: 80, speedKt: 80)
        }))
        #expect(r.count == 901)
        let end = r.count - 1
        // Near the end, with a window that would reach past it: the exact nearest sample.
        #expect(r.nearestIndex(east: 8993, north: 0, hint: 895, window: 100) == 899)
        #expect(r.nearestIndex(east: 9040, north: 0, hint: 895, window: 100) == end)
        // A hint past the end clamps to the last samples, never to the start.
        #expect(r.nearestIndex(east: 9040, north: 0, hint: end + 50, window: 100) == end)
        let nearStart = r.nearestIndex(east: 5, north: 0, hint: end + 50, window: 100)
        #expect(nearStart >= end - 150, "a point by the start, searched from past the end, found \(nearStart): it wrapped")
        let atEndByStart = r.nearestIndex(east: 5, north: 0, hint: end, window: 100)
        #expect(atEndByStart >= end - 100, "found \(atEndByStart): it wrapped to the start")
        // At the start: a hint before it clamps to the first samples, never to the end.
        #expect(r.nearestIndex(east: -40, north: 0, hint: -50, window: 100) == 0)
        #expect(r.nearestIndex(east: 8995, north: 0, hint: -50, window: 100) <= 49, "searched from before the start, it wrapped to the end")
        // And the autopilot's wrap: the aim index past the end is the last sample.
        #expect(r.wrap(end + 30) == end && r.wrap(-30) == 0)
    }

    @Test func nothingWrapsPastEitherEnd() {
        let r = straightOpen()
        #expect(r.wrap(-1) == 0 && r.wrap(-500) == 0)
        #expect(r.wrap(r.count) == r.count - 1 && r.wrap(r.count + 40) == r.count - 1)
        #expect(r.wrap(7) == 7)
        // A window round a hint near the end stops at the end: a point 20 m past the start is not "near" the last sample.
        let end = r.count - 1
        let here = r.nearestIndex(east: 15, north: 0, hint: end, window: 300)
        #expect(here >= end - 300, "the window reaches back 300 samples, not round to the start (\(here))")
        // The same from the start: a point 15 m before the first sample, and one past the last, are nearest the ends.
        #expect(r.nearestIndex(east: -15, north: 0, hint: 0, window: 300) == 0)
        #expect(r.nearestIndex(east: 1015, north: 0, hint: end, window: 300) == end)
        #expect(r.nearestIndex(east: 1015, north: 0) == end)
        #expect(r.nearestIndex(east: -15, north: 0) == 0)
        // A hint past the end (as the autopilot's lookahead can leave one) still finds the end.
        #expect(r.nearestIndex(east: 990, north: 0, hint: end + 5, window: 50) == end - 1)
    }

    @Test func theAutopilotAimsAtTheLastSampleNearTheEnd() {
        let r = straightOpen()
        let t = FlightTuning()
        // 20 m before the end, heading east: the aim is the last sample (not a wrap to the first), so no roll toward the start.
        let s = FlightState(east: 980, north: 0, altitude: 80, heading: .pi / 2, speed: 40)
        let c = Autopilot.control(for: s, route: r, hint: r.count - 3, tuning: t)
        #expect(abs(c.control.roll) < 1e-6, "roll \(c.control.roll)")
        #expect(c.index >= r.count - 4)
    }

    @Test func aClosedRouteStillWrapsAndKeepsItsLength() {
        let w: [(Double, Double)] = [(-400, -300), (400, -300), (400, 300), (-400, 300)]
        let r = Route(file: RouteFile(name: "Square", closed: true, waypoints: w.map { Waypoint(east: $0.0, north: $0.1, alt: 70, speedKt: 80) }))
        #expect(r.closed)
        #expect(r.wrap(-1) == r.count - 1 && r.wrap(r.count) == 0 && r.wrap(r.count + 3) == 3)
        #expect(abs(r.length - Double(r.count) * 10) < 1e-9)
        // The window round a hint at the end of the loop wraps to the start.
        let start = r.samples[2]
        #expect(r.nearestIndex(east: start.east, north: start.north, hint: r.count - 2, window: 20) == 2)
        // A route file marked closed: false is still built as a loop by init(file:) (the format flag is the caller's to read).
        let flagged = Route(file: RouteFile(name: "Flagged", closed: false, waypoints: w.map { Waypoint(east: $0.0, north: $0.1, alt: 70, speedKt: 80) }))
        #expect(flagged.closed && flagged.samples == r.samples)
    }

    @Test func nearestRouteChoosesTheRouteWithTheNearestSample() {
        let a = Route(file: RouteFile(name: "A", closed: true, waypoints: [(-100.0, -100.0), (100, -100), (100, 100), (-100, 100)]
            .map { Waypoint(east: $0.0, north: $0.1, alt: 70, speedKt: 80) }))
        let b = Route(file: RouteFile(name: "B", closed: true, waypoints: [(4900.0, -100.0), (5100, -100), (5100, 100), (4900, 100)]
            .map { Waypoint(east: $0.0, north: $0.1, alt: 70, speedKt: 80) }))
        #expect(PlannedFlight.nearestRoute(east: 300, north: 0, routes: [a, b]) == 0)
        #expect(PlannedFlight.nearestRoute(east: 4000, north: 0, routes: [a, b]) == 1)
        #expect(PlannedFlight.nearestRoute(east: 0, north: 0, routes: []) == nil)
    }
}

@Suite("Planned flight")
struct PlannedFlightTests {
    static let start = FlightState(east: 0, north: 0, altitude: 150, heading: .pi / 2, speed: 40)
    /// Low blocks across the way, a tall tower, and a tall step: a flat road at the start, 2 km of it.
    static let field = PlanBoxField(boxes: [
        (400, 500, -300, 300, 60),      // a block 60 m tall
        (900, 1000, -300, 300, 120),    // a block 120 m tall
        (1400, 1440, -20, 20, 260),     // a tower 260 m tall
    ])

    static func plan(_ points: [SIMD2<Double>], from state: FlightState = start, field: ObstacleSource = field) -> Route? {
        PlannedFlight.route(from: state, points: points, obstacles: field, extent: wideExtent)
    }

    @Test func aOnePointPlanIsAStraightOpenLegToThePoint() throws {
        let r = try #require(Self.plan([SIMD2(2000, 0)]))
        #expect(!r.closed)
        #expect(r.samples.first!.east == 0 && r.samples.first!.north == 0)
        #expect(abs(r.samples.last!.east - 2000) < 1e-6 && abs(r.samples.last!.north) < 1e-6)
        for s in r.samples { #expect(abs(s.north) < 1e-6, "straight leg") }
        #expect(abs(r.length - 2000) < 1)
        let speed = PlannedFlight.cruiseKnots * FlightTuning.knotsToMetresPerSecond
        for s in r.samples { #expect(abs(s.speed - speed) < 1e-9) }
    }

    @Test func theLegClearsEveryRoofByFifteenMetresAndTheRoofsAroundItByThirty() throws {
        let r = try #require(Self.plan([SIMD2(2000, 0)]))
        for s in r.samples {
            let under = Double(Self.field.height(east: s.east, north: s.north))
            #expect(s.altitude - under >= 15, "at east \(s.east): altitude \(s.altitude), roof \(under)")
            let around = PlannedFlight.tallestRoof(near: SIMD2(s.east, s.north), radius: 30, obstacles: Self.field)
            #expect(s.altitude >= around + 30 - 1e-6, "at east \(s.east): \(s.altitude) against roofs within 30 m \(around)")
            #expect(s.altitude >= FlightTuning().floor)
        }
    }

    @Test func theProfileKeepsTheRideLimitsOnATallStep() throws {
        let r = try #require(Self.plan([SIMD2(2000, 0)]))
        let settings = ProfileSmoother.Settings()
        let spacing = r.spacing
        var worstSecond = 0.0, worstSlope = 0.0
        for i in 1..<(r.count - 1) {
            let second = abs(r.samples[i - 1].altitude + r.samples[i + 1].altitude - 2 * r.samples[i].altitude)
            let limit = settings.maxVerticalAcceleration * spacing * spacing / pow(max(r.samples[i].speed, settings.minSpeed), 2)
            worstSecond = max(worstSecond, second / limit)
        }
        for i in 1..<r.count { worstSlope = max(worstSlope, abs(r.samples[i].altitude - r.samples[i - 1].altitude) / spacing / settings.gradient) }
        // The profile is rebuilt on 10 m samples from waypoints about 10 m apart, so allow a few per cent on the limits.
        #expect(worstSecond <= 1.05, "vertical acceleration at \(worstSecond) of the limit")
        #expect(worstSlope <= 1.05, "climb gradient at \(worstSlope) of the limit")
        // And the step is really there: the tower needs 290 m, the first block 90 m.
        #expect(r.samples.map(\.altitude).max()! >= 290)
    }

    @Test func aClimbStartsEarlyEnoughAndADescentFollowsFromTheAircraftsAltitude() throws {
        // High over open ground, the plan comes down from where the aircraft is at the gradient, not in one step.
        let high = FlightState(east: 0, north: 0, altitude: 600, heading: .pi / 2, speed: 40)
        let r = try #require(Self.plan([SIMD2(300, 2000)], from: high, field: PlanBoxField(boxes: [])))
        #expect(r.samples[0].altitude >= 599)
        #expect(r.samples[1].altitude < r.samples[0].altitude)
        let gradient = ProfileSmoother.Settings().gradient
        for i in 1..<r.count { #expect(r.samples[i - 1].altitude - r.samples[i].altitude <= gradient * r.spacing * 1.05) }
        #expect(abs(r.samples.last!.altitude - 30) < 1, "ends at roof + 30 = 30 over open ground")
    }

    @Test func severalPointsAreFlownInOrderAndEachIsReached() throws {
        let points = [SIMD2(1000.0, 0), SIMD2(1000.0, 800), SIMD2(200.0, 900)]
        let r = try #require(Self.plan(points, field: PlanBoxField(boxes: [])))
        #expect(!r.closed)
        for p in points {
            let nearest = r.samples.map { hypot($0.east - p.x, $0.north - p.y) }.min()!
            #expect(nearest < 12, "the plan passes within \(nearest) m of \(p)")
        }
        // In order: the nearest sample to each point comes later than the one before.
        var previous = -1
        for p in points {
            let i = r.nearestIndex(east: p.x, north: p.y)
            #expect(i > previous)
            previous = i
        }
        #expect(abs(r.samples.last!.east - 200) < 1e-6 && abs(r.samples.last!.north - 900) < 1e-6)
    }

    @Test func aRoofTooTallToClearUnderTheCeilingRefusesThePlan() throws {
        let ceiling = FlightTuning().ceiling
        // A roof above the ceiling: roof + 30 m cannot be flown, and clamping to the ceiling would put the plan under it.
        let tall = PlanBoxField(boxes: [(1000, 1100, -50, 50, Float(ceiling + 100))])
        let refused = PlannedFlight.plan(from: Self.start, points: [SIMD2(2000, 0)], obstacles: tall, extent: wideExtent)
        #expect(failure(refused) == .tooTall)
        #expect(Self.plan([SIMD2(2000, 0)], field: tall) == nil)
        // A roof under the ceiling by more than the margin is flown over.
        let ok = PlanBoxField(boxes: [(1000, 1100, -50, 50, Float(ceiling - 60))])
        let route = try #require(Self.plan([SIMD2(2000, 0)], field: ok))
        #expect(route.samples.map(\.altitude).max()! <= ceiling - 5 + 1e-6)
        for s in route.samples where abs(s.east - 1050) < 50 { #expect(s.altitude >= ceiling - 30 - 1e-6) }
        // And the other two reasons are told apart.
        #expect(failure(PlannedFlight.plan(from: Self.start, points: [SIMD2(5, 5)], obstacles: ok, extent: wideExtent)) == .noLeg)
        #expect(failure(PlannedFlight.plan(from: Self.start, points: [SIMD2(30_000, 0)], obstacles: ok, extent: wideExtent)) == .offMap)
    }

    @Test func noLegOrAPointOffTheMapGivesNoPlan() {
        #expect(Self.plan([SIMD2(5, 5)]) == nil)
        #expect(Self.plan([]) == nil)
        #expect(Self.plan([SIMD2(30_000, 0)]) == nil)
        #expect(Self.plan([SIMD2(1000, 0), SIMD2(30_000, 0)]) == nil)
    }

    @Test func theEndIsTheLastSampleOrWithinThirtyMetres() throws {
        let r = try #require(Self.plan([SIMD2(1000, 0)], field: PlanBoxField(boxes: [])))
        #expect(!PlannedFlight.isFinished(route: r, east: 100, north: 0, index: 10))
        #expect(!PlannedFlight.isFinished(route: r, east: 960, north: 0, index: r.count - 5))
        #expect(PlannedFlight.isFinished(route: r, east: 975, north: 0, index: r.count - 4))
        #expect(PlannedFlight.isFinished(route: r, east: 400, north: 500, index: r.count - 1))
    }
}

@Suite("Corner plan legs")
struct PlanLegTests {
    @Test func aLegIsCutIntoStepsAndStopsAtTheEdgeOfTheRing() {
        let legs = CornerMapPlan.legSegments(from: SIMD2(0, 0), through: [SIMD2(1000, 0)], step: 10, trim: 40)
        #expect(legs.first!.x == 0 && legs.last!.z == 960)
        for s in legs.dropLast() { #expect(abs(s.z - s.x - 10) < 1e-3) }
        for k in 1..<legs.count { #expect(legs[k].x == legs[k - 1].z) }
        // The next leg starts at the edge of the ring too; a leg shorter than twice the trim is left out.
        let two = CornerMapPlan.legSegments(from: SIMD2(0, 0), through: [SIMD2(1000, 0), SIMD2(1000, 500)], step: 10, trim: 40)
        #expect(two.contains { $0.x == 1000 && $0.y == 40 })
        #expect(CornerMapPlan.legSegments(from: SIMD2(0, 0), through: [SIMD2(50, 0)], step: 10, trim: 40).isEmpty)
        // No trim: to the point itself.
        #expect(CornerMapPlan.legSegments(from: SIMD2(0, 0), through: [SIMD2(1000, 0)], step: 10).last!.z == 1000)
    }
}

@Suite("Click to fly on Chicago", .enabled(if: PackageTests.built))
struct ClickToFlyChicagoTests {
    struct Result {
        /// Seconds from the start to E, the plan's end (where the planned way back begins), and the distance of the aircraft from the point there.
        var reachedAt: Double?
        var miss = 0.0
        var planClearance = Double.infinity
        var planNudges = 0
        /// The route the way back joined ("Scenic"), or "circle" when it ended circling.
        var route = ""
        var offset = 0.0
        var circled = false
        /// Seconds from E to the join (within 30 m of the route and 20 degrees of its heading for 2 s).
        var joinedAt: Double?
        var joinNudges = 0
        var joinClearance = Double.infinity
        var offRoute = Double.infinity
        var finalOff = Double.infinity   // where the join stood when it stopped
        /// Seconds from E to J1, from J1 until joined, and the length in kilometres of the way back from E to J1.
        var toJ1S: Double?
        var settleS: Double?
        var wayKm = 0.0
        var inward = false
        /// The radius of the way back's first turn, seconds the aircraft was outside the map, and its least distance to the map's edge (m).
        var radius = PlannedFlight.turnRadius
        var outsideS = 0.0
        var minEdgeM = Double.infinity
    }

    /// The routes of the Chicago package the app lists (Scenic and River: `CityCatalog.routeKeys`), prepared as the app flies them.
    static func allRoutes(_ city: CityPackage) throws -> [Route] {
        let dir = PackageTests.chicago.appendingPathComponent("routes")
        return try CityCatalog.routeKeys(in: dir).map { try Route.load(dir.appendingPathComponent("\($0).json")).preparedIfStreet(obstacles: city) }
    }

    /// Flies a one-point plan from `begin` to `to` as the app builds it: the plan and its planned way back to the nearest route
    /// (`PlannedFlight.build` with the map's routes) are one route; at its end (J1) the route takes over from its own sample there,
    /// flown by the usual autopilot. `joinSeconds` is counted from E, where the plan ends.
    static func flyPlanThenJoin(begin: FlightState, to: SIMD2<Double>, joinSeconds: Double = 120, only: Set<String>? = nil) throws -> Result {
        let city = try CityPackage.open(directory: PackageTests.chicago)
        let extent = city.manifest.extentM
        let tuning = FlightTuning()
        let routes = try allRoutes(city).filter { only?.contains($0.name) ?? true }
        var cache: [PlannedFlight.LegKey: Swift.Result<PlannedFlight.Leg, PlannedFlight.PlanFailure>] = [:]
        let built = PlannedFlight.build(from: begin, points: [to], next: 0, loop: false, obstacles: city, joinRoutes: routes, extent: extent, tuning: tuning) { r in
            if let hit = cache[r.key] { return hit }
            let made = PlannedFlight.buildLeg(from: r.from, to: r.to, heading: r.heading, radius: r.radius, obstacles: city, extent: extent, tuning: tuning, checkStart: r.fromPoint >= 0)
            cache[r.key] = made
            return made
        }
        let plan = try #require(built.route)
        var out = Result()
        if let j = built.join { out.route = routes[j.routeIndex].name; out.offset = j.offset; out.inward = j.via != nil; out.radius = j.radius }
        if built.circling != nil { out.route = "circle"; out.circled = true }
        let beginSample = try #require(built.join?.beginSample ?? built.circling?.beginSample, "no way back: stop \(String(describing: built.stop))")
        do {
            var metres = 0.0
            for k in (beginSample + 1)..<max(beginSample + 1, plan.count) { metres += hypot(plan.samples[k].east - plan.samples[k - 1].east, plan.samples[k].north - plan.samples[k - 1].north) }
            out.wayKm = metres / 1000
        }
        var atJ1 = 0.0

        var sim = Simulation(start: begin, tuning: tuning)
        var hint: Int? = nil
        var handBack = Autopilot.startHandBack(begin, obstacles: city)
        var route = plan
        var roofs = RoofCache(count: route.count)
        var near = NearRoofCache(count: route.count)
        var onRoute = false   // J1 has been reached: the route has taken over
        var eTime: Double?
        var nudgesAtE = 0
        var steady = 0.0
        var time = 0.0
        while time < 3600 {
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
            let s = sim.current
            let clearance = s.altitude - Double(city.obstacleHeight(east: s.east, north: s.north))
            let edge = min(s.east - extent.minEast, extent.maxEast - s.east, s.north - extent.minNorth, extent.maxNorth - s.north)
            out.minEdgeM = min(out.minEdgeM, edge)
            if edge < 0 { out.outsideS += tuning.fixedStep }
            if eTime == nil {
                out.planClearance = min(out.planClearance, clearance)
                if (hint ?? 0) >= beginSample {
                    eTime = time
                    out.reachedAt = time
                    out.miss = hypot(s.east - to.x, s.north - to.y)
                    nudgesAtE = sim.nudges
                    out.planNudges = sim.nudges
                }
            } else {
                out.joinClearance = min(out.joinClearance, clearance)
            }
            if !onRoute {
                if (built.join != nil ? PlannedFlight.isJoinReached(route: plan, east: s.east, north: s.north, index: hint ?? 0) : PlannedFlight.isFinished(route: plan, east: s.east, north: s.north, index: hint ?? 0)) {
                    guard let j = built.join else { break }   // circling: nothing to join
                    route = routes[j.routeIndex]
                    roofs = RoofCache(count: route.count)
                    near = NearRoofCache(count: route.count)
                    hint = j.j1Sample
                    handBack = nil
                    onRoute = true
                    atJ1 = time
                    out.toJ1S = eTime.map { time - $0 }
                }
            } else {
                // Joined: within 30 m of the route and within 20 degrees of its heading for 2 s.
                let m = route.samples[route.nearestIndex(east: s.east, north: s.north)]
                let off = hypot(s.east - m.east, s.north - m.north)
                let along = atan2(m.tangentEast, m.tangentNorth)
                let turn = abs(atan2(sin(s.heading - along), cos(s.heading - along)))
                out.finalOff = off
                if off <= 30, turn <= 20 * .pi / 180 { steady += tuning.fixedStep } else { steady = 0 }
                if steady >= 2, let e = eTime { out.joinedAt = time - e; out.settleS = time - atJ1; out.offRoute = off; break }
            }
            if let e = eTime, time - e >= joinSeconds { break }
        }
        out.joinNudges = sim.nudges - nudgesAtE
        return out
    }

    static func report(_ label: String, _ r: Result) {
        print(String(format: "CLICKFLY %@: plan end (E) reached at %.1f s, miss %.1f m, min clearance %.1f m, nudges %d; joined %@ (offset %.0f m%@%@, first turn %.0f m) at %.1f s after E (toJ1S %.1f, settleS %.1f, wayKm %.2f), %.1f m off, min clearance %.1f m, join nudges %d, join ended %.0f m off, outside the map %.1f s, least distance to the map edge %.0f m",
                     label, r.reachedAt ?? -1, r.miss, r.planClearance, r.planNudges, r.route, r.offset, r.inward ? ", via inward waypoint" : "", r.circled ? ", CIRCLING" : "", r.radius,
                     r.joinedAt ?? -1, r.toJ1S ?? -1, r.settleS ?? -1, r.wayKm, r.offRoute, r.joinClearance, r.joinNudges, r.finalOff, r.outsideS, r.minEdgeM))
    }

    /// About 2 km across the Loop: from west of the Willis Tower to east of it, at the height of the Scenic cruise.
    @Test func aOnePointPlanAcrossTheLoopReachesItsPointThenJoinsARoute() throws {
        let city = try CityPackage.open(directory: PackageTests.chicago)
        let willis = try #require(try city.landmarks().first { $0.name.contains("Willis") })
        let from = SIMD2(willis.east - 1100, willis.north + 150), to = SIMD2(willis.east + 1000, willis.north - 100)
        let begin = FlightState(east: from.x, north: from.y, altitude: 200, heading: atan2(to.x - from.x, to.y - from.y), speed: 41)
        let r = try Self.flyPlanThenJoin(begin: begin, to: to)
        Self.report("across the Loop", r)
        #expect(r.reachedAt != nil && r.miss <= 40)
        #expect(r.planNudges == 0, "the plan flew with \(r.planNudges) collision nudges")
        #expect(r.planClearance >= 15, "minimum clearance \(r.planClearance) m")
        #expect(r.joinedAt != nil && r.joinedAt! <= 120, "no join within 120 s")
        #expect(r.joinNudges == 0, "the join flew with \(r.joinNudges) collision nudges")
    }

    /// The first click of the offscreen run: from over the Scenic route, at 115 m, to a point about 800 m away. (A forced
    /// hand-back at its end circled its aim point at 450 m and never joined; the usual one chases and joins.)
    @Test func aPlanFromTheScenicRouteJoinsItAgain() throws {
        let begin = FlightState(east: 2068, north: 428, altitude: 115, heading: 257 * .pi / 180, speed: 41)
        let r = try Self.flyPlanThenJoin(begin: begin, to: SIMD2(1548, 774))
        Self.report("from Scenic", r)
        #expect(r.reachedAt != nil && r.miss <= 40)
        #expect(r.planNudges == 0 && r.planClearance >= 15)
        #expect(r.joinedAt != nil && r.joinedAt! <= 120, "no join within 120 s")
        #expect(r.joinNudges == 0)
    }

    /// A plan that ends beside each of the routes the app flies (so each is the nearest in turn) joins it.
    @Test(arguments: ["scenic", "river"])
    func aPlanEndingBesideARouteJoinsIt(name: String) throws {
        let route = try Route.load(PackageTests.chicago.appendingPathComponent("routes/\(name).json"))
        let a = route.samples[0]
        // Starts 600 m from the route's first sample at 250 m, and flies to a point on the route 40 per cent round (or 60, or 20,
        // when that is under 400 m away), 120 m to its side.
        let target = [2, 3, 1].map { route.samples[route.count * $0 / 5] }.first { hypot($0.east + 120 - a.east + 600, $0.north - a.north) >= 400 } ?? route.samples[route.count * 2 / 5]
        let to = SIMD2(target.east + 120, target.north)
        let begin = FlightState(east: a.east - 600, north: a.north, altitude: 250, heading: atan2(to.x - a.east, to.y - a.north), speed: 41)
        try #require(hypot(to.x - begin.east, to.y - begin.north) >= 400, "the test plan for \(name) is too short to be a plan")
        let r = try Self.flyPlanThenJoin(begin: begin, to: to)
        Self.report(name, r)
        #expect(r.reachedAt != nil && r.miss <= 40)
        #expect(r.planNudges == 0, "the plan flew with \(r.planNudges) collision nudges")
        #expect(r.joinedAt != nil && r.joinedAt! <= 120, "no join within 120 s")
        #expect(r.joinNudges == 0, "the join flew with \(r.joinNudges) collision nudges")
    }

    /// The capture build's click (round 5): from the Scenic route at (2198, 436) to a point 40 m from River, flown against River's
    /// direction. The way back used to turn round at E, fly 430 m along River and then loop 270 degrees at J0 (87 s to J1).
    @Test func aPlanEndingBesideARouteFlyingAgainstItJoinsQuickly() throws {
        let begin = FlightState(east: 2198, north: 436, altitude: 152, heading: 290 * .pi / 180, speed: 41)
        let r = try Self.flyPlanThenJoin(begin: begin, to: SIMD2(774, 1084))
        Self.report("against River", r)
        #expect(r.reachedAt != nil && r.miss <= 40)
        #expect(r.planNudges == 0 && r.planClearance >= 15)
        let toJ1 = try #require(r.toJ1S, "J1 never reached")
        #expect(toJ1 <= 60, "E to J1 took \(toJ1) s")
        #expect(r.settleS != nil, "never settled on \(r.route)")
        #expect(r.joinNudges == 0, "the join flew with \(r.joinNudges) collision nudges")
        #expect(r.joinClearance >= 15, "the join's minimum clearance was \(r.joinClearance) m")
        #expect(r.outsideS == 0)
    }

    /// A plan that ends beside a street loop's own line (a packaged street-N.json, no longer a route the app flies) joins the
    /// nearest of the routes that remain: Scenic or River, never a street route.
    @Test func aPlanEndingBesideAStreetLoopJoinsTheNearestRemainingRoute() throws {
        let city = try CityPackage.open(directory: PackageTests.chicago)
        let routes = try Self.allRoutes(city)
        #expect(routes.map(\.name) == ["Scenic", "River"])
        let street = try Route.load(PackageTests.chicago.appendingPathComponent("routes/street-1.json"))
        let s = street.samples[street.count / 2]
        let choice = try #require(PlannedFlight.nearestRoute(east: s.east, north: s.north, routes: routes))
        #expect(!routes[choice].name.hasPrefix("Street"))
        #expect(["Scenic", "River"].contains(routes[choice].name))
    }

    /// The nearest remaining route is the nearest of those listed, by synthetic routes: a route listed is chosen by distance alone,
    /// and a route that is not listed (a street loop) cannot be chosen however near it is.
    @Test func nearestRouteChoosesOnlyAmongTheRoutesGiven() {
        func line(_ name: String, east: Double) -> Route {
            Route(openFile: RouteFile(name: name, closed: false, waypoints: [
                Waypoint(east: east, north: 0, alt: 100, speedKt: 80), Waypoint(east: east, north: 1000, alt: 100, speedKt: 80),
            ]))
        }
        let scenic = line("Scenic", east: 0), river = line("River", east: 3000), street = line("Street 1", east: 2900)
        #expect(PlannedFlight.nearestRoute(east: 2850, north: 500, routes: [scenic, river, street]) == 2)
        #expect(PlannedFlight.nearestRoute(east: 2850, north: 500, routes: [scenic, river]) == 1)
        #expect(PlannedFlight.nearestRoute(east: 500, north: 500, routes: [scenic, river]) == 0)
    }

    /// A plan that ends far from every route: the spot inside the map farthest from both routes (Scenic and River). The join must
    /// clear the roofs between there and the route (0 nudges, 15 m) and finish within 180 s.
    @Test func aPlanEndingFarFromEveryRouteJoinsSafely() throws {
        let city = try CityPackage.open(directory: PackageTests.chicago)
        let e = city.manifest.extentM
        let only: Set<String>? = nil
        let routes = try Self.allRoutes(city)
        var best = (distance: 0.0, point: SIMD2<Double>(0, 0))
        for east in stride(from: e.minEast + 300, through: e.maxEast - 300, by: 100) {
            for north in stride(from: e.minNorth + 300, through: e.maxNorth - 300, by: 100) {
                var nearest = Double.infinity
                for r in routes {
                    let m = r.samples[r.nearestIndex(east: east, north: north)]
                    nearest = min(nearest, hypot(m.east - east, m.north - north))
                }
                if nearest > best.distance { best = (nearest, SIMD2(east, north)) }
            }
        }
        print(String(format: "CLICKFLY far: the spot farthest from all %d routes is %.0f m from the nearest, at %.0f %.0f", routes.count, best.distance, best.point.x, best.point.y))
        let begin = FlightState(east: 2301, north: 377, altitude: 166, heading: -49 * .pi / 180, speed: 41)
        let r = try Self.flyPlanThenJoin(begin: begin, to: best.point, joinSeconds: 180, only: only)
        Self.report("far end (\(Int(best.distance)) m from a route)", r)
        #expect(r.reachedAt != nil && r.miss <= 40)
        #expect(r.planNudges == 0, "the plan flew with \(r.planNudges) collision nudges")
        #expect(r.joinedAt != nil && r.joinedAt! <= 180, "no join within 180 s")
        #expect(r.joinNudges == 0, "the join flew with \(r.joinNudges) collision nudges")
        #expect(r.joinClearance >= 15, "the join's minimum clearance was \(r.joinClearance) m")
        #expect(r.outsideS == 0, "the flight was outside the map for \(r.outsideS) s (least distance to the edge \(r.minEdgeM) m)")
    }
}
