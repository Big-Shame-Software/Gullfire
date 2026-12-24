import Foundation
import simd
import Testing
@testable import GullfireKit

/// Valley routes and the path graph the terrain packer makes (TM4). The fixture is a closed-form map 12 km square with two
/// valleys running north-south either side of a ridge that dies away at both ends, so a loop can go down one valley and up
/// the other. Each test packs its own copy into the temporary directory and removes it.
@Suite("Terrain routes")
struct TerrainRoutesTests {
    static func smoothstep(_ t: Double) -> Double { let u = min(max(t, 0), 1); return u * u * (3 - 2 * u) }

    /// Metres of height at (east, north) from the map's centre.
    static func valleyHeight(_ x: Double, _ y: Double) -> Float {
        let rim = 500 * smoothstep((max(abs(x), abs(y)) - 3500) / 2500)
        let ridge = 350 * exp(-pow(x / 900, 2)) * exp(-pow(y / 3200, 4))
        let valleys = -160 * (exp(-pow((x - 2400) / 650, 2)) + exp(-pow((x + 2400) / 650, 2)))
        let fall = 0.03 * (y + 6000)
        return Float(300 + rim + ridge + valleys + fall)
    }

    static func packValleys(_ root: URL) throws -> TerrainWriterTests.Packed {
        try TerrainWriterTests.pack(root, cols: 201, rows: 201, cellSizeM: 60, minEast: -6000, minNorth: -6000,
                                    height: valleyHeight)
    }

    /// One shared pack for the tests that only read it (making the routes flies them headless, which is slow in a debug build).
    /// Removed when the test process exits.
    static let sharedRoot: URL = {
        let root = TerrainWriterTests.makeRoot()
        atexit { try? FileManager.default.removeItem(at: TerrainRoutesTests.sharedRoot) }
        return root
    }()
    static let shared: Result<TerrainWriterTests.Packed, Error> = Result { try packValleys(sharedRoot) }

