import Foundation
import Testing
import simd
@testable import GullfireKit

/// F1a (D-0088): a chosen start. The spot is checked against the map, the altitude rule and the edge; the start state flies as
/// the aircraft does; and the first leg of each kind of flight is the planner's own, raised to the start of its route.
/// Synthetic extents, roofs and routes, no city package.
@Suite("Flight start (F1a)")
struct FlightStartTests {
    static let extent = Manifest.Extent(minEast: -5000, maxEast: 5000, minNorth: -5000, maxNorth: 5000)
    static let wide = Manifest.Extent(minEast: -20_000, maxEast: 20_000, minNorth: -20_000, maxNorth: 20_000)

    static func check(_ east: Double, _ north: Double, heading: Double = 0, obstacles: ObstacleSource = NoObstacles(),
                      extent: Manifest.Extent = Self.extent, tuning: FlightTuning = FlightTuning()) -> Result<FlightStart, FlightStart.Refusal> {
        FlightStart.check(east: east, north: north, heading: heading, obstacles: obstacles, extent: extent, tuning: tuning)
    }

    static func refusal(_ r: Result<FlightStart, FlightStart.Refusal>) -> FlightStart.Refusal? {
        if case .failure(let e) = r { return e }
        return nil
    }

    /// The state after one second of neutral flying (throttle at its default), on a flat, empty world.
    static func oneSecond(from s: FlightStart) -> FlightState {
        var sim = Simulation(start: s.state)
        sim.advance(by: 1, control: ControlInput(), obstacles: NoObstacles(), extent: extent)
        return sim.current
    }

    // MARK: The spot

    @Test func aCentreSpotIsAcceptedKeepsItsPlaceAndStartsAtTheFloor() throws {
        let tuning = FlightTuning()
        let s = try Self.check(0, 0, heading: 0).get()
        #expect(s.east == 0 && s.north == 0)
        #expect(s.altitude == max(tuning.floor, tuning.clearance))
    }

    @Test func aSpotOffTheMapIsRefusedOnEachEdgeAndForNaN() {
        #expect(Self.refusal(Self.check(-5001, 0)) == .offMap)
        #expect(Self.refusal(Self.check(5001, 0)) == .offMap)
        #expect(Self.refusal(Self.check(0, -5001)) == .offMap)
        #expect(Self.refusal(Self.check(0, 5001)) == .offMap)
        #expect(Self.refusal(Self.check(.nan, 0)) == .offMap)
        #expect(Self.refusal(Self.check(0, 0, heading: .nan)) == .offMap)
    }

    @Test func aSpotWithinTheBoundaryMarginOfAnEdgeIsRefusedAndExactlyTheMarginIsAccepted() {
        #expect(Self.refusal(Self.check(-4601, 0)) == .nearEdge)   // 399 m from the west edge
        #expect(Self.refusal(Self.check(0, 4601)) == .nearEdge)    // 399 m from the north edge
        #expect(Self.refusal(Self.check(-4600, 0)) == nil)         // 400 m: accepted
        #expect(Self.refusal(Self.check(0, 4600)) == nil)
    }

    @Test func aSpotUnderRoofsAboveTheCeilingIsRefusedAndExactlyAtTheCeilingIsAccepted() throws {
        var tuning = FlightTuning()
        tuning.ceiling = 300
        let tall = PlanBoxField(boxes: [(-10, 10, -10, 10, 290)])      // 290 + 15 clearance is above 300
        #expect(Self.refusal(Self.check(0, 0, obstacles: tall, tuning: tuning)) == .tooTall)

        let atCeiling = PlanBoxField(boxes: [(-10, 10, -10, 10, 285)])  // 285 + 15 is exactly 300
        let s = try Self.check(0, 0, obstacles: atCeiling, tuning: tuning).get()
        #expect(s.altitude == 300)
    }

    @Test func eachRefusalSaysItsWordsForTheScreen() {
        #expect(FlightStart.Refusal.offMap.reason == "OFF THE MAP")
        #expect(FlightStart.Refusal.nearEdge.reason == "TOO NEAR THE EDGE")
        #expect(FlightStart.Refusal.tooTall.reason == "ROOFS ABOVE THE CEILING")
    }

    @Test func offTheMapIsReportedBeforeTheEdgeAndTheRoof() {
        let tall = PlanBoxField(boxes: [(-5200, -5000, -100, 100, 500)])
        #expect(Self.refusal(Self.check(-5100, 0, obstacles: tall)) == .offMap)
        // Near the edge and over a roof that is too tall: the edge is reported first.
        let tallNearEdge = PlanBoxField(boxes: [(-4700, -4600, -100, 100, 2000)])
        #expect(Self.refusal(Self.check(-4650, 0, obstacles: tallNearEdge)) == .nearEdge)
    }

