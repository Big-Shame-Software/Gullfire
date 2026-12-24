import Foundation
import simd

/// A bad terrain raw form (missing or wrong height.json, a height.f32 of the wrong size, a non-finite value).
public struct TerrainError: Error, CustomStringConvertible, LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
    public var errorDescription: String? { message }
}

/// Turns a terrain raw form (`height.f32` and `height.json`, Spikes/TERRAIN_SPEC.md and the TM1 design) into a
/// terrain package (`formatVersion` 2, `kind` "terrain"): manifest.json, obstacles.bin, solids.bin, lines.bin,
/// points.bin and mappoints.bin.
///
/// Heights are posts. Every post is rebased first (minus the grid's minimum, a Float32), and `datumOffsetM` records
/// that minimum. Render space is x = east, y = up, z = -north, as in the city packages.
///
/// Conventions:
/// - Mesh: each cell (c, r) with corners a = (c, r), b = (c+1, r), c' = (c, r+1), d = (c+1, r+1) is split along the
///   a-d diagonal into triangles (a, b, d) and (a, d, c'). One winding for every cell.
/// - obstacles.bin: (cols-1) x (rows-1) Float32, row 0 south, each the max of the cell's 4 rebased corners.
/// - Tiles: 1000 m squares (`TileGrid`). A cell belongs to the tile holding its centre.
///   solids.bin holds 9 Float32 per triangle (three x, y, z vertices): tiles ascending (row-major), the cells of a
///   tile row-major, then the ground quad (y = -0.5, the extent plus 2000 m) last; the quad is `tiles.always`.
///   lines.bin holds 6 Float32 per segment (two x, y, z points): the group "contour" first, then "index". Within a
///   group tiles ascend, a tile's cells are row-major, then triangles in the order (a, b, d), (a, d, c'), then
///   levels ascending. `TileIndex.Entry.lines` has one Range per group in that order (farCount = count).
/// - Contours are at absolute datum heights L = k * 50 (rebased height L - datumOffsetM). A level with k % 5 == 0
///   goes in "index" only, every other level in "contour". A vertex counts as above when h >= level; a triangle with
///   one or two vertices above gives one segment, with each crossing computed from the lower end of its edge.
/// - points.bin (E8 field, a 100 m grid) and mappoints.bin (E0 field, a 150 m grid): 16 bytes per point, four
///   little-endian Float32: x, y, z (render space, on the triangulated surface, rebased) and size = y / heightRange.max
///   (0 when the max is 0). A grid starts at (minEast, minNorth), covers the extent including the far edge when it
///   lands on it, row-major, south first.
public enum TerrainWriter {
    public static let formatVersion = 2
    /// Side of a tile, in metres.
    public static let tileSizeM = 1000.0
    public static let contourIntervalM = 50.0
    /// Every this many contour levels is an index line (250 m).
    static let indexEvery = 5
    public static let pointSpacingM = 100.0
    public static let mapPointSpacingM = 150.0
    static let groundMargin = 2000.0
    static let rawFormat = "gullfire-terrain-raw/1"

    struct RawInfo: Decodable {
        struct Origin: Decodable { var lon: Double; var lat: Double }
        struct Licence: Decodable { var dataset: String; var license: String }
        struct Source: Decodable { var adapter: String; var version: String?; var seed: Int? }
        var format: String
        var name: String
        var cols: Int
        var rows: Int
        var cellSizeM: Double
        var sampling: String
        var minEast: Double
        var minNorth: Double
        var origin: Origin?
        var datum: String
        var licences: [Licence]
        var attribution: String
        var source: Source
        /// Opt-in extras for the packer (a field absent from every generated map): `{"canyon": true}` adds a canyon route.
        struct RouteOptions: Decodable { var canyon: Bool? }
        var routes: RouteOptions?
    }

    // MARK: Helpers (internal, for tests)

    /// Rebased height of the post (c, r).
    @inline(__always)
    static func post(_ h: UnsafePointer<Float>, _ rebase: Float, _ cols: Int, _ c: Int, _ r: Int) -> Float {
        h[r * cols + c] - rebase
    }

