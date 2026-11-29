import CoreGraphics
import Foundation
import Testing
import simd
@testable import GullfireKit

/// The candidate anchors of the near view's place names (1.4 suburb names): two places sharing a straight border with
/// the aircraft just off it, the candidate walk round a ring's closing edge, and an unchanged result when the nearest
/// candidate fits.
@Suite("suburb names: candidate anchors")
struct PlaceCandidatesTests {
    /// A window of 3 km square centred on the origin, drawn in a 1000 px square: 1000 / 3000 px per metre.
    static let window = MapBox(minEast: -1500, maxEast: 1500, minNorth: -1500, maxNorth: 1500)
    static let rect = CGRect(x: 0, y: 0, width: 1000, height: 1000)
    static let projection = CornerMapProjection(box: window, in: rect)
    static let metrics = TextMetrics(advance: 8, lineHeight: 16, ascent: 12)

    /// Evanston north of north 0, Chicago south of it, both 2 km wide.
    static let north = PlaceShape(name: "Evanston", rings: [[SIMD2(-1000, 0), SIMD2(1000, 0), SIMD2(1000, 2000), SIMD2(-1000, 2000)]])
    static let south = PlaceShape(name: "Chicago", rings: [[SIMD2(-1000, -2000), SIMD2(1000, -2000), SIMD2(1000, 0), SIMD2(-1000, 0)]])

    @Test("the aircraft 75 m north of a shared border: each side gets its own name, clear of the aircraft and each other")
    func aircraftOffAStraightBorder() throws {
        let aircraft = SIMD2(0.0, 75.0)
        let centre = Self.projection.point(east: aircraft.x, north: aircraft.y)
        let square = CGRect(x: centre.x - 17, y: centre.y - 17, width: 34, height: 34)
        let index = PlaceIndex(places: [Self.north, Self.south])
        let names = PlaceNames.layout(index: index, window: Self.window, reference: aircraft, projection: Self.projection,
                                      rect: Self.rect, metrics: Self.metrics, padding: 4, aircraftSquare: square)
        #expect(Set(names.map(\.text)) == ["EVANSTON", "CHICAGO"])
        for name in names {
            #expect(!name.plate.intersects(square), "\(name.text) must clear the aircraft")
            let metres = hypot(name.centre.x - centre.x, name.centre.y - centre.y) / Self.projection.pixelsPerMetre
            #expect(metres <= 600, "\(name.text) is within 600 m of the aircraft")
        }
        let evanston = try #require(names.first { $0.text == "EVANSTON" })
        let chicago = try #require(names.first { $0.text == "CHICAGO" })
        // North is up: Evanston's name is above the aircraft (smaller y), Chicago's below it.
        #expect(evanston.centre.y < centre.y)
        #expect(chicago.centre.y > centre.y)
        #expect(!evanston.plate.intersects(chicago.plate))
    }

    @Test("the candidate walk wraps round the ring's closing edge")
    func walkWrapsAtTheClosingEdge() {
        // The reference is 10 m north of the south edge, 30 m east of its west end. Stepping 100 m back along the ring
        // from there crosses vertex (0, 0) and runs up the closing edge (west side) to (0, 70). The inset is 150 m east.
        let square = PlaceShape(name: "Square", rings: [[SIMD2(0, 0), SIMD2(1000, 0), SIMD2(1000, 1000), SIMD2(0, 1000)]])
        let candidates = PlaceNames.candidates(of: square, window: Self.window, reference: SIMD2(30, 10))
        let wrapped = candidates.contains { simd_distance($0.point, SIMD2(150, 70)) < 1e-6 }
        #expect(wrapped)
        // The walk reaches 2 km each way, so the candidate count is at most 41.
        #expect(candidates.count <= 41)
        // Candidates are ordered by the distance of their inset point to the reference: the wrapped point (about 134 m)
        // comes before the direct inset (30, 150) (about 140 m), and both are in the list.
        #expect(candidates.contains { simd_distance($0.point, SIMD2(30, 150)) < 1e-6 }, "the south edge's inset is a candidate")
        #expect(zip(candidates, candidates.dropFirst()).allSatisfy { $0.distance <= $1.distance }, "ordered by distance")
    }

    @Test("a place with two rings walks the ring in the window, even when the other ring is nearer the reference")
    func nearestRingOutsideTheWindow() {
        // One ring well inside the window, one just outside its east edge; the reference sits at the east edge, nearer
        // the outside ring. The candidates must come from the ring inside the window.
        let inside: [SIMD2<Double>] = [SIMD2(-1200, -500), SIMD2(-200, -500), SIMD2(-200, 500), SIMD2(-1200, 500)]
        let outside: [SIMD2<Double>] = [SIMD2(1600, -500), SIMD2(2600, -500), SIMD2(2600, 500), SIMD2(1600, 500)]
        let place = PlaceShape(name: "Skokie", rings: [outside, inside])
        let candidates = PlaceNames.candidates(of: place, window: Self.window, reference: SIMD2(1450, 0))
        #expect(!candidates.isEmpty)
        #expect(candidates.allSatisfy { $0.point.x <= -200 && $0.point.x >= -1200 })
    }

    @Test("a small place gets each candidate point once")
    func smallRingHasNoRepeats() {
        // A 400 m square: perimeter 1,600 m, so the walk stops at 800 m each way and no two candidates coincide.
        let small = PlaceShape(name: "Small", rings: [[SIMD2(0, 0), SIMD2(400, 0), SIMD2(400, 400), SIMD2(0, 400)]])
        let candidates = PlaceNames.candidates(of: small, window: Self.window, reference: SIMD2(200, -50))
        #expect(!candidates.isEmpty)
        for (i, a) in candidates.enumerated() {
            for b in candidates[(i + 1)...] { #expect(simd_distance(a.point, b.point) > 1e-6) }
        }
    }

    @Test("when the nearest candidate already fits, the result is that candidate")
    func nearestCandidateUnchanged() throws {
        let index = PlaceIndex(places: [PlaceShape(name: "Evanston", rings: [[SIMD2(0, 0), SIMD2(1000, 0), SIMD2(1000, 1000), SIMD2(0, 1000)]])])
        let names = PlaceNames.layout(index: index, window: Self.window, reference: SIMD2(500, 1050), projection: Self.projection,
                                      rect: Self.rect, metrics: Self.metrics, padding: 4, aircraftSquare: nil)
        let name = try #require(names.first)
        let expected = Self.projection.point(east: 500, north: 850)
        #expect(names.count == 1)
        #expect(abs(name.centre.x - expected.x) < 1e-6 && abs(name.centre.y - expected.y) < 1e-6)
        let candidates = PlaceNames.candidates(of: index.places[0], window: Self.window, reference: SIMD2(500, 1050))
        #expect(candidates.first.map { simd_distance($0.point, SIMD2(500, 850)) < 1e-6 } == true)
    }
}