    @Test("the packer writes one to three valley routes and the manifest lists them")
    func writesRoutes() throws {
        let p = try Self.shared.get()
        let routes = try #require(p.manifest.routes)
        #expect((1...3).contains(routes.count))
        for (i, r) in routes.enumerated() {
            #expect(r.key == "valley-\(i + 1)")
            #expect(!r.name.isEmpty)
            #expect(FileManager.default.fileExists(atPath: p.url("routes/\(r.key).json").path))
        }
        #expect(Set(routes.map(\.name)).count == routes.count)
        // The manifest on disk says the same.
        let onDisk = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: p.url("manifest.json")))
        #expect(onDisk.routes == routes)
    }

    @Test("each route loads, is a closed loop of at least 4 waypoints under the ceiling, and flies with 0 nudges")
    func routesFlyClean() throws {
        let p = try Self.shared.get()
        let package = try CityPackage.openTerrain(directory: p.out)
        let tuning = FlightTuning.forMap(package.manifest)
        let ceiling = try #require(package.manifest.ceilingM)
        for entry in try #require(p.manifest.routes) {
            let url = p.url("routes/\(entry.key).json")
            let file = try JSONDecoder().decode(RouteFile.self, from: Data(contentsOf: url))
            #expect(file.closed)
            #expect(file.waypoints.count >= 4)
            #expect(file.waypoints.count <= 40 + 8)
            #expect(file.waypoints.allSatisfy { $0.alt < ceiling })
            // Consecutive waypoints are well apart.
            for k in 0..<file.waypoints.count {
                let a = file.waypoints[k], b = file.waypoints[(k + 1) % file.waypoints.count]
                #expect(hypot(a.east - b.east, a.north - b.north) >= 300, "\(entry.key) waypoint \(k)")
            }
            // As loaded, and as prepared (the app may do either): clear of the ground and flown with 0 nudges.
            let loaded = try Route.load(url)
            for route in [loaded, loaded.prepared(obstacles: package)] {
                for s in route.samples {
                    #expect(s.altitude >= Double(package.obstacleHeight(east: s.east, north: s.north)) + 30, "\(entry.key)")
                }
                let report = DryRun.fly(route: route, obstacles: package, extent: package.manifest.extentM, tuning: tuning)
                #expect(report.nudges == 0, "\(entry.key)")
            }
        }
    }

    @Test("the headless flight does see the ground: the same loop 150 m lower is nudged")
    func loweredRouteIsNudged() throws {
        let p = try Self.shared.get()
        let package = try CityPackage.openTerrain(directory: p.out)
        let tuning = FlightTuning.forMap(package.manifest)
        let key = try #require(p.manifest.routes?.first?.key)
        var file = try JSONDecoder().decode(RouteFile.self, from: Data(contentsOf: p.url("routes/\(key).json")))
        for k in file.waypoints.indices { file.waypoints[k].alt -= 150 }
        let report = DryRun.fly(route: Route(file: file), obstacles: package, extent: package.manifest.extentM, tuning: tuning)
        #expect(report.nudges > 0 || !report.avoidanceEvents.isEmpty)
    }

    @Test("streets.json parses, and its stretches are gentle ground at the right size")
    func pathGraphIsGentle() throws {
        let p = try Self.shared.get()
        let graph = try #require(try StreetGraph.load(from: p.out))
        #expect(graph.format == 1)
        #expect(graph.spacing == TerrainRoutes.graphSpacingM)
        #expect(graph.stretches.count >= 10)
        #expect(Set(graph.stretches.map(\.id)).count == graph.stretches.count)
        let posts = p.posts
        for s in graph.stretches {
            #expect(["valley", "bench"].contains(s.streetClass))
            #expect(s.names.isEmpty)
            #expect(s.loops == nil)
            #expect(s.length >= 399 && s.length <= 3001, "\(s.id) \(s.length)")
            let line = s.polyline
            #expect(line.count >= 40)
            // Gentle: the ground changes by less than 0.35 per metre along the line at 100 m steps, nearly everywhere.
            var steep = 0, steps = 0
            var i = 0
            while i + 10 < line.count {
                let a = line[i], b = line[i + 10]
                let ha = posts.withUnsafeBufferPointer {
                    TerrainWriter.surfaceHeight($0.baseAddress!, rebase: p.rebase, cols: p.cols, rows: p.rows, cellSizeM: p.cellSizeM,
                                                x: a.x - p.minEast, y: a.y - p.minNorth)
                }
                let hb = posts.withUnsafeBufferPointer {
                    TerrainWriter.surfaceHeight($0.baseAddress!, rebase: p.rebase, cols: p.cols, rows: p.rows, cellSizeM: p.cellSizeM,
                                                x: b.x - p.minEast, y: b.y - p.minNorth)
                }
                steps += 1
                if abs(Double(hb - ha)) / simd_distance(a, b) > 0.35 { steep += 1 }
                i += 10
            }
            #expect(Double(steep) <= 0.1 * Double(steps), "\(s.id): \(steep) of \(steps) steps steep")
        }
    }

    @Test("the routes and the path graph are the same bytes on every pack")
    func deterministic() throws {
        let rootB = TerrainWriterTests.makeRoot()
        defer { TerrainWriterTests.remove(rootB) }
        let a = try Self.shared.get(), b = try Self.packValleys(rootB)
        let names = ["manifest.json", "streets.json"] + (a.manifest.routes ?? []).map { "routes/\($0.key).json" }
        #expect(names.count >= 3)
        for name in names {
            #expect(try Data(contentsOf: a.url(name)) == Data(contentsOf: b.url(name)), "\(name)")
        }
        #expect(a.manifest.routes == b.manifest.routes)
    }

    @Test("the catalog lists a Country map's routes by the manifest's list, with their names")
    func catalogListsRoutes() throws {
        let root = TerrainWriterTests.makeRoot(); defer { TerrainWriterTests.remove(root) }
        let shared = try Self.shared.get()
        // A copy, since the test removes a route file.
        let copy = root.appendingPathComponent("copy", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: shared.out, to: copy)
        let p = TerrainWriterTests.Packed(out: copy, manifest: shared.manifest, posts: [], cols: shared.cols, rows: shared.rows,
                                          cellSizeM: shared.cellSizeM, minEast: shared.minEast, minNorth: shared.minNorth,
                                          rebase: shared.rebase)
        let entry = try #require(CityCatalog.describe(p.out))
        let listed = try #require(p.manifest.routes)
        #expect(entry.family == .country)
        #expect(entry.routeKeys == listed.map(\.key))
        #expect(entry.routeNames == Dictionary(uniqueKeysWithValues: listed.map { ($0.key, $0.name) }))
        // A route the manifest lists whose file is gone is not offered.
        try FileManager.default.removeItem(at: p.url("routes/\(listed[0].key).json"))
        let fewer = try #require(CityCatalog.describe(p.out))
        #expect(fewer.routeKeys == listed.dropFirst().map(\.key))
        #expect(fewer.routeNames[listed[0].key] == nil)
    }

    @Test("a map too small for a loop gets no routes and no files, as before")
    func smallMapHasNoRoutes() throws {
        let root = TerrainWriterTests.makeRoot(); defer { TerrainWriterTests.remove(root) }
        let p = try TerrainWriterTests.packMain(root)
        #expect(p.manifest.routes == [])
        #expect(!FileManager.default.fileExists(atPath: p.url("routes").path))
        #expect(!FileManager.default.fileExists(atPath: p.url("streets.json").path))
        let entry = try #require(CityCatalog.describe(p.out))
        #expect(entry.routeKeys.isEmpty)
        #expect(entry.routeNames.isEmpty)
    }

    @Test("a flat map gets a clean route set or none, never a bad one")
    func flatMap() throws {
        let root = TerrainWriterTests.makeRoot(); defer { TerrainWriterTests.remove(root) }
        let p = try TerrainWriterTests.pack(root, cols: 161, rows: 161, cellSizeM: 75, minEast: -6000, minNorth: -6000) { _, _ in 100 }
        let package = try CityPackage.openTerrain(directory: p.out)
        let tuning = FlightTuning.forMap(package.manifest)
        for entry in p.manifest.routes ?? [] {
            let route = try Route.load(p.url("routes/\(entry.key).json"))
            let report = DryRun.fly(route: route, obstacles: package, extent: package.manifest.extentM, tuning: tuning)
            #expect(report.nudges == 0)
        }
    }
}

