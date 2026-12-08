import Foundation
import Testing
import simd
@testable import GullfireKit

/// J1: the way back a plan that is not a loop ends with: the choice of the join (offsets, the elevated test, the nearest route
/// first, the next route when one cannot be built, circling when none can), the height it arrives at, and the join's points
/// staying out of the plan. Synthetic routes and roofs, no city package.
@Suite("Plan way back (J1)")
struct PlanJoinTests {
    static let extent = Manifest.Extent(minEast: -30_000, maxEast: 30_000, minNorth: -30_000, maxNorth: 30_000)

    /// A closed square route (the first edge runs east along `origin.y`), `alt` metres up.
    static func square(_ name: String, origin: SIMD2<Double>, side: Double = 3000, alt: Double = 150) -> Route {
        let o = origin
        let corners = [o, o + SIMD2(side, 0), o + SIMD2(side, side), o + SIMD2(0, side)]
        return Route(file: RouteFile(name: name, closed: true, waypoints: corners.map { Waypoint(east: $0.x, north: $0.y, alt: alt, speedKt: 80) }))
    }

    static let end = SIMD2(1500.0, 1200.0)

    /// The 1000 m open plan east from (1500, 1200) to (2500, 1200) the build tests use, flown at 150 m.
    static let start = FlightState(east: 1500, north: 1200, altitude: 150, heading: .pi / 2, speed: 41)

    static func build(routes: [Route], obstacles: ObstacleSource = NoObstacles(), loop: Bool = false,
                      points: [SIMD2<Double>] = [SIMD2(2500, 1200)], block: @escaping (SIMD2<Double>) -> Bool = { _ in false }) -> PlannedFlight.Built {
        PlannedFlight.build(from: start, points: points, next: 0, loop: loop, obstacles: obstacles, joinRoutes: routes) { r in
            if block(r.to) { return .failure(.tooTall) }
            return PlannedFlight.buildLeg(from: r.from, to: r.to, heading: r.heading, radius: r.radius, obstacles: obstacles, extent: extent, checkStart: r.fromPoint >= 0)
        }
    }

    static func near(_ p: SIMD2<Double>, of route: Route) -> Bool {
        route.samples.contains { hypot($0.east - p.x, $0.north - p.y) < 1 }
    }

    // MARK: Which join

    @Test func theCandidatesAreTheNineOffsetsWithJ0TwoAndAHalfTurnRadiiBeforeJ1() {
        let route = Self.square("A", origin: .zero)
        let candidates = PlannedFlight.joinCandidates(from: Self.end, routes: [route], obstacles: NoObstacles())
        #expect(PlannedFlight.joinOffsets == [150, 300, 450, 600, 900, 1200, 1600, 2000, 2500])
        #expect(PlannedFlight.joinLead == 2.5 * PlannedFlight.turnRadius)
        #expect(candidates.map(\.offset) == PlannedFlight.joinOffsets)
        let n = route.nearestIndex(east: Self.end.x, north: Self.end.y)
        let lead = Int((PlannedFlight.joinLead / route.spacing).rounded())
        let steps = PlannedFlight.joinOffsets.map { Int($0 / route.spacing) }
        #expect(candidates.map(\.j1Sample) == steps.map { route.wrap(n + $0) })
        #expect(candidates.map(\.j0Sample) == steps.map { route.wrap(n + $0 - lead) })
        for c in candidates {
            #expect(c.j1 == SIMD2(route.samples[c.j1Sample].east, route.samples[c.j1Sample].north))
            #expect(c.j0 == SIMD2(route.samples[c.j0Sample].east, route.samples[c.j0Sample].north))
            #expect(c.j1Altitude == route.samples[c.j1Sample].altitude)
        }
    }

