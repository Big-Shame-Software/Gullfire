import Foundation
import Testing
import simd
@testable import GullfireKit

/// The 1.5 C1 planner exactly as it was before the leg/assemble split (C4a): the reference `PlannedFlight.plan` must still equal.
enum LegacyPlan {
    static func plan(from state: FlightState, points: [SIMD2<Double>], obstacles: ObstacleSource, extent: Manifest.Extent,
                     tuning: FlightTuning = FlightTuning(), name: String = "Plan") -> Result<Route, PlannedFlight.PlanFailure> {
        let minLeg = PlannedFlight.minLeg, spacing = PlannedFlight.spacing
        var path = [SIMD2(state.east, state.north)]
        for p in points {
            guard p.x >= extent.minEast, p.x <= extent.maxEast, p.y >= extent.minNorth, p.y <= extent.maxNorth else { return .failure(.offMap) }
            if simd_distance(p, path[path.count - 1]) >= minLeg { path.append(p) }
        }
        guard path.count >= 2 else { return .failure(.noLeg) }
        var positions: [SIMD2<Double>] = [path[0]]
        for k in 1..<path.count {
            let a = path[k - 1], b = path[k]
            let pieces = max(1, Int((simd_distance(a, b) / spacing).rounded()))
            for i in 1...pieces { positions.append(a + (b - a) * (Double(i) / Double(pieces))) }
        }
        let n = positions.count
        let top = tuning.ceiling - 5
        var alt = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let roof = PlannedFlight.tallestRoof(near: positions[i], radius: PlannedFlight.roofRadius, obstacles: obstacles)
            alt[i] = max(tuning.floor, roof + PlannedFlight.roofMargin)
            if alt[i] > top { return .failure(.tooTall) }
        }
        var along = [Double](repeating: 0, count: n)
        for i in 1..<n { along[i] = along[i - 1] + simd_distance(positions[i - 1], positions[i]) }
        let gradient = ProfileSmoother.Settings().gradient
        for i in stride(from: n - 2, through: 0, by: -1) { alt[i] = max(alt[i], alt[i + 1] - gradient * (along[i + 1] - along[i])) }
        for i in 0..<n { alt[i] = max(alt[i], state.altitude - gradient * along[i]) }
        let speed = PlannedFlight.cruiseKnots * FlightTuning.knotsToMetresPerSecond
        alt = ProfileSmoother.smooth(altitudes: alt, speeds: [Double](repeating: speed, count: n), spacing: spacing, closed: false)
        for i in 0..<n { alt[i] = min(alt[i], top) }
        let waypoints = (0..<n).map { Waypoint(east: positions[$0].x, north: positions[$0].y, alt: alt[$0], speedKt: PlannedFlight.cruiseKnots) }
        let route = Route(openFile: RouteFile(name: name, closed: false, waypoints: waypoints), spacing: spacing)
        return route.count >= 2 ? .success(route) : .failure(.noLeg)
    }
}

private let planExtent = Manifest.Extent(minEast: -20_000, maxEast: 20_000, minNorth: -20_000, maxNorth: 20_000)

@Suite("Plan refactor keeps the planner's output")
struct PlanRefactorTests {
    static let field = PlanBoxField(boxes: [(400, 500, -300, 300, 60), (900, 1000, -300, 300, 120), (1400, 1440, -20, 20, 260),
                                            (1000, 1100, 700, 900, 80)])
    static let start = FlightState(east: 0, north: 0, altitude: 150, heading: .pi / 2, speed: 40)

