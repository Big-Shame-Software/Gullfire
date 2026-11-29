import Foundation
import simd

// map.bin: the road polylines for the overview map, simplified at three levels and grouped by tier.
//
// Layout. Little-endian throughout. Every value is 4 bytes unless noted.
//   offset 0        8 bytes   magic "GFMAP001"
//   offset 8        UInt32    level count (3)
//   offset 12       one header per level, 32 bytes each, in level order (2 m, 8 m, 32 m):
//                               Float32   tolerance in metres
//                               UInt32    segment count of the level, all tiers
//                               UInt32 x3 first-segment index of tier 0, 1 and 2, counted from the level's first segment
//                               UInt32 x3 segment count of tier 0, 1 and 2
//   then            zero bytes up to the next multiple of 16 (the header is 108 bytes for 3 levels, padded to 112)
//   then            one block per level, in header order. A block is that level's segments, grouped by tier
//                   (tier 0, then 1, then 2). A segment is 16 bytes: Float32 east0, north0, east1, north1, in metres
//                   from the package origin.
//
// A block starts at `blockOffset`, which is the padded header plus the bytes of the earlier blocks, so every block is
// 16-byte aligned. Tiers are grouped and in order, so tiers a...b of a level are one contiguous byte range: from
// blockOffset + 16 * tierFirst[a] for the sum of tierCount[a...b] segments. A reader can map the file and hand that
// range to Metal with no per-segment tier byte.
//
// Tier 0: motorway and trunk. Tier 1: primary and secondary. Tier 2: tertiary, residential, unclassified and
// living_street. Other road classes are not written.
//
// The file is not listed in manifest.json. The app adds it to installed maps itself and must not rewrite the manifest.

/// The overview map's roads: straight segments, simplified at three levels and grouped by tier.
public struct MapRoads: Sendable {
    /// One simplification level of the file.
    public struct Level: Sendable, Equatable {
        /// Douglas-Peucker tolerance in metres.
        public let toleranceM: Float
        /// Segments in the level, all tiers.
        public let segmentCount: Int
        /// Index of each tier's first segment, counted from the level's first segment.
        public let tierFirst: [Int]
        /// Segments in each tier.
        public let tierCount: [Int]
        /// Byte offset in the file of the level's first segment. Always a multiple of 16.
        public let blockOffset: Int
    }

    /// The file name inside a city package.
    public static let fileName = "map.bin"
    /// The first eight bytes of the file.
    public static let magic = "GFMAP001"
    /// The levels as written, in file order: finest first, in metres.
    public static let levelTolerancesM: [Double] = [2, 8, 32]
    /// The number of road tiers.
    public static let tierCount = 3

    static let segmentBytes = 16
    static let levelHeaderBytes = 32
    static let fixedHeaderBytes = 12

    /// The whole file, memory-mapped when read with `read(from:)`.
    public let data: Data
    public let levels: [Level]

    /// Header size in bytes for a file with `levelCount` levels, padded to 16 bytes.
    static func headerBytes(levelCount: Int) -> Int {
        (fixedHeaderBytes + levelHeaderBytes * levelCount + 15) & ~15
    }

    /// Memory-maps `map.bin`.
    public static func read(from url: URL) throws -> MapRoads {
        try parse(Data(contentsOf: url, options: .alwaysMapped))
    }

