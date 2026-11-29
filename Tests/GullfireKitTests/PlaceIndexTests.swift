import Foundation
import Testing
import simd
@testable import GullfireKit

/// Places as shapes (1.4 suburb names): point in place, the grid lookups, and the where line's " IN <PLACE>" part on
/// synthetic places. The real Cook County places are checked when that package is built with format 2 labels.
@Suite("suburb names: points in places")
struct PlaceIndexTests {
    static func square(_ name: String, _ e0: Double, _ n0: Double, _ e1: Double, _ n1: Double) -> PlaceShape {
        PlaceShape(name: name, rings: [[SIMD2(e0, n0), SIMD2(e1, n0), SIMD2(e1, n1), SIMD2(e0, n1)]])
    }

    @Test("a point inside a square is in it, one outside is not")
    func insideAndOutside() {
        let rings = Self.square("A", 0, 0, 1000, 1000).rings
        #expect(PlaceIndex.evenOdd(SIMD2(500, 500), rings: rings))
        #expect(!PlaceIndex.evenOdd(SIMD2(1500, 500), rings: rings))
        #expect(!PlaceIndex.evenOdd(SIMD2(500, -1), rings: rings))
    }

    @Test("a point on an edge is decided by the fixed half-open rule: south and west in, north and east out")
    func edgeRule() {
        let rings = Self.square("A", 0, 0, 1000, 1000).rings
        #expect(PlaceIndex.evenOdd(SIMD2(0, 500), rings: rings), "west edge is in")
        #expect(PlaceIndex.evenOdd(SIMD2(500, 0), rings: rings), "south edge is in")
        #expect(!PlaceIndex.evenOdd(SIMD2(1000, 500), rings: rings), "east edge is out")
        #expect(!PlaceIndex.evenOdd(SIMD2(500, 1000), rings: rings), "north edge is out")
        // Two squares sharing an edge: the shared edge belongs to exactly one of them.
        let left = Self.square("L", 0, 0, 1000, 1000), right = Self.square("R", 1000, 0, 2000, 1000)
        let index = PlaceIndex(places: [left, right])
        #expect(index.places(containing: SIMD2(1000, 500)) == [1])
    }

    @Test("two rings make one place: a point in either ring is in it")
    func twoRings() {
        let skokie = PlaceShape(name: "Skokie", rings: [
            [SIMD2(0, 0), SIMD2(100, 0), SIMD2(100, 100), SIMD2(0, 100)],
            [SIMD2(500, 500), SIMD2(600, 500), SIMD2(600, 600), SIMD2(500, 600)],
        ])
        let index = PlaceIndex(places: [skokie])
        #expect(index.firstPlace(containing: SIMD2(50, 50)) == 0)
        #expect(index.firstPlace(containing: SIMD2(550, 550)) == 0)
        #expect(index.firstPlace(containing: SIMD2(300, 300)) == nil)
    }

    @Test("a place with no ring is dropped, and a short ring is ignored")
    func emptyPlaces() {
        let index = PlaceIndex(places: [PlaceShape(name: "Empty", rings: []),
                                        PlaceShape(name: "Two", rings: [[SIMD2(0, 0), SIMD2(1, 1)]]),
                                        Self.square("Real", 0, 0, 10, 10)])
        #expect(index.places.map(\.name) == ["Real"])
        #expect(index.firstPlace(containing: SIMD2(5, 5)) == 0)
        #expect(PlaceIndex(places: []).firstPlace(containing: SIMD2(5, 5)) == nil)
    }

    @Test("the first place in order wins where places overlap, and all are listed")
    func overlapOrder() {
        let index = PlaceIndex(places: [Self.square("Outer", 0, 0, 3000, 3000), Self.square("Inner", 1000, 1000, 2000, 2000)])
        #expect(index.firstPlace(containing: SIMD2(1500, 1500)) == 0)
        #expect(index.places(containing: SIMD2(1500, 1500)) == [0, 1])
        #expect(index.places(containing: SIMD2(2500, 2500)) == [0])
    }

    @Test("the grid gives the same answers as a check of every place, on random points")
    func gridMatchesBruteForce() {
        // A fixed linear congruential sequence, so the run is the same every time.
        var seed: UInt64 = 7
        func next(_ range: ClosedRange<Double>) -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let unit = Double(seed >> 11) / Double(1 << 53)
            return range.lowerBound + unit * (range.upperBound - range.lowerBound)
        }
        var places: [PlaceShape] = []
        for k in 0..<40 {
            let e = next(0...8000), n = next(0...8000)
            let w = next(100...2500), h = next(100...2500)
            places.append(Self.square("P\(k)", e, n, e + w, n + h))
        }
        let index = PlaceIndex(places: places)
        for _ in 0..<2000 {
            let p = SIMD2(next(-500...8500), next(-500...8500))
            let brute = places.indices.filter { PlaceIndex.evenOdd(p, rings: places[$0].rings) }
            #expect(index.places(containing: p) == brute)
        }
    }

    // The real package, when it is built with format 2 labels (see LabelPlacesTests.cookBuilt).
    @Test(.enabled(if: LabelPlacesTests.cookBuilt))
    func cookCountyPlaces() throws {
        let labels = try Labels.read(from: LabelPlacesTests.cook.appendingPathComponent(Labels.fileName))
        let index = PlaceIndex(places: labels.places.map(PlaceShape.init))
        // Howard Street runs between Evanston (north) and Chicago (south), as the capture points show.
        let evanston = try #require(index.firstPlace(containing: SIMD2(-4500, 14950)))
        #expect(index.places[evanston].name == "Evanston")
        let chicago = try #require(index.firstPlace(containing: SIMD2(-4500, 14600)))
        #expect(index.places[chicago].name == labels.home)
    }
}
