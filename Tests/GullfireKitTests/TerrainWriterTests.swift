import Foundation
import simd
import Testing
@testable import GullfireKit

/// Terrain packer tests (TM1), checked against Spikes/TERRAIN_SPEC.md §3 and the TM1 design (DESIGN.md §1 and §5).
/// Every test packs its own fixture into the system temporary directory and removes it.
@Suite("Terrain writer")
struct TerrainWriterTests {
    static let cols = 9, rows = 7

    /// A tilted plane (heights 100 + 0.5 per post east + 0.25 per post north) with one bump.
    static func makeRaw() throws -> (raw: URL, out: URL, posts: [Float]) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TerrainWriter-\(UUID().uuidString)", isDirectory: true)
        let raw = dir.appendingPathComponent("raw", isDirectory: true)
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        var posts: [Float] = []
        for r in 0..<rows {
            for c in 0..<cols {
                var h = 100 + 0.5 * Float(c) + 0.25 * Float(r)
                if c == 4, r == 3 { h += 40 }
                posts.append(h)
            }
        }
        try posts.withUnsafeBytes { Data($0) }.write(to: raw.appendingPathComponent("height.f32"))
        let json = """
        {
          "attribution": "Test terrain.",
          "cellSizeM": 25.0,
          "cols": \(cols),
          "datum": "generated",
          "format": "gullfire-terrain-raw/1",
          "licences": [{"dataset": "generated", "license": "CC0-1.0"}],
          "minEast": -100.0,
          "minNorth": -75.0,
          "name": "Smoke",
          "origin": null,
          "rows": \(rows),
          "sampling": "posts",
          "source": {"adapter": "generated", "seed": 7, "version": "generated/1"}
        }
        """
        try Data(json.utf8).write(to: raw.appendingPathComponent("height.json"))
        return (raw, dir.appendingPathComponent("out", isDirectory: true), posts)
    }

    @Test("a tiny raw form packs into a consistent terrain package")
    func smoke() throws {
        let (raw, out, posts) = try Self.makeRaw()
        let manifest = try TerrainWriter.write(rawDirectory: raw, outputDirectory: out)
        #expect(manifest.formatVersion == 2)
        #expect(manifest.kind == "terrain")

        for file in manifest.files {
            let size = try FileManager.default.attributesOfItem(atPath: out.appendingPathComponent(file.name).path)[.size] as? Int
            #expect(size == file.bytes, "\(file.name)")
        }
        let byName = Dictionary(uniqueKeysWithValues: manifest.files.map { ($0.name, $0) })
        #expect(byName["obstacles.bin"]?.count == (Self.cols - 1) * (Self.rows - 1))
        #expect(byName["solids.bin"]?.count == ((Self.cols - 1) * (Self.rows - 1) * 2 + 2) * 3)

        let minPost = posts.min()!
        #expect(manifest.datumOffsetM == Double(minPost))
        let data = try Data(contentsOf: out.appendingPathComponent("obstacles.bin"))
        let cell00: Float = data.withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
        let corners = [posts[0], posts[1], posts[Self.cols], posts[Self.cols + 1]].map { $0 - minPost }
        #expect(cell00 == corners.max()!)

        let json = try Data(contentsOf: out.appendingPathComponent("manifest.json"))
        #expect(try JSONDecoder().decode(Manifest.self, from: json) == manifest)
    }

    // MARK: - Fixtures and helpers

    /// Main fixture: 81 x 61 posts at 25 m (2000 x 1500 m, tiles 2 x 2 with partial tiles). A Gaussian bump of 600 m
    /// on 312.5 m, with a gentle tilt, so the lowest post is not 0 and both contour groups occur.
    static func mainHeight(_ east: Double, _ north: Double) -> Float {
        let dx = east + 300, dy = north - 150
        let bump = 600 * exp(-(dx * dx + dy * dy) / (2 * 420 * 420))
        return Float(312.5 + bump + 0.0123 * east + 0.0071 * north)
    }

    /// Second fixture: 71 x 51 posts at 30 m (2100 x 1500 m), so the 100 m point grid does not land on posts.
    static func thirtyHeight(_ east: Double, _ north: Double) -> Float {
        let dx = east + 300, dy = north - 150
        let bump = 600 * exp(-(dx * dx + dy * dy) / (2 * 420 * 420))
        return Float(312.5 + bump + 0.0123 * east + 0.0071 * north)
    }

    /// A step on a 5 x 5 grid at 25 m: 300 m west of east 0, 800 m from there on. The cells west of the step are flat
    /// (rebased 0), and the highest ground rebased is exactly 500.
    static func stepHeight(_ east: Double, _ north: Double) -> Float { east < 0 ? 300 : 800 }

    /// A written terrain package and what the tests need to check it.
    struct Packed {
        let out: URL
        let manifest: Manifest
        /// Raw heights, row-major, row 0 south.
        let posts: [Float]
        let cols: Int
        let rows: Int
        let cellSizeM: Double
        let minEast: Double
        let minNorth: Double
        /// The lowest raw post, subtracted from every height.
        let rebase: Float

        var cells: Int { (cols - 1) * (rows - 1) }

        func url(_ name: String) -> URL { out.appendingPathComponent(name) }

        func floats(_ name: String) throws -> [Float] { try readFloats(url(name)) }

        func rebased(_ c: Int, _ r: Int) -> Float { posts[r * cols + c] - rebase }

        /// The largest rebased corner of cell (c, r), computed as the packer does.
        func cellMax(_ c: Int, _ r: Int) -> Float {
            max(max(rebased(c, r), rebased(c + 1, r)), max(rebased(c, r + 1), rebased(c + 1, r + 1)))
        }

        /// Surface height (rebased) at `east` and `north` metres from the grid's minimum corner.
        func surface(east: Double, north: Double) -> Float {
            let r = rebase, c = cols, n = rows, s = cellSizeM
            return posts.withUnsafeBufferPointer {
                TerrainWriter.surfaceHeight($0.baseAddress!, rebase: r, cols: c, rows: n, cellSizeM: s, x: east, y: north)
            }
        }
    }

    static func makeRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("TerrainWriterTests-\(UUID().uuidString)", isDirectory: true)
    }

    static func remove(_ root: URL) {
        try? FileManager.default.removeItem(at: root)
    }

    /// Writes `root/raw/height.f32` and `height.json` (DESIGN.md §1). Parameters other than the posts can be changed
    /// to make a refused form.
    @discardableResult
    static func writeRaw(_ root: URL, posts: [Float], cols: Int, rows: Int, cellSizeM: Double = 25,
                         minEast: Double = -50, minNorth: Double = -50, origin: (lon: Double, lat: Double)? = nil,
                         datum: String = "generated", format: String = "gullfire-terrain-raw/1",
                         sampling: String = "posts", writeJSON: Bool = true) throws -> URL {
        let raw = root.appendingPathComponent("raw", isDirectory: true)
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        try posts.withUnsafeBytes { Data($0) }.write(to: raw.appendingPathComponent("height.f32"))
        if writeJSON {
            let finite = posts.filter { $0.isFinite }
            let originText = origin.map { "{\"lon\": \($0.lon), \"lat\": \($0.lat)}" } ?? "null"
            let json = """
            {
              "attribution": "Test terrain.",
              "cellSizeM": \(cellSizeM),
              "cols": \(cols),
              "converter": {"config": "test"},
              "datum": "\(datum)",
              "format": "\(format)",
              "heightMax": \(finite.max() ?? 0),
              "heightMin": \(finite.min() ?? 0),
              "licences": [{"dataset": "generated", "license": "CC0-1.0"}],
              "minEast": \(minEast),
              "minNorth": \(minNorth),
              "name": "Test",
              "nodata": "none",
              "origin": \(originText),
              "rows": \(rows),
              "sampling": "\(sampling)",
              "source": {"adapter": "generated", "seed": 1976, "version": "generated/1"},
              "waterLevelM": null
            }
            """
            try Data(json.utf8).write(to: raw.appendingPathComponent("height.json"))
        }
        return raw
    }

    /// Samples `height` at each post (east and north in metres from the minimum corner), writes the raw form, and packs
    /// it into `root/out`.
    static func pack(_ root: URL, cols: Int, rows: Int, cellSizeM: Double, minEast: Double, minNorth: Double,
                     origin: (lon: Double, lat: Double)? = nil, height: (Double, Double) -> Float) throws -> Packed {
        var posts: [Float] = []
        posts.reserveCapacity(cols * rows)
        for r in 0..<rows {
            for c in 0..<cols {
                posts.append(height(minEast + Double(c) * cellSizeM, minNorth + Double(r) * cellSizeM))
            }
        }
        let raw = try writeRaw(root, posts: posts, cols: cols, rows: rows, cellSizeM: cellSizeM,
                               minEast: minEast, minNorth: minNorth, origin: origin)
        let out = root.appendingPathComponent("out", isDirectory: true)
        let manifest = try TerrainWriter.write(rawDirectory: raw, outputDirectory: out)
        return Packed(out: out, manifest: manifest, posts: posts, cols: cols, rows: rows, cellSizeM: cellSizeM,
                      minEast: minEast, minNorth: minNorth, rebase: posts.min()!)
    }

    /// Tests for the main fixture. Each packs its own copy.
    static func packMain(_ root: URL) throws -> Packed {
        try pack(root, cols: 81, rows: 61, cellSizeM: 25, minEast: -1000, minNorth: -750, height: mainHeight)
    }

    static func packStep(_ root: URL, origin: (lon: Double, lat: Double)? = nil) throws -> Packed {
        try pack(root, cols: 5, rows: 5, cellSizeM: 25, minEast: -50, minNorth: -50, origin: origin, height: stepHeight)
    }

    static func bitsEqual(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Bool {
        a.x.bitPattern == b.x.bitPattern && a.y.bitPattern == b.y.bitPattern && a.z.bitPattern == b.z.bitPattern
    }

    /// Point-grid checks for points.bin or mappoints.bin. Returns the count and the expected count, and each problem.
    static func pointProblems(_ p: Packed, _ name: String, spacingM: Double, onPosts: Bool)
        throws -> (count: Int, expected: Int, problems: [String]) {
        let width = Double(p.cols - 1) * p.cellSizeM, height = Double(p.rows - 1) * p.cellSizeM
        let nx = Int((width / spacingM).rounded(.down)) + 1, ny = Int((height / spacingM).rounded(.down)) + 1
        let floats = try p.floats(name)
        let heightMax = Float(p.manifest.heightRange!.max)
        var problems: [String] = []
        guard floats.count == nx * ny * 4 else {
            return (floats.count / 4, nx * ny, ["\(name) has \(floats.count / 4) points, grid has \(nx * ny)"])
        }
        for j in 0..<ny {
            for i in 0..<nx {
                let base = (j * nx + i) * 4
                let x = Double(floats[base]), y = floats[base + 1], z = Double(floats[base + 2]), size = floats[base + 3]
                // The grid starts at the minimum corner and takes the far edge when the step lands past it.
                let east = min(Double(i) * spacingM, width), north = min(Double(j) * spacingM, height)
                let tag = "\(name) point \(i),\(j)"
                if abs(x - (p.minEast + east)) > 1e-3 || abs(-z - (p.minNorth + north)) > 1e-3 {
                    problems.append("\(tag) at (\(x), \(-z)) expected (\(p.minEast + east), \(p.minNorth + north))")
                }
                let surface = p.surface(east: east, north: north)
                if abs(surface - y) > 1e-4 { problems.append("\(tag) y \(y), surface \(surface)") }
                if abs(size - y / heightMax) > 1e-5 || size < 0 || size > 1 {
                    problems.append("\(tag) size \(size), y / max \(y / heightMax)")
                }
                if onPosts {
                    let c = Int((east / p.cellSizeM).rounded()), r = Int((north / p.cellSizeM).rounded())
                    if abs(y - p.rebased(c, r)) > 1e-4 { problems.append("\(tag) y \(y), post \(p.rebased(c, r))") }
                }
            }
        }
        return (nx * ny, nx * ny, problems)
    }

    // MARK: - 1. Rebase

    @Test("the packer subtracts the raw minimum, records it as datumOffsetM, and reports a rebased range from 0")
    func rebaseSubtractsTheRawMinimum() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let p = try Self.packMain(root)
        let m = p.manifest
        let rawMin = p.posts.min()!, rawMax = p.posts.max()!
        #expect(m.datumOffsetM == Double(rawMin))
        #expect(m.heightRange?.min == 0)
        let range = try #require(m.heightRange)
        #expect(abs(range.max - Double(rawMax - rawMin)) < 1e-3)

        // The lowest cell is the largest rebased corner of each cell, so the minimum is the least of those, not 0
        // (the lowest post on its own does not make a cell at 0).
        var lowest = Float.infinity
        for r in 0..<(p.rows - 1) { for c in 0..<(p.cols - 1) { lowest = min(lowest, p.cellMax(c, r)) } }
        let obstacles = try p.floats("obstacles.bin")
        #expect(obstacles.min() == lowest)
    }

    @Test("obstacles reach 0 where the ground is flat at its lowest level")
    func obstaclesReachZeroOnAFlatFloor() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let p = try Self.packStep(root)
        #expect(try p.floats("obstacles.bin").min() == 0)
        #expect(p.manifest.heightRange?.min == 0)
        #expect(p.manifest.datumOffsetM == 300)
    }

    // MARK: - 2. Upper bound

    @Test("every obstacle cell is the largest of its four rebased corners")
    func obstacleCellsAreTheMaxOfTheirCorners() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let p = try Self.packMain(root)
        let obstacles = try p.floats("obstacles.bin")
        #expect(obstacles.count == p.cells)
        var bad: [String] = []
        for r in 0..<(p.rows - 1) {
            for c in 0..<(p.cols - 1) {
                let got = obstacles[r * (p.cols - 1) + c], want = p.cellMax(c, r)
                if got != want { bad.append("cell \(c),\(r): got \(got), want \(want)") }
            }
        }
        #expect(bad.isEmpty, "\(bad.count) cells differ, first \(bad.prefix(3))")
    }

    @Test("the drawn surface stays under each obstacle cell's value")
    func surfaceStaysUnderEachObstacleCell() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let p = try Self.packMain(root)
        let obstacles = try p.floats("obstacles.bin")
        let fractions: [Double] = [0.1, 0.3, 0.5, 0.7, 0.9]
        var bad: [String] = []
        for r in 0..<(p.rows - 1) {
            for c in 0..<(p.cols - 1) {
                let top = obstacles[r * (p.cols - 1) + c]
                for fy in fractions {
                    for fx in fractions {
                        let s = p.surface(east: (Double(c) + fx) * p.cellSizeM, north: (Double(r) + fy) * p.cellSizeM)
                        if s > top + 1e-4 { bad.append("cell \(c),\(r) at \(fx),\(fy): surface \(s) > \(top)") }
                    }
                }
            }
        }
        #expect(bad.isEmpty, "\(bad.count) points above their cell, first \(bad.prefix(3))")
    }

    // MARK: - 3. Ceiling

    @Test("ceilingM is the highest rebased ground plus 1500 m, rounded up to 100 m")
    func ceilingRoundsUp() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let p = try Self.packMain(root)
        let relief = Double(p.posts.max()! - p.posts.min()!)
        #expect(p.manifest.ceilingM == ((relief + 1500) / 100).rounded(.up) * 100)
    }

    @Test("ceilingM is 2000 when the rebased maximum is exactly 500")
    func ceilingIs2000AtRelief500() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let p = try Self.packStep(root)
        #expect(p.manifest.heightRange?.max == 500)
        #expect(p.manifest.ceilingM == 2000)
    }

    // MARK: - 4. Manifest

    @Test("the manifest is a format 2 terrain manifest with the city fields empty")
    func manifestTerrainFields() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let m = try Self.packMain(root).manifest
        #expect(m.formatVersion == 2)
        #expect(m.kind == "terrain")
        #expect(m.overtureRelease == "none")
        #expect(m.routes == [])
        #expect(m.heights == Manifest.HeightCounts(measured: 0, floors: 0, defaulted: 0))
        #expect(m.lineGroups.map(\.name) == ["buildingsMeasured", "buildingsFloors", "buildingsDefault", "water", "roads"])
        #expect(m.lineGroups.allSatisfy { $0.first == 0 && $0.count == 0 })
    }

    @Test("terrainLines is contour then index, contiguous, and sums to segmentCount")
    func terrainLinesAreContiguous() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let m = try Self.packMain(root).manifest
        let groups = try #require(m.terrainLines)
        #expect(groups.map(\.name) == ["contour", "index"])
        #expect(groups[0].first == 0)
        #expect(groups[1].first == groups[0].first + groups[0].count)
        #expect(groups[0].count + groups[1].count == m.segmentCount)
        #expect(m.solidCount == (try #require(m.tiles)).entries.count)
    }

    @Test("datum and source are copied from height.json")
    func datumAndSourceAreCopied() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let m = try Self.packMain(root).manifest
        #expect(m.datum == "generated")
        #expect(m.source == Manifest.TerrainSource(adapter: "generated", seed: 1976, version: "generated/1"))
        #expect(m.attribution == "Test terrain.")
    }

    @Test("extentM and obstacleGrid follow the raw grid")
    func extentAndObstacleGridFollowTheRawGrid() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let m = try Self.packMain(root).manifest
        #expect(m.extentM == Manifest.Extent(minEast: -1000, maxEast: 1000, minNorth: -750, maxNorth: 750))
        #expect(m.obstacleGrid == Manifest.ObstacleGridInfo(cols: 80, rows: 60, cellSizeM: 25, minEast: -1000, minNorth: -750))
    }

    @Test("without an origin the manifest has origin 0,0 and a bbox from the frame at 0,0")
    func originIsZeroWithoutOneInHeightJSON() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let m = try Self.packStep(root).manifest
        #expect(m.origin == Manifest.Origin(lon: 0, lat: 0))
        let frame = LocalFrame(lon0: 0, lat0: 0)
        let lo = frame.coordinates(east: -50, north: -50), hi = frame.coordinates(east: 50, north: 50)
        #expect(m.bbox == Manifest.BBox(minLon: lo.lon, minLat: lo.lat, maxLon: hi.lon, maxLat: hi.lat))
    }

    @Test("with an origin the manifest keeps it, and the bbox contains it")
    func bboxContainsTheOrigin() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let m = try Self.packStep(root, origin: (lon: 8.5, lat: 47.4)).manifest
        #expect(m.origin == Manifest.Origin(lon: 8.5, lat: 47.4))
        #expect(m.bbox.minLon < 8.5 && 8.5 < m.bbox.maxLon)
        #expect(m.bbox.minLat < 47.4 && 47.4 < m.bbox.maxLat)
    }

    // MARK: - 5. File sizes

    @Test("every file's bytes match the manifest and the counts match the record sizes")
    func fileSizesMatchTheCounts() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let p = try Self.packMain(root)
        let m = p.manifest
        for f in m.files {
            let size = try FileManager.default.attributesOfItem(atPath: p.url(f.name).path)[.size] as? Int
            #expect(size == f.bytes, "\(f.name)")
        }
        let bytes = Dictionary(uniqueKeysWithValues: m.files.map { ($0.name, $0.bytes) })
        #expect(bytes["solids.bin"] == m.solidTriangleCount * 36)
        #expect(bytes["lines.bin"] == m.segmentCount * 24)
        #expect(bytes["obstacles.bin"] == p.cells * 4)
        let width = Double(p.cols - 1) * p.cellSizeM, height = Double(p.rows - 1) * p.cellSizeM
        let pointCount = (Int(width / 100) + 1) * (Int(height / 100) + 1)
        let mapCount = (Int(width / 150) + 1) * (Int(height / 150) + 1)
        #expect(bytes["points.bin"] == pointCount * 16)
        #expect(bytes["mappoints.bin"] == mapCount * 16)
        #expect(m.solidTriangleCount == 2 * p.cells + 2)
    }

    // MARK: - 6. Contours

    @Test("every contour and index segment sits on a whole level, on the mesh, with the right group")
    func contoursSitOnLevelsOnTheMesh() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let p = try Self.packMain(root)
        let groups = try #require(p.manifest.terrainLines)
        let datum = try #require(p.manifest.datumOffsetM)
        let lines = try p.floats("lines.bin")
        for g in groups { #expect(g.count > 0, "group \(g.name) has segments") }

        var problems: [String] = []
        for group in groups {
            for s in group.first..<(group.first + group.count) {
                for e in 0..<2 {
                    let i = s * 6 + e * 3
                    let x = Double(lines[i]), y = Double(lines[i + 1]), z = Double(lines[i + 2])
                    let k = ((Double(y) + datum) / 50).rounded()
                    let tag = "\(group.name) segment \(s) end \(e)"
                    if abs(Double(y) - (k * 50 - datum)) > 1e-3 { problems.append("\(tag): y \(y) is not a whole level") }
                    if (Int(k) % 5 == 0) != (group.name == "index") {
                        problems.append("\(tag): level k \(Int(k)) in \(group.name)")
                    }
                    let surface = p.surface(east: x - p.minEast, north: -z - p.minNorth)
                    if abs(surface - Float(y)) > 0.01 { problems.append("\(tag): y \(y), mesh \(surface)") }
                }
            }
        }
        #expect(problems.isEmpty, "\(problems.count) problems, first \(problems.prefix(3))")
    }

    // MARK: - 7. Tile index

    @Test("the solid ranges of the tiles and the ground quad cover every vertex once, the quad last")
    func solidRangesTileTheVertices() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let p = try Self.packMain(root)
        let t = try #require(p.manifest.tiles)
        let total = p.manifest.files.first { $0.name == "solids.bin" }!.count
        let spans = t.entries.map { ($0.solidFirst, $0.solidCount) }.sorted { $0.0 < $1.0 }
        var next = 0
        for s in spans {
            #expect(s.0 == next, "solid range at \(s.0)")
            next = s.0 + s.1
        }
        #expect(t.always.solidCount == 6)
        #expect(t.always.solidFirst == next, "the ground quad follows the tiles")
        #expect(t.always.solidFirst + t.always.solidCount == total)
    }

    @Test("each tile has two line ranges, contiguous across the tiles within each group")
    func lineRangesAreContiguousPerGroup() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let p = try Self.packMain(root)
        let t = try #require(p.manifest.tiles)
        let groups = try #require(p.manifest.terrainLines)
        for e in t.entries { #expect(e.lines.count == 2, "tile \(e.col),\(e.row)") }
        for (g, group) in groups.enumerated() {
            var next = group.first
            for e in t.entries where e.lines.count == 2 {
                let r = e.lines[g]
                #expect(r.first == next, "\(group.name) tile \(e.col),\(e.row)")
                #expect(r.farCount == r.count)
                next = r.first + r.count
            }
            #expect(next == group.first + group.count, "\(group.name) is covered to its end")
        }
    }

    @Test("each tile's triangles and segments lie inside its box")
    func tileGeometryLiesInsideItsBox() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let p = try Self.packMain(root)
        let t = try #require(p.manifest.tiles)
        let groups = try #require(p.manifest.terrainLines)
        let solids = try p.floats("solids.bin")
        let lines = try p.floats("lines.bin")
        let tol = 1e-3
        var problems: [String] = []
        func check(_ e: TileIndex.Entry, east: Double, north: Double, up: Double, what: String) {
            let inside = east >= e.min[0] - tol && east <= e.max[0] + tol
                && north >= e.min[1] - tol && north <= e.max[1] + tol
                && up >= e.min[2] - tol && up <= e.max[2] + tol
            if !inside {
                problems.append("tile \(e.col),\(e.row) \(what): (\(east), \(north), \(up)) outside \(e.min) to \(e.max)")
            }
        }
        for e in t.entries {
            for v in e.solidFirst..<(e.solidFirst + e.solidCount) {
                let i = v * 3
                check(e, east: Double(solids[i]), north: -Double(solids[i + 2]), up: Double(solids[i + 1]), what: "triangle")
            }
            for (g, _) in groups.enumerated() {
                let r = e.lines[g]
                for s in r.first..<(r.first + r.count) {
                    for end in 0..<2 {
                        let i = s * 6 + end * 3
                        check(e, east: Double(lines[i]), north: -Double(lines[i + 2]), up: Double(lines[i + 1]),
                              what: "segment \(s)")
                    }
                }
            }
        }
        #expect(problems.isEmpty, "\(problems.count) outside, first \(problems.prefix(3))")
    }

    // MARK: - 8. Points

    @Test("points.bin and mappoints.bin have the 100 m and 150 m grid counts")
    func pointGridCounts() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let p = try Self.packMain(root)
        let a = try Self.pointProblems(p, "points.bin", spacingM: 100, onPosts: true)
        let b = try Self.pointProblems(p, "mappoints.bin", spacingM: 150, onPosts: true)
        #expect(a.count == a.expected && a.count == 21 * 16)
        #expect(b.count == b.expected && b.count == 14 * 11)
    }

    @Test("the 25 m fixture's points sit on the surface, with size in 0...1, and on posts they equal the post height")
    func pointsOnTheMainFixture() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let p = try Self.packMain(root)
        let a = try Self.pointProblems(p, "points.bin", spacingM: 100, onPosts: true)
        let b = try Self.pointProblems(p, "mappoints.bin", spacingM: 150, onPosts: true)
        #expect(a.problems.isEmpty, "\(a.problems.count) problems, first \(a.problems.prefix(3))")
        #expect(b.problems.isEmpty, "\(b.problems.count) problems, first \(b.problems.prefix(3))")
    }

    @Test("the 30 m fixture's points sit on the surface, with size in 0...1")
    func pointsOnTheThirtyMetreFixture() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let p = try Self.pack(root, cols: 71, rows: 51, cellSizeM: 30, minEast: -1050, minNorth: -750,
                              height: Self.thirtyHeight)
        let a = try Self.pointProblems(p, "points.bin", spacingM: 100, onPosts: false)
        let b = try Self.pointProblems(p, "mappoints.bin", spacingM: 150, onPosts: false)
        #expect(a.count == 22 * 16)
        #expect(a.problems.isEmpty, "\(a.problems.count) problems, first \(a.problems.prefix(3))")
        #expect(b.problems.isEmpty, "\(b.problems.count) problems, first \(b.problems.prefix(3))")
    }

    // MARK: - 9. contourCut

    @Test("a triangle entirely above or entirely below a level gives no cut")
    func contourCutNilWhenFullyOnOneSide() {
        let above = (SIMD3<Float>(0, 10, 0), SIMD3<Float>(1, 11, 0), SIMD3<Float>(0, 12, 1))
        let below = (SIMD3<Float>(0, 1, 0), SIMD3<Float>(1, 2, 0), SIMD3<Float>(0, 3, 1))
        #expect(TerrainWriter.contourCut(above.0, above.1, above.2, level: 5) == nil)
        #expect(TerrainWriter.contourCut(below.0, below.1, below.2, level: 5) == nil)
    }

    @Test("a triangle with one vertex exactly on the level and the others below gives no cut (zero length)")
    func contourCutNilForAVertexOnTheLevel() {
        let v0 = SIMD3<Float>(0, 5, 0), v1 = SIMD3<Float>(1, 0, 0), v2 = SIMD3<Float>(0, 0, 1)
        #expect(TerrainWriter.contourCut(v0, v1, v2, level: 5) == nil)
    }

    @Test("a simple crossing gives two points on the level, on the two crossed edges")
    func contourCutCrossesTheEdges() throws {
        let v0 = SIMD3<Float>(0, 0, 0), v1 = SIMD3<Float>(10, 10, 0), v2 = SIMD3<Float>(0, 10, 10)
        let (p, q) = try #require(TerrainWriter.contourCut(v0, v1, v2, level: 5))
        #expect(p.y == 5 && q.y == 5)
        let expected: [SIMD3<Float>] = [SIMD3(5, 5, 0), SIMD3(0, 5, 5)]
        #expect(expected.contains { Self.bitsEqual($0, p) })
        #expect(expected.contains { Self.bitsEqual($0, q) })
        #expect(!Self.bitsEqual(p, q))
    }

    @Test("two triangles sharing an edge compute bit-identical crossing points on it")
    func sharedEdgeCrossingIsBitEqual() throws {
        let a = SIMD3<Float>(0, 0, 0), b = SIMD3<Float>(10, 20, 0)
        let c = SIMD3<Float>(0, 30, 10), d = SIMD3<Float>(10, 2, 10)
        // Both triangles hold the edge a-b, with a below the level and b above, but in opposite vertex order.
        let t1 = try #require(TerrainWriter.contourCut(a, b, c, level: 5))
        let t2 = try #require(TerrainWriter.contourCut(b, a, d, level: 5))
        let shared = SIMD3<Float>(2.5, 5, 0)
        #expect([t1.0, t1.1].contains { Self.bitsEqual($0, shared) })
        #expect([t2.0, t2.1].contains { Self.bitsEqual($0, shared) })
    }

    // MARK: - 10. Determinism

    @Test("packing the same raw form twice gives byte-identical files")
    func packingIsDeterministic() throws {
        let rootA = Self.makeRoot(), rootB = Self.makeRoot()
        defer { Self.remove(rootA); Self.remove(rootB) }
        let a = try Self.packMain(rootA)
        let b = try Self.packMain(rootB)
        for name in a.manifest.files.map(\.name) + ["manifest.json"] {
            #expect(try Data(contentsOf: a.url(name)) == Data(contentsOf: b.url(name)), "\(name)")
        }
    }

    // MARK: - 11. Refusals

    @Test("a height.f32 one value short is refused")
    func refusesAShortHeightFile() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let raw = try Self.writeRaw(root, posts: [Float](repeating: 100, count: 5 * 5 - 1), cols: 5, rows: 5)
        #expect(throws: TerrainError.self) {
            _ = try TerrainWriter.write(rawDirectory: raw, outputDirectory: root.appendingPathComponent("out"))
        }
    }

    @Test("a NaN post is refused")
    func refusesANaNPost() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        var posts = [Float](repeating: 100, count: 5 * 5)
        posts[7] = .nan
        let raw = try Self.writeRaw(root, posts: posts, cols: 5, rows: 5)
        #expect(throws: TerrainError.self) {
            _ = try TerrainWriter.write(rawDirectory: raw, outputDirectory: root.appendingPathComponent("out"))
        }
    }

    @Test("a raw form sampled as cells is refused")
    func refusesCellSampling() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let raw = try Self.writeRaw(root, posts: [Float](repeating: 100, count: 5 * 5), cols: 5, rows: 5, sampling: "cells")
        #expect(throws: TerrainError.self) {
            _ = try TerrainWriter.write(rawDirectory: raw, outputDirectory: root.appendingPathComponent("out"))
        }
    }

    @Test("a raw form with cols 1 is refused")
    func refusesOneColumn() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let raw = try Self.writeRaw(root, posts: [Float](repeating: 100, count: 1 * 7), cols: 1, rows: 7)
        #expect(throws: TerrainError.self) {
            _ = try TerrainWriter.write(rawDirectory: raw, outputDirectory: root.appendingPathComponent("out"))
        }
    }

    @Test("a raw form with the wrong format string is refused")
    func refusesAWrongFormat() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let raw = try Self.writeRaw(root, posts: [Float](repeating: 100, count: 5 * 5), cols: 5, rows: 5,
                                    format: "gullfire-terrain-raw/2")
        #expect(throws: TerrainError.self) {
            _ = try TerrainWriter.write(rawDirectory: raw, outputDirectory: root.appendingPathComponent("out"))
        }
    }

    @Test("a raw form without height.json is refused")
    func refusesAMissingHeightJSON() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let raw = try Self.writeRaw(root, posts: [Float](repeating: 100, count: 5 * 5), cols: 5, rows: 5, writeJSON: false)
        #expect(throws: TerrainError.self) {
            _ = try TerrainWriter.write(rawDirectory: raw, outputDirectory: root.appendingPathComponent("out"))
        }
    }

    // MARK: - 12. The city reader

    @Test("CityPackage.open refuses a terrain package (format 2) until TM3")
    func cityOpenRefusesATerrainPackage() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let p = try Self.packStep(root)
        #expect(throws: PackageError.unsupportedFormat(2)) {
            _ = try CityPackage.open(directory: p.out)
        }
    }

    // MARK: - 13. The drawn mesh (solids.bin), independent of surfaceHeight

    @Test("every contour and index endpoint lies on an edge of a drawn triangle")
    func contourEndpointsLieOnDrawnEdges() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let p = try Self.packMain(root)
        let problems = try Self.endpointsOffMeshEdges(p)
        #expect(problems.isEmpty, "\(problems.count) endpoints off the mesh, first \(problems.prefix(3))")
    }

    @Test("every point of points.bin and mappoints.bin has the height of the drawn triangle under it")
    func pointsLieOnDrawnTriangles() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let p = try Self.packMain(root)
        let mesh = try DrawnMesh(solids: p.floats("solids.bin"))
        for name in ["points.bin", "mappoints.bin"] {
            let problems = try Self.pointsOffDrawnMesh(p, name, mesh: mesh)
            #expect(problems.isEmpty, "\(name): \(problems.count) problems, first \(problems.prefix(3))")
        }
    }

    // MARK: - 14. Flat, negative, non-square and odd-cell grids

    @Test("a flat grid at 120 m has datum 120, no relief, zero obstacles and point sizes, and no contours")
    func flatGridHasNoRelief() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let p = try Self.pack(root, cols: 5, rows: 5, cellSizeM: 25, minEast: -50, minNorth: -50) { _, _ in 120 }
        let m = p.manifest
        #expect(m.datumOffsetM == 120)
        #expect(m.heightRange?.max == 0)
        #expect(m.ceilingM == 1500)
        let obstacles = try p.floats("obstacles.bin")
        #expect(obstacles.count == p.cells && obstacles.allSatisfy { $0 == 0 })
        for name in ["points.bin", "mappoints.bin"] {
            let f = try p.floats(name)
            #expect(!f.isEmpty)
            #expect(stride(from: 3, to: f.count, by: 4).allSatisfy { f[$0] == 0 }, "\(name) sizes")
        }
        #expect(m.segmentCount == 0)
    }

    @Test("negative raw heights rebase to the negative minimum, and contours stay at absolute levels k * 50")
    func negativeHeightsKeepAbsoluteLevels() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        // -86 at the west edge, 400 at the east edge, linear in between.
        let p = try Self.pack(root, cols: 9, rows: 9, cellSizeM: 25, minEast: -100, minNorth: -100) { e, _ in
            Float(-86 + 486 * (e + 100) / 200)
        }
        #expect(p.manifest.datumOffsetM == -86)
        let obstacles = try p.floats("obstacles.bin")
        let lowestObstacle = obstacles.min() ?? -1
        #expect(lowestObstacle >= 0)

        let datum = try #require(p.manifest.datumOffsetM)
        let lines = try p.floats("lines.bin")
        var levels = Set<Int>()
        var notLevels: [String] = []
        for i in 0..<(lines.count / 3) {
            let y = Double(lines[i * 3 + 1])
            let k = ((y + datum) / 50).rounded()
            levels.insert(Int(k))
            if abs(y - (k * 50 - datum)) > 1e-3 { notLevels.append("point \(i): y \(y) is not a level") }
        }
        #expect(notLevels.isEmpty, "\(notLevels.count) not levels, first \(notLevels.prefix(3))")
        // k = -1 is the absolute level -50, which lies inside the ground (-86 to 400).
        #expect(levels.contains(-1))

        let problems = try Self.endpointsOffMeshEdges(p)
        #expect(problems.isEmpty, "\(problems.count) endpoints off the mesh, first \(problems.prefix(3))")
    }

    @Test("a 41 x 97 grid at 25 m packs into 1 x 3 tiles with the last partial, and the counts match")
    func nonSquareGridPacks() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let p = try Self.pack(root, cols: 41, rows: 97, cellSizeM: 25, minEast: -500, minNorth: -750, height: Self.mainHeight)
        let m = p.manifest
        #expect(m.obstacleGrid.cols == 40 && m.obstacleGrid.rows == 96)
        let t = try #require(m.tiles)
        #expect(t.cols == 1 && t.rows == 3)
        let problems = try Self.solidCoverProblems(p) + Self.sizeProblems(p)
        #expect(problems.isEmpty, "\(problems.count) problems, first \(problems.prefix(3))")
    }

    @Test("a 35 m grid (about 1.4 km x 1.1 km) packs into tiles, with consistent sizes and contours on the mesh")
    func oddCellSizePacks() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let p = try Self.pack(root, cols: 41, rows: 32, cellSizeM: 35, minEast: -700, minNorth: -550, height: Self.mainHeight)
        let t = try #require(p.manifest.tiles)
        #expect(t.cols == 2 && t.rows == 2)
        let problems = try Self.solidCoverProblems(p) + Self.sizeProblems(p) + Self.endpointsOffMeshEdges(p)
        #expect(problems.isEmpty, "\(problems.count) problems, first \(problems.prefix(3))")
    }

    // MARK: - 15. Failure leaves no stale package

    @Test("a rewrite that fails leaves no manifest and no .partial file in the folder")
    func failedRewriteLeavesNoStalePackage() throws {
        let root = Self.makeRoot(); defer { Self.remove(root) }
        let p = try Self.packStep(root)
        #expect(FileManager.default.fileExists(atPath: p.url("manifest.json").path))

        var posts = [Float](repeating: 100, count: 5 * 5)
        posts[7] = .nan
        let raw = try Self.writeRaw(root, posts: posts, cols: 5, rows: 5)
        #expect(throws: TerrainError.self) {
            _ = try TerrainWriter.write(rawDirectory: raw, outputDirectory: p.out)
        }
        #expect(!FileManager.default.fileExists(atPath: p.url("manifest.json").path))
        let names = try FileManager.default.contentsOfDirectory(atPath: p.out.path)
        #expect(names.filter { $0.hasSuffix(".partial") }.isEmpty, "\(names)")
    }

    // MARK: - Mesh helpers

    /// Each segment endpoint of lines.bin, checked to lie within 1e-3 m of an edge of a drawn triangle. Returns the problems.
    private static func endpointsOffMeshEdges(_ p: Packed) throws -> [String] {
        let mesh = try DrawnMesh(solids: p.floats("solids.bin"))
        let f = try p.floats("lines.bin")
        var problems: [String] = []
        for s in 0..<(f.count / 6) {
            for e in 0..<2 {
                let i = s * 6 + e * 3
                let q = SIMD3(Double(f[i]), Double(f[i + 1]), Double(f[i + 2]))
                var nearest = Double.infinity
                for t in mesh.candidates(x: q.x, z: q.z) {
                    let v = mesh.triangles[t]
                    for (a, b) in [(v[0], v[1]), (v[1], v[2]), (v[2], v[0])] {
                        nearest = min(nearest, distanceToSegment(q, a, b))
                    }
                }
                if nearest > 1e-3 { problems.append("segment \(s) end \(e) at \(q): \(nearest) m from the nearest edge") }
            }
        }
        return problems
    }

    /// Each point of points.bin or mappoints.bin lies under at least one drawn triangle, and its y is that triangle's
    /// barycentric height (within 1e-3 m). Returns the problems.
    private static func pointsOffDrawnMesh(_ p: Packed, _ name: String, mesh: DrawnMesh) throws -> [String] {
        let f = try p.floats(name)
        var problems: [String] = []
        for i in 0..<(f.count / 4) {
            let x = Double(f[i * 4]), y = Double(f[i * 4 + 1]), z = Double(f[i * 4 + 2])
            var hits = 0
            for t in mesh.candidates(x: x, z: z) {
                guard let w = mesh.weights(t, x: x, z: z), min(w.x, w.y, w.z) >= -1e-6 else { continue }
                hits += 1
                let v = mesh.triangles[t]
                let want = w.x * v[0].y + w.y * v[1].y + w.z * v[2].y
                if abs(want - y) > 1e-3 { problems.append("\(name) point \(i) at (\(x), \(z)): y \(y), drawn \(want)") }
            }
            if hits == 0 { problems.append("\(name) point \(i) at (\(x), \(z)) is under no drawn triangle") }
        }
        return problems
    }

    /// Solid ranges: solids.bin holds 3 vertices per drawn triangle, and the tiles then the ground quad cover it in order.
    private static func solidCoverProblems(_ p: Packed) throws -> [String] {
        let t = try #require(p.manifest.tiles)
        let total = p.manifest.files.first { $0.name == "solids.bin" }!.count
        let expected = 3 * (2 * p.cells + 2)
        var problems: [String] = []
        if total != expected { problems.append("solids.bin has \(total) vertices, expected \(expected)") }
        var next = 0
        for e in t.entries.sorted(by: { $0.solidFirst < $1.solidFirst }) {
            if e.solidFirst != next { problems.append("tile \(e.col),\(e.row) starts at \(e.solidFirst), expected \(next)") }
            next = e.solidFirst + e.solidCount
        }
        if t.always.solidFirst != next || t.always.solidCount != 6 || t.always.solidFirst + 6 != total {
            problems.append("ground quad at \(t.always.solidFirst), count \(t.always.solidCount); tiles end at \(next), total \(total)")
        }
        return problems
    }

    /// Each package file's size on disk against the manifest. Returns the problems.
    private static func sizeProblems(_ p: Packed) throws -> [String] {
        var problems: [String] = []
        for f in p.manifest.files {
            let size = try FileManager.default.attributesOfItem(atPath: p.url(f.name).path)[.size] as? Int
            if size != f.bytes { problems.append("\(f.name): \(String(describing: size)) bytes, manifest \(f.bytes)") }
        }
        return problems
    }

    private static func distanceToSegment(_ q: SIMD3<Double>, _ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        let ab = b - a
        let len2 = dot3(ab, ab)
        let t = len2 > 0 ? min(max(dot3(q - a, ab) / len2, 0), 1) : 0
        let d = q - (a + t * ab)
        return dot3(d, d).squareRoot()
    }

    private static func dot3(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        a.x * b.x + a.y * b.y + a.z * b.z
    }
}