    @Test(arguments: [
        [SIMD2(2000.0, 0)],
        // One point, the aircraft (facing east) not aimed at it: the lead-in is straight whatever the heading, as in C1.
        [SIMD2(300.0, 2000.0)],
        [SIMD2(-1500.0, -200.0)],
        // Straight on from the start, so no arc: the same samples as before the plan turned at its points. (A plan with a real
        // turn legitimately differs now: it flies an arc at each point. The old multi-turn fixtures were replaced by these.)
        [SIMD2(1000.0, 0), SIMD2(2000.0, 0), SIMD2(2600.0, 0)],
        [SIMD2(5.0, 5), SIMD2(1800.0, 0)],
    ])
    func theSplitPlannerGivesTheSameSamples(points: [SIMD2<Double>]) throws {
        for begin in [Self.start, FlightState(east: 0, north: 0, altitude: 600, heading: .pi / 2, speed: 40)] {
            let now = PlannedFlight.plan(from: begin, points: points, obstacles: Self.field, extent: planExtent, name: "P")
            let was = LegacyPlan.plan(from: begin, points: points, obstacles: Self.field, extent: planExtent, name: "P")
            #expect(try now.get().samples == was.get().samples)
            #expect(try now.get().waypoints == was.get().waypoints)
        }
    }

    @Test func failuresAreTheSameKindsInTheSameOrder() {
        let ceiling = FlightTuning().ceiling
        let tall = PlanBoxField(boxes: [(1000, 1100, -50, 50, Float(ceiling + 100))])
        for (points, field) in [([SIMD2(2000.0, 0)], tall as ObstacleSource), ([SIMD2(5.0, 5)], tall), ([SIMD2(30_000.0, 0)], tall),
                                ([SIMD2(2000.0, 0), SIMD2(30_000.0, 0)], tall), ([], tall)] as [([SIMD2<Double>], ObstacleSource)] {
            let a = PlannedFlight.plan(from: Self.start, points: points, obstacles: field, extent: planExtent)
            let b = LegacyPlan.plan(from: Self.start, points: points, obstacles: field, extent: planExtent)
            switch (a, b) {
            case (.failure(let x), .failure(let y)): #expect(x == y)
            case (.success(let x), .success(let y)): #expect(x.samples == y.samples)
            default: Issue.record("one planned and the other did not")
            }
        }
    }
}

@Suite("Flight plan")
struct FlightPlanTests {
    private func p(_ x: Double, _ y: Double = 0) -> SIMD2<Double> { SIMD2(x, y) }

