import Foundation
import Testing
@testable import GullfireKit

/// Endless flight over terrain (TM4; D-0098): the assembler, the checker and the joins work in height above the local ground,
/// which is the obstacle grid on a terrain package and the constant 0 on a city. A small synthetic map (the render tests'
/// closed-form valley, ridge and basin) with a hand-made path graph of valley-floor stretches and cross-valley ones.
@Suite("Endless flight on terrain", .serialized)
struct TerrainEndlessTests {
    /// The map, packed once for the run into a temporary folder.
    static let map: CityPackage = {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TerrainEndlessTests-\(UUID().uuidString)", isDirectory: true)
        let packed = try! TerrainWriterTests.pack(root, cols: 161, rows: 161, cellSizeM: 25, minEast: -2000, minNorth: -2000,
                                                  height: { TerrainRenderTests.raw($0, $1) })
        return try! CityPackage.openTerrain(directory: packed.out)
    }()

    /// A stretch along a straight line from a to b, a point every 10 m.
    static func stretch(_ id: String, from a: SIMD2<Double>, to b: SIMD2<Double>) -> StreetStretch {
        let length = hypot(b.x - a.x, b.y - a.y)
        let n = Int(length / 10)
        var points: [Double] = []
        for k in 0...n {
            let f = Double(k) * 10 / length
            points.append(a.x + (b.x - a.x) * f)
            points.append(a.y + (b.y - a.y) * f)
        }
        return StreetStretch(id: id, streetClass: "valley", names: [], length: length, points: points)
    }

    /// A lattice of stretches 400 m long with 200 m gaps (a join needs 150 m or more): east-west rows over the plateau, the basin
    /// and across the valley, and north-south columns, one of them down the valley floor (east -600).
    static let graph: StreetGraph = {
        var list: [StreetStretch] = []
        let starts: [Double] = [-1300, -700, -100, 500, 1100]
        for n in [-1300.0, -900, -500, -100, 300] {
            for e in starts where e + 400 <= 1400 {
                list.append(stretch("r\(Int(n))e\(Int(e))", from: SIMD2(e, n), to: SIMD2(e + 400, n)))
            }
        }
        for e in [-1000.0, -600, -200, 200, 600, 1000, 1300] {
            for n in [-1300.0, -700, -100] {
                list.append(stretch("c\(Int(e))n\(Int(n))", from: SIMD2(e, n), to: SIMD2(e, n + 400)))
            }
        }
        return StreetGraph(format: 1, altitude: 100, spacing: 10, stretches: list)
    }()

    @Test func cityDefaultsAreFlat() {
        #expect(AssemblySettings.standard.ground.isFlat)
        #expect(JoinSettings.standard(for: Self.map.manifest).ground.isFlat)
        #expect(JoinSettings.standard(for: Self.map.manifest).ceiling == .infinity)
        #expect(GroundModel.flat.height(east: 12, north: -7) == 0)
    }

    @Test func terrainSettingsAreHeightAboveGroundWithTheMapsCeiling() {
        let a = AssemblySettings.terrain(for: Self.map), j = JoinSettings.terrain(for: Self.map)
        #expect(!a.ground.isFlat && !j.ground.isFlat)
        #expect(a.altitude == 100 && j.altitude == 100)
        #expect(j.ceiling == FlightTuning.forMap(Self.map.manifest).ceiling)
        // The ground model is at least the grid, nowhere below it.
        for (e, n) in [(-600.0, 0.0), (0, 800), (1000, -800), (-1300, 1200)] {
            #expect(a.ground.height(east: e, north: n) >= Double(Self.map.obstacleHeight(east: e, north: n)))
        }
    }

    @Test func aStretchIsFlownAboveTheGroundAtAGradientTheAircraftCanFly() {
        let s = AssemblySettings.terrain(for: Self.map)
        // Across the ridge: the ground climbs faster than the plan gradient in places.
        let line = Self.stretch("ridge", from: SIMD2(0, -200), to: SIMD2(0, 1400))
        let planned = PlannedStretch(stretch: line, reversed: false)
        let joins = [Join(path: [], alt: [], startAlt: 100, endAlt: 100, length: 0)]
        let asm = RouteAssembler.assemble([planned], joins: joins, settings: s)
        #expect(asm.waypoints.count > 50)
        var worst = Double.infinity, steepest = 0.0
        for (k, w) in asm.waypoints.enumerated() {
            worst = min(worst, w.alt - s.ground.height(east: w.east, north: w.north))
            if k > 0 {
                let p = asm.waypoints[k - 1]
                steepest = max(steepest, abs(w.alt - p.alt) / hypot(w.east - p.east, w.north - p.north))
            }
        }
        #expect(worst >= 100 - 1e-9, "flown \(worst) m above the ground")
        #expect(steepest <= RouteAssembler.terrainGradient + 1e-9, "gradient \(steepest)")
        // And the ground really does rise along it (the test is not on flat ground).
        let heights = asm.waypoints.map { s.ground.height(east: $0.east, north: $0.north) }
        #expect((heights.max() ?? 0) - (heights.min() ?? 0) > 200)
    }

