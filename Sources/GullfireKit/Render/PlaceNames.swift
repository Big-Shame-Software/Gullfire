import CoreGraphics
import Foundation
import simd

// The place names on the near view (1.4 suburb names, D-0008): one name per place with a ring in the window, centred
// 150 m inside the place next to its border, on a black plate. Pure layout: the Metal text is drawn by the renderer.

/// A name placed on the near map: its upper-cased text, the anchor (the plate's centre), the text's top left and the
/// plate (the text box grown by the padding), all in drawable pixels.
public struct PlacedName: Equatable, Sendable {
    public var text: String
    public var centre: CGPoint
    public var textOrigin: CGPoint
    public var plate: CGRect
}

public enum PlaceNames {
    /// How far inside the place the anchor sits, from the border point nearest the aircraft, in metres.
    public static let insetM = 150.0
    /// The text's size and the plate's padding, in points at scale 1 (pixels are these times the map's scale).
    public static let textPt = 13.0
    public static let platePt = 4.0

    /// Candidate anchors are taken every `candidateSpacingM` of arc length along the ring nearest the reference, out to
    /// `candidateReachM` each way (so at most 41 per place: the nearest point and 20 each way).
    public static let candidateSpacingM = 100.0
    public static let candidateReachM = 2000.0

    /// The candidate anchors of a place in metres, nearest the reference first. Each is the ring point at one step along
    /// the walk, moved `insetM` into the place along the normal of its edge (the side that lands inside the place). A step
    /// is skipped when neither side is inside, and kept only when its point lies inside `window`. The walk wraps round a
    /// ring's closing edge. Empty when no ring of the place is in `window`. Distances are to `reference`.
    public static func candidates(of place: PlaceShape, window: MapBox, reference: SIMD2<Double>)
        -> [(point: SIMD2<Double>, distance: Double)] {
        // The nearest point over the rings that reach the window (a ring outside it would give no candidate in it), as a
        // ring and an arc position along it.
        var nearest: (ring: Int, edge: Int, t: Double, d: Double)?
        for (r, ring) in place.rings.enumerated() where ring.count >= 2 && ringTouches(ring, window) {
            for i in 0..<ring.count {
                let a = ring[i], b = ring[(i + 1) % ring.count]
                guard a != b else { continue }
                let (t, d) = nearestParameter(reference, a, b)
                if d < (nearest?.d ?? .infinity) { nearest = (r, i, t, d) }
            }
        }
        guard let nearest else { return [] }
        let ring = place.rings[nearest.ring]
        let count = ring.count
        // Cumulative arc length at each vertex, and the perimeter.
        var cum = [Double](repeating: 0, count: count + 1)
        for i in 0..<count {
            let a = ring[i], b = ring[(i + 1) % count]
            cum[i + 1] = cum[i] + simd_distance(a, b)
        }
        let perimeter = cum[count]
        guard perimeter > 0 else { return [] }
        let start = cum[nearest.edge] + nearest.t * (cum[nearest.edge + 1] - cum[nearest.edge])
        // On a ring shorter than twice the reach, the walk stops short of half the perimeter each way, so no ring point
        // is visited twice (the two walks would meet there).
        let steps = min(Int((candidateReachM / candidateSpacingM).rounded()),
                        Int(((perimeter / 2 - 1e-6) / candidateSpacingM).rounded(.down)))

        var out: [(point: SIMD2<Double>, distance: Double, order: Int)] = []
        for k in -steps...steps {
            var s = (start + Double(k) * candidateSpacingM).truncatingRemainder(dividingBy: perimeter)
            if s < 0 { s += perimeter }
            // The edge that holds arc position s (zero-length edges hold no position).
            var e = 0
            while e < count - 1 && cum[e + 1] <= s { e += 1 }
            let a = ring[e], b = ring[(e + 1) % count]
            let len = cum[e + 1] - cum[e]
            guard len > 0 else { continue }
            let point = a + (b - a) * ((s - cum[e]) / len)
            let edge = b - a
            let normal = SIMD2(-edge.y, edge.x) / len
            for side in [normal, -normal] {
                let p = point + side * insetM
                if PlaceIndex.evenOdd(p, rings: place.rings) {
                    if inside(p, window) {
                        out.append((p, simd_distance(p, reference), k + steps))
                    }
                    break
                }
            }
        }
        out.sort { ($0.distance, $0.order) < ($1.distance, $1.order) }
        return out.map { ($0.point, $0.distance) }
    }