    /// The two triangles of a cell, in order: (a, b, d) and (a, d, c').
    static func cellTriangles(a: SIMD3<Float>, b: SIMD3<Float>, c: SIMD3<Float>, d: SIMD3<Float>)
        -> [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] {
        [(a, b, d), (a, d, c)]
    }

    /// Surface height at a point, in metres east and north of the grid's minimum corner, on the same triangulation
    /// as the mesh. Exact on posts. `h` holds raw posts, `rebase` is subtracted from each. Points outside clamp to the edge.
    static func surfaceHeight(_ h: UnsafePointer<Float>, rebase: Float, cols: Int, rows: Int, cellSizeM: Double,
                              x: Double, y: Double) -> Float {
        let fx = x / cellSizeM, fy = y / cellSizeM
        let c = min(max(Int(fx.rounded(.down)), 0), cols - 2)
        let r = min(max(Int(fy.rounded(.down)), 0), rows - 2)
        let u = Float(min(max(fx - Double(c), 0), 1)), v = Float(min(max(fy - Double(r), 0), 1))
        let ha = post(h, rebase, cols, c, r), hb = post(h, rebase, cols, c + 1, r)
        let hc = post(h, rebase, cols, c, r + 1), hd = post(h, rebase, cols, c + 1, r + 1)
        if u >= v {
            // Triangle (a, b, d).
            return ha + u * (hb - ha) + v * (hd - hb)
        } else {
            // Triangle (a, d, c').
            return ha + u * (hd - hc) + v * (hc - ha)
        }
    }

    /// The contour cut of one triangle (render-space vertices) at a rebased level: nil, or the two crossing points.
    /// A vertex counts as above when y >= level. Zero-length cuts give nil.
    static func contourCut(_ v0: SIMD3<Float>, _ v1: SIMD3<Float>, _ v2: SIMD3<Float>, level: Float)
        -> (SIMD3<Float>, SIMD3<Float>)? {
        let v = [v0, v1, v2]
        let above = [v0.y >= level, v1.y >= level, v2.y >= level]
        let n = above.filter { $0 }.count
        guard n == 1 || n == 2 else { return nil }
        var points: [SIMD3<Float>] = []
        for i in 0..<3 {
            let j = (i + 1) % 3
            guard above[i] != above[j] else { continue }
            // Always from the lower end, so the two triangles that share an edge compute the same point.
            let (p, q) = v[i].y <= v[j].y ? (v[i], v[j]) : (v[j], v[i])
            let t = (level - p.y) / (q.y - p.y)
            points.append(p + t * (q - p))
        }
        guard points.count == 2, points[0] != points[1] else { return nil }
        return (points[0], points[1])
    }

    /// Number of points along one side of a point grid: spacing steps that fit the length, plus the start.
    static func pointCount(lengthM: Double, spacingM: Double) -> Int {
        Int((lengthM / spacingM + 1e-9).rounded(.down)) + 1
    }

    /// The point grid as 4 Float32 per point (x, y, z, size), row-major, south first.
    static func pointGrid(_ h: UnsafePointer<Float>, rebase: Float, cols: Int, rows: Int, cellSizeM: Double,
                          minEast: Double, minNorth: Double, spacingM: Double, heightMax: Float) -> [Float] {
        let width = Double(cols - 1) * cellSizeM, height = Double(rows - 1) * cellSizeM
        let nx = pointCount(lengthM: width, spacingM: spacingM), ny = pointCount(lengthM: height, spacingM: spacingM)
        var out: [Float] = []
        out.reserveCapacity(nx * ny * 4)
        for j in 0..<ny {
            let y = min(Double(j) * spacingM, height)
            for i in 0..<nx {
                let x = min(Double(i) * spacingM, width)
                let up = surfaceHeight(h, rebase: rebase, cols: cols, rows: rows, cellSizeM: cellSizeM, x: x, y: y)
                out.append(Float(minEast + x))
                out.append(up)
                out.append(Float(-(minNorth + y)))
                out.append(heightMax > 0 ? up / heightMax : 0)
            }
        }
        return out
    }

