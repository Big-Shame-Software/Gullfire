import Foundation
import Testing
import simd
@testable import GullfireKit

/// J1 as the APP flies it (round 5): the capture build's click at (774, 1084) on Chicago from the Scenic route joined River at
/// offset 600 and then orbited a point near the end of the way back without ever reaching J1.
@Suite("Plan way back as the app flies it", .enabled(if: PackageTests.built))
struct PlanJoinAppTests {
    static let trace = ProcessInfo.processInfo.environment["GULLFIRE_J1_TRACE"] == "1"

    /// What the app does with a built plan, frame by frame (`MetalView.planStep`): the autopilot on the plan's route with the hint it
    /// keeps, the stage change at E (`beginSample`), and `isFinished` on the route. Returns when J1 is reached (the route would take
    /// over), or after `limit` seconds.
    struct Flown {
        var reachedJ1At: Double?
        var passedEAt: Double?
        var nudges = 0
        var minClearance = Double.infinity
        var closest = Double.infinity   // closest approach to the last sample
        var settledOn = false
    }

    static func flyLikeTheApp(begin: FlightState, to point: SIMD2<Double>, limit: Double = 400) throws -> (Flown, PlannedFlight.Built) {
        let city = try CityPackage.open(directory: PackageTests.chicago)
        let extent = city.manifest.extentM
        let tuning = FlightTuning()
        let routes = try ClickToFlyChicagoTests.allRoutes(city)
        var cache: [PlannedFlight.LegKey: Result<PlannedFlight.Leg, PlannedFlight.PlanFailure>] = [:]
        let built = PlannedFlight.build(from: begin, points: [point], next: 0, loop: false, obstacles: city, joinRoutes: routes, extent: extent, tuning: tuning, name: "Plan 1") { r in
            if let hit = cache[r.key] { return hit }
            let made = PlannedFlight.buildLeg(from: r.from, to: r.to, heading: r.heading, radius: r.radius, obstacles: city, extent: extent, tuning: tuning, checkStart: r.fromPoint >= 0)
            cache[r.key] = made
            return made
        }
        let plan = try #require(built.route)
        let join = try #require(built.join)
        var out = Flown()
        var sim = Simulation(start: begin, tuning: tuning)
        var route = plan
        var hint: Int? = nil
        var handBack = Autopilot.startHandBack(begin, obstacles: city)
        var roofs = RoofCache(count: route.count)
        var near = NearRoofCache(count: route.count)
        var onRoute = false
        var time = 0.0
        if trace {
            let last = plan.samples.last!
            print(String(format: "J1TRACE route=%@ offset=%.0f firstTurn=%.0f via=%@ beginSample=%d count=%d j1Sample=%d end=%.0f,%.0f j0=%.0f,%.0f j1=%.0f,%.0f lastSample=%.0f,%.0f alt %.0f",
                         routes[join.routeIndex].name, join.offset, join.radius, join.via != nil ? "W" : "-", join.beginSample, plan.count, join.j1Sample,
                         join.end.x, join.end.y, join.j0.x, join.j0.y, join.j1.x, join.j1.y, last.east, last.north, last.altitude))
        }
        while time < limit {
            sim.advance(by: tuning.fixedStep, obstacles: city, extent: extent) { s, _ in
                if handBack != nil,
                   let r = Autopilot.handBackControl(for: s, route: route, obstacles: city, state: &handBack, tuning: tuning, roofs: near) {
                    hint = r.index
                    return r.control
                }
                let r = Autopilot.control(for: s, route: route, hint: hint, tuning: tuning, heightOffset: 0, obstacles: city, roofs: roofs)
                hint = r.index
                return r.control
            }
            time += tuning.fixedStep
            let s = sim.current
            out.minClearance = min(out.minClearance, s.altitude - Double(city.obstacleHeight(east: s.east, north: s.north)))
            let index = hint ?? 0
            if !onRoute {
                if out.passedEAt == nil, index >= join.beginSample { out.passedEAt = time }
                let last = plan.samples[plan.count - 1]
                out.closest = min(out.closest, hypot(last.east - s.east, last.north - s.north))
                if trace, Int((time * 120).rounded()) % 480 == 0 {
                    print(String(format: "J1TRACE t=%.0f e=%.0f n=%.0f alt=%.0f hdg=%.0f idx=%d/%d toLast=%.0f routeAlt@idx=%.0f nudges=%d", time, s.east, s.north, s.altitude,
                                 s.heading * 180 / .pi, index, plan.count, hypot(last.east - s.east, last.north - s.north), plan.samples[min(index, plan.count - 1)].altitude, sim.nudges))
                }
                if PlannedFlight.isJoinReached(route: plan, east: s.east, north: s.north, index: index) {
                    out.reachedJ1At = time
                    route = routes[join.routeIndex]
                    roofs = RoofCache(count: route.count)
                    near = NearRoofCache(count: route.count)
                    hint = join.j1Sample
                    handBack = nil
                    onRoute = true
                    time += 0
                }
            } else {
                let m = route.samples[route.nearestIndex(east: s.east, north: s.north)]
                let off = hypot(s.east - m.east, s.north - m.north)
                let along = atan2(m.tangentEast, m.tangentNorth)
                let turn = abs(atan2(sin(s.heading - along), cos(s.heading - along)))
                if off <= 30, turn <= 20 * .pi / 180, time - (out.reachedJ1At ?? time) >= 2 { out.settledOn = true; break }
                if time - (out.reachedJ1At ?? time) > 120 { break }
            }
        }
        out.nudges = sim.nudges
        return (out, built)
    }

    /// The capture build's click: from the Scenic route at (2198, 436), 152 m, heading 290 degrees, to the point (774, 1084), which is
    /// 40 m from River and flown WEST, against River's direction. What the capture showed as an orbit is the planned way back: a
    /// U-turn at E (500 m across), a straight to J0 400 m along River, then J0 to J1, which lies inside the 250 m turn circle at J0, so
    /// the arc goes the long way round (270 degrees, about 250 m radius, at the profile's 341 m). The aircraft does reach J1 (the app
    /// at 129.5 s, 87 s after E; this loop at about 126 s) and settles on River, but the capture's 120 s cut-off came first.
    /// What this test holds: through the app's code path, the way back ends at J1 within 60 s of E and the route takes over.
    @Test func theCaptureBuildsClickReachesJ1AndSettlesOnTheRoute() throws {
        let begin = FlightState(east: 2198, north: 436, altitude: 152, heading: 290 * .pi / 180, speed: 41)
        let (flown, built) = try Self.flyLikeTheApp(begin: begin, to: SIMD2(774, 1084))
        let join = try #require(built.join)
        print("J1TRACE result: passedE \(String(describing: flown.passedEAt)) reachedJ1 \(String(describing: flown.reachedJ1At)) closest to last \(flown.closest) m, settled \(flown.settledOn), nudges \(flown.nudges), clearance \(flown.minClearance), join offset \(join.offset)")
        #expect(flown.reachedJ1At != nil, "J1 was never reached: the aircraft came no nearer than \(flown.closest) m to it")
        #expect(flown.settledOn)
        if let e = flown.passedEAt, let j = flown.reachedJ1At { #expect(j - e <= 60, "E to J1 took \(j - e) s") }
        #expect(flown.nudges == 0)
        #expect(flown.minClearance >= 15)
    }
}
