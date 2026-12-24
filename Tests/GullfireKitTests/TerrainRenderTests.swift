import Foundation
import Metal
import Testing
import simd
@testable import GullfireKit

/// A terrain package drawn by the 3D renderer (TM2a; D-0094): the depth mesh, the contours and the dot field. Headless pixel
/// tests on a small deterministic map made here (no Chicago, no Python), plus a gated generator for stills of a real package.
///
/// The reference images in `TerrainReferences/` come from the Metal device of the machine that made them, and are compared with
/// the same rounding allowance as the culling tests, so they hold on this Mac's GPU and driver only: on another one, look at fresh renders and remake them. A missing reference fails, unless `GULLFIRE_TERRAIN_REFS_WRITE=1`, which
/// writes it (and passes): that is how the references are made, and how they are made again once their look has been approved anew.
@Suite("Terrain renders", .serialized, .enabled(if: MTLCreateSystemDefaultDevice() != nil))
struct TerrainRenderTests {
    static let width = 640, height = 360

    // MARK: The test map

    /// 4 x 4 km (east and north -2000 ... 2000), 25 m posts: a ridge across the north (east-west, peak 1200 m), a valley down
    /// the west (north-south, floor at 0 m), a basin in the south-east. A closed form, so the map is the same every run.
    static func raw(_ e: Double, _ n: Double) -> Float {
        let ridge = exp(-pow((n - 800) / 450, 2)) * (0.65 + 0.35 * cos(e / 500))
        let valley = exp(-pow((e + 600) / 220, 2))
        let basin = exp(-((e - 1000) * (e - 1000) + (n + 800) * (n + 800)) / (400 * 400))
        let ripple = 15 * sin(e / 137) * cos(n / 191)
        return Float(max(0, 400 + 800 * ridge - 400 * valley - 300 * basin + ripple))
    }

    /// The map, packed once for the run into a temporary folder (about 6 MB, left to the system's temporary-file cleanup).
    static let map: (directory: URL, rebase: Float) = {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TerrainRenderTests-\(UUID().uuidString)", isDirectory: true)
        let packed = try! TerrainWriterTests.pack(root, cols: 161, rows: 161, cellSizeM: 25, minEast: -2000, minNorth: -2000,
                                                  height: { raw($0, $1) })
        return (packed.out, packed.rebase)
    }()

