import Foundation
import simd

// Places as shapes for the flight (1.4 suburb names): which place holds a point, and which places reach a window. Pure:
// no Metal and no files. Built from `Labels.places` off the main thread, with the where index and the map. The rings
// are exterior rings in package metres (east, north), open (no repeated first point).

/// One place: its name and its rings in package metres.
public struct PlaceShape: Sendable {
    public var name: String
    public var rings: [[SIMD2<Double>]]

    public init(name: String, rings: [[SIMD2<Double>]]) {
        self.name = name
        self.rings = rings
    }

    /// From a `labels.json` place: each ring's numbers as pairs, and rings with under three points dropped.
    public init(_ place: Labels.Place) {
        name = place.name
        rings = place.rings.compactMap { flat in
            let points = stride(from: 0, to: flat.count - 1, by: 2).map { SIMD2(flat[$0], flat[$0 + 1]) }
            return points.count >= 3 ? points : nil
        }
    }

    /// The bounding box of its rings (those with at least three points), or nil when it has none.
    public var box: MapBox? {
        var lo = SIMD2<Double>(.infinity, .infinity), hi = SIMD2<Double>(-.infinity, -.infinity)
        for ring in rings where ring.count >= 3 {
            for p in ring {
                lo = pointwiseMin(lo, p)
                hi = pointwiseMax(hi, p)
            }
        }
        guard lo.x.isFinite else { return nil }
        return MapBox(minEast: lo.x, maxEast: hi.x, minNorth: lo.y, maxNorth: hi.y)
    }
}

/// The places of one package, with a coarse grid of their bounding boxes for point lookups. A place's index in
/// `places` is its order in labels.json, so the lowest index is the first place in that order.
public struct PlaceIndex: Sendable {
    /// Metres per grid cell.
    static let cellSize = 500.0

    /// The places that have at least one ring, in their original order.
    public let places: [PlaceShape]
    private let boxes: [MapBox]
    private let origin: SIMD2<Double>
    private let columns: Int
    private let rows: Int
    /// `items[cellStart[c]..<cellStart[c + 1]]` are the place indices whose boxes touch cell `c`, ascending.
    private let cellStart: [Int]
    private let items: [Int]

    public init(places input: [PlaceShape]) {
        var kept: [PlaceShape] = []
        var boxes: [MapBox] = []
        for place in input {
            // Rings with under three points are not shapes: they are left out here, so every place below has real rings.
            let shape = PlaceShape(name: place.name, rings: place.rings.filter { $0.count >= 3 })
            guard let box = shape.box else { continue }
            kept.append(shape)
            boxes.append(box)
        }
        places = kept
        self.boxes = boxes

        guard let first = boxes.first else {
            origin = .zero; columns = 0; rows = 0; cellStart = [0]; items = []
            return
        }
        var lo = SIMD2(first.minEast, first.minNorth), hi = SIMD2(first.maxEast, first.maxNorth)
        for box in boxes {
            lo = pointwiseMin(lo, SIMD2(box.minEast, box.minNorth))
            hi = pointwiseMax(hi, SIMD2(box.maxEast, box.maxNorth))
        }
        let size = Self.cellSize
        let cols = Int(((hi.x - lo.x) / size).rounded(.down)) + 1
        let rowCount = Int(((hi.y - lo.y) / size).rounded(.down)) + 1
        origin = lo
        columns = cols
        rows = rowCount
        func clampColumn(_ x: Double) -> Int { min(max(Int(((x - lo.x) / size).rounded(.down)), 0), cols - 1) }
        func clampRow(_ y: Double) -> Int { min(max(Int(((y - lo.y) / size).rounded(.down)), 0), rowCount - 1) }

        var counts = [Int](repeating: 0, count: cols * rowCount)
        var ranges: [(c0: Int, c1: Int, r0: Int, r1: Int)] = []
        ranges.reserveCapacity(boxes.count)
        for box in boxes {
            let range = (c0: clampColumn(box.minEast), c1: clampColumn(box.maxEast),
                         r0: clampRow(box.minNorth), r1: clampRow(box.maxNorth))
            ranges.append(range)
            for r in range.r0...range.r1 { for c in range.c0...range.c1 { counts[r * cols + c] += 1 } }
        }
        var start = [Int](repeating: 0, count: cols * rowCount + 1)
        for cell in 0..<(cols * rowCount) { start[cell + 1] = start[cell] + counts[cell] }
        var fill = start
        var filled = [Int](repeating: 0, count: start[cols * rowCount])
        for (index, range) in ranges.enumerated() {
            for r in range.r0...range.r1 {
                for c in range.c0...range.c1 {
                    let cell = r * cols + c
                    filled[fill[cell]] = index
                    fill[cell] += 1
                }
            }
        }
        cellStart = start
        items = filled
    }

    public var isEmpty: Bool { places.isEmpty }

    /// Every place index whose place contains the point, ascending. Even-odd over all of a place's rings.
    public func places(containing p: SIMD2<Double>) -> [Int] {
        guard columns > 0, p.x.isFinite, p.y.isFinite else { return [] }
        let size = Self.cellSize
        let c = Int(((p.x - origin.x) / size).rounded(.down)), r = Int(((p.y - origin.y) / size).rounded(.down))
        guard c >= 0, c < columns, r >= 0, r < rows else { return [] }
        let cell = r * columns + c
        var out: [Int] = []
        for index in items[cellStart[cell]..<cellStart[cell + 1]] {
            let box = boxes[index]
            guard p.x >= box.minEast, p.x <= box.maxEast, p.y >= box.minNorth, p.y <= box.maxNorth else { continue }
            if Self.evenOdd(p, rings: places[index].rings) { out.append(index) }
        }
        return out
    }

    /// The first place in labels.json order that contains the point, or nil.
    public func firstPlace(containing p: SIMD2<Double>) -> Int? {
        places(containing: p).first
    }

    /// The indices of the places whose bounding boxes overlap `window`, ascending. A superset of the places with a ring in it.
    public func places(overlapping window: MapBox) -> [Int] {
        boxes.indices.filter { i in
            let b = boxes[i]
            return b.maxEast >= window.minEast && b.minEast <= window.maxEast
                && b.maxNorth >= window.minNorth && b.minNorth <= window.maxNorth
        }
    }

    /// Even-odd point in polygon over a set of rings. A point on an edge is inside on the south and west sides of a
    /// shape and outside on the north and east sides (a half-open rule), so a point on an edge two places share is in
    /// exactly one of them. Rings with under three points are ignored.
    public static func evenOdd(_ p: SIMD2<Double>, rings: [[SIMD2<Double>]]) -> Bool {
        var inside = false
        for ring in rings where ring.count >= 3 {
            var j = ring.count - 1
            for i in 0..<ring.count {
                let a = ring[j], b = ring[i]
                if (a.y > p.y) != (b.y > p.y), p.x < a.x + (p.y - a.y) * (b.x - a.x) / (b.y - a.y) {
                    inside.toggle()
                }
                j = i
            }
        }
        return inside
    }
}
