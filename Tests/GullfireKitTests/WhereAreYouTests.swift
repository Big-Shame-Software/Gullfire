import Foundation
import Testing
@testable import GullfireKit

/// The where-you-are line on a small synthetic graph (1.4 step 3). No package needed.
@Suite("where you are: nearest street and landmark")
struct WhereAreYouTests {
    /// A stretch along the east axis at `north` metres, from `east0` to `east1`, with the given names.
    static func stretch(_ id: String, names: [String], north: Double, east0: Double, east1: Double) -> StreetStretch {
        StreetStretch(id: id, streetClass: "secondary", names: names, length: east1 - east0,
                      points: [east0, north, east1, north])
    }

    static let graph = StreetGraph(format: 1, altitude: 300, spacing: 10, stretches: [
        stretch("wacker", names: ["West Wacker Drive"], north: 0, east0: -1000, east1: 1000),
        stretch("north", names: ["North Avenue"], north: 1000, east0: -1000, east1: 1000),
        stretch("trump", names: ["Trump Street"], north: 50, east0: 5000, east1: 5200),
        stretch("alias", names: ["Trump Street", "Lake Shore Drive"], north: 80, east0: -3000, east1: -2900),
        stretch("nameless", names: [], north: 10, east0: 9000, east1: 9100),
    ])

    @Test("the nearest named stretch within 150 m, shortened with the display rules")
    func nearestStreet() {
        let index = WhereAreYou(graph: Self.graph, landmarks: [], excluded: [])
        #expect(index.line(at: SIMD2(0, 100)) == "NEAR W WACKER DR")
        #expect(index.line(at: SIMD2(0, 960)) == "NEAR NORTH AVE")
        // 100 m from Wacker and 900 m from North: Wacker wins.
        #expect(index.line(at: SIMD2(10, 100)) == "NEAR W WACKER DR")
    }

    @Test("nothing within 150 m: no line")
    func outOfRange() {
        let index = WhereAreYou(graph: Self.graph, landmarks: [], excluded: [])
        #expect(index.line(at: SIMD2(0, 200)) == nil)
        #expect(index.line(at: SIMD2(0, 149)) == "NEAR W WACKER DR")
        #expect(index.line(at: SIMD2(0, 151)) == nil)
    }

    @Test("a landmark within 400 m is appended; one beyond is not")
    func landmarks() {
        let near = WhereAreYou(graph: Self.graph, landmarks: [(name: "Willis Tower", east: 100.0, north: 300.0)], excluded: [])
        // 224 m from (0, 100): in range.
        #expect(near.line(at: SIMD2(0, 100)) == "NEAR W WACKER DR / WILLIS TOWER")
        let far = WhereAreYou(graph: Self.graph, landmarks: [(name: "Far Place", east: 0.0, north: 700.0)], excluded: [])
        // 600 m from (0, 100): out of range.
        #expect(far.line(at: SIMD2(0, 100)) == "NEAR W WACKER DR")
    }

    @Test("excluded names never appear: streets, landmarks, and the next name of a stretch")
    func exclusion() {
        let marks = [(name: "Trump Tower", east: 0.0, north: 120.0)]
        let index = WhereAreYou(graph: Self.graph, landmarks: marks, excluded: ["Trump"])
        // The Trump stretch is far away; the aliased one falls back to its second name, 80 m from the aircraft.
        let line = index.line(at: SIMD2(-2950, 100))
        #expect(line == "NEAR LAKE SHORE DR")
        #expect(index.line(at: SIMD2(0, 100)) == "NEAR W WACKER DR")
        #expect(line?.contains("TRUMP") != true)
        // A point only the excluded street is near gives nothing.
        #expect(index.line(at: SIMD2(5100, 40)) == nil)
    }

    @Test("the range is measured to the end of a stretch, not past it")
    func endPoints() {
        let index = WhereAreYou(graph: Self.graph, landmarks: [], excluded: [])
        #expect(index.line(at: SIMD2(1200, 0)) == nil)
        #expect(index.line(at: SIMD2(1000, 100)) == "NEAR W WACKER DR")
    }
}