    @Test func aCandidateWhoseJ0OrJ1IsNotThirtyMetresAboveTheRoofsIsSkipped() {
        let route = Self.square("A", origin: .zero)
        let n = route.nearestIndex(east: Self.end.x, north: Self.end.y)
        let lead = Int((PlannedFlight.joinLead / route.spacing).rounded())
        func box(at k: Int, height: Float) -> (Double, Double, Double, Double, Float) {
            let s = route.samples[route.wrap(k)]
            return (s.east - 20, s.east + 20, s.north - 20, s.north + 20, height)
        }
        // A roof 130 m up beside J1 of the 150 m candidate (150 - 130 is under 30), another beside J0 of the 450 m one.
        let roofs = PlanBoxField(boxes: [box(at: n + 15, height: 130), box(at: n + 45 - lead, height: 130)])
        let candidates = PlannedFlight.joinCandidates(from: Self.end, routes: [route], obstacles: roofs)
        #expect(candidates.map(\.offset) == [300, 600, 900, 1200, 1600, 2000, 2500])
        // A roof 100 m up leaves 50 m: elevated, so the candidate stays.
        let low = PlanBoxField(boxes: [box(at: n + 15, height: 100)])
        #expect(PlannedFlight.joinCandidates(from: Self.end, routes: [route], obstacles: low).map(\.offset) == PlannedFlight.joinOffsets)
    }

    @Test func theNearestRouteComesFirstThenTheNext() {
        let a = Self.square("A", origin: .zero), b = Self.square("B", origin: SIMD2(0, -4000))
        // A is much nearer (1200 m from its first edge) than B (2200 m from its top edge).
        let first = PlannedFlight.joinCandidates(from: Self.end, routes: [a, b], obstacles: NoObstacles())
        #expect(first.map(\.routeIndex) == Array(repeating: 0, count: 9) + Array(repeating: 1, count: 9))
        // The same routes the other way round in the array: the nearest is still first.
        let swapped = PlannedFlight.joinCandidates(from: Self.end, routes: [b, a], obstacles: NoObstacles())
        #expect(swapped.map(\.routeIndex) == Array(repeating: 1, count: 9) + Array(repeating: 0, count: 9))
        // No routes, no candidates.
        #expect(PlannedFlight.joinCandidates(from: Self.end, routes: [], obstacles: NoObstacles()).isEmpty)
    }

    @Test func aRouteThatCannotBeBuiltGivesWayToTheNextThenToCircling() {
        let a = Self.square("A", origin: .zero), b = Self.square("B", origin: SIMD2(0, -4000))
        // Everything goes to A.
        let toA = Self.build(routes: [a, b])
        #expect(toA.join?.routeIndex == 0)
        #expect(toA.circling == nil && toA.stop == nil)
        // Every leg to a point of A fails: the join is on B.
        let toB = Self.build(routes: [a, b], block: { Self.near($0, of: a) })
        #expect(toB.join?.routeIndex == 1)
        // Every leg to a point of either route fails: the plan ends circling, on the first radius that builds (300 m).
        let circling = Self.build(routes: [a, b], block: { Self.near($0, of: a) || Self.near($0, of: b) })
        #expect(circling.join == nil)
        let circle = circling.circling
        #expect(circle?.radius == 300)
        #expect(circle?.route.closed == true)
        // The circle is entered tangentially: the entry arrives within 15 degrees of the loop's own heading at its first point.
        #expect(circle.map { PlannedFlight.headingGap($0.entryHeading, $0.loopHeading) <= PlannedFlight.circleEntryTolerance * .pi / 180 } == true)
        #expect(circling.stop == nil)
        // No routes at all: circling too.
        #expect(Self.build(routes: []).circling != nil)
        // The 300 m ring's sides are 424 m: with every such leg failing, the loop is on 250 m (sides of 354 m).
        let wide = Manifest.Extent(minEast: -30_000, maxEast: 30_000, minNorth: -30_000, maxNorth: 30_000)
        let tighter = Self.buildAt(Self.start, points: [SIMD2(2500, 1200)], routes: [], extent: wide, passExtent: true,
                                   block: { from, to in abs(hypot(to.x - from.x, to.y - from.y) - 300 * 2.0.squareRoot()) < 3 })
        #expect(tighter.circling?.radius == 250)
        // Not even a circle: the plan stops at its end (leg -3), flying only what it has.
        let nothing = Self.build(routes: [a, b], block: { hypot($0.x - 2500, $0.y - 1200) > 1 })
        #expect(nothing.join == nil && nothing.circling == nil)
        #expect(nothing.stop?.leg == -3 && nothing.noWayBack)
        #expect(nothing.route != nil)
    }

    // MARK: The height it arrives at