    /// Reads the header and checks that the sizes agree. Segments are not copied.
    public static func parse(_ data: Data) throws -> MapRoads {
        guard data.count >= fixedHeaderBytes else { throw MapRoadsError.truncated(expected: fixedHeaderBytes, actual: data.count) }
        guard data.prefix(magic.utf8.count).elementsEqual(magic.utf8) else { throw MapRoadsError.badMagic }
        let levelCount = Int(u32(data, 8))
        guard (1...16).contains(levelCount) else { throw MapRoadsError.badLevelCount(levelCount) }
        let headerEnd = headerBytes(levelCount: levelCount)
        guard data.count >= headerEnd else { throw MapRoadsError.truncated(expected: headerEnd, actual: data.count) }
        var levels: [Level] = []
        var offset = headerEnd
        for index in 0..<levelCount {
            let h = fixedHeaderBytes + levelHeaderBytes * index
            let segments = Int(u32(data, h + 4))
            let first = (0..<tierCount).map { Int(u32(data, h + 8 + 4 * $0)) }
            let count = (0..<tierCount).map { Int(u32(data, h + 20 + 4 * $0)) }
            guard count.reduce(0, +) == segments, first[0] == 0,
                  first.indices.dropFirst().allSatisfy({ t in first[t] == first[t - 1] + count[t - 1] }) else {
                throw MapRoadsError.inconsistentLevel(index)
            }
            levels.append(Level(toleranceM: f32(data, h), segmentCount: segments, tierFirst: first,
                                tierCount: count, blockOffset: offset))
            offset += segments * segmentBytes
        }
        guard data.count == offset else { throw MapRoadsError.sizeMismatch(expected: offset, actual: data.count) }
        return MapRoads(data: data, levels: levels)
    }

    /// Byte range in `data` of the segments of `tiers` at `level`, or nil when there are none. Tiers are contiguous.
    public func byteRange(level: Int, tiers: ClosedRange<Int>) -> Range<Int>? {
        let lv = levels[level]
        let count = tiers.reduce(0) { $0 + lv.tierCount[$1] }
        guard count > 0 else { return nil }
        let start = lv.blockOffset + lv.tierFirst[tiers.lowerBound] * MapRoads.segmentBytes
        return start..<(start + count * MapRoads.segmentBytes)
    }

    /// The segments of one tier at one level, copied out (for tests and tools; the renderer reads the mapped bytes).
    public func segments(level: Int, tier: Int) -> [SIMD4<Float>] {
        let lv = levels[level]
        let start = lv.blockOffset + lv.tierFirst[tier] * MapRoads.segmentBytes
        return (0..<lv.tierCount[tier]).map { i in
            let o = start + i * MapRoads.segmentBytes
            return SIMD4(MapRoads.f32(data, o), MapRoads.f32(data, o + 4), MapRoads.f32(data, o + 8), MapRoads.f32(data, o + 12))
        }
    }

    static func u32(_ data: Data, _ offset: Int) -> UInt32 {
        data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    static func f32(_ data: Data, _ offset: Int) -> Float {
        Float(bitPattern: u32(data, offset))
    }

    /// One level as written: its tolerance and its segments per tier.
    struct EncodedLevel {
        var toleranceM: Float
        var tiers: [[SIMD4<Float>]]
    }

    /// Encodes the file. `levels` are in file order and each has `tierCount` tiers.
    static func encode(_ levels: [EncodedLevel]) -> Data {
        let headerEnd = headerBytes(levelCount: levels.count)
        let segmentTotal = levels.reduce(0) { $0 + $1.tiers.reduce(0) { $0 + $1.count } }
        var out = Data(capacity: headerEnd + segmentTotal * segmentBytes)
        out.append(contentsOf: Array(magic.utf8))
        appendU32(&out, UInt32(levels.count))
        for level in levels {
            let counts = level.tiers.map(\.count)
            appendU32(&out, level.toleranceM.bitPattern)
            appendU32(&out, UInt32(counts.reduce(0, +)))
            var running = 0
            for count in counts {
                appendU32(&out, UInt32(running))
                running += count
            }
            for count in counts { appendU32(&out, UInt32(count)) }
        }
        out.append(contentsOf: [UInt8](repeating: 0, count: headerEnd - out.count))
        for level in levels {
            for tier in level.tiers {
                for s in tier {
                    appendU32(&out, s.x.bitPattern)
                    appendU32(&out, s.y.bitPattern)
                    appendU32(&out, s.z.bitPattern)
                    appendU32(&out, s.w.bitPattern)
                }
            }
        }
        return out
    }

    static func appendU32(_ out: inout Data, _ value: UInt32) {
        withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) }
    }
}