    // MARK: Heading and the start state

    @Test func aHeadingIsNormalisedToZeroToTwoPi() throws {
        let west = try Self.check(0, 0, heading: -.pi / 2).get()
        #expect(abs(west.heading - 3 * .pi / 2) < 1e-12)
        let east = try Self.check(0, 0, heading: 5 * .pi / 2).get()
        #expect(abs(east.heading - .pi / 2) < 1e-12)
    }

    @Test func theStartStateIsTheSpotAtTheStartAltitudeAndHeadingAt85Knots() throws {
        let s = try Self.check(1200, -800, heading: .pi / 4, obstacles: PlanBoxField(boxes: [(0, 10, 0, 10, 60)])).get()
        let state = s.state
        #expect(state.east == 1200 && state.north == -800)
        #expect(state.altitude == s.altitude)
        #expect(abs(state.heading - .pi / 4) < 1e-12)
        #expect(state.pitch == 0 && state.bank == 0)
        #expect(abs(state.speed - 85 * FlightTuning.knotsToMetresPerSecond) < 1e-9)
        #expect(state.speed == FlightTuning.knotsToMetresPerSecond * FlightStart.speedKnots)
    }

    @Test func headingZeroFliesNorthAndHalfPiFliesEast() throws {
        let north = Self.oneSecond(from: try Self.check(0, 0, heading: 0).get())
        #expect(north.north > 41 && north.north < 46)     // about 43.7 m at 85 knots
        #expect(abs(north.east) < 0.5)

        let east = Self.oneSecond(from: try Self.check(0, 0, heading: .pi / 2).get())
        #expect(east.east > 41 && east.east < 46)
        #expect(abs(east.north) < 0.5)
    }

    // MARK: The altitude rule

    @Test func aRoofInsideTheTurnRadiusSetsTheAltitudeAndOneOutsideDoesNot() {
        let tuning = FlightTuning()
        let near = PlanBoxField(boxes: [(200, 210, -10, 10, 100)])     // 200 m away: inside 250 m
        #expect(FlightStart.altitude(at: .zero, obstacles: near, tuning: tuning) == 115)
        let far = PlanBoxField(boxes: [(300, 310, -10, 10, 100)])      // 300 m away: outside 250 m
        #expect(FlightStart.altitude(at: .zero, obstacles: far, tuning: tuning) == 15)
    }

    @Test func theFloorIsTheLowestAltitude() {
        var tuning = FlightTuning()
        tuning.floor = 50
        #expect(FlightStart.altitude(at: .zero, obstacles: NoObstacles(), tuning: tuning) == 50)
    }

    // MARK: First legs

    /// A closed 3 km square route from the origin, for the way back to join.
    static let square = PlanJoinTests.square("A", origin: .zero)

    @Test func aPlanFromTheStartHasARouteAndJoinsWhenNoRoofIsInTheWay() throws {
        let s = try Self.check(1500, 1200, heading: .pi / 2, extent: Self.wide).get()
        let points = [SIMD2(2500.0, 1200.0), SIMD2(2500.0, 2200.0)]
        let leg = s.plan(points: points, loop: false, obstacles: NoObstacles(), joinRoutes: [Self.square], extent: Self.wide,
                         legFor: FlightStart.directLegs(obstacles: NoObstacles(), extent: Self.wide))
        #expect(leg.built.route != nil)
        #expect(leg.built.stop == nil)
        #expect(leg.built.reached.allSatisfy { $0 != nil })
        #expect(leg.built.join != nil)

        let direct = PlannedFlight.build(from: leg.state, points: points, next: 0, loop: false, obstacles: NoObstacles(),
                                         joinRoutes: [Self.square], extent: Self.wide,
                                         legFor: FlightStart.directLegs(obstacles: NoObstacles(), extent: Self.wide))
        #expect(leg.built.route?.count == direct.route?.count)
        #expect(leg.built.join == direct.join)
    }

    /// The bearing (radians, 0 north) from sample `a` to sample `b` of `route`.
    static func bearing(_ route: Route, _ a: Int, _ b: Int) -> Double {
        atan2(route.samples[b].east - route.samples[a].east, route.samples[b].north - route.samples[a].north)
    }

    static func gap(_ a: Double, _ b: Double) -> Double { abs(atan2(sin(a - b), cos(a - b))) }