    @Test func theLegArrivesAtTheRoutesOwnAltitudeAtJ1() throws {
        for alt in [60.0, 150.0, 200.0] {
            let route = Self.square("A", origin: .zero, alt: alt)
            let built = Self.build(routes: [route])
            let join = try #require(built.join)
            let flown = try #require(built.route)
            // The last 600 m (the J0 to J1 leg) never fly below the route's height at J1.
            let leg = flown.samples.suffix(60)
            #expect(leg.allSatisfy { $0.altitude >= route.samples[join.j1Sample].altitude - 0.01 })
            #expect(flown.samples.last!.altitude >= route.samples[join.j1Sample].altitude - 0.01)
            // And the route ends where J1 is.
            #expect(hypot(flown.samples.last!.east - join.j1.x, flown.samples.last!.north - join.j1.y) < 1)
        }
    }

    @Test func aRoofHigherThanTheRouteStillRaisesTheLegNeverLowered() throws {
        let route = Self.square("A", origin: .zero, alt: 150)
        // The join the plan takes with no roofs about, and a 130 m block beside the middle of its J0 to J1 leg: the leg needs 160 m
        // there, above the route's 150 m, and keeps it. The block is far from both join points, so both stay elevated.
        let clearBuilt = Self.build(routes: [route])
        let clear = try #require(clearBuilt.join)
        let midSample = clearBuilt.route!.samples[clearBuilt.route!.count - 1 - 30]   // 300 m before J1, in the middle of the J0 to J1 leg
        let mid = SIMD2(midSample.east, midSample.north)
        let roofs = PlanBoxField(boxes: [(mid.x - 20, mid.x + 20, mid.y - 20, mid.y + 20, 130)])
        let built = Self.build(routes: [route], obstacles: roofs)
        let join = try #require(built.join)
        #expect(join.j1Sample == clear.j1Sample)
        let flown = try #require(built.route)
        let nearMid = flown.samples.filter { hypot($0.east - mid.x, $0.north - mid.y) < 30 }.map(\.altitude)
        #expect(!nearMid.isEmpty && nearMid.max()! >= 159.9, "the leg beside the roof: \(nearMid.max() ?? 0) m")
        #expect(flown.samples.last!.altitude >= 149.99)
    }

    /// The leg is raised only at its own samples; the early climb still lifts the samples before J0 to follow it at the climb gradient.
    @Test func theEarlyClimbStillRaisesTheSamplesBeforeJ0() throws {
        let route = Self.square("A", origin: .zero, alt: 200)
        let built = Self.build(routes: [route])
        _ = try #require(built.join)
        let flown = try #require(built.route)
        let gradient = ProfileSmoother.Settings().gradient
        let last = flown.count - 1
        let lead = Int((PlannedFlight.joinLead / flown.spacing).rounded())
        // 100 m to 600 m before J0: at least the route's height less the gradient over the distance past J0.
        for before in stride(from: 10, through: 60, by: 10) {
            let alt = flown.samples[last - lead - before].altitude
            #expect(alt >= 200 - gradient * Double(before) * flown.spacing - 0.01, "sample \(before) before J0: \(alt) m")
        }
    }

    /// J1 on a closed route where the offset wraps past the end: the sample is the wrapped one, and the route is flown on from it.
    @Test func j1OnAClosedRouteWrapsPastTheEnd() throws {
        let route = Self.square("A", origin: .zero)
        let near = route.samples[route.count - 5]   // 50 m before the end of the route
        let e = SIMD2(near.east - 300, near.north)
        let n = route.nearestIndex(east: e.x, north: e.y)
        #expect(n > route.count - 40, "nearest sample \(n) of \(route.count)")
        // Several of the candidates wrap past the end of the route.
        let all = PlannedFlight.joinCandidates(from: e, routes: [route], obstacles: NoObstacles())
        #expect(all.contains { $0.j1Sample < n })
        let start = FlightState(east: e.x - 1000, north: e.y, altitude: 150, heading: .pi / 2, speed: 41)
        let built = Self.buildAt(start, points: [e], routes: [route], extent: Self.extent, passExtent: true)
        let join = try #require(built.join)
        let steps = Int(join.offset / route.spacing)
        #expect(join.j1Sample == route.wrap(n + steps))
        #expect(join.j1Sample < n || n + steps < route.count)   // wrapped, when the offset reaches past the end
        #expect(hypot(join.j1.x - route.samples[join.j1Sample].east, join.j1.y - route.samples[join.j1Sample].north) < 1e-9)
    }