    @Test func pointsAreAddedUpToTenAndTheEleventhIsRefused() {
        var plan = FlightPlan()
        for k in 0..<10 { #expect(plan.append(p(Double(k) * 100)) == .added) }
        #expect(plan.append(p(5000)) == .full)
        #expect(plan.points.count == 10)
    }

    @Test func aPointWithinTwentyMetresOfTheLastIsRefused() {
        var plan = FlightPlan(points: [p(0)])
        #expect(plan.append(p(19.9)) == .tooClose)
        #expect(plan.append(p(20)) == .added)
        #expect(plan.points.count == 2)
    }

    /// An independent review (H1): a loop's `next` is never one past the last point, or the plan would read as finished.
    @Test func aLoopsNextWrapsWhenAPointIsRemovedOrLoopComesOn() {
        var loop = FlightPlan(points: [p(0), p(100), p(200)], loop: true)
        loop.setNext(2)
        let removed = loop.removeLast()
        #expect(removed && loop.points.count == 2 && loop.next == 0 && loop.loops && !loop.isComplete)
        var open = FlightPlan(points: [p(0), p(100), p(200)])
        open.setNext(3)
        #expect(open.isComplete)
        open.setLoop(true)
        #expect(open.next == 0 && !open.isComplete)
        open.setNext(3)
        #expect(open.next == 0)
    }

    @Test func removeLastAndClear() {
        var plan = FlightPlan(points: [p(0), p(100), p(200)])
        plan.setNext(2)
        let removed = plan.removeLast()
        #expect(removed)
        #expect(plan.points.count == 2 && plan.next == 2 && plan.isComplete)
        plan.clear()
        #expect(plan.isEmpty && plan.next == 0)
        let again = plan.removeLast()
        #expect(!again)
    }

    @Test func loopNeedsTwoPointsAndNeverCompletes() {
        var plan = FlightPlan(points: [p(0)], loop: true)
        #expect(!plan.loops)
        plan.append(p(100))
        #expect(plan.loops && !plan.isComplete)
        plan.setNext(2)
        #expect(!plan.isComplete)
        let on = plan.toggleLoop()
        #expect(on == false)
    }

    @Test func openPlanShowsOnlyPointsNotYetReachedWithTheirOwnNumbers() {
        var plan = FlightPlan(points: [p(0), p(100), p(200), p(300)])
        #expect(plan.shownPoints == [0, 1, 2, 3])
        plan.setNext(2)
        #expect(plan.shownPoints == [2, 3])
        let legs = plan.mapLegs()
        #expect(legs == [.init(from: nil, to: 2), .init(from: 2, to: 3)])
        #expect(plan.mapLegs(aircraftLeg: false) == [.init(from: 2, to: 3)])
    }

    @Test func aLoopShowsEveryPointAndTheClosingLeg() {
        var plan = FlightPlan(points: [p(0), p(100), p(200)], loop: true)
        plan.setNext(1)
        #expect(plan.shownPoints == [0, 1, 2])
        // Flying the loop: the leg into the next point is the aircraft's own.
        let flying = plan.mapLegs()
        #expect(flying.contains(.init(from: 2, to: 0)))
        #expect(flying.contains(.init(from: 1, to: 2)))
        #expect(!flying.contains(.init(from: 0, to: 1)))
        #expect(flying.contains(.init(from: nil, to: 1)))
        // Still flying the lead-in: the whole loop shows.
        #expect(plan.mapLegs(enteringLoop: true).contains(.init(from: 0, to: 1)))
    }

    @Test func theKeysAndClicksAreAsSpecified() {
        #expect(PlanKey.click(shift: false, command: false, control: false, option: false) == .plain)
        #expect(PlanKey.click(shift: true, command: false, control: false, option: false) == .addPoint)
        #expect(PlanKey.click(shift: false, command: true, control: false, option: false) == .ignored)
        #expect(PlanKey.click(shift: true, command: false, control: true, option: false) == .ignored)
        #expect(PlanKey.click(shift: false, command: false, control: false, option: true) == .ignored)
        #expect(PlanKey.removesPoint(keyCode: 51, command: false, control: false, option: false))
        #expect(!PlanKey.removesPoint(keyCode: 51, command: true, control: false, option: false))
        #expect(!PlanKey.removesPoint(keyCode: 51, command: false, control: true, option: false))
        #expect(!PlanKey.removesPoint(keyCode: 51, command: false, control: false, option: true))
        #expect(PlanKey.clearsPlan(keyCode: 51, command: true, control: false, option: false))
        #expect(!PlanKey.clearsPlan(keyCode: 51, command: true, control: true, option: false))
        #expect(!PlanKey.clearsPlan(keyCode: 51, command: true, control: false, option: true))
        #expect(!PlanKey.clearsPlan(keyCode: 53, command: true, control: false, option: false))   // Esc never clears
        #expect(!PlanKey.clearsPlan(keyCode: 51, command: false, control: false, option: false))
        #expect(PlanKey.isBackspace(51) && !PlanKey.isBackspace(53))
    }

    @Test func oTogglesLoopOnlyWithoutCommandControlOrOption() {
        #expect(LoopKey.toggles(key: "o", command: false, control: false, option: false))
        #expect(LoopKey.toggles(key: "O", command: false, control: false, option: false))
        #expect(!LoopKey.toggles(key: "o", command: true, control: false, option: false))
        #expect(!LoopKey.toggles(key: "o", command: false, control: true, option: false))
        #expect(!LoopKey.toggles(key: "o", command: false, control: false, option: true))
        #expect(LoopKey.isLoopKey("o") && !LoopKey.isLoopKey("l"))
    }

    @Test func theLegendListsThePlanKeys() {
        let plan = KeyLegend.groups.first { $0.title == "PLAN" }?.entries ?? []
        #expect(plan.map(\.key) == ["SHIFT CLICK", "⌫", "⌘⌫", "O"])
        #expect(plan.map(\.label) == ["ADD POINT", "REMOVE POINT", "CLEAR PLAN", "LOOP"])
        #expect(KeyLegend.actionKeys.contains("o") && KeyLegend.namedKeys.contains("o"))
        #expect(!KeyLegend.namedKeys.contains("click") && !KeyLegend.namedKeys.contains("⌫"))
    }
}

@Suite("Plan legs and the plan as built")
struct PlanBuildTests {
    static let start = FlightState(east: 0, north: 0, altitude: 150, heading: .pi / 2, speed: 40)
    static func legs(_ field: ObstacleSource) -> (PlannedFlight.LegRequest) -> Result<PlannedFlight.Leg, PlannedFlight.PlanFailure> {
        { PlannedFlight.buildLeg(from: $0.from, to: $0.to, heading: $0.heading, radius: $0.radius, obstacles: field, extent: planExtent, checkStart: $0.fromPoint >= 0) }
    }

