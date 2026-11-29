import CoreGraphics
import Foundation
import Testing
import simd
@testable import GullfireKit

/// The near view's place names and borders (1.4 suburb names): dot spacing in screen space, the anchor 150 m inside a
/// place, and which names are kept (inside the map, clear of the aircraft and of each other, nearest first).
@Suite("suburb names: dots, anchors and the near view's layout")
struct PlaceNamesTests {
    // MARK: dots along a line in screen space

    @Test("dots every spacing along a straight line, starting at its first point")
    func straightLine() {
        let dots = BorderDots.positions(along: [SIMD2(0, 0), SIMD2(100, 0)], spacing: 12)
        #expect(dots.count == 9)
        for (k, d) in dots.enumerated() {
            #expect(abs(d.x - Double(k) * 12) < 1e-9 && d.y == 0)
        }
    }

    @Test("the spacing carries round a corner: arc lengths 0, 7 and 14 of an L of 10 + 10")
    func corner() {
        let dots = BorderDots.positions(along: [SIMD2(0, 0), SIMD2(10, 0), SIMD2(10, 10)], spacing: 7)
        #expect(dots.count == 3)
        #expect(abs(dots[1].x - 7) < 1e-9 && abs(dots[1].y) < 1e-9)
        #expect(abs(dots[2].x - 10) < 1e-9 && abs(dots[2].y - 4) < 1e-9)
    }

    @Test("zero-length segments are skipped; a single point is one dot; no spacing gives none")
    func degenerate() {
        #expect(BorderDots.positions(along: [SIMD2(1, 1), SIMD2(1, 1), SIMD2(1, 1)], spacing: 5) == [SIMD2(1, 1)])
        #expect(BorderDots.positions(along: [SIMD2(3, 4)], spacing: 5) == [SIMD2(3, 4)])
        #expect(BorderDots.positions(along: [SIMD2(0, 0), SIMD2(10, 0)], spacing: 0).isEmpty)
        #expect(BorderDots.positions(along: [], spacing: 5).isEmpty)
    }

    @Test("instances keep only dots whose disc reaches the rect, and stop at the capacity")
    func instances() {
        let window = MapBox(minEast: 0, maxEast: 1000, minNorth: 0, maxNorth: 1000)
        let projection = CornerMapProjection(box: window, in: CGRect(x: 0, y: 0, width: 1000, height: 1000))
        // A line across the window at north 500, and one far outside it.
        let across = [SIMD2(0.0, 500.0), SIMD2(1000.0, 500.0)]
        let far = [SIMD2(5000.0, 5000.0), SIMD2(6000.0, 5000.0)]
        let all = BorderDots.instances(lines: [across, far], projection: projection, rect: CGRect(x: 0, y: 0, width: 1000, height: 1000),
                                       spacing: 100, radius: 4, capacity: 1000)
        #expect(all.count == 11)
        #expect(all.allSatisfy { $0.z == 4 })
        let capped = BorderDots.instances(lines: [across], projection: projection, rect: CGRect(x: 0, y: 0, width: 1000, height: 1000),
                                          spacing: 100, radius: 4, capacity: 5)
        #expect(capped.count == 5)
    }

    @Test("the map's border style: near 13, 4 and 12; whole 7, 2 and 7; all times the scale")
    func borderStyle() {
        let near = CornerMapStyle.borderStyle(near: true, scale: 2)
        #expect(near.casing == 26 && near.radius == 8 && near.spacing == 24)
        let whole = CornerMapStyle.borderStyle(near: false, scale: 1)
        #expect(whole.casing == 7 && whole.radius == 2 && whole.spacing == 7)
    }

    // MARK: the anchor

    /// A square place from (0, 0) to (1000, 1000).
    static let square = PlaceShape(name: "Evanston", rings: [[SIMD2(0, 0), SIMD2(1000, 0), SIMD2(1000, 1000), SIMD2(0, 1000)]])
    static let window = MapBox(minEast: -500, maxEast: 1500, minNorth: -500, maxNorth: 1500)

    @Test("the anchor is 150 m inside the place from the border point nearest the reference")
    func anchorInside() throws {
        // The reference is 50 m north of the north edge: the anchor is 150 m south of that edge.
        let a = try #require(PlaceNames.anchor(of: Self.square, window: Self.window, reference: SIMD2(500, 1050)))
        #expect(abs(a.point.x - 500) < 1e-9 && abs(a.point.y - 850) < 1e-9)
        #expect(abs(a.distance - 200) < 1e-9)
    }

    @Test("the anchor takes the normal that lands inside: the west edge gives a point to the east")
    func anchorWestEdge() throws {
        let a = try #require(PlaceNames.anchor(of: Self.square, window: Self.window, reference: SIMD2(-40, 500)))
        #expect(abs(a.point.x - 150) < 1e-9 && abs(a.point.y - 500) < 1e-9)
    }

    @Test("no anchor when no ring is in the window, or when neither side of the nearest edge is inside")
    func noAnchor() {
        let far = MapBox(minEast: 5000, maxEast: 6000, minNorth: 5000, maxNorth: 6000)
        #expect(PlaceNames.anchor(of: Self.square, window: far, reference: SIMD2(0, 0)) == nil)
        // A 100 m square: 150 m either side of its south edge is outside it.
        let small = PlaceShape(name: "Small", rings: [[SIMD2(0, 0), SIMD2(100, 0), SIMD2(100, 100), SIMD2(0, 100)]])
        #expect(PlaceNames.anchor(of: small, window: Self.window, reference: SIMD2(50, -10)) == nil)
    }