    /// The shortest candidate's built leg arrives across the route at J1 (as a corner in the route can make it): it is rejected and
    /// the next shortest is taken.
    @Test func aJoinThatArrivesAcrossTheRouteIsRejected() throws {
        let route = Self.square("A", origin: .zero)
        let e = SIMD2(2500.0, 1200)
        let clear = try #require(Self.build(routes: [route]).join)
        let built = PlannedFlight.build(from: Self.start, points: [e], next: 0, loop: false, obstacles: NoObstacles(), joinRoutes: [route]) { r in
            if hypot(r.to.x - clear.j1.x, r.to.y - clear.j1.y) < 1, r.fromPoint >= 0 {
                // A leg whose last stretch runs at right angles to the route at J1.
                let heading = atan2(route.samples[clear.j1Sample].tangentEast, route.samples[clear.j1Sample].tangentNorth)
                let across = SIMD2(cos(heading), -sin(heading))
                let mid = r.to - across * 40
                return .success(PlannedFlight.Leg(from: r.from, to: r.to, positions: [r.from, mid, r.to], need: [60, 60, 60]))
            }
            return PlannedFlight.buildLeg(from: r.from, to: r.to, heading: r.heading, radius: r.radius, obstacles: NoObstacles(), extent: Self.extent, checkStart: r.fromPoint >= 0)
        }
        let join = try #require(built.join)
        #expect(join.j1Sample != clear.j1Sample)
    }

    /// The shortest way back is taken, not the first that builds: of two candidates that both build, the one with the shorter path.
    @Test func ofTheJoinsThatBuildTheShortestIsTaken() throws {
        let route = Self.square("A", origin: .zero)
        let e = SIMD2(2500.0, 1200)
        var lengths: [Double: Double] = [:]   // path of the J1 leg ending at each candidate's J1 (by easting x 10)
        var chosenLength = 0.0
        let built = PlannedFlight.build(from: Self.start, points: [e], next: 0, loop: false, obstacles: NoObstacles(), joinRoutes: [route]) { r in
            PlannedFlight.buildLeg(from: r.from, to: r.to, heading: r.heading, radius: r.radius, obstacles: NoObstacles(), extent: Self.extent, checkStart: r.fromPoint >= 0)
        }
        let join = try #require(built.join)
        // The same plan's way back at every offset (the others blocked): none is shorter than the one chosen.
        for c in PlannedFlight.joinCandidates(from: e, routes: [route], obstacles: NoObstacles()) {
            let only = PlannedFlight.build(from: Self.start, points: [e], next: 0, loop: false, obstacles: NoObstacles(), joinRoutes: [route]) { r in
                if r.fromPoint >= 0, Self.near(r.to, of: route), hypot(r.to.x - c.j1.x, r.to.y - c.j1.y) > 1, hypot(r.to.x - c.j0.x, r.to.y - c.j0.y) > 1 { return .failure(.offMap) }
                return PlannedFlight.buildLeg(from: r.from, to: r.to, heading: r.heading, radius: r.radius, obstacles: NoObstacles(), extent: Self.extent, checkStart: r.fromPoint >= 0)
            }
            if let j = only.join, j.j1Sample == c.j1Sample, let route = only.route {
                lengths[c.offset] = Double(route.count)
                if j.j1Sample == join.j1Sample { chosenLength = Double(route.count) }
            }
        }
        #expect(chosenLength > 0 && lengths.values.allSatisfy { $0 >= chosenLength }, "chosen \(chosenLength) samples; all \(lengths)")
    }

    /// A leg that has to take the far-side arc (the near one leaves the map) ends on a different heading from the near-side arc's; the
    /// leg after it is built from the heading the first really ended with, so its arc is tangent to it.
    @Test func aLegAfterAFarSideArcStartsTangentToWhereItEnded() throws {
        let extent = Manifest.Extent(minEast: -3000, maxEast: 3000, minNorth: -3000, maxNorth: 3000)
        let e = SIMD2(0.0, 2600), q = SIMD2(-800.0, 2900), r2 = SIMD2(-800.0, 1500)
        let build: (PlannedFlight.LegRequest) -> Result<PlannedFlight.Leg, PlannedFlight.PlanFailure> = { r in
            PlannedFlight.buildLeg(from: r.from, to: r.to, heading: r.heading, radius: r.radius, obstacles: NoObstacles(), extent: extent, checkStart: true)
        }
        let legs = try #require(PlannedFlight.chain(from: e, index: -1, heading: .pi / 2, to: [q, r2], firstIndex: 5, legFor: build))
        #expect(legs.count == 2)
        let flown = PlannedFlight.finalHeading(legs[0])
        let nearSide = PlannedFlight.turnPath(from: e, heading: .pi / 2, to: q).endHeading
        #expect(PlannedFlight.headingGap(flown, nearSide) > 30 * .pi / 180, "the premise: the far-side arc ends on another heading")
        // The second leg's first step runs along the heading the first ended with (an arc starts tangent; one step turns about 1 degree).
        let p = legs[1].positions
        let step = atan2(p[1].x - p[0].x, p[1].y - p[0].y)
        #expect(PlannedFlight.headingGap(step, flown) < 5 * .pi / 180, "step \(step * 180 / .pi) deg against \(flown * 180 / .pi) deg")
    }