/// Why `map.bin` could not be read.
public enum MapRoadsError: Error, Equatable {
    case truncated(expected: Int, actual: Int)
    case badMagic
    case badLevelCount(Int)
    case inconsistentLevel(Int)
    case sizeMismatch(expected: Int, actual: Int)
}

/// Road tiers for the map and the street names. Shared by `map.bin` and `labels.json`.
public enum RoadTiers {
    static let table: [String: Int] = [
        "motorway": 0, "trunk": 0,
        "primary": 1, "secondary": 1,
        "tertiary": 2, "residential": 2, "unclassified": 2, "living_street": 2,
    ]

    /// The tier of a road class, or nil when the class is not drawn on the map or named.
    public static func tier(of roadClass: String) -> Int? {
        table[roadClass]
    }
}

/// Douglas-Peucker simplification, with the same rule as GEOS's simplifier: a vertex is kept when its distance to the
/// chord of the span it sits in is more than the tolerance. The first farthest vertex wins a tie.
enum Simplify {
    static func douglasPeucker(_ points: [SIMD2<Double>], tolerance: Double) -> [SIMD2<Double>] {
        let n = points.count
        guard n > 2 else { return points }
        var keep = [Bool](repeating: false, count: n)
        keep[0] = true
        keep[n - 1] = true
        // Explicit stack, so a long road cannot overflow the call stack.
        var spans: [(Int, Int)] = [(0, n - 1)]
        while let (i, j) = spans.popLast() {
            guard j - i >= 2 else { continue }
            var farthest = -1.0
            var index = i
            for k in (i + 1)..<j {
                let d = distance(from: points[k], toSegmentFrom: points[i], to: points[j])
                if d > farthest {
                    farthest = d
                    index = k
                }
            }
            if farthest > tolerance {
                keep[index] = true
                spans.append((i, index))
                spans.append((index, j))
            }
        }
        var out: [SIMD2<Double>] = []
        out.reserveCapacity(n)
        for k in 0..<n where keep[k] { out.append(points[k]) }
        return out
    }

    /// Distance from a point to a segment, the same formula GEOS uses.
    static func distance(from p: SIMD2<Double>, toSegmentFrom a: SIMD2<Double>, to b: SIMD2<Double>) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        if len2 == 0 { return simd_length(p - a) }
        let r = ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2
        if r <= 0 { return simd_length(p - a) }
        if r >= 1 { return simd_length(p - b) }
        let s = ((a.y - p.y) * dx - (a.x - p.x) * dy) / len2
        return abs(s) * len2.squareRoot()
    }
}

/// Collects the simplified segments of every road while the build streams the features.
struct MapRoadsAccumulator {
    /// `[level][tier]` segments.
    private(set) var tiers: [[[SIMD4<Float>]]] = Array(
        repeating: Array(repeating: [], count: MapRoads.tierCount),
        count: MapRoads.levelTolerancesM.count)

    /// Adds one road part (metres from the origin) of the given tier at every level.
    mutating func add(_ points: [SIMD2<Double>], tier: Int) {
        for level in 0..<MapRoads.levelTolerancesM.count {
            let kept = Simplify.douglasPeucker(points, tolerance: MapRoads.levelTolerancesM[level])
            guard kept.count >= 2 else { continue }
            for k in 0..<(kept.count - 1) {
                tiers[level][tier].append(SIMD4(Float(kept[k].x), Float(kept[k].y),
                                                Float(kept[k + 1].x), Float(kept[k + 1].y)))
            }
        }
    }

    /// Segment counts `[level][tier]`.
    var segmentCounts: [[Int]] { tiers.map { $0.map(\.count) } }

    func encoded() -> Data {
        MapRoads.encode(zip(MapRoads.levelTolerancesM, tiers).map {
            MapRoads.EncodedLevel(toleranceM: Float($0.0), tiers: $0.1)
        })
    }
}