/// The opt-in canyon route (TM5c): `raw/height.json` may hold `"routes": {"canyon": true}`.
@Suite("Terrain canyon route")
struct TerrainCanyonRouteTests {
    /// A plateau 600 m high cut by a winding canyon (300 m deep, walls about 1.5 km across) that runs west to east and
    /// falls towards the east.
    static func canyonHeight(_ x: Double, _ y: Double) -> Float {
        let centre = 1000 * sin(2 * Double.pi * x / 9000)
        let d = abs(y - centre)
        let wall = TerrainRoutesTests.smoothstep((d - 200) / 1500)
        return Float(300 + 300 * wall - 0.004 * x)
    }

    /// Packs `height` into `root`, with `routes` written into raw/height.json when given (a JSON object text).
    static func pack(_ root: URL, routes: String?, cols: Int, rows: Int, cellSizeM: Double, minEast: Double, minNorth: Double,
                     height: (Double, Double) -> Float) throws -> URL {
        var posts: [Float] = []
        for r in 0..<rows { for c in 0..<cols { posts.append(height(minEast + Double(c) * cellSizeM, minNorth + Double(r) * cellSizeM)) } }
        let raw = try TerrainWriterTests.writeRaw(root, posts: posts, cols: cols, rows: rows, cellSizeM: cellSizeM,
                                                  minEast: minEast, minNorth: minNorth)
        if let routes {
            let url = raw.appendingPathComponent("height.json")
            var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            object["routes"] = try JSONSerialization.jsonObject(with: Data(routes.utf8))
            try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: url)
        }
        let out = root.appendingPathComponent("out", isDirectory: true)
        _ = try TerrainWriter.write(rawDirectory: raw, outputDirectory: out)
        return out
    }

    static func files(_ directory: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        let base = directory.standardizedFileURL.path
        for case let url as URL in try #require(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey])) {
            guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { continue }
            out[String(url.standardizedFileURL.path.dropFirst(base.count))] = try Data(contentsOf: url)
        }
        return out
    }

    @Test("\"routes\": {\"canyon\": false} packs the same bytes as no routes field")
    func canyonOffIsIdentical() throws {
        let a = TerrainWriterTests.makeRoot(), b = TerrainWriterTests.makeRoot()
        defer { TerrainWriterTests.remove(a); TerrainWriterTests.remove(b) }
        let without = try Self.pack(a, routes: nil, cols: 101, rows: 101, cellSizeM: 120, minEast: -6000, minNorth: -6000,
                                    height: TerrainRoutesTests.valleyHeight)
        let off = try Self.pack(b, routes: "{\"canyon\": false}", cols: 101, rows: 101, cellSizeM: 120, minEast: -6000,
                                minNorth: -6000, height: TerrainRoutesTests.valleyHeight)
        let x = try Self.files(without), y = try Self.files(off)
        #expect(x.keys.sorted() == y.keys.sorted())
        #expect(x.keys.contains("/manifest.json"))
        for (name, data) in x { #expect(data == y[name], "\(name)") }
        #expect(!x.keys.contains("/routes/canyon.json"))
    }

    @Test("canyon on gives a first route 'Canyon run' that is closed, passes the checks and runs over the canyon floor")
    func canyonRoute() throws {
        let root = TerrainWriterTests.makeRoot(); defer { TerrainWriterTests.remove(root) }
        let out = try Self.pack(root, routes: "{\"canyon\": true}", cols: 301, rows: 301, cellSizeM: 60, minEast: -9000,
                                minNorth: -9000, height: Self.canyonHeight)
        let package = try CityPackage.openTerrain(directory: out)
        let routes = try #require(package.manifest.routes)
        let first = try #require(routes.first)
        #expect(first.key == "canyon")
        #expect(first.name == "Canyon run")
        // The valley routes keep their own keys.
        for (i, r) in routes.dropFirst().enumerated() { #expect(r.key == "valley-\(i + 1)") }
        let url = out.appendingPathComponent("routes/canyon.json")
        let file = try JSONDecoder().decode(RouteFile.self, from: Data(contentsOf: url))
        #expect(file.closed)
        #expect(file.name == "Canyon run")
        let ceiling = try #require(package.manifest.ceilingM)
        #expect(file.waypoints.allSatisfy { $0.alt < ceiling })
        let tuning = FlightTuning.forMap(package.manifest)
        let loaded = try Route.load(url)
        #expect(loaded.length > TerrainRoutes.canyonMinLoopM)
        #expect(loaded.length <= TerrainRoutes.canyonMaxLoopM)
        for route in [loaded, loaded.prepared(obstacles: package)] {
            for s in route.samples {
                #expect(s.radius >= TerrainRoutes.minRadiusM)
                #expect(s.altitude >= Double(package.obstacleHeight(east: s.east, north: s.north)) + 30)
            }
            let report = DryRun.fly(route: route, obstacles: package, extent: package.manifest.extentM, tuning: tuning)
            #expect(report.nudges == 0)
        }
        // Most of it is flown over the canyon: the ground under it is more than 100 m below the plateau.
        let plateau = 600.0 - (300.0 - 0.004 * 9000)   // rebased: the lowest post is the floor at the east edge
        var over = 0
        for s in loaded.samples where Double(package.obstacleHeight(east: s.east, north: s.north)) < plateau - 100 { over += 1 }
        #expect(Double(over) / Double(loaded.count) > 0.35, "share over the canyon \(Double(over) / Double(loaded.count))")
    }
}