    /// Three points; the leg 2 to 3 crosses a roof above the ceiling.
    @Test func aPlanWithATooTallLegStopsBeforeItAndSaysSo() throws {
        let ceiling = FlightTuning().ceiling
        let points = [SIMD2(800.0, 0), SIMD2(800.0, 1000), SIMD2(1500.0, 1000)]
        // The tall roof is on the leg from point 2 to point 3.
        let wall = PlanBoxField(boxes: [(1400, 1460, 1030, 1110, Float(ceiling + 100))])
        let built = PlannedFlight.build(from: Self.start, points: points, next: 0, loop: false, obstacles: wall, wayBack: false, legFor: Self.legs(wall))
        #expect(built.stop == PlannedFlight.Stop(leg: 1, failure: .tooTall))
        let route = try #require(built.route)
        // The route ends at point 2, and points 1 and 2 are reached on it, point 3 is not.
        #expect(abs(route.samples.last!.east - 800) < 1 && abs(route.samples.last!.north - 1000) < 1)
        #expect(built.reached[0] != nil && built.reached[1] != nil && built.reached[2] == nil)
        #expect(built.loop == nil)
    }

    @Test func aFailedLeadInGivesNoRouteAndStopsAtTheAircraft() {
        let ceiling = FlightTuning().ceiling
        let wall = PlanBoxField(boxes: [(400, 500, -50, 50, Float(ceiling + 100))])
        let built = PlannedFlight.build(from: Self.start, points: [SIMD2(1000, 0)], next: 0, loop: false, obstacles: wall, wayBack: false, legFor: Self.legs(wall))
        #expect(built.route == nil && built.stop == PlannedFlight.Stop(leg: -1, failure: .tooTall))
    }

    @Test func aPointOffTheMapIsAnOffMapLegNotADroppedPoint() {
        let field = PlanBoxField(boxes: [])
        let built = PlannedFlight.build(from: Self.start, points: [SIMD2(1000, 0), SIMD2(30_000, 0)], next: 0, loop: false, obstacles: field, wayBack: false, legFor: Self.legs(field))
        #expect(built.stop == PlannedFlight.Stop(leg: 0, failure: .offMap))
        #expect(built.route != nil)
    }