    @Test func aPlanWhoseFirstPointIsBehindTheStartLeavesAlongTheHeadingAndHasNoKinkAtPointOne() throws {
        // Heading north, point 1 1.5 km south: a straight lead-in would start the aircraft flying away from its line.
        let s = try Self.check(0, 0, heading: 0, extent: Self.wide).get()
        let points = [SIMD2(0.0, -1500.0), SIMD2(1500.0, -1500.0)]
        var asked: [PlannedFlight.LegRequest] = []
        let direct = FlightStart.directLegs(obstacles: NoObstacles(), extent: Self.wide)
        let leg = s.plan(points: points, loop: false, obstacles: NoObstacles(), joinRoutes: [], extent: Self.wide) { r in
            asked.append(r)
            return direct(r)
        }
        let route = try #require(leg.built.route)
        // It leaves along the heading (north) and turns round on the arc.
        #expect(Self.gap(Self.bearing(route, 0, 3), 0) < 10 * .pi / 180)
        let leadIn = try #require(asked.last { $0.fromPoint == -1 && $0.toPoint == 0 })
        #expect(leadIn.heading == PlannedFlight.roundedHeading(0))
        // Point 1 is reached, and the path's direction just before and just after it agree (no kink).
        let at = try #require(leg.built.reached[0])
        #expect(Self.gap(Self.bearing(route, at - 3, at), Self.bearing(route, at, at + 3)) < 5 * .pi / 180)
        // The leg from point 1 is asked for with the heading the lead-in really ended with.
        let lead = try direct(leadIn).get()
        let next = try #require(asked.last { $0.fromPoint == 0 && $0.toPoint == 1 })
        #expect(next.heading == PlannedFlight.roundedHeading(PlannedFlight.finalHeading(lead)))
    }

    @Test func aLoopPlanFromTheStartIsFlownAsALoop() throws {
        let s = try Self.check(1500, 1200, heading: .pi / 2, extent: Self.wide).get()
        let points = [SIMD2(2500.0, 1200.0), SIMD2(2500.0, 2200.0), SIMD2(1500.0, 2200.0)]
        let leg = s.plan(points: points, loop: true, obstacles: NoObstacles(), joinRoutes: [], extent: Self.wide,
                         legFor: FlightStart.directLegs(obstacles: NoObstacles(), extent: Self.wide))
        #expect(leg.built.loop != nil)
    }

    @Test func aTowerOnThePlanRaisesTheStartToTheRoutesFirstSample() throws {
        let tower = PlanBoxField(boxes: [(-20, 20, 280, 320, 400)])   // 40 m square, 280 m to 320 m ahead, on the line to point 1
        let s = try Self.check(0, 0, heading: 0, obstacles: tower, extent: Self.wide).get()
        let leg = s.plan(points: [SIMD2(0, 1000)], loop: false, obstacles: tower, joinRoutes: [], extent: Self.wide,
                         legFor: FlightStart.directLegs(obstacles: tower, extent: Self.wide))
        let first = try #require(leg.built.route?.samples.first)
        #expect(leg.state.altitude > s.altitude)
        #expect(abs(leg.state.altitude - first.altitude) < 0.01)
    }

    @Test func aTowerOnTheWayBackRaisesTheStartToTheRoutesFirstSample() throws {
        let s = try Self.check(1500, 1200, heading: .pi / 2, extent: Self.wide).get()
        let plain = s.toRoute([Self.square], obstacles: NoObstacles(), extent: Self.wide,
                              legFor: FlightStart.directLegs(obstacles: NoObstacles(), extent: Self.wide))
        let route = try #require(plain.built.route)
        // A 40 m tower on a sample of the way back more than 300 m from the spot.
        let far = try #require(route.samples.first { hypot($0.east - 1500, $0.north - 1200) > 300 })
        let tower = PlanBoxField(boxes: [(far.east - 20, far.east + 20, far.north - 20, far.north + 20, 400)])
        let leg = s.toRoute([Self.square], obstacles: tower, extent: Self.wide,
                            legFor: FlightStart.directLegs(obstacles: tower, extent: Self.wide))
        let first = try #require(leg.built.route?.samples.first)
        #expect(leg.state.altitude > s.altitude)
        #expect(abs(leg.state.altitude - first.altitude) < 0.01)
    }

    @Test func withNoTowerTheStartIsRaisedOnlyToTheRoutesFirstSample() throws {
        let s = try Self.check(0, 0, heading: 0, extent: Self.wide).get()
        let leg = s.plan(points: [SIMD2(0, 1000)], loop: false, obstacles: NoObstacles(), joinRoutes: [], extent: Self.wide,
                         legFor: FlightStart.directLegs(obstacles: NoObstacles(), extent: Self.wide))
        let first = try #require(leg.built.route?.samples.first)
        #expect(leg.state.altitude == max(s.altitude, first.altitude))
        #expect(leg.state.east == s.state.east && leg.state.north == s.state.north)
        #expect(leg.state.heading == s.state.heading && leg.state.speed == s.state.speed)
    }

