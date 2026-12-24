import CoreGraphics
import Foundation
import simd

// The place names on the near view (1.4 suburb names, D-0008): one name per place with a ring in the window, centred
// 150 m inside the place next to its border, on a black plate. And on the big map's whole view with borders (1.5, C2):
// one name per place that fits, biggest first, at the place's centre. Pure layout: the Metal text is drawn by the renderer.

/// A name placed on the near map: its upper-cased text, the anchor (the plate's centre), the text's top left and the
/// plate (the text box grown by the padding), all in drawable pixels.
public struct PlacedName: Equatable, Sendable {
    public var text: String
    public var centre: CGPoint
    public var textOrigin: CGPoint
    public var plate: CGRect
    /// A district (a neighbourhood inside the home place, C2 round 2), drawn smaller and dimmer than a town's name.
    public var isDistrict = false
}

/// A district of the home place, for the whole map's names: a `macrohood` area of `labels.json` whose point lies inside the
/// home place (Chicago's community areas, for example).
public struct DistrictPoint: Equatable, Sendable {
    public var name: String
    public var point: SIMD2<Double>

    public init(name: String, point: SIMD2<Double>) {
        self.name = name
        self.point = point
    }

    /// The districts of a package's labels: its macrohood areas whose point lies inside the home place. Empty when there is
    /// no home place or it has no outline.
    public static func of(_ labels: Labels) -> [DistrictPoint] {
        guard let home = labels.home, let place = labels.places.first(where: { $0.name == home }) else { return [] }
        let shape = PlaceShape(place)
        return labels.areas.compactMap { area in
            let p = SIMD2(area.e, area.n)
            guard area.kind == "macrohood", PlaceIndex.evenOdd(p, rings: shape.rings) else { return nil }
            return DistrictPoint(name: area.name, point: p)
        }
    }
}