    @Test func aLoopIsALeadInThenAClosedRouteThatPassesEveryPoint() throws {
        let field = PlanBoxField(boxes: [(400, 500, -300, 300, 60)])
        let points = [SIMD2(1000.0, 0), SIMD2(1000.0, 800), SIMD2(200.0, 900)]
        let built = PlannedFlight.build(from: Self.start, points: points, next: 0, loop: true, obstacles: field, legFor: Self.legs(field))
        #expect(built.stop == nil)
        let lead = try #require(built.route)
        #expect(!lead.closed && abs(lead.samples.last!.east - 1000) < 1e-6)
        let loop = try #require(built.loop)
        #expect(loop.closed && built.loopIndices.count == 3)
        for (k, p) in points.enumerated() {
            let s = loop.samples[built.loopIndices[k]]
            #expect(hypot(s.east - p.x, s.north - p.y) < 15, "point \(k + 1) is at loop sample \(built.loopIndices[k])")
        }
        #expect(built.loopIndices == built.loopIndices.sorted())
        // The loop clears every roof by 15 m.
        for s in loop.samples { #expect(s.altitude - Double(field.height(east: s.east, north: s.north)) >= 15) }
    }

    @Test func aLoopWithAFailedLegIsAnOpenRouteUpToItAndStops() throws {
        let ceiling = FlightTuning().ceiling
        // The closing leg (point 3 back to point 1) crosses the tall roof.
        let points = [SIMD2(1000.0, 0), SIMD2(1000.0, 800), SIMD2(200.0, 900)]
        // Find the closing leg's own path, and put the roof on it.
        let heads = PlannedFlight.loopHeadings(points: points)
        let closing = try #require(try? PlannedFlight.buildLeg(from: points[2], to: points[0], heading: heads[2], obstacles: PlanBoxField(boxes: []),
                                                               extent: planExtent).get())
        let mid = closing.positions[closing.positions.count * 3 / 5]
        let wall = PlanBoxField(boxes: [(mid.x - 25, mid.x + 25, mid.y - 25, mid.y + 25, Float(ceiling + 100))])
        let built = PlannedFlight.build(from: Self.start, points: points, next: 0, loop: true, obstacles: wall, legFor: Self.legs(wall))
        #expect(built.loop == nil)
        #expect(built.stop?.failure == .tooTall)
        #expect(built.route != nil)
    }

    @Test func legsAreBuiltOnceAndReusedByTheirEndPoints() {
        let a = SIMD2(0.0, 0), b = SIMD2(500.0, 0)
        #expect(PlannedFlight.LegKey(from: a, to: b) == PlannedFlight.LegKey(from: a, to: b))
        #expect(PlannedFlight.LegKey(from: a, to: b) != PlannedFlight.LegKey(from: b, to: a))
        let reqs = PlannedFlight.legRequests(aircraft: SIMD2(0, 0), points: [SIMD2(500, 0), SIMD2(500, 500), SIMD2(0, 500)], next: 1, loop: false)
        #expect(reqs.map(\.toPoint) == [1, 2])
        let loopReqs = PlannedFlight.legRequests(aircraft: SIMD2(0, 0), points: [SIMD2(500, 0), SIMD2(500, 500), SIMD2(0, 500)], next: 1, loop: true)
        // The lead-in lap (aircraft to point 2, point 3, then round to point 1), then the loop's own legs from the next point.
        #expect(loopReqs.map(\.fromPoint) == [-1, 1, 2, 1, 2, 0] && loopReqs.map(\.toPoint) == [1, 2, 0, 2, 0, 1])
        #expect(loopReqs.map(\.loopLeg) == [false, false, false, true, true, true])
    }

    @Test func theFailedLegDrawsCrossesNotDashes() {
        let marks = CornerMapPlan.crossSegments(from: SIMD2(0, 0), to: SIMD2(400, 0), every: 40, size: 8)
        #expect(marks.count == 20)   // ten crosses of two strokes
        let cross = CornerMapPlan.cross(at: SIMD2(100, 100), half: 4)
        #expect(cross == [SIMD4(96, 96, 104, 104), SIMD4(96, 104, 104, 96)])
        let one = CornerMapPlan.legSegments(from: SIMD2(0, 0), to: SIMD2(1000, 0), step: 10, trimStart: 40, trimEnd: 40)
        #expect(one.first!.x == 40 && one.last!.z == 960)
    }
}