    @Test func aRouteLegFromTheStartJoinsAndStartsAtTheSpotAlongItsHeading() throws {
        let s = try Self.check(1500, 1200, heading: .pi / 2, extent: Self.wide).get()
        let leg = s.toRoute([Self.square], obstacles: NoObstacles(), extent: Self.wide,
                            legFor: FlightStart.directLegs(obstacles: NoObstacles(), extent: Self.wide)).built
        let route = try #require(leg.route)
        let join = try #require(leg.join)
        #expect(leg.stop == nil)
        #expect(!leg.hasPlanLegs)
        #expect(leg.reached.isEmpty && leg.leadSteps.isEmpty && leg.legStatuses.isEmpty)

        let first = route.samples[0]
        #expect(hypot(first.east - 1500, first.north - 1200) < 1)
        // The first leg leaves along the start heading (east): the bearing of samples 0 to 3, 0 north and clockwise, is within 10 degrees.
        let a = route.samples[0], b = route.samples[3]
        let bearing = atan2(b.east - a.east, b.north - a.north)
        #expect(abs(atan2(sin(bearing - s.heading), cos(bearing - s.heading))) < 10 * .pi / 180)
        // The way back ends at the join point J1.
        let last = route.samples[route.count - 1]
        #expect(hypot(last.east - join.j1.x, last.north - join.j1.y) < 1)
    }

    @Test func aRouteLegFromTheStartHeadingAwayFromTheRouteStillJoins() throws {
        let s = try Self.check(1500, 1200, heading: -.pi / 2, extent: Self.wide).get()
        let leg = s.toRoute([Self.square], obstacles: NoObstacles(), extent: Self.wide,
                            legFor: FlightStart.directLegs(obstacles: NoObstacles(), extent: Self.wide)).built
        #expect(leg.join != nil)
        #expect(leg.stop == nil)
    }

    @Test func aRouteLegNeverAsksForThePlaceholderPoint() throws {
        let s = try Self.check(1500, 1200, heading: .pi / 2, extent: Self.wide).get()
        let direct = FlightStart.directLegs(obstacles: NoObstacles(), extent: Self.wide)
        var asked: [PlannedFlight.LegRequest] = []
        let leg = s.toRoute([Self.square], obstacles: NoObstacles(), extent: Self.wide) { r in
            asked.append(r)
            return direct(r)
        }
        #expect(!asked.isEmpty)
        // Only way-back legs are asked for: numbered after the one placeholder point (1 and on), the first from the aircraft along
        // the start heading.
        #expect(asked.allSatisfy { $0.toPoint >= 1 })
        #expect(asked.first?.fromPoint == -1)
        #expect(asked.first?.heading == PlannedFlight.roundedHeading(s.heading))
        #expect(leg.built.join != nil)
    }

    @Test func aSpotInACornerHeadingOutwardWithItsPointBehindStillStartsItsPlan() throws {
        // 400 m from the north and east edges (accepted), heading north-east (out), point 1 behind it: both 250 m arcs at the spot
        // leave the map, so the lead-in is the straight one a click uses.
        let s = try Self.check(4600, 4600, heading: .pi / 4).get()
        let p1 = SIMD2(3000.0, 3200.0)
        let direct = FlightStart.directLegs(obstacles: NoObstacles(), extent: Self.extent)
        // The precondition: the arc lead-in alone cannot be built here.
        let arc = direct(PlannedFlight.LegRequest(from: s.position, to: p1, heading: PlannedFlight.roundedHeading(s.heading),
                                                  fromPoint: -1, toPoint: 0, loopLeg: false))
        #expect(arc == .failure(.offMap))
        let leg = s.plan(points: [p1], loop: false, obstacles: NoObstacles(), joinRoutes: [], extent: Self.extent, legFor: direct)
        #expect(leg.built.hasPlanLegs)
        #expect(leg.built.reached[0] != nil)
        #expect(leg.built.legStatuses.first?.failure == nil)
    }

    @Test func aHeadingJustUnderZeroIsNotTwoPi() throws {
        let s = try Self.check(0, 0, heading: -1e-20).get()
        #expect(s.heading >= 0 && s.heading < 2 * .pi)
    }

    @Test func aRouteLegWithNoWayBackStopsAtTheSpot() throws {
        // A small map with the spot in its middle: no route, and no circle fits, so there is no way back.
        let small = Manifest.Extent(minEast: -600, maxEast: 600, minNorth: -600, maxNorth: 600)
        let s = FlightStart(east: 0, north: 0, heading: 0, altitude: 15)
        let leg = s.toRoute([], obstacles: NoObstacles(), extent: small,
                            legFor: FlightStart.directLegs(obstacles: NoObstacles(), extent: small)).built
        #expect(leg.noWayBack)
        #expect(leg.stop == PlannedFlight.Stop(leg: -3, failure: .noLeg))
    }
}