    /// Two 1 km ramps for the line brightness test, each crossing one contour level across its middle (east 0): one at level 250
    /// (an index line) and one at level 350 (an ordinary contour).
    static func ramp(base: Float) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TerrainRenderTests-ramp-\(UUID().uuidString)", isDirectory: true)
        let packed = try TerrainWriterTests.pack(root, cols: 41, rows: 41, cellSizeM: 25, minEast: -500, minNorth: -500,
                                                 height: { e, _ in base + 0.04 * Float(e + 500) })
        return packed.out
    }

    /// Rebased ground height at a point (the closed form at a post; the mesh is exact on posts).
    static func ground(_ e: Double, _ n: Double) -> Float { raw(e, n) - map.rebase }

    // MARK: Cameras

    /// Low in the valley, about 100 m above its floor, looking up it (north).
    static var valleyCamera: Camera {
        let y = ground(-600, -1800) + 100
        return Camera(eye: SIMD3(-600, y, 1800), target: SIMD3(-600, y + 40, -400), fovDegrees: 55)
    }
    /// High over the range, 2500 m up, looking 25 degrees down at the ridge from the south.
    static var rangeCamera: Camera {
        let drop = Float(tan(25.0 * Double.pi / 180))
        let target = SIMD3<Float>(0, 400, -800)
        let run = (2500 - target.y) / drop
        return Camera(eye: SIMD3(0, 2500, target.z + run), target: target, fovDegrees: 55)
    }
    /// Straight down over the whole map, narrow field of view; the target is slightly north so north is up.
    static var mapCamera: Camera {
        Camera(eye: SIMD3(0, 31_000, 0), target: SIMD3(0, 0, -100), fovDegrees: 8)
    }
    static var views: [(name: String, camera: Camera)] {
        [("valley", valleyCamera), ("range", rangeCamera), ("map", mapCamera)]
    }

    static func make(_ directory: URL, width: Int = width, height: Int = height) throws -> Renderer {
        try Renderer(city: CityPackage.openTerrain(directory: directory), width: width, height: height)
    }

    static func render(_ r: Renderer, _ camera: Camera, drawHidden: Bool = true) throws -> [UInt8] {
        try r.render(camera: camera, palette: .standard, drawHidden: drawHidden)
        return r.pixels()
    }

    /// Pixels whose green byte is above a small floor (BGRA: index 1 of each four).
    static func lit(_ p: [UInt8]) -> Int {
        var n = 0
        var i = 1
        while i < p.count { if p[i] > 16 { n += 1 }; i += 4 }
        return n
    }
    static func greenSum(_ p: [UInt8]) -> Int {
        var s = 0
        var i = 1
        while i < p.count { s += Int(p[i]); i += 4 }
        return s
    }
    static func greenMax(_ p: [UInt8]) -> Int {
        var m = 0
        var i = 1
        while i < p.count { m = max(m, Int(p[i])); i += 4 }
        return m
    }

    static let referenceDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("TerrainReferences", isDirectory: true)

    // MARK: Tests

    @Test("each view matches its reference image")
    func viewsMatchReferences() throws {
        let renderer = try Self.make(Self.map.directory)
        let writing = ProcessInfo.processInfo.environment["GULLFIRE_TERRAIN_REFS_WRITE"] == "1"
        for (name, camera) in Self.views {
            let pixels = try Self.render(renderer, camera)
            let url = Self.referenceDirectory.appendingPathComponent("\(name).png")
            if !FileManager.default.fileExists(atPath: url.path) {
                if writing {
                    try FileManager.default.createDirectory(at: Self.referenceDirectory, withIntermediateDirectories: true)
                    try Image.writePNG(bgra: pixels, width: Self.width, height: Self.height, to: url)
                    continue
                }
                Issue.record("no reference image \(name).png; make it with GULLFIRE_TERRAIN_REFS_WRITE=1")
                continue
            }
            let reference = try Image.readBGRA(from: url)
            #expect(reference.width == Self.width && reference.height == Self.height, "\(name): reference size")
            let d = CullingTests.difference(pixels, reference.pixels)
            #expect(pixels.count == reference.pixels.count && d.large == 0 && d.byOne <= CullingTests.roundingAllowance,
                    "\(name): \(d.large) bytes differ by more than 1, \(d.byOne) by 1, of \(pixels.count)")
        }
    }

    @Test("contours are drawn in every view")
    func contoursAreDrawn() throws {
        let renderer = try Self.make(Self.map.directory)
        let minimum = ["valley": 500, "range": 3000, "map": 3000]
        for (name, camera) in Self.views {
            let n = Self.lit(try Self.render(renderer, camera))
            #expect(n >= minimum[name]!, "\(name): only \(n) lit pixels")
        }
    }

    @Test("an index line is brighter than a contour line")
    func indexLinesAreBrighter() throws {
        let index = try Self.ramp(base: 230), contour = try Self.ramp(base: 330)
        defer {
            // The ramps' roots (`out` is inside each).
            try? FileManager.default.removeItem(at: index.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: contour.deletingLastPathComponent())
        }
        // The ramps really have one group each.
        let a = try CityPackage.openTerrain(directory: index).manifest.terrainLines!
        let b = try CityPackage.openTerrain(directory: contour).manifest.terrainLines!
        #expect(a.map(\.name) == ["contour", "index"] && a[0].count == 0 && a[1].count > 0)
        #expect(b[0].count > 0 && b[1].count == 0)
        let camera = Camera(eye: SIMD3(60, 120, 250), target: SIMD3(0, 0, -100))
        let ri = try Self.make(index), rc = try Self.make(contour)
        // The dots at full lightness (E7) would match the index lines' brightness: dim them so that the lines decide the maximum.
        ri.terrainDotLightness = TerrainStyle.dotLightnessDim
        rc.terrainDotLightness = TerrainStyle.dotLightnessDim
        let pi = try Self.render(ri, camera), pc = try Self.render(rc, camera)
        #expect(Self.greenMax(pi) > Self.greenMax(pc), "max green: index \(Self.greenMax(pi)), contour \(Self.greenMax(pc))")
        #expect(Self.greenSum(pi) > Self.greenSum(pc) * 3 / 2, "green sum: index \(Self.greenSum(pi)), contour \(Self.greenSum(pc))")
    }

    @Test("the near ground hides the lines behind it")
    func nearGroundHidesFarLines() throws {
        let renderer = try Self.make(Self.map.directory)
        let camera = Self.valleyCamera
        let withGround = Self.lit(try Self.render(renderer, camera, drawHidden: true))
        let without = Self.lit(try Self.render(renderer, camera, drawHidden: false))
        #expect(without > withGround, "with the ground \(withGround) lit pixels, without \(without)")
    }

    @Test("the dot lightness changes only the dots")
    func dotLightness() throws {
        let renderer = try Self.make(Self.map.directory)
        for (name, camera) in Self.views {
            renderer.terrainDotLightness = TerrainStyle.dotLightnessDim
            let dim = try Self.render(renderer, camera)
            renderer.terrainDotLightness = TerrainStyle.dotLightness
            let bright = try Self.render(renderer, camera)
            var brighter = 0, dimmer = 0
            var i = 1
            while i < dim.count {
                if bright[i] > dim[i] { brighter += 1 } else if bright[i] < dim[i] { dimmer += 1 }
                i += 4
            }
            #expect(dimmer == 0, "\(name): \(dimmer) pixels got dimmer")
            #expect(brighter >= (name == "map" ? 200 : 100), "\(name): only \(brighter) pixels got brighter")
        }
    }

    @Test("culled and unculled frames match")
    func culledMatchesUnculled() throws {
        let renderer = try Self.make(Self.map.directory)
        var someCulled = false
        for (name, camera) in Self.views {
            renderer.culling = false
            let full = try Self.render(renderer, camera)
            renderer.culling = true
            let culled = try Self.render(renderer, camera)
            if renderer.lastTilesDrawn < renderer.lastTilesTotal { someCulled = true }
            let d = CullingTests.difference(full, culled)
            #expect(d.large == 0 && d.byOne <= CullingTests.roundingAllowance,
                    "\(name): \(d.large) bytes differ by more than 1, \(d.byOne) by 1")
        }
        #expect(someCulled, "no view culled a tile")
    }

    @Test("openTerrain and open each refuse the other kind; a short points file is refused")
    func openRefusals() throws {
        let terrain = Self.map.directory
        let package = try CityPackage.openTerrain(directory: terrain)
        #expect(package.isTerrain)
        let counts = Dictionary(uniqueKeysWithValues: package.manifest.files.map { ($0.name, $0.count) })
        #expect(package.points?.count == counts["points.bin"]! * 16 && counts["points.bin"]! > 0)
        #expect(package.mapPoints?.count == counts["mappoints.bin"]! * 16 && counts["mappoints.bin"]! > 0)
        // `open` refuses format 2.
        #expect(throws: PackageError.unsupportedFormat(2)) { _ = try CityPackage.open(directory: terrain) }

        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("TerrainRenderTests-open-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        /// A copy of the package's folder (links to its files) whose manifest is changed by `edit`, and whose named file may be replaced.
        func variant(_ name: String, replace: [String: Data] = [:], edit: (inout [String: Any]) -> Void) throws -> URL {
            let dir = scratch.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for file in ["solids.bin", "lines.bin", "obstacles.bin", "points.bin", "mappoints.bin"] {
                if let data = replace[file] {
                    try data.write(to: dir.appendingPathComponent(file))
                } else {
                    try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent(file),
                                                               withDestinationURL: terrain.appendingPathComponent(file))
                }
            }
            var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: terrain.appendingPathComponent("manifest.json"))) as? [String: Any])
            edit(&json)
            try JSONSerialization.data(withJSONObject: json).write(to: dir.appendingPathComponent("manifest.json"))
            return dir
        }
        // A city's manifest (format 1, no kind) and a format 2 without the kind are both refused.
        let city = try variant("city") { $0["formatVersion"] = 1; $0["kind"] = nil }
        #expect(throws: PackageError.unsupportedFormat(1)) { _ = try CityPackage.openTerrain(directory: city) }
        let noKind = try variant("nokind") { $0["kind"] = nil }
        #expect(throws: PackageError.unsupportedFormat(2)) { _ = try CityPackage.openTerrain(directory: noKind) }
        // A short points.bin (and mappoints.bin) is a size mismatch.
        let shortPoints = try variant("short-points", replace: ["points.bin": try Data(contentsOf: terrain.appendingPathComponent("points.bin")).dropLast(16)]) { _ in }
        #expect(throws: PackageError.sizeMismatch(file: "points.bin", expected: counts["points.bin"]! * 16, actual: counts["points.bin"]! * 16 - 16)) {
            _ = try CityPackage.openTerrain(directory: shortPoints)
        }
        let shortMap = try variant("short-map", replace: ["mappoints.bin": Data(count: 8)]) { _ in }
        #expect(throws: PackageError.sizeMismatch(file: "mappoints.bin", expected: counts["mappoints.bin"]! * 16, actual: 8)) {
            _ = try CityPackage.openTerrain(directory: shortMap)
        }
    }

    @Test("with a draw distance, the dots stop where the ground does")
    func dotsStopAtTheDrawDistance() throws {
        // Top-down over the whole map, with a draw distance that keeps only the middle: no dot may stay lit where every line
        // and every tile is gone. Lightness 1 for the dots makes them easy to see.
        let renderer = try Self.make(Self.map.directory)
        renderer.terrainDotLightness = TerrainStyle.dotLightness
        let camera = Camera(eye: SIMD3(0, 6000, 0), target: SIMD3(0, 0, -100), fovDegrees: 40)
        let all = Self.lit(try Self.render(renderer, camera))
        renderer.drawDistance = 6500
        let near = Self.lit(try Self.render(renderer, camera))
        renderer.drawDistance = 4000   // the eye is at least 4800 m above every point of the ground: nothing is in reach
        let none = Self.lit(try Self.render(renderer, camera))
        #expect(all > near && near > 0, "lit pixels: no draw distance \(all), 6500 m \(near)")
        #expect(none == 0, "lit pixels with nothing in reach: \(none)")
    }

    @Test("openTerrain refuses a bad terrain line table")
    func badTerrainLinesAreRefused() throws {
        let terrain = Self.map.directory
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("TerrainRenderTests-lines-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        func variant(_ name: String, edit: (inout [String: Any]) -> Void) throws -> URL {
            let dir = scratch.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for file in ["solids.bin", "lines.bin", "obstacles.bin", "points.bin", "mappoints.bin"] {
                try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent(file),
                                                           withDestinationURL: terrain.appendingPathComponent(file))
            }
            var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: terrain.appendingPathComponent("manifest.json"))) as? [String: Any])
            edit(&json)
            try JSONSerialization.data(withJSONObject: json).write(to: dir.appendingPathComponent("manifest.json"))
            return dir
        }
        let missing = try variant("missing") { $0["terrainLines"] = nil }
        #expect(throws: PackageError.badTerrainLines) { _ = try CityPackage.openTerrain(directory: missing) }
        let tooMany = try variant("too-many") { json in
            let one: [String: Any] = ["name": "contour", "first": 0, "count": 0]
            json["terrainLines"] = Array(repeating: one, count: 6)
        }
        #expect(throws: PackageError.badTerrainLines) { _ = try CityPackage.openTerrain(directory: tooMany) }
        let pastEnd = try variant("past-end") { json in
            var groups = json["terrainLines"] as! [[String: Any]]
            groups[1]["count"] = (groups[1]["count"] as! Int) + 1
            json["terrainLines"] = groups
        }
        #expect(throws: PackageError.badTerrainLines) { _ = try CityPackage.openTerrain(directory: pastEnd) }
        // The unedited manifest still opens.
        _ = try CityPackage.openTerrain(directory: try variant("same") { _ in })
    }

    @Test("the terrain draw distance skips the area rule")
    func terrainDistance() {
        // 256 km2 is over the city area rule, but a terrain map is exempt from it.
        #expect(DrawDistancePolicy.distance(areaKm2: 256, segments: 200_000) == 5000)
        #expect(DrawDistancePolicy.terrainDistance(segments: 200_000) == nil)
        #expect(DrawDistancePolicy.terrainDistance(segments: 1_500_000) == nil)
        #expect(DrawDistancePolicy.terrainDistance(segments: 2_000_000) == 5000)
        // The override: above 0 is used as given, 0 or less turns it off.
        #expect(DrawDistancePolicy.terrainDistance(segments: 200_000, override: 3000) == 3000)
        #expect(DrawDistancePolicy.terrainDistance(segments: 2_000_000, override: 0) == nil)
        #expect(DrawDistancePolicy.terrainDistance(segments: 2_000_000, override: -1) == nil)
    }
}