@Suite("Plan edits reuse the legs")
struct PlanCacheTests {
    @Test func movingTheAircraftAlongItsLeadInBuildsOnlyTheNewLeadIn() {
        let field = PlanBoxField(boxes: [])
        let points = [SIMD2(1000.0, 300), SIMD2(1000.0, 1500), SIMD2(-500.0, 1500), SIMD2(-500.0, 200)]
        var cache: [PlannedFlight.LegKey: Result<PlannedFlight.Leg, PlannedFlight.PlanFailure>] = [:]
        var built = 0
        func run(from start: SIMD2<Double>) {
            let state = FlightState(east: start.x, north: start.y, altitude: 150, heading: 0, speed: 40)
            _ = PlannedFlight.build(from: state, points: points, next: 0, loop: false, obstacles: field, wayBack: false) { r in
                if let hit = cache[r.key] { return hit }
                built += 1
                let made = PlannedFlight.buildLeg(from: r.from, to: r.to, heading: r.heading, radius: r.radius, obstacles: field, extent: planExtent, checkStart: r.fromPoint >= 0)
                cache[r.key] = made
                return made
            }
        }
        run(from: SIMD2(0, 0))
        #expect(built == 4)
        // 40 m along the lead-in towards point 1: the same bearing, so the same quantised heading at point 1.
        let along = SIMD2(0.0, 0) + (points[0] / simd_length(points[0])) * 40
        run(from: along)
        #expect(built == 5, "only the new lead-in was built; \(built - 4) legs were built again")
        // The same for a loop (its lap and the loop's own legs).
        built = 0
        cache = [:]
        let state = FlightState(east: 0, north: 0, altitude: 150, heading: 0, speed: 40)
        func loopRun(_ s: FlightState) {
            _ = PlannedFlight.build(from: s, points: points, next: 0, loop: true, obstacles: field) { r in
                if let hit = cache[r.key] { return hit }
                built += 1
                let made = PlannedFlight.buildLeg(from: r.from, to: r.to, heading: r.heading, radius: r.radius, obstacles: field, extent: planExtent, checkStart: r.fromPoint >= 0)
                cache[r.key] = made
                return made
            }
        }
        loopRun(state)
        let first = built
        loopRun(FlightState(east: along.x, north: along.y, altitude: 150, heading: 0, speed: 40))
        #expect(built == first + 1)
    }

    @Test func aTurnTowardTheEdgeOfTheMapTakesTheSideThatStaysInside() throws {
        // Facing north at p, 200 m inside the east edge; q is behind and to the right, so the near turn is a right one that
        // swings east, out of the map. The other way round (the longer turn, west) stays inside.
        let edge = Manifest.Extent(minEast: -600, maxEast: 200, minNorth: -2000, maxNorth: 2000)
        let p = SIMD2(0.0, 0), q = SIMD2(100.0, -600)
        let near = try #require(PlannedFlight.turnPath(from: p, heading: 0, to: q).arc)
        #expect(near.clockwise)   // the near side, to the right
        let leg = try PlannedFlight.buildLeg(from: p, to: q, heading: 0, obstacles: PlanBoxField(boxes: []), extent: edge, checkStart: true).get()
        #expect(leg.positions.allSatisfy { $0.x <= edge.maxEast && $0.x >= edge.minEast })
        #expect(leg.positions.contains { $0.x < -200 })   // it went the long way, west
        #expect(leg.positions.last == q)
        // Both sides leave the map: no leg.
        let narrow = Manifest.Extent(minEast: -100, maxEast: 200, minNorth: -2000, maxNorth: 2000)
        let none = PlannedFlight.buildLeg(from: p, to: q, heading: 0, obstacles: PlanBoxField(boxes: []), extent: narrow, checkStart: true)
        if case .failure(let why) = none { #expect(why == .offMap) } else { Issue.record("a leg that cannot stay on the map was built") }
    }

    @Test func anArcWithNoSweepIsStraightAndHasNoDuplicateFirstSample() throws {
        let leg = try PlannedFlight.buildLeg(from: SIMD2(0, 0), to: SIMD2(0, 1000), heading: 0.0001, obstacles: PlanBoxField(boxes: []), extent: planExtent).get()
        #expect(leg.positions[0] != leg.positions[1])
        for (a, b) in zip(leg.positions, leg.positions.dropFirst()) { #expect(simd_distance(a, b) > 1) }
    }
}