    /// Via W with a tight first turn: the one request that is not on 250 m is the first of the chain (E to W); the turn at W is 250 m.
    @Test func onlyTheFirstTurnOfTheChainIsTight() throws {
        let extent = Manifest.Extent(minEast: -6000, maxEast: 6000, minNorth: -6000, maxNorth: 6000)
        let route = Self.square("A", origin: SIMD2(-4000, 1500), side: 8000, alt: 150)
        let start = FlightState(east: 1000, north: 0, altitude: 150, heading: .pi / 2, speed: 41)
        let e = SIMD2(2000.0, 0), w = SIMD2(1500.0, 0)
        var seen: [PlannedFlight.LegRequest] = []
        let built = PlannedFlight.build(from: start, points: [e], next: 0, loop: false, obstacles: NoObstacles(), joinRoutes: [route], extent: extent) { r in
            seen.append(r)
            let fromE = hypot(r.from.x - e.x, r.from.y - e.y) < 1
            if fromE, Self.near(r.to, of: route) { return .failure(.offMap) }                                   // direct fails
            if fromE, r.radius == PlannedFlight.turnRadius, hypot(r.to.x - w.x, r.to.y - w.y) < 1 { return .failure(.offMap) }   // 250 m at E fails
            return PlannedFlight.buildLeg(from: r.from, to: r.to, heading: r.heading, radius: r.radius, obstacles: NoObstacles(), extent: extent, checkStart: r.fromPoint >= 0)
        }
        let join = try #require(built.join)
        #expect(join.via != nil && join.radius == PlannedFlight.tightRadii()[0])
        let tight = seen.filter { $0.radius != PlannedFlight.turnRadius }
        #expect(!tight.isEmpty)
        #expect(tight.allSatisfy { hypot($0.from.x - e.x, $0.from.y - e.y) < 1 })       // only a turn at E is ever tight
        let fromW = seen.filter { hypot($0.from.x - w.x, $0.from.y - w.y) < 1 }
        #expect(!fromW.isEmpty && fromW.allSatisfy { $0.radius == PlannedFlight.turnRadius })
    }

    // MARK: Not part of the plan

    @Test func theJoinPointsAreNotPlanPoints() throws {
        let route = Self.square("A", origin: .zero)
        let points = [SIMD2(2000.0, 1200.0), SIMD2(2500.0, 1500.0)]
        let built = Self.build(routes: [route], points: points)
        let join = try #require(built.join)
        // Only the plan's own points are numbered, reached and flown to.
        #expect(built.reached.count == 2)
        #expect(built.leadSteps.map(\.point) == [0, 1])
        #expect(built.legStatuses.map(\.to).max() == 1)
        // The join begins where the plan's last point is reached, and the route runs on past it to J1.
        #expect(join.beginSample == built.reached[1])
        #expect(join.end == points[1])
        #expect(built.route!.count - 1 > join.beginSample)
        // The plan itself is as it was clicked: its points are the same with or without the join.
        let without = Self.build(routes: [], points: points)
        #expect(without.reached == built.reached)
        #expect(without.leadSteps.map(\.sample) == built.leadSteps.map(\.sample))
        var plan = FlightPlan(points: points)
        #expect(plan.points.count == 2)
        plan.setNext(2)
        #expect(plan.isComplete)
    }

    @Test func aLoopHasNoWayBack() {
        let route = Self.square("A", origin: .zero)
        let built = Self.build(routes: [route], loop: true, points: [SIMD2(2000, 1200), SIMD2(2500, 1800), SIMD2(1800, 1900)])
        #expect(built.loop != nil)
        #expect(built.join == nil && built.circling == nil)
        #expect(built.stop == nil)
    }

