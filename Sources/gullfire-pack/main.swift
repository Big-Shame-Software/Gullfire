import Foundation
import GullfireKit

// usage: gullfire-pack <city-directory> | labels <city-directory> | routes ... | loops ...
// Reads <city-directory>/raw and writes the city package beside it.

func fail(_ message: String, status: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(status)
}

let arguments = CommandLine.arguments
let usage = "usage: gullfire-pack <city-directory> | gullfire-pack terrain <raw-directory> <output-directory> | gullfire-pack labels <city-directory> | gullfire-pack routes <city-directory> | gullfire-pack loops <city-directory>"
if arguments.count >= 2, arguments[1] == "terrain" {
    // The terrain packer: <raw-directory> holds height.f32 and height.json; the package is written into <output-directory>.
    guard arguments.count == 4 else { fail(usage, status: 2) }
    let raw = URL(fileURLWithPath: arguments[2], isDirectory: true)
    let out = URL(fileURLWithPath: arguments[3], isDirectory: true)
    let started = Date()
    do {
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let m = try TerrainWriter.write(rawDirectory: raw, outputDirectory: out, report: { print($0) })
        let seconds = Date().timeIntervalSince(started)
        let g = m.obstacleGrid
        func bytes(_ name: String) -> Int { m.files.first { $0.name == name }?.bytes ?? 0 }
        print("grid \(g.cols + 1) x \(g.rows + 1) posts at \(g.cellSizeM) m")
        print("solids \(m.solidTriangleCount) triangles, \(bytes("solids.bin")) bytes")
        print("lines \(m.segmentCount) segments: " + (m.terrainLines ?? []).map { "\($0.name) \($0.count)" }.joined(separator: ", "))
        print("points \(bytes("points.bin") / 16), mappoints \(bytes("mappoints.bin") / 16)")
        print("height range \(m.heightRange?.min ?? 0) to \(m.heightRange?.max ?? 0) m, datumOffsetM \(m.datumOffsetM ?? 0), ceilingM \(m.ceilingM ?? 0)")
        print(String(format: "time %.1f s", seconds))
    } catch {
        fail("gullfire-pack terrain: \(error)", status: 1)
    }
    exit(0)
}
guard arguments.count == 2 || arguments.count == 3 else { fail(usage, status: 2) }

if arguments[1] == "routes" {
    // The River loop and its altitude profile. Reads the chains and the obstacle grid.
    guard arguments.count == 3 else { fail("usage: gullfire-pack routes <city-directory>", status: 2) }
    let city = URL(fileURLWithPath: arguments[2], isDirectory: true)
    do {
        let package = try CityPackage.open(directory: city)
        let chains = try JSONDecoder().decode(RiverChains.self, from: Data(contentsOf: city.appendingPathComponent("routes/river_chains.json")))
        let profile: RiverRoute.Profile
        if let path = chains.path, path.count > 1 {
            // A city whose config names its river: one joined path and a sideways shift for the return leg.
            profile = RiverRoute.build(path: path, returnShift: chains.returnShift ?? [0, RiverRoute.returnOffset],
                                       obstacles: package, tuning: FlightTuning())
        } else {
            let branch = chains.chains[0].points
            let fork = branch[0]
            guard let stem = chains.chains.dropFirst().first(where: { c in
                guard let end = c.points.last else { return false }
                return ((end[0] - fork[0]) * (end[0] - fork[0]) + (end[1] - fork[1]) * (end[1] - fork[1])).squareRoot() < 120
            })?.points else { fail("no main stem ends at the fork", status: 1) }
            profile = RiverRoute.build(stem: stem, branch: branch, obstacles: package, tuning: FlightTuning())
        }
        // NOTE: the app keys on the route name "River" (Route.interpolatesAltitudeByArc); keep it when writing the route.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(profile.route)
        try data.write(to: city.appendingPathComponent("routes/river.json"))
        print(String(format: "river: %d waypoints; ramp gradient %.3f (seamGradient %.3f, pitch limit tan %.3f)",
                     profile.route.waypoints.count, profile.gradient, RiverRoute.seamGradient, tan(FlightTuning().pitchLimit)))
        print(String(format: "low leg at 60 m for %.1f%% of its length", profile.shareAtFloor * 100))
        for (n, st) in profile.stretches.enumerated() {
            print(String(format: "stretch %d: from E %.0f N %.0f (%.0f m) to E %.0f N %.0f (%.0f m), peak %.0f m, caused by a %.0f m building at E %.0f N %.0f",
                         n + 1, st.startEast, st.startNorth, st.startDistance, st.endEast, st.endNorth, st.endDistance,
                         st.peakAltitude, st.causeHeight, st.causeEast, st.causeNorth))
        }
        print("stretches: \(profile.stretches.count)")
    } catch {
        fail("gullfire-pack routes: \(error)", status: 1)
    }
    exit(0)
}
if arguments[1] == "loops" {
    // Marks which street stretches can start a loop, in each direction, by running the walker that endless flight uses.
    // Reads and rewrites <city-directory>/streets.json (made by Tools/make_street_graph.py).
    guard arguments.count == 3 else { fail("usage: gullfire-pack loops <city-directory>", status: 2) }
    let city = URL(fileURLWithPath: arguments[2], isDirectory: true)
    do {
        let package = try CityPackage.open(directory: city)
        guard var graph = try StreetGraph.load(from: city) else { fail("gullfire-pack loops: no streets.json in \(city.path)", status: 1) }
        let settings = JoinSettings.standard(for: package.manifest)
        let count = graph.stretches.count
        let snapshot = graph
        final class Marks: @unchecked Sendable {
            let lock = NSLock()
            var values: [[Bool]]
            init(_ n: Int) { values = Array(repeating: [false, false], count: n) }
            func set(_ i: Int, _ r: Int, _ v: Bool) { lock.lock(); values[i][r] = v; lock.unlock() }
        }
        let marks = Marks(count)
        // A stretch works in a direction when the walker makes a loop from it with any of the first three seeds.
        DispatchQueue.concurrentPerform(iterations: count * 2) { job in
            let index = job / 2, reversed = job % 2 == 1
            let id = snapshot.stretches[index].id
            let works = (1...3).contains { seed in
                RouteWalker.loop(graph: snapshot, obstacles: package, seed: UInt64(seed), joinSettings: settings,
                                 startingWith: (id: id, reversed: reversed)) != nil
            }
            marks.set(index, reversed ? 1 : 0, works)
        }
        for i in 0..<count { graph.stretches[i].loops = marks.values[i] }
        // Sorted keys, so the same map always gives the same bytes (the default key order can differ between processes).
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(graph).write(to: city.appendingPathComponent(StreetGraph.fileName))
        let any = graph.stretches.filter(\.canStartAny).count
        print("loops: \(any) of \(count) stretches can start a loop (forward \(marks.values.filter { $0[0] }.count), reversed \(marks.values.filter { $0[1] }.count))")
    } catch {
        fail("gullfire-pack loops: \(error)", status: 1)
    }
    exit(0)
}
let directory = URL(fileURLWithPath: arguments[1], isDirectory: true)

