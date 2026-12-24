#if DEBUG
import Foundation
import Metal
import Testing
import simd
@testable import GullfireKit

/// The TM2b demo: water, a snow line and a tree line on a real terrain package, as headless stills, for the owner to choose from.
/// Nothing here ships. Gated: needs `GULLFIRE_TERRAIN_DEMO_DIR` (an existing or new folder) and `GULLFIRE_TERRAIN_PACKAGE` (a terrain
/// package's folder with its `raw/height.f32` and `raw/height.json` beside it). `GULLFIRE_TERRAIN_VALLEY=east,north,headingDeg`
/// places the low camera as in `TerrainStillsTests` (default -700,3800,330).
///
/// Each picture is several renders of the same view, each from a scratch package that differs from the real one in only a few files
/// (its solids clamped to a water level, its lines filtered by height, its dots replaced), combined by the per-pixel maximum, as the
/// line and dot pipelines already blend. One hue only: the layers differ in lightness, size, pattern and density.
@Suite("Terrain demo", .serialized, .enabled(if: DemoGate.on))
struct TerrainDemoTests {
    // MARK: What the demo uses

    static let w = 2560, h = 1440
    /// Water surface levels in metres (rebased ground height, min 0): a small lake in the lowest basins, a bigger one, a flooded valley.
    static let waterLevels: [Float] = [8, 45, 160]
    /// The snow line and the tree line, as shares of the highest ground.
    static let snowShare: Float = 0.70, treeShare: Float = 0.45

    /// One render: a scratch package built from the real one, the dot lightness and an optional line style.
    struct Pass {
        enum Lines { case all, none, above(Float) }
        var clamp: Float?              // solids clamped up to this height (the water surface), nil for the real ground
        var lines: Lines = .all
        var points: [SIMD4<Float>]     // x, y(up), z(-north), size 0...1
        var dots: Float = TerrainStyle.dotLightness
        var style: [(lightness: Float, width: Float)]?
    }

    final class Context {
        let package: CityPackage
        let scratch: URL
        let heights: [Float]
        let cols: Int, rows: Int
        let minEast: Double, minNorth: Double, cell: Double
        let maxHeight: Float
        let points: [SIMD4<Float>]
        var clamped: [Float: URL] = [:]
        var counter = 0