    @Test("a ring that only crosses the window counts as in it")
    func crossingRing() {
        // The square's north edge (north 1000) crosses this window; no vertex of the square is inside it.
        let window = MapBox(minEast: 400, maxEast: 600, minNorth: 950, maxNorth: 1050)
        #expect(PlaceNames.ringTouches(Self.square.rings[0], window))
        // A window wholly inside the square has no ring in it, so the place gets no name there.
        let inside = MapBox(minEast: 400, maxEast: 600, minNorth: 900, maxNorth: 950)
        #expect(!PlaceNames.ringTouches(Self.square.rings[0], inside))
        let beside = MapBox(minEast: 1100, maxEast: 1200, minNorth: 900, maxNorth: 950)
        #expect(!PlaceNames.ringTouches(Self.square.rings[0], beside))
    }

    // MARK: the layout

    static let metrics = TextMetrics(advance: 8, lineHeight: 16, ascent: 12)
    static let rect = CGRect(x: 0, y: 0, width: 1000, height: 1000)
    static var projection: CornerMapProjection { CornerMapProjection(box: window, in: rect) }

    @Test("a name is uppercased, centred on its anchor, and its plate is the text box grown by the padding")
    func layoutOne() {
        let index = PlaceIndex(places: [Self.square])
        let names = PlaceNames.layout(index: index, window: Self.window, reference: SIMD2(500, 1050), projection: Self.projection,
                                      rect: Self.rect, metrics: Self.metrics, padding: 4, aircraftSquare: nil)
        #expect(names.count == 1)
        let name = names.first
        #expect(name?.text == "EVANSTON")
        // Eight characters of 8 px, 16 px high, with a 4 px padding: the plate is 72 by 24.
        let width = 8.0 * 8
        let textX = Double(name?.textOrigin.x ?? -1)
        #expect(abs(textX - (Double(Self.projection.point(east: 500, north: 850).x) - width / 2)) < 1e-6)
        let plateWidth = Double(name?.plate.width ?? -1), plateHeight = Double(name?.plate.height ?? -1)
        #expect(plateWidth == 72)
        #expect(plateHeight == 24)
    }

    @Test("a name whose plate would leave the map is dropped")
    func leavesTheMap() {
        let index = PlaceIndex(places: [Self.square])
        let tiny = CGRect(x: 0, y: 0, width: 40, height: 40)
        let projection = CornerMapProjection(box: Self.window, in: tiny)
        let names = PlaceNames.layout(index: index, window: Self.window, reference: SIMD2(500, 1050), projection: projection,
                                      rect: tiny, metrics: Self.metrics, padding: 4, aircraftSquare: nil)
        #expect(names.isEmpty)
    }

    @Test("a name under the aircraft's square moves to a later candidate that clears it")
    func aircraftSquare() {
        let index = PlaceIndex(places: [Self.square])
        let centre = Self.projection.point(east: 500, north: 850)
        let square = CGRect(x: centre.x - 20, y: centre.y - 20, width: 40, height: 40)
        let moved = PlaceNames.layout(index: index, window: Self.window, reference: SIMD2(500, 1050), projection: Self.projection,
                                      rect: Self.rect, metrics: Self.metrics, padding: 4, aircraftSquare: square)
        #expect(moved.count == 1, "the place is still named")
        #expect(moved.first.map { !$0.plate.intersects(square) } == true, "and the name clears the aircraft")
        let shown = PlaceNames.layout(index: index, window: Self.window, reference: SIMD2(500, 1050), projection: Self.projection,
                                      rect: Self.rect, metrics: Self.metrics, padding: 4, aircraftSquare: nil)
        #expect(shown.first?.centre == Self.projection.point(east: 500, north: 850), "without the aircraft the nearest candidate is used")
    }

    @Test("a place with no fitting candidate is dropped")
    func noFittingCandidate() {
        // The aircraft's square covers the whole map, so every candidate's plate meets it and the place is dropped.
        let index = PlaceIndex(places: [Self.square])
        let names = PlaceNames.layout(index: index, window: Self.window, reference: SIMD2(500, 1050), projection: Self.projection,
                                      rect: Self.rect, metrics: Self.metrics, padding: 4, aircraftSquare: Self.rect)
        #expect(names.isEmpty)
    }

    @Test("two names that would overlap: the second takes its next candidate, and the two do not overlap")
    func collision() {
        // Two identical places: the same nearest anchor, so the second must move to a later candidate (100 m along).
        let twin = PlaceShape(name: "Twin", rings: Self.square.rings)
        let index = PlaceIndex(places: [Self.square, twin])
        let names = PlaceNames.layout(index: index, window: Self.window, reference: SIMD2(500, 1050), projection: Self.projection,
                                      rect: Self.rect, metrics: Self.metrics, padding: 4, aircraftSquare: nil)
        #expect(names.map(\.text) == ["EVANSTON", "TWIN"])
        #expect(names.count == 2 && !names[0].plate.intersects(names[1].plate))
    }

    @Test("names that do not overlap are all kept, nearest to the aircraft first")
    func nearestFirst() {
        // Two separate squares. The reference is level with the far one's middle, so its anchor sits mid-edge (a reference
        // beyond a corner's own edge line would put the anchor on the boundary, where no side is inside).
        let far = PlaceShape(name: "Far", rings: [[SIMD2(-400, 400), SIMD2(-100, 400), SIMD2(-100, 700), SIMD2(-400, 700)]])
        let near = PlaceShape(name: "Near", rings: [[SIMD2(600, 600), SIMD2(1000, 600), SIMD2(1000, 1000), SIMD2(600, 1000)]])
        let index = PlaceIndex(places: [far, near])
        let names = PlaceNames.layout(index: index, window: Self.window, reference: SIMD2(800, 550), projection: Self.projection,
                                      rect: Self.rect, metrics: Self.metrics, padding: 4, aircraftSquare: nil)
        #expect(names.map(\.text) == ["NEAR", "FAR"])
    }
}