    /// A file written through a `.partial` and renamed on `finish`.
    final class PartialFile {
        let final: URL
        let partial: URL
        let handle: FileHandle
        private(set) var bytes = 0

        init(_ url: URL) throws {
            final = url
            partial = url.appendingPathExtension("partial")
            FileManager.default.createFile(atPath: partial.path, contents: nil)
            handle = try FileHandle(forWritingTo: partial)
        }

        deinit { try? handle.close() }

        func write(_ floats: [Float]) throws {
            guard !floats.isEmpty else { return }
            try floats.withUnsafeBytes { try handle.write(contentsOf: Data($0)) }
            bytes += floats.count * 4
        }

        func finish() throws {
            try handle.close()
            if FileManager.default.fileExists(atPath: final.path) { try FileManager.default.removeItem(at: final) }
            try FileManager.default.moveItem(at: partial, to: final)
        }
    }

    // MARK: Write

    @discardableResult
    public static func write(rawDirectory: URL, outputDirectory: URL, report: ((String) -> Void)? = nil) throws -> Manifest {
        // The raw form.
        let jsonURL = rawDirectory.appendingPathComponent("height.json")
        let heightURL = rawDirectory.appendingPathComponent("height.f32")
        guard let jsonData = try? Data(contentsOf: jsonURL) else {
            throw TerrainError("height.json is missing or unreadable in \(rawDirectory.path)")
        }
        let info: RawInfo
        do { info = try JSONDecoder().decode(RawInfo.self, from: jsonData) } catch {
            throw TerrainError("height.json is not a valid terrain raw description: \(error)")
        }
        guard info.format == rawFormat else {
            throw TerrainError("height.json format is \"\(info.format)\", expected \"\(rawFormat)\"")
        }
        guard info.sampling == "posts" else {
            throw TerrainError("height.json sampling is \"\(info.sampling)\", expected \"posts\"")
        }
        guard info.cols >= 2, info.rows >= 2 else {
            throw TerrainError("height.json cols and rows must be at least 2 (got \(info.cols) x \(info.rows))")
        }
        guard info.cellSizeM.isFinite, info.cellSizeM > 0 else {
            throw TerrainError("height.json cellSizeM must be above 0 (got \(info.cellSizeM))")
        }
        guard info.minEast.isFinite, info.minNorth.isFinite else {
            throw TerrainError("height.json minEast and minNorth must be finite")
        }
        let (postCount, overflow) = info.cols.multipliedReportingOverflow(by: info.rows)
        guard !overflow, postCount <= Int.max / 8 else { throw TerrainError("height.json grid is too large") }
        let mapped: Data
        do { mapped = try Data(contentsOf: heightURL, options: .alwaysMapped) } catch {
            throw TerrainError("height.f32 is missing or unreadable in \(rawDirectory.path)")
        }
        guard mapped.count == postCount * 4 else {
            throw TerrainError("height.f32 is \(mapped.count) bytes, expected \(postCount * 4) for \(info.cols) x \(info.rows) posts")
        }

        let fm = FileManager.default
        try fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        // A package is complete only once manifest.json is written, last. Removing an old manifest first means a failed
        // rebuild never leaves an old manifest beside new binary files; on failure the .partial files are removed too.
        let manifestURL = outputDirectory.appendingPathComponent("manifest.json")
        if fm.fileExists(atPath: manifestURL.path) { try fm.removeItem(at: manifestURL) }
        do {
            return try writePackage(mapped: mapped, info: info, postCount: postCount, outputDirectory: outputDirectory, report: report)
        } catch {
            for name in ["obstacles.bin", "solids.bin", "lines.bin", "points.bin", "mappoints.bin"] {
                try? fm.removeItem(at: outputDirectory.appendingPathComponent(name + ".partial"))
            }
            throw error
        }
    }

