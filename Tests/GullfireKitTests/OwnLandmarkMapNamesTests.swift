import CoreGraphics
import Foundation
import Testing
import simd
@testable import GullfireKit

/// P1b: the owner's own landmarks as names on the corner and full map, under the Landmarks switch.
@Suite("own landmark names on the corner and full map")
struct OwnLandmarkMapNamesTests {
    static let metrics = TextMetrics(advance: 8, lineHeight: 16, ascent: 12)
    static let window = MapBox(minEast: 0, maxEast: 10_000, minNorth: 0, maxNorth: 10_000)
    static let rect = CGRect(x: 0, y: 0, width: 1000, height: 1000)
    static let projection = CornerMapProjection(box: window, in: rect)

    static func own(_ name: String, _ east: Double, _ north: Double) -> OwnLandmark {
        OwnLandmark(id: UUID(), name: name, east: east, north: north, lat: nil, lon: nil, source: .click)
    }

    static func ownNames(_ list: [OwnLandmark]) -> [PlacedName] {
        PlaceNames.ownLayout(list, window: window, projection: projection, rect: rect, metrics: metrics, padding: 4)
    }

    static func box(_ name: String, _ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> PlaceShape {
        PlaceShape(name: name, rings: [[SIMD2(x0, y0), SIMD2(x1, y0), SIMD2(x1, y1), SIMD2(x0, y1)]])
    }

    @Test("names show only with the switch on and only in the views that draw names")
    func gate() {
        let list = [Self.own("Home", 5000, 5000)]
        for mode in CornerMapMode.allCases {
            for size in CornerMapSize.allCases {
                let on = CornerMapRenderer.shownOwnLandmarks(list, labels: LabelSwitches(landmarks: true), mode: mode, size: size)
                let off = CornerMapRenderer.shownOwnLandmarks(list, labels: LabelSwitches(landmarks: false, towns: true), mode: mode, size: size)
                #expect(on.isEmpty == !CornerMapRenderer.showsNames(mode: mode, size: size))
                #expect(off.isEmpty)
            }
        }
        #expect(!CornerMapRenderer.shownOwnLandmarks(list, labels: LabelSwitches(landmarks: true), mode: .whole, size: .big).isEmpty)
        #expect(CornerMapRenderer.shownOwnLandmarks(list, labels: LabelSwitches(landmarks: true), mode: .whole, size: .small).isEmpty)
        #expect(!CornerMapRenderer.shownOwnLandmarks(list, labels: LabelSwitches(landmarks: true), mode: .near, size: .small).isEmpty)
    }

    @Test("a name is centred at its projected point, upper-cased, in the place names' plate")
    func placement() throws {
        let names = Self.ownNames([Self.own("Home", 5000, 5000)])
        let n = try #require(names.first)
        #expect(n.text == "HOME")
        #expect(n.centre == CGPoint(x: 500, y: 500))
        #expect(n.plate == CGRect(x: 500 - 16 - 4, y: 500 - 8 - 4, width: 32 + 8, height: 16 + 8))
        #expect(!n.isDistrict)
    }

    @Test("a name outside the map, or whose plate leaves the rectangle, is skipped; one that meets an earlier one too")
    func skipped() {
        let names = Self.ownNames([Self.own("Out", 12_000, 5000), Self.own("Edge", 100, 5000), Self.own("A", 3000, 3000),
                                   Self.own("B", 3050, 3000), Self.own("Here", 7000, 7000)])
        #expect(names.map(\.text) == ["A", "HERE"])
    }

    @Test("an own name wins over a colliding place name, near and whole")
    func wins() {
        let town = Self.box("TOWN", 2000, 2000, 8000, 8000)  // its centre is 5000, 5000
        let index = PlaceIndex(places: [town])
        let own = Self.ownNames([Self.own("Mine", 5000, 5000)])
        let plain = PlaceNames.wholeLayout(index: index, window: Self.window, projection: Self.projection, rect: Self.rect,
                                           metrics: Self.metrics, padding: 4)
        #expect(plain.map(\.text) == ["TOWN"])
        let avoiding = PlaceNames.wholeLayout(index: index, window: Self.window, projection: Self.projection, rect: Self.rect,
                                              metrics: Self.metrics, padding: 4, avoiding: own.map(\.plate))
        #expect(avoiding.isEmpty)
        let near = PlaceNames.layout(index: index, window: Self.window, reference: SIMD2(5000, 5000), projection: Self.projection,
                                     rect: Self.rect, metrics: Self.metrics, padding: 4, aircraftSquare: nil,
                                     avoiding: own.map(\.plate))
        #expect(!near.contains { $0.plate.intersects(own[0].plate) })
    }

    @Test("with nothing to avoid the layouts are what they were")
    func unchanged() {
        let index = PlaceIndex(places: [Self.box("TOWN", 2000, 2000, 8000, 8000), Self.box("OTHER", 100, 100, 1900, 1900)])
        let a = PlaceNames.wholeLayout(index: index, window: Self.window, projection: Self.projection, rect: Self.rect,
                                       metrics: Self.metrics, padding: 4)
        let b = PlaceNames.wholeLayout(index: index, window: Self.window, projection: Self.projection, rect: Self.rect,
                                       metrics: Self.metrics, padding: 4, avoiding: [])
        #expect(a == b)
        #expect(Self.ownNames([]).isEmpty)
    }

    @Test("on a map with no places (a terrain map) the own names still lay out")
    func terrain() {
        let own = Self.ownNames([Self.own("Peak", 4000, 6000)])
        let empty = PlaceIndex(places: [])
        let whole = PlaceNames.wholeLayout(index: empty, window: Self.window, projection: Self.projection, rect: Self.rect,
                                           metrics: Self.metrics, padding: 4, avoiding: own.map(\.plate))
        #expect((own + whole).map(\.text) == ["PEAK"])
    }
}