    @Test func theCitySettingsCannotFlyTerrain() {
        // The reason for the change: at a constant 15 m the walker finds nothing it can check clear.
        let js = JoinSettings.standard(for: Self.map.manifest)
        #expect(RouteWalker.loop(graph: Self.graph, obstacles: Self.map, seed: 1, joinSettings: js) == nil)
    }

    @Test(arguments: [UInt64(1), 7]) func endlessLoopsAssembleCheckAndFlyWithNoNudges(seed: UInt64) throws {
        var flight = try #require(EndlessFlight(city: Self.map, seed: seed, graph: Self.graph))
        let tuning = FlightTuning.forMap(Self.map.manifest)
        let a = AssemblySettings.terrain(for: Self.map), j = JoinSettings.terrain(for: Self.map)
        let first = flight.nextLoop()
        var made = try #require(first, "no first loop")
        var flown = 0
        for loop in 1...2 {
            let plan = made.plan
            flown += 1
            // The checker passes the loop again, on its own.
            #expect(RouteChecker.check(plan, obstacles: Self.map, joinSettings: j, settings: a).isEmpty, "loop \(loop)")
            // Every stretch waypoint is above the ground by at least the clearance rule.
            var low = Double.infinity
            for (w, o) in zip(plan.assembly.waypoints, plan.assembly.owners) {
                if case .run = o { low = min(low, w.alt - a.ground.height(east: w.east, north: w.north)) }
            }
            #expect(low >= 100 - 1e-9, "loop \(loop): stretch \(low) m above the ground")
            // The route as flown (prepared) stays 15 m or more above the grid at every sample.
            var clear = Double.infinity
            for s in made.route.samples {
                clear = min(clear, s.altitude - Double(Self.map.obstacleHeight(east: s.east, north: s.north)))
            }
            #expect(clear >= 15, "loop \(loop): \(clear) m above the grid")
            // And flown: 0 nudges and no avoidance, with the map's tuning.
            let report = DryRun.fly(route: made.route, obstacles: Self.map, extent: Self.map.manifest.extentM, tuning: tuning)
            #expect(report.seconds > 30, "loop \(loop): flown for only \(report.seconds) s")
            print("TERRAINENDLESS seed \(seed) loop \(loop): \(made.plan.stretches.count) stretches, \(Int(made.route.length)) m, flown \(Int(report.seconds)) s, nudges \(report.nudges), avoidance \(report.avoidanceEvents.count), lowest \(Int(clear)) m above the grid, stretches \(Int(low)) m above the ground")
            #expect(report.nudges == 0, "loop \(loop): \(report.nudges) nudges")
            #expect(report.avoidanceEvents.isEmpty, "loop \(loop): \(report.avoidanceEvents.count) avoidance events")
            guard loop < 2, let next = flight.nextLoop(after: plan) else { break }
            made = next
        }
        #expect(flown == 2, "only \(flown) loops chained")
    }

    /// The endless fallback (TM5c): chaining works, so `nextLoopOrFresh(after:)` is `nextLoop(after:)`, flagged chained.
    @Test func theFallbackChainsWhenAChainedLoopCanBeBuilt() throws {
        var a = try #require(EndlessFlight(city: Self.map, seed: 1, graph: Self.graph))
        let firstMade = a.nextLoop()
        let first = try #require(firstMade)
        var b = a
        let chainedMade = a.nextLoop(after: first.plan)
        let chained = try #require(chainedMade)
        let viaMade = b.nextLoopOrFresh(after: first.plan)
        let viaFallback = try #require(viaMade)
        #expect(viaFallback.chained)
        #expect(viaFallback.plan.stretches.map { $0.stretch.id } == chained.plan.stretches.map { $0.stretch.id })
        #expect(viaFallback.route.samples == chained.route.samples)
        #expect(b.loopNumber == a.loopNumber)
    }

    /// Chaining is impossible when the plan's second stretch is not in the graph the flight walks: a fresh loop is given, not
    /// chained, and it differs from the last one.
    @Test func theFallbackGivesAFreshLoopWhenChainingIsImpossible() throws {
        var full = try #require(EndlessFlight(city: Self.map, seed: 1, graph: Self.graph))
        let fullMade = full.nextLoop()
        let first = try #require(fullMade)
        let second = first.plan.stretches[1].stretch.id
        let cut = StreetGraph(format: 1, altitude: 100, spacing: 10, stretches: Self.graph.stretches.filter { $0.id != second })
        var flight = try #require(EndlessFlight(city: Self.map, seed: 1, graph: cut))
        let loopMade = flight.nextLoop()
        let loop = try #require(loopMade)
        // A plan whose second stretch the flight's graph lacks: use the first loop of the full graph.
        var probe = flight
        #expect(probe.nextLoop(after: first.plan) == nil, "chaining from a stretch the graph lacks should fail")
        let freshMade = flight.nextLoopOrFresh(after: first.plan)
        let made = try #require(freshMade)
        #expect(!made.chained)
        #expect(made.plan.stretches.map { $0.stretch.id } != loop.plan.stretches.map { $0.stretch.id })
        #expect(!made.plan.stretches.contains { $0.stretch.id == second })
        #expect(flight.loopNumber > 1)
    }
}