    private static func writePackage(mapped: Data, info: RawInfo, postCount: Int, outputDirectory: URL,
                                     report: ((String) -> Void)?) throws -> Manifest {
        return try mapped.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Manifest in
            let h = raw.baseAddress!.assumingMemoryBound(to: Float.self)
            let cols = info.cols, rows = info.rows
            let cell = info.cellSizeM
            let cellCols = cols - 1, cellRows = rows - 1

            // Minimum and maximum, and the finite check, in one pass.
            var minF = Float.infinity, maxRaw = -Float.infinity
            for i in 0..<postCount {
                let v = h[i]
                guard v.isFinite else {
                    throw TerrainError("height.f32 has a non-finite value at column \(i % cols), row \(i / cols)")
                }
                if v < minF { minF = v }
                if v > maxRaw { maxRaw = v }
            }
            let rebase = minF
            let heightMax = maxRaw - rebase

            // Vertex coordinates in render space, by column and by row.
            let xs: [Float] = (0..<cols).map { Float(info.minEast + Double($0) * cell) }
            let zs: [Float] = (0..<rows).map { Float(-(info.minNorth + Double($0) * cell)) }

            let maxEast = info.minEast + Double(cellCols) * cell
            let maxNorth = info.minNorth + Double(cellRows) * cell
            let extent = Manifest.Extent(minEast: info.minEast, maxEast: maxEast, minNorth: info.minNorth, maxNorth: maxNorth)
            let tileGrid = TileGrid(extent: extent, sizeM: tileSizeM)

            // A cell belongs to the tile holding its centre: the columns and rows of each tile.
            var colRange = [Range<Int>?](repeating: nil, count: tileGrid.cols)
            for c in 0..<cellCols {
                let t = tileGrid.colRow(east: info.minEast + (Double(c) + 0.5) * cell, north: info.minNorth).col
                if let r = colRange[t] { colRange[t] = r.lowerBound..<(c + 1) } else { colRange[t] = c..<(c + 1) }
            }
            var rowRange = [Range<Int>?](repeating: nil, count: tileGrid.rows)
            for r in 0..<cellRows {
                let t = tileGrid.colRow(east: info.minEast, north: info.minNorth + (Double(r) + 0.5) * cell).row
                if let q = rowRange[t] { rowRange[t] = q.lowerBound..<(r + 1) } else { rowRange[t] = r..<(r + 1) }
            }

            func vertex(_ c: Int, _ r: Int) -> SIMD3<Float> {
                SIMD3(xs[c], post(h, rebase, cols, c, r), zs[r])
            }

            // obstacles.bin: the max of each cell's four rebased corners, streamed one row at a time.
            let obstaclesFile = try PartialFile(outputDirectory.appendingPathComponent("obstacles.bin"))
            var obstacleRow = [Float](repeating: 0, count: cellCols)
            for r in 0..<cellRows {
                for c in 0..<cellCols {
                    obstacleRow[c] = max(max(post(h, rebase, cols, c, r), post(h, rebase, cols, c + 1, r)),
                                         max(post(h, rebase, cols, c, r + 1), post(h, rebase, cols, c + 1, r + 1)))
                }
                try obstaclesFile.write(obstacleRow)
            }
            try obstaclesFile.finish()

            // solids.bin, tile by tile, and the bounds as we go.
            var entries: [TileIndex.Entry] = []
            var tileCells: [(col: Int, row: Int, cols: Range<Int>, rows: Range<Int>)] = []
            let solidsFile = try PartialFile(outputDirectory.appendingPathComponent("solids.bin"))
            var solidVertices = 0
            for tr in 0..<tileGrid.rows {
                for tc in 0..<tileGrid.cols {
                    guard let cr = colRange[tc], let rr = rowRange[tr] else { continue }
                    try autoreleasepool {
                        var buffer: [Float] = []
                        buffer.reserveCapacity(cr.count * rr.count * 18)
                        var lo = Float.infinity, hi = -Float.infinity
                        for r in rr {
                            for c in cr {
                                let a = vertex(c, r), b = vertex(c + 1, r), cc = vertex(c, r + 1), d = vertex(c + 1, r + 1)
                                for t in cellTriangles(a: a, b: b, c: cc, d: d) {
                                    for p in [t.0, t.1, t.2] { buffer.append(p.x); buffer.append(p.y); buffer.append(p.z) }
                                }
                                lo = min(lo, min(min(a.y, b.y), min(cc.y, d.y)))
                                hi = max(hi, max(max(a.y, b.y), max(cc.y, d.y)))
                            }
                        }
                        try solidsFile.write(buffer)
                        let count = cr.count * rr.count * 6
                        entries.append(TileIndex.Entry(
                            col: tc, row: tr,
                            min: [Double(xs[cr.lowerBound]), -Double(zs[rr.lowerBound]), Double(lo)],
                            max: [Double(xs[cr.upperBound]), -Double(zs[rr.upperBound]), Double(hi)],
                            solidFirst: solidVertices, solidCount: count, lines: []))
                        tileCells.append((tc, tr, cr, rr))
                        solidVertices += count
                    }
                }
            }
            // The ground quad, last, as in the city packages.
            let alwaysFirst = solidVertices
            do {
                let x0 = Float(info.minEast - groundMargin), x1 = Float(maxEast + groundMargin)
                let y0 = Float(info.minNorth - groundMargin), y1 = Float(maxNorth + groundMargin)
                let a = SIMD3<Float>(x0, -0.5, -y0), b = SIMD3<Float>(x1, -0.5, -y0)
                let c = SIMD3<Float>(x1, -0.5, -y1), d = SIMD3<Float>(x0, -0.5, -y1)
                var quad: [Float] = []
                for p in [a, b, c, a, c, d] { quad.append(p.x); quad.append(p.y); quad.append(p.z) }
                try solidsFile.write(quad)
                solidVertices += 6
            }
            try solidsFile.finish()
            let triangleTotal = solidVertices / 3

            // lines.bin: the group "contour", then "index". Tile by tile, one buffer at a time.
            let datumOffset = Double(rebase)
            let linesFile = try PartialFile(outputDirectory.appendingPathComponent("lines.bin"))
            var segmentTotal = 0
            var groupCounts: [Int] = []
            for group in 0..<2 {
                let groupStart = segmentTotal
                for (k, tile) in tileCells.enumerated() {
                    try autoreleasepool {
                        var buffer: [Float] = []
                        for r in tile.rows {
                            for c in tile.cols {
                                let a = vertex(c, r), b = vertex(c + 1, r), cc = vertex(c, r + 1), d = vertex(c + 1, r + 1)
                                let lowest = min(min(a.y, b.y), min(cc.y, d.y)), highest = max(max(a.y, b.y), max(cc.y, d.y))
                                let kLo = Int(((Double(lowest) + datumOffset) / contourIntervalM).rounded(.down))
                                let kHi = Int(((Double(highest) + datumOffset) / contourIntervalM).rounded(.up))
                                for t in cellTriangles(a: a, b: b, c: cc, d: d) {
                                    for level in kLo...kHi {
                                        let isIndex = level % indexEvery == 0
                                        guard isIndex == (group == 1) else { continue }
                                        let rebased = Float(Double(level) * contourIntervalM - datumOffset)
                                        if let (p, q) = contourCut(t.0, t.1, t.2, level: rebased) {
                                            buffer.append(contentsOf: [p.x, p.y, p.z, q.x, q.y, q.z])
                                        }
                                    }
                                }
                            }
                        }
                        let n = buffer.count / 6
                        try linesFile.write(buffer)
                        entries[k].lines.append(TileIndex.Range(first: segmentTotal, count: n, farCount: n))
                        segmentTotal += n
                    }
                }
                groupCounts.append(segmentTotal - groupStart)
            }
            try linesFile.finish()

            // points.bin and mappoints.bin.
            func writePoints(_ name: String, spacing: Double) throws -> (bytes: Int, count: Int) {
                let floats = pointGrid(h, rebase: rebase, cols: cols, rows: rows, cellSizeM: cell,
                                       minEast: info.minEast, minNorth: info.minNorth, spacingM: spacing,
                                       heightMax: heightMax)
                let file = try PartialFile(outputDirectory.appendingPathComponent(name))
                try file.write(floats)
                try file.finish()
                return (file.bytes, floats.count / 4)
            }
            let points = try writePoints("points.bin", spacing: pointSpacingM)
            let mapPoints = try writePoints("mappoints.bin", spacing: mapPointSpacingM)

            // manifest.json
            let frame = LocalFrame(lon0: info.origin?.lon ?? 0, lat0: info.origin?.lat ?? 0)
            let lo = frame.coordinates(east: info.minEast, north: info.minNorth)
            let hi = frame.coordinates(east: maxEast, north: maxNorth)
            let filler = LineGroup.allCases.map { String(describing: $0) }
            let index = TileIndex(
                sizeM: tileSizeM, cols: tileGrid.cols, rows: tileGrid.rows,
                always: .init(solidFirst: alwaysFirst, solidCount: 6), entries: entries)
            var manifest = Manifest(
                formatVersion: formatVersion,
                name: info.name,
                origin: .init(lon: frame.lon0, lat: frame.lat0),
                bbox: .init(minLon: lo.lon, minLat: lo.lat, maxLon: hi.lon, maxLat: hi.lat),
                extentM: extent,
                overtureRelease: "none",
                attribution: info.attribution,
                licences: info.licences.map { .init(dataset: $0.dataset, license: $0.license, count: postCount) },
                files: [
                    .init(name: "solids.bin", bytes: solidsFile.bytes, count: solidVertices),
                    .init(name: "lines.bin", bytes: linesFile.bytes, count: segmentTotal),
                    .init(name: "obstacles.bin", bytes: obstaclesFile.bytes, count: cellCols * cellRows),
                    .init(name: "points.bin", bytes: points.bytes, count: points.count),
                    .init(name: "mappoints.bin", bytes: mapPoints.bytes, count: mapPoints.count),
                ],
                solidCount: entries.count,
                solidTriangleCount: triangleTotal,
                segmentCount: segmentTotal,
                lineGroups: filler.map { .init(name: $0, first: 0, count: 0) },
                obstacleGrid: .init(cols: cellCols, rows: cellRows, cellSizeM: cell,
                                    minEast: info.minEast, minNorth: info.minNorth),
                heights: .init(measured: 0, floors: 0, defaulted: 0),
                tiles: index)
            manifest.kind = "terrain"
            manifest.ceilingM = ((Double(heightMax) + 1500) / 100).rounded(.up) * 100
            manifest.datumOffsetM = datumOffset
            manifest.heightRange = .init(min: 0, max: Double(heightMax))
            manifest.datum = info.datum
            manifest.source = .init(adapter: info.source.adapter, seed: info.source.seed, version: info.source.version)
            // Valley routes and the path graph (TM4), made from the rebased heights; routes/ and streets.json are written
            // before the manifest, like the binary files.
            let generated = TerrainRoutes.generate(posts: h, rebase: rebase, cols: cols, rows: rows, cellSizeM: cell,
                                                   minEast: info.minEast, minNorth: info.minNorth,
                                                   ceilingM: manifest.ceilingM ?? 1500,
                                                   canyon: info.routes?.canyon == true)
            try TerrainRoutes.write(generated, to: outputDirectory)
            manifest.routes = generated.routes.map { .init(key: $0.key, name: $0.name) }
            if let report {
                report("routes \(generated.routes.count) (candidates \(generated.candidates), flown \(generated.flown))")
                if !generated.rejected.isEmpty {
                    report("  dropped: " + generated.rejected.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
                }
                for r in generated.routes {
                    report(String(format: "  %@ \"%@\": %d waypoints, %.1f km, min clearance %.0f m", r.key, r.name,
                                  r.file.waypoints.count, r.lengthM / 1000, r.minClearanceM))
                }
                report("streets \(generated.graph?.stretches.count ?? 0) stretches, "
                       + String(format: "%.1f km", generated.graph?.totalLengthKm ?? 0))
            }
            manifest.terrainLines = [
                .init(name: "contour", first: 0, count: groupCounts[0]),
                .init(name: "index", first: groupCounts[0], count: groupCounts[1]),
            ]
            try JSONEncoder.pretty.encode(manifest)
                .write(to: outputDirectory.appendingPathComponent("manifest.json"), options: .atomic)
            return manifest
        }
    }
}