    // MARK: Near the edge of the map

    /// A plan from `start` through `points`, built with the map's `extent` given to the build (or not) and to every leg.
    static func buildAt(_ start: FlightState, points: [SIMD2<Double>], routes: [Route], obstacles: ObstacleSource = NoObstacles(),
                        extent: Manifest.Extent, passExtent: Bool, block: @escaping (SIMD2<Double>, SIMD2<Double>) -> Bool = { _, _ in false }) -> PlannedFlight.Built {
        PlannedFlight.build(from: start, points: points, next: 0, loop: false, obstacles: obstacles, joinRoutes: routes,
                            extent: passExtent ? extent : nil) { r in
            if block(r.from, r.to) { return .failure(.offMap) }
            return PlannedFlight.buildLeg(from: r.from, to: r.to, heading: r.heading, radius: r.radius, obstacles: obstacles, extent: extent, checkStart: r.fromPoint >= 0)
        }
    }

    @Test func theInwardPointIs500MetresTowardTheMiddleKeptOffTheEdge() {
        let e = Manifest.Extent(minEast: -3000, maxEast: 3000, minNorth: -3000, maxNorth: 3000)
        let w = PlannedFlight.inwardPoint(from: SIMD2(2000, 0), extent: e)
        #expect(w != nil && hypot(w!.x - 1500, w!.y) < 1e-6)
        // From near a corner, 500 m along the diagonal.
        let c = PlannedFlight.inwardPoint(from: SIMD2(2900, 2900), extent: e)!
        #expect(abs(c.x - (2900 - 500 / 2.0.squareRoot())) < 1e-6 && abs(c.y - c.x) < 1e-6)
        // An extent narrower than twice the inset has no inward point.
        #expect(PlannedFlight.inwardPoint(from: SIMD2(-2900, 0), extent: Manifest.Extent(minEast: -3000, maxEast: -2500, minNorth: -3000, maxNorth: 3000)) == nil)
    }

    @Test func theCirclesCentreIsEMovedInwardJustEnoughToHoldItAnd300mMore() {
        let e = Manifest.Extent(minEast: -3000, maxEast: 3000, minNorth: -3000, maxNorth: 3000)
        // Well inside: E itself.
        #expect(PlannedFlight.circleCentre(near: SIMD2(100, 200), radius: 300, extent: e) == SIMD2(100, 200))
        // Near the corner: clamped to 3000 - 300 - 300 = 2400, the nearest centre to E.
        #expect(PlannedFlight.circleCentre(near: SIMD2(2900, 2300), radius: 300, extent: e) == SIMD2(2400, 2300))
        #expect(PlannedFlight.circleCentre(near: SIMD2(-2900, 2900), radius: 400, extent: e) == SIMD2(-2300, 2300))
        // Too small to hold it: none. No extent: E.
        #expect(PlannedFlight.circleCentre(near: .zero, radius: 300, extent: Manifest.Extent(minEast: -500, maxEast: 500, minNorth: -500, maxNorth: 500)) == nil)
        #expect(PlannedFlight.circleCentre(near: SIMD2(5, 6), radius: 300, extent: nil) == SIMD2(5, 6))
    }

    /// Every leg from E straight to the route fails (as a wall, or the edge of the map, would make it); the legs through the inward
    /// waypoint W (500 m toward the middle) are fine. The join is then built through W, with the same candidates and order.
    @Test func whenNoJoinBuildsFromETheInwardWaypointGetsAroundIt() throws {
        let extent = Manifest.Extent(minEast: -6000, maxEast: 6000, minNorth: -6000, maxNorth: 6000)
        let route = Self.square("A", origin: SIMD2(-4000, 1500), side: 8000, alt: 150)
        let start = FlightState(east: 1000, north: 0, altitude: 150, heading: .pi / 2, speed: 41)
        let points = [SIMD2(2000.0, 0)]
        let fromE: (SIMD2<Double>, SIMD2<Double>) -> Bool = { from, to in hypot(from.x - 2000, from.y) < 1 && Self.near(to, of: route) }
        // Without the extent there is no retry: no join (the plan ends circling instead).
        let direct = Self.buildAt(start, points: points, routes: [route], extent: extent, passExtent: false, block: fromE)
        #expect(direct.join == nil && direct.circling != nil)
        // With it: the first candidate, through W, which is not a plan point.
        let built = Self.buildAt(start, points: points, routes: [route], extent: extent, passExtent: true, block: fromE)
        let join = try #require(built.join)
        let w = try #require(join.via)
        #expect(hypot(w.x - 1500, w.y - 0) < 1e-6)
        #expect(built.circling == nil && built.stop == nil)
        #expect(built.reached.count == 1)
        #expect(built.leadSteps.map(\.point) == [0])
        // A join that builds direct takes no waypoint.
        #expect(Self.buildAt(start, points: points, routes: [route], extent: extent, passExtent: true).join?.via == nil)
    }

