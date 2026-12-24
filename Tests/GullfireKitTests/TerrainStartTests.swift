import Foundation
import Testing
@testable import GullfireKit

/// The Country start altitude (TM4): the highest ground within 1 km plus 100 m, capped at the ceiling less 50 m, never below
/// the city rule. A city (or any non-terrain source) keeps the city rule.
@Suite("Country start altitude", .serialized)
struct TerrainStartTests {
    static let map: CityPackage = {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TerrainStartTests-\(UUID().uuidString)", isDirectory: true)
        let packed = try! TerrainWriterTests.pack(root, cols: 161, rows: 161, cellSizeM: 25, minEast: -2000, minNorth: -2000,
                                                  height: { TerrainRenderTests.raw($0, $1) })
        return try! CityPackage.openTerrain(directory: packed.out)
    }()

    /// The highest ground within 1 km of `p`, read on a 5 m grid.
    static func highest(near p: SIMD2<Double>) -> Double {
        var best = 0.0
        var dx = -1000.0
        while dx <= 1000 {
            var dy = -1000.0
            while dy <= 1000 {
                if dx * dx + dy * dy <= 1_000_000 { best = max(best, Double(map.obstacleHeight(east: p.x + dx, north: p.y + dy))) }
                dy += 5
            }
            dx += 5
        }
        return best
    }

    @Test func countryStartIsTheHighestGroundWithin1kmPlus100m() throws {
        let tuning = FlightTuning.forMap(Self.map.manifest)
        let extent = Self.map.manifest.extentM
        for p in [SIMD2(0.0, 0.0), SIMD2(-600, 200), SIMD2(1000, -800), SIMD2(0, 900)] {
            let expected = Self.highest(near: p) + 100
            let city = FlightStart.altitude(at: p, obstacles: Self.map, tuning: tuning)
            #expect(expected < tuning.ceiling - 50, "the test spot must not meet the cap")
            let got = try #require(FlightStart.countryAltitude(at: p, obstacles: Self.map, tuning: tuning))
            #expect(abs(got - max(expected, city ?? 0)) <= 1, "\(p): \(got) against \(expected)")
            // The start-spot rule picks it by itself, from the package's kind.
            guard case .success(let start) = StartSpot(east: p.x, north: p.y, headingDeg: 90).check(obstacles: Self.map, extent: extent, tuning: tuning) else {
                Issue.record("\(p) refused")
                continue
            }
            #expect(start.altitude == got)
            #expect(got >= (city ?? 0))
        }
        // And the default start of the map.
        let c = FlightStart.countryDefault(package: Self.map, tuning: tuning)
        #expect(c.altitude >= (FlightStart.altitude(at: SIMD2(c.east, c.north), obstacles: Self.map, tuning: tuning) ?? 0))
        #expect(abs(c.altitude - (Self.highest(near: SIMD2(c.east, c.north)) + 100)) <= 1)
    }

    @Test func theCeilingCapsItButNeverBelowTheCityRule() throws {
        var tuning = FlightTuning.forMap(Self.map.manifest)
        let p = SIMD2(0.0, 900.0)
        let base = try #require(FlightStart.altitude(at: p, obstacles: Self.map, tuning: tuning))
        tuning.ceiling = base + 120   // the rule wants more than ceiling - 50
        #expect(Self.highest(near: p) + 100 > tuning.ceiling - 50)
        let got = try #require(FlightStart.countryAltitude(at: p, obstacles: Self.map, tuning: tuning))
        #expect(got == max(base, tuning.ceiling - 50))
        tuning.ceiling = base + 10   // the cap is below the city rule: the city rule stands
        #expect(FlightStart.countryAltitude(at: p, obstacles: Self.map, tuning: tuning) == base)
        tuning.ceiling = base - 1    // the city rule itself is too tall
        #expect(FlightStart.countryAltitude(at: p, obstacles: Self.map, tuning: tuning) == nil)
    }

    @Test func aCityStartIsUnchanged() throws {
        let tuning = FlightTuning()
        let extent = Manifest.Extent(minEast: -2000, maxEast: 2000, minNorth: -2000, maxNorth: 2000)
        let city = TerrainStartTests.CityLike()
        let want = try #require(FlightStart.altitude(at: SIMD2(0, 0), obstacles: city, tuning: tuning))
        guard case .success(let start) = FlightStart.check(east: 0, north: 0, heading: 0, obstacles: city, extent: extent, tuning: tuning) else {
            Issue.record("refused")
            return
        }
        #expect(start.altitude == want)
        #expect(want == max(tuning.floor, 40 + tuning.clearance))
        // The same spot on the terrain map with `terrain: false` also keeps the city rule.
        let tm = FlightTuning.forMap(Self.map.manifest)
        guard case .success(let s2) = FlightStart.check(east: 0, north: 900, heading: 0, obstacles: Self.map, extent: Self.map.manifest.extentM,
                                                        tuning: tm, terrain: false) else {
            Issue.record("refused")
            return
        }
        #expect(s2.altitude == FlightStart.altitude(at: SIMD2(0, 900), obstacles: Self.map, tuning: tm))
    }

    /// A flat 40 m roof field: not a CityPackage, so the city rule.
    struct CityLike: ObstacleSource {
        func height(east: Double, north: Double) -> Float { 40 }
    }
}
