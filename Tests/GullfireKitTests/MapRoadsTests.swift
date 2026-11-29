import Foundation
import Testing
import simd
@testable import GullfireKit

/// The map file's layout and the simplification it is built from. No city data: everything is made here.
@Suite("map.bin layout and simplification")
struct MapRoadsTests {
    static func sample() -> [MapRoads.EncodedLevel] {
        [
            MapRoads.EncodedLevel(toleranceM: 2, tiers: [
                [SIMD4(0, 0, 10, 0), SIMD4(10, 0, 10, 10)],
                [SIMD4(1, 1, 2, 2)],
                [],
            ]),
            MapRoads.EncodedLevel(toleranceM: 8, tiers: [
                [SIMD4(0, 0, 10, 0)],
                [],
                [SIMD4(5, 5, -5, -5), SIMD4(-1, 2, 3, 4), SIMD4(0, 0, 0, 1)],
            ]),
        ]
    }

    @Test func roundTripKeepsHeaderAndSegments() throws {
        let data = MapRoads.encode(Self.sample())
        let map = try MapRoads.parse(data)

        #expect(Array(data.prefix(8)) == Array("GFMAP001".utf8))
        #expect(map.levels.count == 2)
        #expect(map.levels[0].toleranceM == 2)
        #expect(map.levels[0].segmentCount == 3)
        #expect(map.levels[0].tierFirst == [0, 2, 3])
        #expect(map.levels[0].tierCount == [2, 1, 0])
        #expect(map.levels[1].toleranceM == 8)
        #expect(map.levels[1].segmentCount == 4)
        #expect(map.levels[1].tierFirst == [0, 1, 1])
        #expect(map.levels[1].tierCount == [1, 0, 3])

        #expect(map.segments(level: 0, tier: 0) == [SIMD4(0, 0, 10, 0), SIMD4(10, 0, 10, 10)])
        #expect(map.segments(level: 0, tier: 1) == [SIMD4(1, 1, 2, 2)])
        #expect(map.segments(level: 1, tier: 0) == [SIMD4(0, 0, 10, 0)])
        #expect(map.segments(level: 1, tier: 2) == [SIMD4(5, 5, -5, -5), SIMD4(-1, 2, 3, 4), SIMD4(0, 0, 0, 1)])
    }

    @Test func blocksAreSixteenByteAlignedAndTiersAreContiguous() throws {
        let data = MapRoads.encode(Self.sample())
        let map = try MapRoads.parse(data)
        // Header: 12 + 2 * 32 = 76 bytes, padded to 80.
        #expect(map.levels[0].blockOffset == 80)
        #expect(map.levels.allSatisfy { $0.blockOffset % 16 == 0 })
        #expect(map.levels[1].blockOffset == 80 + 3 * 16)
        // Tiers 0 and 1 at level 0 are one range: both segments of tier 0 and the one of tier 1.
        #expect(map.byteRange(level: 0, tiers: 0...1) == 80..<(80 + 3 * 16))
        #expect(map.byteRange(level: 0, tiers: 2...2) == nil)
        #expect(map.byteRange(level: 1, tiers: 2...2) == (80 + 3 * 16 + 1 * 16)..<(80 + 3 * 16 + 4 * 16))
        #expect(data.count == 80 + 3 * 16 + 4 * 16)
    }

    @Test func emptyLevelsStillParse() throws {
        let levels = [MapRoads.EncodedLevel(toleranceM: 32, tiers: [[], [], []])]
        let map = try MapRoads.parse(MapRoads.encode(levels))
        #expect(map.levels[0].segmentCount == 0)
        #expect(map.segments(level: 0, tier: 1).isEmpty)
    }

    @Test func rejectsBadMagicAndTruncation() {
        var data = MapRoads.encode(Self.sample())
        data[0] = UInt8(ascii: "X")
        #expect(throws: MapRoadsError.badMagic) { try MapRoads.parse(data) }
        let short = MapRoads.encode(Self.sample()).prefix(100)
        #expect(throws: MapRoadsError.self) { try MapRoads.parse(Data(short)) }
        var extra = MapRoads.encode(Self.sample())
        extra.append(0)
        #expect(throws: MapRoadsError.self) { try MapRoads.parse(extra) }
    }

    @Test func mapsFromDiskTheSameAsItWasWritten() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(MapRoads.fileName)
        try MapRoads.encode(Self.sample()).write(to: url)
        let map = try MapRoads.read(from: url)
        #expect(map.levels.map(\.segmentCount) == [3, 4])
        #expect(map.segments(level: 1, tier: 2).count == 3)
    }

    // Simplification. A vertex is kept when it lies more than the tolerance from the chord it sits on.

    @Test func straightLineKeepsOnlyItsEnds() {
        let line: [SIMD2<Double>] = [[0, 0], [50, 0], [100, 0], [150, 0]]
        #expect(Simplify.douglasPeucker(line, tolerance: 2) == [[0, 0], [150, 0]])
    }

    @Test func bentVertexSurvivesOnlyBelowItsDistance() {
        // The middle vertex is 5 m off the chord from (0,0) to (200,0).
        let bent: [SIMD2<Double>] = [[0, 0], [100, 5], [200, 0]]
        #expect(Simplify.douglasPeucker(bent, tolerance: 2) == bent)
        #expect(Simplify.douglasPeucker(bent, tolerance: 8) == [[0, 0], [200, 0]])
    }

    @Test func distanceToSegmentMatchesGeometry() {
        let a = SIMD2<Double>(0, 0), b = SIMD2<Double>(10, 0)
        #expect(abs(Simplify.distance(from: [5, 3], toSegmentFrom: a, to: b) - 3) < 1e-12)
        #expect(abs(Simplify.distance(from: [-4, 3], toSegmentFrom: a, to: b) - 5) < 1e-12)
        #expect(abs(Simplify.distance(from: [13, 4], toSegmentFrom: a, to: b) - 5) < 1e-12)
        // A degenerate segment is a point.
        #expect(abs(Simplify.distance(from: [3, 4], toSegmentFrom: a, to: a) - 5) < 1e-12)
    }

    @Test func levelsAreCoarserAsTheToleranceGrows() {
        let wiggly: [SIMD2<Double>] = (0...40).map { i in
            SIMD2(Double(i) * 10, i.isMultiple(of: 2) ? 0 : 3)
        }
        let counts = MapRoads.levelTolerancesM.map { Simplify.douglasPeucker(wiggly, tolerance: $0).count }
        #expect(counts[0] >= counts[1])
        #expect(counts[1] >= counts[2])
        #expect(counts[2] == 2)
    }
}
