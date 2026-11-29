import Foundation

public enum PackageError: Error, Equatable {
    case unsupportedFormat(Int)
    case sizeMismatch(file: String, expected: Int, actual: Int)
}

/// A city package opened read-only. The binary files are memory-mapped, so the system can
/// drop their pages under pressure without any copy.
public struct CityPackage: Sendable {
    public let directory: URL
    public let manifest: Manifest
    public let solids: Data
    public let lines: Data
    public let obstacles: Data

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