        init(package: CityPackage, scratch: URL) throws {
            self.package = package
            self.scratch = scratch
            let raw = package.directory.appendingPathComponent("raw")
            let info = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: raw.appendingPathComponent("height.json"))) as? [String: Any])
            cols = info["cols"] as! Int
            rows = info["rows"] as! Int
            minEast = info["minEast"] as! Double
            minNorth = info["minNorth"] as! Double
            cell = info["cellSizeM"] as! Double
            let data = try Data(contentsOf: raw.appendingPathComponent("height.f32"))
            var all = [Float](repeating: 0, count: data.count / 4)
            _ = all.withUnsafeMutableBytes { data.copyBytes(to: $0) }
            let low = all.min() ?? 0
            #expect(low == 0, "the demo expects a rebase of 0 (lowest ground 0 m)")
            heights = all
            maxHeight = all.max() ?? 1
            points = Context.readPoints(package.points ?? Data())
        }

        static func readPoints(_ data: Data) -> [SIMD4<Float>] {
            (0..<(data.count / 16)).map { i in
                data.withUnsafeBytes { r in
                    SIMD4(r.loadUnaligned(fromByteOffset: i * 16, as: Float.self), r.loadUnaligned(fromByteOffset: i * 16 + 4, as: Float.self),
                          r.loadUnaligned(fromByteOffset: i * 16 + 8, as: Float.self), r.loadUnaligned(fromByteOffset: i * 16 + 12, as: Float.self))
                }
            }
        }

        func post(_ c: Int, _ r: Int) -> Float { heights[min(max(r, 0), rows - 1) * cols + min(max(c, 0), cols - 1)] }

        /// Bilinear ground height at a point.
        func ground(_ east: Double, _ north: Double) -> Float {
            let fc = (east - minEast) / cell, fr = (north - minNorth) / cell
            let c = Int(fc.rounded(.down)), r = Int(fr.rounded(.down))
            let tx = Float(fc - Double(c)), ty = Float(fr - Double(r))
            let a = post(c, r) * (1 - tx) + post(c + 1, r) * tx
            let b = post(c, r + 1) * (1 - tx) + post(c + 1, r + 1) * tx
            return a * (1 - ty) + b * ty
        }

        func point(_ east: Double, _ north: Double, y: Float? = nil, size: Float) -> SIMD4<Float> {
            SIMD4(Float(east), y ?? ground(east, north), Float(-north), size)
        }

        /// A square grid of dots, `spacing` metres apart, where `keep(height)` holds, sized by height (as the real field's) unless `size` is given.
        func grid(spacing: Double, keep: (Float) -> Bool, size: ((Float) -> Float)? = nil) -> [SIMD4<Float>] {
            var out: [SIMD4<Float>] = []
            let east = Double(cols - 1) * cell, north = Double(rows - 1) * cell
            var n = 0.0
            while n <= north {
                var e = 0.0
                while e <= east {
                    let y = ground(minEast + e, minNorth + n)
                    if keep(y) { out.append(point(minEast + e, minNorth + n, size: size?(y) ?? y / maxHeight)) }
                    e += spacing
                }
                n += spacing
            }
            return out
        }

        /// Dots along the waterline at `level`: one at the middle of each marching-squares segment (25 to 35 m apart on 25 m posts).
        func shore(level: Float) -> [SIMD4<Float>] {
            var out: [SIMD4<Float>] = []
            for r in 0..<(rows - 1) {
                for c in 0..<(cols - 1) {
                    let corners = [(c, r), (c + 1, r), (c + 1, r + 1), (c, r + 1)]
                    var crossings: [SIMD2<Double>] = []
                    for k in 0..<4 {
                        let (c0, r0) = corners[k], (c1, r1) = corners[(k + 1) % 4]
                        let a = post(c0, r0) - level, b = post(c1, r1) - level
                        guard (a < 0) != (b < 0) else { continue }
                        let t = Double(a / (a - b))
                        crossings.append(SIMD2(minEast + (Double(c0) + t * Double(c1 - c0)) * cell, minNorth + (Double(r0) + t * Double(r1 - r0)) * cell))
                    }
                    var i = 0
                    while i + 1 < crossings.count {
                        let m = (crossings[i] + crossings[i + 1]) / 2
                        out.append(point(m.x, m.y, y: level, size: 0))
                        i += 2
                    }
                }
            }
            return out
        }

        /// A copy of the real solids with every vertex's height raised to at least `level`: the depth mesh becomes the water's surface.
        func clampedSolids(_ level: Float) throws -> URL {
            if let url = clamped[level] { return url }
            let url = scratch.appendingPathComponent("solids-\(Int(level)).bin")
            var floats = [Float](repeating: 0, count: package.solids.count / 4)
            _ = floats.withUnsafeMutableBytes { package.solids.copyBytes(to: $0) }
            var i = 1
            while i < floats.count { floats[i] = max(floats[i], level); i += 3 }
            try floats.withUnsafeBytes { Data($0) }.write(to: url)
            clamped[level] = url
            return url
        }

        /// Line segments (24 bytes each) of a group of lines.bin, kept by their height (a contour segment is level).
        func lines(group name: String, _ keep: (Float) -> Bool) -> Data {
            guard let g = package.manifest.terrainLines?.first(where: { $0.name == name }) else { return Data() }
            var out = Data()
            package.lines.withUnsafeBytes { raw in
                for i in g.first..<(g.first + g.count) {
                    let y = raw.loadUnaligned(fromByteOffset: i * 24 + 4, as: Float.self)
                    if keep(y) { out.append(Data(bytes: raw.baseAddress! + i * 24, count: 24)) }
                }
            }
            return out
        }

        /// A scratch package for a pass: the real obstacles, the pass's solids, lines and dots; no tiles (render with culling off).
        func build(_ pass: Pass) throws -> URL {
            counter += 1
            let dir = scratch.appendingPathComponent("pass-\(counter)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            func link(_ name: String, to target: URL) throws {
                try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent(name), withDestinationURL: target)
            }
            let real = package.directory
            try link("obstacles.bin", to: real.appendingPathComponent("obstacles.bin"))
            try link("solids.bin", to: try pass.clamp.map(clampedSolids) ?? real.appendingPathComponent("solids.bin"))
            let keep: (Float) -> Bool
            switch pass.lines {
            case .all: keep = { _ in true }
            case .none: keep = { _ in false }
            case .above(let level): keep = { $0 > level }
            }
            let contour = lines(group: "contour", keep), index = lines(group: "index", keep)
            // The renderer cannot wrap an empty file: a pass with no lines gets one unused segment, outside both groups.
            let pad = contour.isEmpty && index.isEmpty ? Data(count: 24) : Data()
            try (contour + index + pad).write(to: dir.appendingPathComponent("lines.bin"))
            let dots = pass.points.withUnsafeBytes { Data($0) }
            try dots.write(to: dir.appendingPathComponent("points.bin"))
            try Data().write(to: dir.appendingPathComponent("mappoints.bin"))
            var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: real.appendingPathComponent("manifest.json"))) as? [String: Any])
            let nc = contour.count / 24, ni = index.count / 24
            json["segmentCount"] = nc + ni + pad.count / 24
            json["terrainLines"] = [["name": "contour", "first": 0, "count": nc], ["name": "index", "first": nc, "count": ni]]
            json["tiles"] = nil
            var files = json["files"] as! [[String: Any]]
            for i in files.indices {
                switch files[i]["name"] as! String {
                case "lines.bin": files[i]["count"] = nc + ni + pad.count / 24; files[i]["bytes"] = (nc + ni) * 24 + pad.count
                case "points.bin": files[i]["count"] = pass.points.count; files[i]["bytes"] = pass.points.count * 16
                case "mappoints.bin": files[i]["count"] = 0; files[i]["bytes"] = 0
                default: break
                }
            }
            json["files"] = files
            try JSONSerialization.data(withJSONObject: json).write(to: dir.appendingPathComponent("manifest.json"))
            return dir
        }
    }

    /// Renders a picture's passes from both cameras, combines each camera's passes by the per-pixel maximum, and returns the two images.
    static func compose(_ passes: [Pass], _ context: Context, cameras: [Camera]) throws -> [[UInt8]] {
        var combined: [[UInt8]] = cameras.map { _ in [UInt8](repeating: 0, count: w * h * 4) }
        for pass in passes {
            try autoreleasepool {
                let dir = try context.build(pass)
                let renderer = try Renderer(city: CityPackage.openTerrain(directory: dir), width: w, height: h)
                renderer.culling = false
                renderer.terrainDotLightness = pass.dots
                renderer.debugTerrainLineStyle = pass.style
                for (k, camera) in cameras.enumerated() {
                    try renderer.render(camera: camera, palette: .standard)
                    let pixels = renderer.pixels()
                    for i in 0..<pixels.count where pixels[i] > combined[k][i] { combined[k][i] = pixels[i] }
                }
                try? FileManager.default.removeItem(at: dir)
            }
        }
        return combined
    }

    @Test("water, snow line and tree line stills")
    func demo() throws {
        let env = ProcessInfo.processInfo.environment
        let out = URL(fileURLWithPath: env["GULLFIRE_TERRAIN_DEMO_DIR"]!, isDirectory: true)
        let package = try CityPackage.openTerrain(directory: URL(fileURLWithPath: env["GULLFIRE_TERRAIN_PACKAGE"]!, isDirectory: true))
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("TerrainDemo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let c = try Context(package: package, scratch: scratch)
        let (low, high, cameraLog) = Self.cameras(package: package, env: env)
        let snow = Self.snowShare * c.maxHeight, tree = Self.treeShare * c.maxHeight
        var log: [String] = ["package \(package.manifest.name); highest ground \(c.maxHeight) m; snow line \(snow) m (\(Self.snowShare * 100)%); tree line \(tree) m (\(Self.treeShare * 100)%)"]
        log += cameraLog
        log.append("Every picture: 2560 x 1440, standard palette (one hue), E7 dots (lightness 1.0) and the standard contours unless the picture says otherwise; layers combined by per-pixel maximum.")

        func write(_ name: String, _ what: String, _ passes: [Pass]) throws {
            for (view, pixels) in zip(["low", "high"], try Self.compose(passes, c, cameras: [low, high])) {
                try Image.writePNG(bgra: pixels, width: Self.w, height: Self.h, to: out.appendingPathComponent("\(name)-\(view).png"))
            }
            log.append("\(name)-low.png, \(name)-high.png: \(what)")
        }
        let real = Pass(clamp: nil, points: c.points)
        let sizeByTree: (Float) -> Float = { $0 < tree ? 1.0 : 0.0 }
        func recoloured(_ points: [SIMD4<Float>], below: Float? = nil, atLeast: Float? = nil) -> [SIMD4<Float>] {
            points.filter { $0.y > (atLeast ?? -1) && $0.y <= (below ?? .infinity) }
        }

        // Water.
        try write("water-0-off", "the TM2a look: contours and E7 dots, no water", [real])
        func water(_ level: Float, dots ground: [SIMD4<Float>], lineStyle: [(lightness: Float, width: Float)]? = nil) -> [Pass] {
            let flat = c.grid(spacing: 200, keep: { $0 < level - 2 }, size: { _ in 0 }).map { SIMD4($0.x, level, $0.z, 0) }
            return [
                // The ground above the water: contours and dots; the depth mesh is the water's flat surface, so what is below is hidden.
                Pass(clamp: level, lines: .above(level), points: ground, dots: TerrainStyle.dotLightness),
                // The water's surface: sparse small dots at low lightness (0.45), no lines.
                Pass(clamp: level, lines: .none, points: flat, dots: 0.45),
                // The shore: a dotted line of small bright dots along the waterline.
                Pass(clamp: level, lines: .none, points: c.shore(level: level), dots: 1.0),
            ]
        }
        for (k, level) in Self.waterLevels.enumerated() {
            try write("water-\(k + 1)-\(Int(level))m",
                      "flat water at \(level) m: contours and dots below it gone; water surface = dim small dots on a 200 m grid (lightness 0.45); shore = bright small dots about 30 m apart",
                      water(level, dots: recoloured(c.points, atLeast: level)))
        }

        // Snow line.
        try write("snow-0-off", "the TM2a look, no snow line", [real])
        try write("snow-a-dots", "above \(Int(snow)) m the dots are at full lightness (1.0), below it half (0.5); contours as usual",
                  [Pass(clamp: nil, points: recoloured(c.points, below: snow), dots: 0.5),
                   Pass(clamp: nil, lines: .none, points: recoloured(c.points, atLeast: snow), dots: 1.0)])
        try write("snow-b-lines", "above \(Int(snow)) m the contours are redrawn brighter (1.0) and heavier (2x) and the index lines 1.75x heavier; dots as usual",
                  [real, Pass(clamp: nil, lines: .above(snow), points: [], style: [(1.0, 2.0 * TerrainStyle.contourWidth * 1.0), (1.0, 1.75 * TerrainStyle.indexWidth)])])

        // Tree line.
        try write("tree-0-off", "the TM2a look, no tree line", [real])
        let sizedByTree = c.points.map { SIMD4($0.x, $0.y, $0.z, sizeByTree($0.y)) }
        try write("tree-a-size", "below \(Int(tree)) m the dots are large (the 4.2x step), above it small (the 2x step); same 100 m grid",
                  [Pass(clamp: nil, points: sizedByTree)])
        let denser = c.grid(spacing: 50, keep: { $0 < tree }) + c.grid(spacing: 200, keep: { $0 >= tree })
        try write("tree-b-density", "below \(Int(tree)) m a 50 m grid of dots, above it a 200 m grid; sizes by height as usual",
                  [Pass(clamp: nil, points: denser)])

        // Combined: water (the middle level) + snow (a) + trees (a).
        let mid = Self.waterLevels[1]
        let ground = sizedByTree.filter { $0.y > mid }
        var passes = water(mid, dots: [])
        passes[0] = Pass(clamp: mid, lines: .above(mid), points: ground.filter { $0.y <= snow }, dots: 0.5)
        passes.append(Pass(clamp: mid, lines: .none, points: ground.filter { $0.y > snow }, dots: 1.0))
        try write("combined", "water at \(Int(mid)) m, snow line (a) at \(Int(snow)) m, tree line (a) at \(Int(tree)) m, together", passes)

        try log.joined(separator: "\n").write(to: out.appendingPathComponent("demo.txt"), atomically: true, encoding: .utf8)
    }

    // MARK: Cameras

    /// The low camera (the stills test's valley view, placed by hand) and the high one (its range view).
    static func cameras(package: CityPackage, env: [String: String]) -> (low: Camera, high: Camera, log: [String]) {
        let e = package.manifest.extentM
        func ground(_ east: Double, _ north: Double) -> Double { Double(package.obstacleHeight(east: east, north: north)) }
        let g = (env["GULLFIRE_TERRAIN_VALLEY"] ?? "-700,3800,330").split(separator: ",").compactMap { Double($0) }
        let state = FlightState(east: g[0], north: g[1], altitude: ground(g[0], g[1]) + 100, heading: g[2] * Double.pi / 180,
                                speed: 85 * FlightTuning.knotsToMetresPerSecond)
        var chase = ChaseCamera()
        let low = chase.update(state, dt: 0, reduceMotion: false)
        var peak = (e: 0.0, n: 0.0, h: -1.0)
        for east in stride(from: e.minEast, through: e.maxEast, by: 100) {
            for north in stride(from: e.minNorth, through: e.maxNorth, by: 100) where ground(east, north) > peak.h {
                peak = (east, north, ground(east, north))
            }
        }
        let aim = SIMD3<Float>(Float(peak.e), Float(peak.h * 0.5), Float(-peak.n))
        let run = Float(5000), side = run * 0.70710678
        let high = Camera(eye: SIMD3(aim.x + side, aim.y + run * Float(tan(25.0 * Double.pi / 180)), aim.z + side), target: aim)
        return (low, high, [
            "low camera: the valley view, aircraft east \(g[0]) north \(g[1]) heading \(g[2]) deg, 100 m above the ground (\(ground(g[0], g[1])) m); eye \(low.eye), target \(low.target), FOV 55",
            "high camera: the range view, 5000 m from the highest cell (east \(peak.e), north \(peak.n), \(peak.h) m) to the south-east, 25 degrees down; eye \(high.eye), target \(high.target), FOV 55",
        ])
    }
}

enum DemoGate {
    static var on: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["GULLFIRE_TERRAIN_DEMO_DIR"] != nil && env["GULLFIRE_TERRAIN_PACKAGE"] != nil && MTLCreateSystemDefaultDevice() != nil
    }
}
#endif