public enum PlaceNames {
    /// How far inside the place the anchor sits, from the border point nearest the aircraft, in metres.
    public static let insetM = 150.0
    /// The text's size and the plate's padding, in points at scale 1 (pixels are these times the map's scale).
    public static let textPt = 13.0
    public static let platePt = 4.0
    /// A district's name on the whole map: smaller than a town's (and drawn dimmer), so the two kinds differ by size and
    /// brightness, not by colour.
    public static let districtTextPt = 11.0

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
                              rect: CGRect, metrics: TextMetrics, padding: Double, aircraftSquare: CGRect?,
                              avoiding: [CGRect] = []) -> [PlacedName] {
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
                guard !placed.contains(where: { $0.plate.intersects(plate) }),
                      !avoiding.contains(where: { $0.intersects(plate) }) else { continue }
                placed.append(PlacedName(text: text, centre: centre, textOrigin: origin, plate: plate))
                break
            }
        }
        return placed
    }

    // MARK: The whole map's names (1.5, C2)

    /// The anchor of a place on the whole map, and its size for the order: the area-weighted centre of its biggest ring when
    /// that lies inside the place, else the nearest candidate to it (150 m inside the border, see `candidates`). The area is the
    /// biggest ring's, in square metres. Nil for a place with no ring.
    public static func wholeAnchor(of place: PlaceShape) -> (point: SIMD2<Double>, area: Double)? {
        var best: (ring: [SIMD2<Double>], area: Double, centre: SIMD2<Double>)?
        for ring in place.rings where ring.count >= 3 {
            var twice = 0.0, cx = 0.0, cy = 0.0
            for i in 0..<ring.count {
                let a = ring[i], b = ring[(i + 1) % ring.count]
                let cross = a.x * b.y - b.x * a.y
                twice += cross
                cx += (a.x + b.x) * cross
                cy += (a.y + b.y) * cross
            }
            let area = abs(twice) / 2
            guard area > 0, area > (best?.area ?? 0) else { continue }
            best = (ring, area, SIMD2(cx, cy) / (3 * twice))
        }
        guard let best else { return nil }
        if PlaceIndex.evenOdd(best.centre, rings: place.rings) { return (best.centre, best.area) }
        let xs = best.ring.map(\.x), ys = best.ring.map(\.y)
        let box = MapBox(minEast: xs.min()!, maxEast: xs.max()!, minNorth: ys.min()!, maxNorth: ys.max()!)
        guard let near = anchor(of: place, window: box, reference: best.centre) else { return nil }
        return (near.point, best.area)
    }

    /// The names that fit on the whole map. Places are taken biggest first (by `wholeAnchor`'s area), so the big towns win
    /// and the small ones are thinned out. A place is left out when its anchor's plate is not wholly in `rect`, when the place
    /// covers less of the map than its plate does (the name would sit mostly over its neighbours), or when the plate meets a
    /// name already placed. The aircraft's marker and the plan's rings move every frame, so the caller drops the names under
    /// them then (`hidden(_:by:)`), as the near view does.
    ///
    /// Then the home place's districts, in the space the towns left: those with the most room first (the farthest from their
    /// nearest neighbouring district, since a district comes as a point with no outline), each at its point, kept when its
    /// plate is wholly in `rect` and meets no name already placed. The home place's own name is no obstacle to them: it is
    /// dropped when at least one district is placed, and kept when none fits. A district never moves or drops a town.
    public static func wholeLayout(index: PlaceIndex, window: MapBox, projection: CornerMapProjection, rect: CGRect,
                                   metrics: TextMetrics, padding: Double, districts: [DistrictPoint] = [], home: String? = nil,
                                   districtMetrics: TextMetrics? = nil, avoiding: [CGRect] = []) -> [PlacedName] {
        let ppm = projection.pixelsPerMetre
        var places: [(index: Int, point: SIMD2<Double>, area: Double)] = []
        let middle = SIMD2(window.minEast + (window.maxEast - window.minEast) / 2, window.minNorth + (window.maxNorth - window.minNorth) / 2)
        for i in index.places(overlapping: window) {
            let place = index.places[i]
            guard let a = wholeAnchor(of: place) else { continue }
            // A place whose centre is off the map (a big place the map is a corner of): 150 m inside its border within the
            // map, nearest that centre; or the map's middle when the place covers it and no border is on the map.
            if inside(a.point, window) {
                places.append((i, a.point, a.area))
            } else if let near = anchor(of: place, window: window, reference: a.point) {
                places.append((i, near.point, a.area))
            } else if PlaceIndex.evenOdd(middle, rings: place.rings) {
                places.append((i, middle, a.area))
            }
        }
        places.sort { ($0.area, -$0.index) > ($1.area, -$1.index) }
        var placed: [PlacedName] = []
        for entry in places {
            let text = index.places[entry.index].name.uppercased()
            let width = TextLayout.width(text, metrics: metrics)
            let height = metrics.lineHeight
            let centre = projection.point(east: entry.point.x, north: entry.point.y)
            let origin = CGPoint(x: centre.x - width / 2, y: centre.y - height / 2)
            let plate = CGRect(x: origin.x - padding, y: origin.y - padding, width: width + 2 * padding, height: height + 2 * padding)
            guard rect.contains(plate) else { continue }
            guard entry.area * ppm * ppm >= Double(plate.width * plate.height) else { continue }
            guard !placed.contains(where: { $0.plate.intersects(plate) }),
                  !avoiding.contains(where: { $0.intersects(plate) }) else { continue }
            placed.append(PlacedName(text: text, centre: centre, textOrigin: origin, plate: plate))
        }
        guard !districts.isEmpty else { return placed }
        let homeText = home?.uppercased()
        let towns = placed.filter { $0.text != homeText }
        let dm = districtMetrics ?? metrics
        // The room round each district: the distance to its nearest neighbour.
        let room = districts.map { d in
            districts.lazy.filter { $0 != d }.map { simd_distance($0.point, d.point) }.min() ?? .infinity
        }
        let order = districts.indices.sorted { (room[$0], districts[$1].name) > (room[$1], districts[$0].name) }
        var placedDistricts: [PlacedName] = []
        for k in order {
            let d = districts[k]
            guard inside(d.point, window) else { continue }
            let text = d.name.uppercased()
            let width = TextLayout.width(text, metrics: dm)
            let centre = projection.point(east: d.point.x, north: d.point.y)
            let origin = CGPoint(x: centre.x - width / 2, y: centre.y - dm.lineHeight / 2)
            let plate = CGRect(x: origin.x - padding, y: origin.y - padding, width: width + 2 * padding,
                               height: dm.lineHeight + 2 * padding)
            guard rect.contains(plate) else { continue }
            guard !towns.contains(where: { $0.plate.intersects(plate) }),
                  !placedDistricts.contains(where: { $0.plate.intersects(plate) }),
                  !avoiding.contains(where: { $0.intersects(plate) }) else { continue }
            placedDistricts.append(PlacedName(text: text, centre: centre, textOrigin: origin, plate: plate, isDistrict: true))
        }
        return placedDistricts.isEmpty ? placed : towns + placedDistricts
    }

    /// The owner's own landmarks as names on a map view (P1b): each at its projected point, in the place names' style (centred, on
    /// a plate). Taken in list order; one whose point is outside `window`, whose plate is not wholly in `rect`, or whose plate
    /// meets one already placed is skipped. They are laid out first and the place names then avoid them (`avoiding`), so the
    /// owner's names win a collision.
    public static func ownLayout(_ landmarks: [OwnLandmark], window: MapBox, projection: CornerMapProjection, rect: CGRect,
                                 metrics: TextMetrics, padding: Double) -> [PlacedName] {
        var placed: [PlacedName] = []
        for landmark in landmarks {
            let text = landmark.name.uppercased()
            guard !text.isEmpty, inside(SIMD2(landmark.east, landmark.north), window) else { continue }
            let width = TextLayout.width(text, metrics: metrics)
            let centre = projection.point(east: landmark.east, north: landmark.north)
            let origin = CGPoint(x: centre.x - width / 2, y: centre.y - metrics.lineHeight / 2)
            let plate = CGRect(x: origin.x - padding, y: origin.y - padding, width: width + 2 * padding,
                               height: metrics.lineHeight + 2 * padding)
            guard rect.contains(plate), !placed.contains(where: { $0.plate.intersects(plate) }) else { continue }
            placed.append(PlacedName(text: text, centre: centre, textOrigin: origin, plate: plate))
        }
        return placed
    }

    /// Whether a placed name is hidden this frame: its plate meets one of `marks` (the aircraft's marker, the plan's rings).
    public static func hidden(_ name: PlacedName, by marks: [CGRect]) -> Bool {
        marks.contains { name.plate.intersects($0) }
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
