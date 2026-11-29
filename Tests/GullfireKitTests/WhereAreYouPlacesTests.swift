import Foundation
import Testing
import simd
@testable import GullfireKit

/// The where-you-are line with places (1.4 suburb names): " / IN <PLACE>" outside home, "IN <PLACE>" alone when no
/// street is in range, and unchanged lines for packages without places.
@Suite("where you are: the place part")
struct WhereAreYouPlacesTests {
    /// Wacker along north 0 (the Chicago and Evanston border), North Avenue along north 1000.
    static let graph = StreetGraph(format: 1, altitude: 300, spacing: 10, stretches: [
        StreetStretch(id: "wacker", streetClass: "secondary", names: ["West Wacker Drive"], length: 2000,
                      points: [-1000, 0, 1000, 0]),
        StreetStretch(id: "north", streetClass: "secondary", names: ["North Avenue"], length: 2000,
                      points: [-1000, 1000, 1000, 1000]),
    ])

    static func square(_ name: String, _ e0: Double, _ n0: Double, _ e1: Double, _ n1: Double) -> Labels.Place {
        Labels.Place(name: name, rings: [[e0, n0, e1, n0, e1, n1, e0, n1]])
    }

    /// Chicago (home) south of north 0, Evanston from 0 to 600 north.
    static let places = [
        square("Evanston", -3000, 0, 3000, 600),
        square("Chicago", -3000, -3000, 3000, 0),
    ]

    @Test("inside a place that is not home, the line ends with IN and the place's name")
    func insideAnotherPlace() {
        let index = WhereAreYou(graph: Self.graph, landmarks: [], excluded: [], places: Self.places, home: "Chicago")
        #expect(index.line(at: SIMD2(0, 100)) == "NEAR W WACKER DR / IN EVANSTON")
    }

    @Test("inside home, the line is unchanged")
    func insideHome() {
        let index = WhereAreYou(graph: Self.graph, landmarks: [], excluded: [], places: Self.places, home: "Chicago")
        #expect(index.line(at: SIMD2(0, -100)) == "NEAR W WACKER DR")
        #expect(index.placeName(at: SIMD2(0, -100)) == nil)
    }

    @Test("outside every place, the line is unchanged")
    func outsideAllPlaces() {
        let index = WhereAreYou(graph: Self.graph, landmarks: [], excluded: [], places: Self.places, home: "Chicago")
        #expect(index.line(at: SIMD2(0, 900)) == "NEAR NORTH AVE")
        #expect(index.line(at: SIMD2(5000, 5000)) == nil)
    }

    @Test("a street within range and a landmark: the place part comes last")
    func landmarkThenPlace() {
        let index = WhereAreYou(graph: Self.graph, landmarks: [(name: "Willis Tower", east: 100, north: 300)], excluded: [],
                                places: Self.places, home: "Chicago")
        #expect(index.line(at: SIMD2(0, 100)) == "NEAR W WACKER DR / WILLIS TOWER / IN EVANSTON")
    }

    @Test("no street in range but inside a place that is not home: IN and the name alone")
    func placeWithoutStreet() {
        let index = WhereAreYou(graph: Self.graph, landmarks: [], excluded: [], places: Self.places, home: "Chicago")
        #expect(index.line(at: SIMD2(2500, 300)) == "IN EVANSTON")
        // No street and inside home: nothing, as before.
        #expect(index.line(at: SIMD2(2500, -300)) == nil)
    }

    @Test("on the edge between two places, the point is in the one whose edge it is on the south or west side of")
    func sharedEdge() {
        let index = WhereAreYou(graph: Self.graph, landmarks: [], excluded: [], places: Self.places, home: "Chicago")
        // North 0 is the south edge of Evanston (inside it) and the north edge of Chicago (outside it).
        #expect(index.placeName(at: SIMD2(0, 0)) == "EVANSTON")
        #expect(index.line(at: SIMD2(0, 0)) == "NEAR W WACKER DR / IN EVANSTON")
        // The north edge of Evanston (north 600) is outside it, and nothing else is there.
        #expect(index.placeName(at: SIMD2(0, 600)) == nil)
    }

    @Test("where places overlap, the first in labels.json order gives the name; home first gives no part")
    func firstPlaceWins() {
        let overlap = [Self.square("Alpha", -500, -500, 500, 500), Self.square("Beta", -100, -100, 100, 100)]
        let plain = WhereAreYou(graph: Self.graph, landmarks: [], excluded: [], places: overlap, home: nil)
        #expect(plain.placeName(at: SIMD2(0, 0)) == "ALPHA")
        let homeFirst = WhereAreYou(graph: Self.graph, landmarks: [], excluded: [], places: overlap, home: "Alpha")
        #expect(homeFirst.line(at: SIMD2(0, 0)) == "NEAR W WACKER DR")
        #expect(homeFirst.placeName(at: SIMD2(0, 0)) == nil)
    }

    @Test("a package without places (format 1) gives the line it always gave")
    func noPlaces() {
        let index = WhereAreYou(graph: Self.graph, landmarks: [], excluded: [])
        #expect(index.line(at: SIMD2(0, 100)) == "NEAR W WACKER DR")
        #expect(index.line(at: SIMD2(0, 900)) == "NEAR NORTH AVE")
        #expect(index.line(at: SIMD2(2500, 300)) == nil)
    }
}