    /// The anchor of a place: its nearest candidate (see `candidates`), or nil when there is none.
    public static func anchor(of place: PlaceShape, window: MapBox, reference: SIMD2<Double>)
        -> (point: SIMD2<Double>, distance: Double)? {
        candidates(of: place, window: window, reference: reference).first
    }

    /// The names that fit on the map. Places are taken nearest first (by their nearest candidate). Each tries its
    /// candidates nearest first and takes the first whose plate is wholly in `rect`, misses `aircraftSquare` (the
    /// aircraft's marker, in pixels) and every name already placed. A place with no fitting candidate is dropped.
    /// `projection` maps metres to the same pixels as `rect`.
    public static func layout(index: PlaceIndex, window: MapBox, reference: SIMD2<Double>, projection: CornerMapProjection,
                              rect: CGRect, metrics: TextMetrics, padding: Double, aircraftSquare: CGRect?) -> [PlacedName] {
        var places: [(index: Int, candidates: [(point: SIMD2<Double>, distance: Double)])] = []
        for i in index.places(overlapping: window) {
            let c = candidates(of: index.places[i], window: window, reference: reference)
            if !c.isEmpty { places.append((i, c)) }
        }
        places.sort { ($0.candidates[0].distance, $0.index) < ($1.candidates[0].distance, $1.index) }

        var placed: [PlacedName] = []
        for entry in places {
            let text = index.places[entry.index].name.uppercased()
            let width = TextLayout.width(text, metrics: metrics)
            let height = metrics.lineHeight
            for candidate in entry.candidates {
                let centre = projection.point(east: candidate.point.x, north: candidate.point.y)
                let origin = CGPoint(x: centre.x - width / 2, y: centre.y - height / 2)
                let plate = CGRect(x: origin.x - padding, y: origin.y - padding,
                                   width: width + 2 * padding, height: height + 2 * padding)
                guard rect.contains(plate) else { continue }
                if let aircraftSquare, plate.intersects(aircraftSquare) { continue }
                guard !placed.contains(where: { $0.plate.intersects(plate) }) else { continue }
                placed.append(PlacedName(text: text, centre: centre, textOrigin: origin, plate: plate))
                break
            }
        }
        return placed
    }

    /// True when a ring has a vertex in `box` or an edge that crosses it (Liang-Barsky clip per edge).
    static func ringTouches(_ ring: [SIMD2<Double>], _ box: MapBox) -> Bool {
        guard ring.count >= 2 else { return ring.contains { inside($0, box) } }
        var j = ring.count - 1
        for i in 0..<ring.count {
            let a = ring[j], b = ring[i]
            j = i
            if inside(a, box) || segmentCrosses(a, b, box) { return true }
        }
        return false
    }

    static func inside(_ p: SIMD2<Double>, _ box: MapBox) -> Bool {
        p.x >= box.minEast && p.x <= box.maxEast && p.y >= box.minNorth && p.y <= box.maxNorth
    }

    /// Whether the segment a to b meets the box (Liang-Barsky).
    static func segmentCrosses(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ box: MapBox) -> Bool {
        var t0 = 0.0, t1 = 1.0
        let d = b - a
        let tests: [(p: Double, q: Double)] = [(-d.x, a.x - box.minEast), (d.x, box.maxEast - a.x),
                                               (-d.y, a.y - box.minNorth), (d.y, box.maxNorth - a.y)]
        for (p, q) in tests {
            if p == 0 {
                if q < 0 { return false }
            } else {
                let r = q / p
                if p < 0 {
                    if r > t1 { return false }
                    if r > t0 { t0 = r }
                } else {
                    if r < t0 { return false }
                    if r < t1 { t1 = r }
                }
            }
        }
        return t0 <= t1
    }

    /// The parameter t (0 at a, 1 at b) of the point on segment a to b nearest p, and its distance.
    static func nearestParameter(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> (Double, Double) {
        let ab = b - a
        let len2 = simd_dot(ab, ab)
        let t = len2 > 0 ? min(max(simd_dot(p - a, ab) / len2, 0), 1) : 0
        return (t, simd_distance(p, a + ab * t))
    }
}
