import Foundation

public enum PackageError: Error, Equatable {
    case unsupportedFormat(Int)
    case sizeMismatch(file: String, expected: Int, actual: Int)
    /// A terrain manifest whose `terrainLines` table is missing, too long, or out of step with lines.bin or the tiles.
    case badTerrainLines
}

/// A city package opened read-only. The binary files are memory-mapped, so the system can
/// drop their pages under pressure without any copy.
public struct CityPackage: Sendable {
    public let directory: URL
    public let manifest: Manifest
    public let solids: Data
    public let lines: Data
    public let obstacles: Data
    /// Terrain packages only (nil for cities): points.bin, the dot field (16 bytes per point: x, y, z, size), and mappoints.bin,
    /// the corner map's field. Memory-mapped like the other files.
    public let points: Data?
    public let mapPoints: Data?

    /// True for a terrain package (`kind` "terrain", format 2), which `openTerrain` opens.
    public var isTerrain: Bool { manifest.kind == "terrain" }

    init(directory: URL, manifest: Manifest, solids: Data, lines: Data, obstacles: Data,
         points: Data? = nil, mapPoints: Data? = nil) {
        self.directory = directory
        self.manifest = manifest
        self.solids = solids
        self.lines = lines
        self.obstacles = obstacles
        self.points = points
        self.mapPoints = mapPoints
    }

    /// Opens a terrain package (written by `gullfire-pack terrain`): format 2, `kind` "terrain". Maps the same files as `open`,
    /// plus points.bin and mappoints.bin, each checked against its `files` entry (16 bytes per point).
    public static func openTerrain(directory: URL) throws -> CityPackage {
        let manifest = try JSONDecoder().decode(Manifest.self,
                                                from: Data(contentsOf: directory.appendingPathComponent("manifest.json")))
        guard manifest.formatVersion == 2, manifest.kind == "terrain" else {
            throw PackageError.unsupportedFormat(manifest.formatVersion)
        }
        let solids = try Data(contentsOf: directory.appendingPathComponent("solids.bin"), options: .alwaysMapped)
        let lines = try Data(contentsOf: directory.appendingPathComponent("lines.bin"), options: .alwaysMapped)
        let obstacles = try Data(contentsOf: directory.appendingPathComponent("obstacles.bin"), options: .alwaysMapped)
        let expectedSolids = manifest.solidTriangleCount * 3 * 12
        guard solids.count == expectedSolids else {
            throw PackageError.sizeMismatch(file: "solids.bin", expected: expectedSolids, actual: solids.count)
        }
        let expectedLines = manifest.segmentCount * 24
        guard lines.count == expectedLines else {
            throw PackageError.sizeMismatch(file: "lines.bin", expected: expectedLines, actual: lines.count)
        }
        let expectedObstacles = manifest.obstacleGrid.cols * manifest.obstacleGrid.rows * 4
        guard obstacles.count == expectedObstacles else {
            throw PackageError.sizeMismatch(file: "obstacles.bin", expected: expectedObstacles, actual: obstacles.count)
        }
        // The terrain line table: 1 to 5 groups (the renderer keeps runs for at most `LineGroup`'s five), each inside lines.bin,
        // and every tile with one range per group, inside its group.
        let groups = manifest.terrainLines ?? []
        guard (1...LineGroup.allCases.count).contains(groups.count),
              groups.allSatisfy({ $0.first >= 0 && $0.count >= 0 && $0.first + $0.count <= manifest.segmentCount }),
              (manifest.tiles?.entries ?? []).allSatisfy({ entry in
                  entry.lines.count == groups.count && zip(entry.lines, groups).allSatisfy { range, group in
                      range.first >= group.first && range.count >= 0 && range.first + range.count <= group.first + group.count
                  }
              })
        else { throw PackageError.badTerrainLines }
        func points(_ name: String) throws -> Data {
            let count = manifest.files.first { $0.name == name }?.count ?? 0
            let data = try Data(contentsOf: directory.appendingPathComponent(name), options: .alwaysMapped)
            guard data.count == count * 16 else {
                throw PackageError.sizeMismatch(file: name, expected: count * 16, actual: data.count)
            }
            return data
        }
        return CityPackage(directory: directory, manifest: manifest, solids: solids, lines: lines, obstacles: obstacles,
                           points: try points("points.bin"), mapPoints: try points("mappoints.bin"))
    }

    /// Opens either kind of map: reads the manifest once, then format 1 goes to `open` and format 2 terrain to `openTerrain`.
    /// Anything else throws `unsupportedFormat`.
    public static func openMap(directory: URL) throws -> CityPackage {
        let manifest = try JSONDecoder().decode(Manifest.self,
                                                from: Data(contentsOf: directory.appendingPathComponent("manifest.json")))
        switch manifest.formatVersion {
        case 1: return try open(directory: directory)
        case 2 where manifest.kind == "terrain": return try openTerrain(directory: directory)
        default: throw PackageError.unsupportedFormat(manifest.formatVersion)
        }
    }