// The excluded name words come from the shipped recipe list, so packing never runs without the filter.
let recipesURL = ProcessInfo.processInfo.environment["GULLFIRE_RECIPES"].map { URL(fileURLWithPath: $0) }
    ?? URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Recipes/recipes.json")
let excludedNames: [String]
do {
    excludedNames = try RecipeList.load(recipesURL).excludedNames ?? []
} catch {
    fail("gullfire-pack: cannot read the excluded names from \(recipesURL.path): \(error)", status: 1)
}

if arguments[1] == "labels" {
    // The label data for a built package: map.bin (roads by level and tier) and labels.json (street, landmark and
    // area names), from the kept raw data only. Adds two files; manifest.json is not changed.
    guard arguments.count == 3 else { fail("usage: gullfire-pack labels <city-directory>", status: 2) }
    let city = URL(fileURLWithPath: arguments[2], isDirectory: true)
    let started = Date()
    do {
        let r = try LabelBuilder.build(cityDirectory: city, excludedNames: excludedNames, progress: { _ in })
        let seconds = Date().timeIntervalSince(started)
        print("map.bin: \(r.mapBytes) bytes, \(r.roadFeatures) road features")
        for (level, counts) in r.segments.enumerated() {
            let tolerance = MapRoads.levelTolerancesM[level]
            let perTier = counts.map(String.init).joined(separator: " / ")
            print("  level \(Int(tolerance)) m: tiers 0 / 1 / 2 segments \(perTier), total \(counts.reduce(0, +))")
        }
        print("labels.json: \(r.labelsBytes) bytes")
        print("  streets \(r.streetRecords) (tier 0 / 1 / 2: \(r.streetRecordsByTier.map(String.init).joined(separator: " / "))), excluded names \(r.excludedStreetNames)")
        print("  landmarks \(r.landmarkRecords), areas \(r.areaRecords)")
        print("  places \(r.placeRecords), border runs \(r.borderRuns), home \(r.home ?? "none")")
        print(String(format: "time %.1f s", seconds))
    } catch {
        fail("gullfire-pack labels: \(error)", status: 1)
    }
    exit(0)
}

do {
    let m = try PackageWriter.write(cityDirectory: directory, outOfCore: ProcessInfo.processInfo.environment["GULLFIRE_OUT_OF_CORE"] == "1",
                                    excludedNames: excludedNames)
    print("city \(m.name): \(m.solidCount) solids, \(m.solidTriangleCount) triangles")
    print("segments \(m.segmentCount): " + m.lineGroups.map { "\($0.name) \($0.count)" }.joined(separator: ", "))
    print("heights: measured \(m.heights.measured), floors \(m.heights.floors), default \(m.heights.defaulted)")
    print("obstacle grid \(m.obstacleGrid.cols) x \(m.obstacleGrid.rows) at \(m.obstacleGrid.cellSizeM) m")
    if let t = m.tiles {
        print("tiles: \(t.entries.count) of \(t.cols) x \(t.rows) at \(t.sizeM) m")
    }
} catch {
    fail("gullfire-pack: \(error)", status: 1)
}

struct RiverChains: Decodable {
    struct Chain: Decodable { let points: [[Double]] }
    let chains: [Chain]
    /// Present when the city config names its river (Vienna); absent for Chicago.
    let path: [[Double]]?
    let returnShift: [Double]?
}