/// The drawn triangles of a package: solids.bin without its last two triangles (the ground quad). Each triangle is filed
/// under the 50 m buckets its xz box covers, so a point finds its candidates without searching them all.
private struct DrawnMesh {
    struct BucketKey: Hashable { let x: Int; let z: Int }
    static let bucketM = 50.0
    static func bucket(_ v: Double) -> Int { Int((v / bucketM).rounded(.down)) }

    let triangles: [[SIMD3<Double>]]
    private var buckets: [BucketKey: [Int]] = [:]

    init(solids: [Float]) {
        let count = solids.count / 9 - 2
        triangles = (0..<count).map { t in
            (0..<3).map { v in
                let i = t * 9 + v * 3
                return SIMD3(Double(solids[i]), Double(solids[i + 1]), Double(solids[i + 2]))
            }
        }
        for (t, tri) in triangles.enumerated() {
            let xs = tri.map { $0.x }, zs = tri.map { $0.z }
            for bx in Self.bucket(xs.min()!)...Self.bucket(xs.max()!) {
                for bz in Self.bucket(zs.min()!)...Self.bucket(zs.max()!) {
                    buckets[BucketKey(x: bx, z: bz), default: []].append(t)
                }
            }
        }
    }

    /// Triangles whose xz box lies within `tol` of (x, z), ascending.
    func candidates(x: Double, z: Double, tol: Double = 0.01) -> [Int] {
        var found = Set<Int>()
        for bx in Self.bucket(x - tol)...Self.bucket(x + tol) {
            for bz in Self.bucket(z - tol)...Self.bucket(z + tol) {
                found.formUnion(buckets[BucketKey(x: bx, z: bz)] ?? [])
            }
        }
        return found.sorted()
    }

    /// Barycentric weights of (x, z) over triangle t's xz projection (weights of a, b, c), or nil when it has no area.
    func weights(_ t: Int, x: Double, z: Double) -> SIMD3<Double>? {
        let a = triangles[t][0], b = triangles[t][1], c = triangles[t][2]
        let det = (b.z - c.z) * (a.x - c.x) + (c.x - b.x) * (a.z - c.z)
        guard abs(det) > 1e-12 else { return nil }
        let u = ((b.z - c.z) * (x - c.x) + (c.x - b.x) * (z - c.z)) / det
        let v = ((c.z - a.z) * (x - c.x) + (a.x - c.x) * (z - c.z)) / det
        return SIMD3(u, v, 1 - u - v)
    }
}

/// Reads a file of little-endian Float32 values.
private func readFloats(_ url: URL) throws -> [Float] {
    let data = try Data(contentsOf: url)
    return data.withUnsafeBytes { raw in
        (0..<raw.count / 4).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) }
    }
}