    public static func open(directory: URL) throws -> CityPackage {
        let manifest = try JSONDecoder().decode(Manifest.self,
                                                from: Data(contentsOf: directory.appendingPathComponent("manifest.json")))
        guard manifest.formatVersion == 1 else { throw PackageError.unsupportedFormat(manifest.formatVersion) }
        let solids = try Data(contentsOf: directory.appendingPathComponent("solids.bin"), options: .alwaysMapped)
        let lines = try Data(contentsOf: directory.appendingPathComponent("lines.bin"), options: .alwaysMapped)
        let obstacles = try Data(contentsOf: directory.appendingPathComponent("obstacles.bin"), options: .alwaysMapped)

        let expectedSolids = manifest.solidTriangleCount * 3 * 12
        guard solids.count == expectedSolids else {
            throw PackageError.sizeMismatch(file: "solids.bin", expected: expectedSolids, actual: solids.count)
        }
        let expectedLines = manifest.segmentCount * 24
        guard lines.count == expectedLines else {
            throw PackageError.sizeMismatch(file: "lines.bin", expected: expectedLines, actual: lines.count)
        }
        let expectedObstacles = manifest.obstacleGrid.cols * manifest.obstacleGrid.rows * 4
        guard obstacles.count == expectedObstacles else {
            throw PackageError.sizeMismatch(file: "obstacles.bin", expected: expectedObstacles, actual: obstacles.count)
        }
        return CityPackage(directory: directory, manifest: manifest,
                           solids: solids, lines: lines, obstacles: obstacles)
    }

    /// Segment indices for one line group.
    public func lineRange(_ group: LineGroup) -> Range<Int> {
        let range = manifest.lineGroups[group.rawValue]
        return range.first..<(range.first + range.count)
    }

    /// Tallest building height at a point, in metres (0 where nothing stands or outside the grid).
    public func obstacleHeight(east: Double, north: Double) -> Float {
        let g = manifest.obstacleGrid
        guard let index = ObstacleGrid.index(east: east, north: north, minEast: g.minEast, minNorth: g.minNorth,
                                             cellSize: g.cellSizeM, cols: g.cols, rows: g.rows) else { return 0 }
        return obstacles.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: index * 4, as: Float.self) }
    }

    /// Byte ranges of obstacles.bin (one per grid row, row-major) covering a box in metres, clipped to the grid. Empty when the
    /// box is empty or lies wholly outside the grid.
    func obstacleByteRanges(minEast: Double, maxEast: Double, minNorth: Double, maxNorth: Double) -> [Range<Int>] {
        let g = manifest.obstacleGrid
        guard let cols = ObstacleGrid.cellRange(lo: minEast, hi: maxEast, origin: g.minEast, cellSize: g.cellSizeM, count: g.cols),
              let rows = ObstacleGrid.cellRange(lo: minNorth, hi: maxNorth, origin: g.minNorth, cellSize: g.cellSizeM, count: g.rows)
        else { return [] }
        return rows.map { r in (r * g.cols + cols.lowerBound) * 4 ..< (r * g.cols + cols.upperBound + 1) * 4 }
    }

    /// Asks the system to read ahead the pages of obstacles.bin under a box in metres (madvise MADV_WILLNEED). It only advises:
    /// no byte is read into the app's memory, and a box outside the grid, or an empty one, does nothing.
    public func prefetchObstacles(minEast: Double, maxEast: Double, minNorth: Double, maxNorth: Double) {
        let ranges = obstacleByteRanges(minEast: minEast, maxEast: maxEast, minNorth: minNorth, maxNorth: maxNorth)
        guard !ranges.isEmpty else { return }
        let page = Int(getpagesize())
        obstacles.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            let origin = Int(bitPattern: base)
            for range in ranges {
                let start = (origin + range.lowerBound) & ~(page - 1)
                let end = min(origin + raw.count, (origin + range.upperBound + page - 1) & ~(page - 1))
                guard end > start, let address = UnsafeMutableRawPointer(bitPattern: start) else { continue }
                _ = madvise(address, end - start, MADV_WILLNEED)
            }
        }
    }

    /// Share (0...1) of the pages under a box of obstacles.bin that the system reports as resident (mincore), sampling at most
    /// `maxSamples` pages evenly. nil for a box outside the grid. Reads no obstacle data; used for the capture logs.
    public func obstacleResidency(minEast: Double, maxEast: Double, minNorth: Double, maxNorth: Double,
                                  maxSamples: Int = 4000) -> Double? {
        let ranges = obstacleByteRanges(minEast: minEast, maxEast: maxEast, minNorth: minNorth, maxNorth: maxNorth)
        guard !ranges.isEmpty else { return nil }
        let page = Int(getpagesize())
        let origin = obstacles.withUnsafeBytes { Int(bitPattern: $0.baseAddress) }
        // Each row's whole pages, as (first page address, page count).
        let spans: [(start: Int, count: Int)] = ranges.map { range in
            let start = (origin + range.lowerBound) & ~(page - 1)
            let end = (origin + range.upperBound + page - 1) & ~(page - 1)
            return (start, max(0, (end - start) / page))
        }
        let total = spans.reduce(0) { $0 + $1.count }
        guard total > 0 else { return nil }
        let step = max(1, total / max(1, maxSamples))
        var sampled = 0, resident = 0, offset = 0, next = 0
        for span in spans {
            while next < offset + span.count {
                var vector: CChar = 0
                let address = UnsafeMutableRawPointer(bitPattern: span.start + (next - offset) * page)
                if mincore(address, page, &vector) == 0 {
                    sampled += 1
                    if Int(vector) & 1 != 0 { resident += 1 }
                }
                next += step
            }
            offset += span.count
        }
        return sampled > 0 ? Double(resident) / Double(sampled) : nil
    }

    /// Landmarks written beside the package.
    public func landmarks() throws -> [Landmark] {
        struct File: Decodable { let landmarks: [Landmark] }
        let data = try Data(contentsOf: directory.appendingPathComponent("landmarks.json"))
        return try JSONDecoder().decode(File.self, from: data).landmarks
    }

    /// Landmarks whose names contain none of the words as a whole word (see `RecipeList.isExcluded`).
    /// Filters at read time, so packages written before the filter existed are covered too.
    public func landmarks(excluding words: [String]) throws -> [Landmark] {
        try landmarks().filter { !RecipeList.isExcluded($0.name, words: words) }
    }
}
