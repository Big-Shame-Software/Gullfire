import Foundation
import Testing
@testable import GullfireKit

/// The obstacle page prefetch (1.4 hitch): it only advises the system, so the tests check that boxes inside, partly outside,
/// wholly outside and empty do not crash, and that the row ranges it advises are the right ones.

@Suite("Cell range for a box")
struct CellRangeTests {
    @Test func insideAndClipped() {
        // 10 cells of 4 m from origin 0: cell 0 is [0, 4).
        #expect(ObstacleGrid.cellRange(lo: 5, hi: 9, origin: 0, cellSize: 4, count: 10) == 1...2)
        #expect(ObstacleGrid.cellRange(lo: -100, hi: 9, origin: 0, cellSize: 4, count: 10) == 0...2)
        #expect(ObstacleGrid.cellRange(lo: 30, hi: 1000, origin: 0, cellSize: 4, count: 10) == 7...9)
    }

    @Test func wholeGridAndOutside() {
        #expect(ObstacleGrid.cellRange(lo: -1e9, hi: 1e9, origin: 0, cellSize: 4, count: 10) == 0...9)
        #expect(ObstacleGrid.cellRange(lo: 40, hi: 80, origin: 0, cellSize: 4, count: 10) == nil)
        #expect(ObstacleGrid.cellRange(lo: -80, hi: -1, origin: 0, cellSize: 4, count: 10) == nil)
    }

    @Test func emptyOrNonFiniteIsNil() {
        #expect(ObstacleGrid.cellRange(lo: 9, hi: 5, origin: 0, cellSize: 4, count: 10) == nil)
        #expect(ObstacleGrid.cellRange(lo: .nan, hi: 5, origin: 0, cellSize: 4, count: 10) == nil)
        #expect(ObstacleGrid.cellRange(lo: 0, hi: .infinity, origin: 0, cellSize: 4, count: 10) == nil)
        #expect(ObstacleGrid.cellRange(lo: 0, hi: 5, origin: 0, cellSize: 0, count: 10) == nil)
    }
}

/// Real packages, where built (Chicago and CookCounty). Skips a package that is not built.
@Suite("Obstacle page prefetch on a real package")
struct ObstaclePrefetchTests {
    static let packages: [URL] = ["Chicago", "CookCounty"]
        .map { PackageTests.root.appendingPathComponent("Cities/\($0)", isDirectory: true) }
        .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("obstacles.bin").path) }
        .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("manifest.json").path) }

    @Test func insideBoxAdvisesRowsWithinTheData() throws {
        for dir in Self.packages {
            let city = try CityPackage.open(directory: dir)
            let g = city.manifest.obstacleGrid
            let ranges = city.obstacleByteRanges(minEast: g.minEast, maxEast: g.minEast + 500,
                                                 minNorth: g.minNorth, maxNorth: g.minNorth + 500)
            #expect(!ranges.isEmpty, "\(dir.lastPathComponent) has no cells in its first 500 m")
            for range in ranges {
                #expect(range.lowerBound >= 0 && range.upperBound <= city.obstacles.count && !range.isEmpty)
                #expect(range.count % 4 == 0)
            }
            city.prefetchObstacles(minEast: g.minEast, maxEast: g.minEast + 500,
                                   minNorth: g.minNorth, maxNorth: g.minNorth + 500)
            let resident = city.obstacleResidency(minEast: g.minEast, maxEast: g.minEast + 500,
                                                  minNorth: g.minNorth, maxNorth: g.minNorth + 500)
            #expect(resident.map { $0 >= 0 && $0 <= 1 } ?? false)
        }
    }

    @Test func boxesPartlyOrWhollyOutsideAndEmptyDoNotCrash() throws {
        for dir in Self.packages {
            let city = try CityPackage.open(directory: dir)
            let g = city.manifest.obstacleGrid
            let far = g.minEast + Double(g.cols) * g.cellSizeM
            let boxes: [(Double, Double, Double, Double)] = [
                (g.minEast - 5_000, g.minEast + 300, g.minNorth - 5_000, g.minNorth + 300),   // partly outside
                (far + 1_000, far + 2_000, g.minNorth, g.minNorth + 500),                      // wholly outside (east)
                (-1e12, 1e12, -1e12, 1e12),                                                    // everything
                (g.minEast + 300, g.minEast + 100, g.minNorth, g.minNorth + 500),              // empty (east < west)
                (g.minEast + 100, g.minEast + 100, g.minNorth + 100, g.minNorth + 100),        // a single point
                (.nan, 0, 0, 0),                                                               // not a number
            ]
            for b in boxes {
                city.prefetchObstacles(minEast: b.0, maxEast: b.1, minNorth: b.2, maxNorth: b.3)
                _ = city.obstacleResidency(minEast: b.0, maxEast: b.1, minNorth: b.2, maxNorth: b.3)
            }
            // Wholly outside and empty boxes advise nothing and have no residency.
            #expect(city.obstacleResidency(minEast: far + 1_000, maxEast: far + 2_000,
                                           minNorth: g.minNorth, maxNorth: g.minNorth + 500) == nil)
            #expect(city.obstacleResidency(minEast: g.minEast + 300, maxEast: g.minEast + 100,
                                           minNorth: g.minNorth, maxNorth: g.minNorth + 500) == nil)
        }
    }
}