    /// No route to join, E 500 m from the north edge flying north: the ring placed to be entered tangentially would reach past the map's
    /// inset, so it is moved inward along the line of flight (E stays on its side) and entered along it.
    @Test func whenNoJoinBuildsAtAllTheCircleMovesInsideTheMap() throws {
        let extent = Manifest.Extent(minEast: -3000, maxEast: 3000, minNorth: -3000, maxNorth: 3000)
        let start = FlightState(east: 0, north: 1500, altitude: 150, heading: 0, speed: 41)
        let built = Self.buildAt(start, points: [SIMD2(0, 2500)], routes: [], extent: extent, passExtent: true)
        let circling = try #require(built.circling)
        #expect(built.stop == nil && built.join == nil && !built.noWayBack)
        // The first radius whose legs build (300, 250, 400); the circle and 300 m more lie inside the map, and it is entered tangentially.
        #expect(PlannedFlight.circleRadii.contains(circling.radius))
        #expect(abs(circling.centre.x) <= 3000 - circling.radius - 300 + 1e-6 && abs(circling.centre.y) <= 3000 - circling.radius - 300 + 1e-6)
        #expect(circling.centre.y < 2500)   // moved back from E
        #expect(PlannedFlight.headingGap(circling.entryHeading, circling.loopHeading) <= PlannedFlight.circleEntryTolerance * .pi / 180)
        // The entry's last samples, as flown, are that heading too.
        let tail = built.route!.samples.suffix(2)
        let flown = atan2(tail.last!.east - tail.first!.east, tail.last!.north - tail.first!.north)
        #expect(PlannedFlight.headingGap(flown, circling.loopHeading) <= PlannedFlight.circleEntryTolerance * .pi / 180)
        #expect(circling.route.samples.allSatisfy { abs($0.east) < 3000 && abs($0.north) < 3000 })
        #expect(circling.route.closed)
    }

    @Test func theTighterRadiiAreTwoHundredThenTheBankLimitTurn() {
        // 80 kt (41.2 m/s) at the 45 degree roll limit: v^2 / g = 173 m, up to a multiple of 5 m.
        #expect(PlannedFlight.tightRadii() == [200, 175])
    }

    /// E is 300 m from the west edge and 340 m from the north, flying north-west into the corner: no arc of 250 m at E stays on the map,
    /// nor does one of 200 m (it would reach 341 m north), but the bank-limit turn does. The turns after the first stay 250 m.
    @Test func anEndAtACornerTakesTheTighterFirstTurn() throws {
        let extent = Manifest.Extent(minEast: -3000, maxEast: 3000, minNorth: -3000, maxNorth: 3000)
        let e = SIMD2(-2700.0, 2660.0)
        let start = FlightState(east: e.x + 700, north: e.y - 700, altitude: 150, heading: -.pi / 4, speed: 41)
        let route = Self.square("A", origin: SIMD2(-2000, -2000), side: 4000, alt: 150)
        let built = Self.buildAt(start, points: [e], routes: [route], extent: extent, passExtent: true)
        let join = try #require(built.join, "no way back from the corner: stop \(String(describing: built.stop))")
        #expect(join.radius == 175)
        #expect(built.circling == nil && built.stop == nil)
        // The whole flown route stays on the map.
        #expect(built.route!.samples.allSatisfy { $0.east > extent.minEast && $0.east < extent.maxEast && $0.north > extent.minNorth && $0.north < extent.maxNorth })
        // Where the first turn could be 250 m (an end well inside the map) it is.
        let inside = Self.buildAt(FlightState(east: -300, north: 1200, altitude: 150, heading: .pi / 2, speed: 41), points: [SIMD2(0, 1200)],
                                  routes: [route], extent: extent, passExtent: true)
        #expect(inside.join?.radius == PlannedFlight.turnRadius)
    }
}
