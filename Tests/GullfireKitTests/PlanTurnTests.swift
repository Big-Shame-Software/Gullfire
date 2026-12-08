import Foundation
import Testing
import simd
@testable import GullfireKit

private let turnExtent = Manifest.Extent(minEast: -20_000, maxEast: 20_000, minNorth: -20_000, maxNorth: 20_000)

@Suite("Turns at the points")
struct PlanTurnTests {
    static let field = PlanBoxField(boxes: [])
    static func leg(from p: SIMD2<Double>, heading: Double, to q: SIMD2<Double>) throws -> PlannedFlight.Leg {
        try PlannedFlight.buildLeg(from: p, to: q, heading: heading, obstacles: field, extent: turnExtent).get()
    }
    static func spacingOK(_ leg: PlannedFlight.Leg) -> Bool {
        zip(leg.positions, leg.positions.dropFirst()).allSatisfy { simd_distance($0, $1) <= 10 + 1e-6 }
    }

    /// Facing north at the origin; a point due east (a 90 degree turn to the right) and one almost straight behind (178).
    @Test(arguments: [SIMD2(1500.0, 0), SIMD2(-40.0, -1500)])
    func aTurnPassesThroughThePointOnAnArcAndEndsOnTheNextPoint(q: SIMD2<Double>) throws {
        let p = SIMD2(0.0, 0)
        let leg = try Self.leg(from: p, heading: 0, to: q)
        #expect(leg.positions.first == p && leg.positions.last == q)
        #expect(Self.spacingOK(leg))
        #expect(leg.need.count == leg.positions.count)
        let turn = PlannedFlight.turnPath(from: p, heading: 0, to: q)
        let arc = try #require(turn.arc)
        let r = PlannedFlight.turnRadius
        #expect(abs(simd_distance(p, arc.centre) - r) < 1e-9)
        // The arc samples stay within R + 1 m of the centre.
        let onArc = leg.positions.filter { abs(simd_distance($0, arc.centre) - r) <= 1 }
        #expect(onArc.count >= 3)
        let arcSamples = Int((r * arc.sweep / PlannedFlight.spacing).rounded(.up)) + 1
        for s in leg.positions.prefix(arcSamples) { #expect(abs(simd_distance(s, arc.centre) - r) <= 1) }
        // Tangent at p: the first step leaves along the heading (north).
        let first = leg.positions[1] - leg.positions[0]
        #expect(abs(atan2(first.x, first.y)) < 0.05)
        // After the arc the path is straight to q, arriving with the heading the turn reported.
        let last = leg.positions[leg.positions.count - 1] - leg.positions[leg.positions.count - 2]
        let end = atan2(last.x, last.y)
        #expect(abs(atan2(sin(end - turn.endHeading), cos(end - turn.endHeading))) < 0.01)
    }

    @Test func aNinetyDegreeTurnSweepsAboutAQuarterOfTheCircleAndAReversalAboutHalf() throws {
        let quarter = try #require(PlannedFlight.turnPath(from: SIMD2(0, 0), heading: 0, to: SIMD2(1500, 250)).arc)
        #expect(quarter.clockwise && quarter.sweep > 1.2 && quarter.sweep < 1.7)
        let reversal = try #require(PlannedFlight.turnPath(from: SIMD2(0, 0), heading: 0, to: SIMD2(-40, -1500)).arc)
        #expect(reversal.sweep > 2.8 && reversal.sweep < 3.5)
    }

    @Test func aPointInsideTheNearCircleTakesTheFarSide() throws {
        // Facing north; q is to the right but inside the near (right) circle, centre (250, 0).
        let q = SIMD2(120.0, 60.0)
        #expect(simd_distance(q, SIMD2(250, 0)) < PlannedFlight.turnRadius + 1)
        let arc = try #require(PlannedFlight.turnPath(from: SIMD2(0, 0), heading: 0, to: q).arc)
        #expect(!arc.clockwise && simd_distance(arc.centre, SIMD2(-250, 0)) < 1e-6)
        #expect(arc.sweep > .pi)
        let leg = try Self.leg(from: SIMD2(0, 0), heading: 0, to: q)
        #expect(leg.positions.last == q && Self.spacingOK(leg))
    }

    @Test func aSmallTurnIsStraight() {
        #expect(PlannedFlight.turnPath(from: SIMD2(0, 0), heading: 0, to: SIMD2(30, 1000)).arc == nil)   // 1.7 degrees
        #expect(PlannedFlight.turnPath(from: SIMD2(0, 0), heading: 0, to: SIMD2(40, 1000)).arc != nil)   // 2.3 degrees
    }

    /// The lead-in from the aircraft is straight whatever way it faces (as click to fly always had it); the first arc is at the
    /// first point, tangent to the lead-in's own direction.
    @Test(arguments: [0.0, Double.pi / 2, Double.pi, 4.0])
    func theLeadInIsStraightWhateverTheAircraftsHeading(heading: Double) throws {
        let start = FlightState(east: 0, north: 0, altitude: 150, heading: heading, speed: 40)
        let route = try PlannedFlight.plan(from: start, points: [SIMD2(0, 2000)], obstacles: Self.field, extent: turnExtent).get()
        #expect(route.samples.allSatisfy { abs($0.east) < 1e-6 })
        // And with a second point to turn towards, the turn is at the first point: the path reaches (0, 2000) first.
        let two = try PlannedFlight.plan(from: start, points: [SIMD2(0, 2000), SIMD2(2000, 2000)], obstacles: Self.field, extent: turnExtent).get()
        #expect(two.samples.filter { $0.north < 1950 }.prefix(190).allSatisfy { abs($0.east) < 1 })
        #expect(two.samples.contains { $0.north > 2100 })   // the arc after the point swings past it
    }

    @Test func aRouteThatPassesItsLastPointHalfWayAlongIsNotFinishedThere() {
        // Out and back along the same line: the route's last sample is back at the start, so at the start (halfway along
        // is also 0 m from it) the distance rule would say finished.
        let wps = stride(from: 0.0, through: 1000.0, by: 100).map { Waypoint(east: $0, north: 0, alt: 80, speedKt: 80) }
            + stride(from: 900.0, through: 0.0, by: -100).map { Waypoint(east: $0, north: 10, alt: 80, speedKt: 80) }
        let route = Route(openFile: RouteFile(name: "Back", closed: false, waypoints: wps))
        let last = route.samples.last!
        // The aircraft at the last point's place but with the nearest sample the first, halfway through the plan's start.
        #expect(!PlannedFlight.isFinished(route: route, east: last.east, north: last.north, index: 2))
        #expect(!PlannedFlight.isFinished(route: route, east: last.east, north: last.north, index: route.count / 2))
        // Near the end the rule still holds.
        #expect(PlannedFlight.isFinished(route: route, east: last.east + 5, north: last.north, index: route.count - 10))
        #expect(PlannedFlight.isFinished(route: route, east: 0, north: 500, index: route.count - 1))
    }

    @Test func aLegIsKeyedByItsIncomingHeadingToo() {
        let a = SIMD2(0.0, 0), b = SIMD2(500.0, 0)
        #expect(PlannedFlight.LegKey(from: a, to: b, heading: 0) != PlannedFlight.LegKey(from: a, to: b, heading: 0.1))
        #expect(PlannedFlight.LegKey(from: a, to: b, heading: 0) == PlannedFlight.LegKey(from: a, to: b, heading: 0.0004))
        #expect(PlannedFlight.LegKey(from: a, to: b, heading: 1).endpoints == PlannedFlight.LegKey(from: a, to: b, heading: 2).endpoints)
    }

    @Test func aLoopHasOneSampleAtEachPointAndTurnsOnArcsAllRound() throws {
        let points = [SIMD2(1000.0, 0), SIMD2(1000.0, 800), SIMD2(200.0, 900), SIMD2(1000.0, 100)]
        let start = FlightState(east: 0, north: 0, altitude: 150, heading: .pi / 2, speed: 40)
        let built = PlannedFlight.build(from: start, points: points, next: 0, loop: true, obstacles: Self.field) {
            PlannedFlight.buildLeg(from: $0.from, to: $0.to, heading: $0.heading, radius: $0.radius, obstacles: Self.field, extent: turnExtent, checkStart: true)
        }
        let loop = try #require(built.loop)
        for (k, p) in points.enumerated() {
            let s = loop.samples[built.loopIndices[k]]
            #expect(hypot(s.east - p.x, s.north - p.y) < 12, "point \(k + 1)")
        }
    }
}
