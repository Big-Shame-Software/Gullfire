import Foundation
import simd

// Places and their shared borders, for labels.json format 2 (1.4 suburb names). Read from the kept raw data only.
//
// A place is a division_area feature with subtype "locality" whose division_id is the id of a division point (Overture's
// `division` layer, raw/division.geojsonl) whose English local_type is city, town or village. Other localities (community
// areas, townships, hamlets) are not places. A name in the excluded list is dropped. A place's outline is the exterior
// ring of each of its polygons, simplified with Douglas-Peucker at 10 m, open (no repeated first point), rounded to 0.1 m.
//
// A border is an edge that two places share. To find it, each ring is sampled every 20 m (a test device only: the output
// is the simplified ring). A sample is shared when a ring edge of another place with a different name is within 40 m of
// it, measured to a point inside that edge (or exactly on it). Measuring to an edge's end point would make every corner
// spread a 40 m fringe along the other place's sides, so a sample whose nearest point is an end point is not shared.
// A sample with a later-sorted place near it and no earlier-sorted place near it is written by the earlier place, so a
// shared stretch is written once, by the lower-sorted place of the pair, and a short place touching the middle of a long
// side still gets its border. Each run of shared samples is simplified (Douglas-Peucker, 10 m) into a border. The lake
// and the box edge have no second place, so they give no border. A border shorter than 60 m is dropped (the lakeshore
// slivers where two shores meet within 40 m).
//
// Only the package's area counts: a place is kept when its bounding box meets the package extent grown by 500 m on each
// side, and a border is kept when one of its points is inside that grown extent. Without raw/division.geojsonl there are
// no places, no borders and no home.

enum LabelPlaces {
    /// The division point layer, beside raw/division_area.geojsonl.
    static let pointsFileName = "division.geojsonl"
    /// The area layer the places are outlined from.
    static let areasFileName = "division_area.geojsonl"
    /// The English local_type values of the division points that make places.
    static let placeKinds: Set<String> = ["city", "town", "village"]
    /// Douglas-Peucker tolerance for the outlines, metres.
    static let simplifyM = 10.0
    /// How close another place's ring must be for a vertex to count as shared, metres.
    static let sharedM = 40.0
    /// A border shorter than this, metres, is dropped.
    static let minBorderM = 60.0
    /// How far outside the package extent a place or a border may lie and still be kept, metres.
    static let extentMarginM = 500.0
    /// Edge index cell size, metres. It only has to be at least `sharedM` for the one-cell lookup to be right.
    static let cellM = 200.0
    /// Spacing of the test samples along each ring edge, metres.
    static let sampleM = 20.0

    /// What the places step gives the builder.
    struct Result: Equatable {
        var places: [Labels.Place] = []
        var borders: [[Double]] = []
        var home: String? = nil
    }

    /// The places, their borders and the home place. Empty when `raw/division.geojsonl` or `division_area.geojsonl` is
    /// missing. `extent` is the package extent (see the header). `isCancelled` is asked once per feature line, as in the
    /// other passes.
    static func build(raw: URL, frame: LocalFrame, extent: Manifest.Extent, excluded: [String],
                      isCancelled: () -> Bool) throws -> Result {
        let areaURL = raw.appendingPathComponent(areasFileName)
        guard FileManager.default.fileExists(atPath: areaURL.path) else { return Result() }
        let ids = try placeIDs(raw: raw, isCancelled: isCancelled)
        guard !ids.isEmpty else { return Result() }

        var candidates: [Candidate] = []
        try FeatureStream.forEach(at: areaURL, isCancelled: isCancelled) { feature in
            if let candidate = candidate(feature, frame: frame, placeIDs: ids, excluded: excluded) {
                candidates.append(candidate)
            }
        }

        // Simplified outlines, sorted by name then by the first vertex of the first ring, so the output is the same
        // every time. A place's index in this order decides which side of a shared edge writes it.
        var outlines: [Outline] = []
        for candidate in candidates {
            let rings = candidate.exterior.compactMap(simplifiedRing)
            guard !rings.isEmpty else { continue }
            outlines.append(Outline(name: candidate.name, rings: rings, exterior: candidate.exterior))
        }
        outlines.sort { a, b in
            let fa = a.rings[0][0], fb = b.rings[0][0]
            return (a.name, fa.x, fa.y) < (b.name, fb.x, fb.y)
        }

        let home = outlines.first { outline in
            outline.exterior.contains { contains(.zero, ring: $0) }
        }?.name

        var edges = EdgeIndex()
        for (index, outline) in outlines.enumerated() {
            for ring in outline.rings {
                for i in ring.indices {
                    edges.add(ring[i], ring[(i + 1) % ring.count], place: index)
                }
            }
        }
        var borders = borderRuns(outlines: outlines, edges: edges)

        let area = Box(extent: extent, margin: extentMarginM)
        borders = borders.filter { run in
            polylineLength(run) >= minBorderM && stride(from: 0, to: run.count - 1, by: 2).contains { i in
                area.contains(run[i], run[i + 1])
            }
        }
        let places = outlines.filter { outline in area.overlaps(outline.rings.flatMap { $0 }) }.map { outline in
            Labels.Place(name: outline.name, rings: outline.rings.map(flatten))
        }
        return Result(places: places, borders: borders, home: home)
    }

    /// A rectangle in metres, for the package extent grown by a margin.
    struct Box {
        let minE, maxE, minN, maxN: Double

        init(extent: Manifest.Extent, margin: Double) {
            minE = extent.minEast - margin
            maxE = extent.maxEast + margin
            minN = extent.minNorth - margin
            maxN = extent.maxNorth + margin
        }

        func contains(_ e: Double, _ n: Double) -> Bool {
            e >= minE && e <= maxE && n >= minN && n <= maxN
        }

        /// Whether the bounding box of the points meets this box (points may lie outside it on every side).
        func overlaps(_ points: [SIMD2<Double>]) -> Bool {
            guard let first = points.first else { return false }
            var lo = first, hi = first
            for p in points {
                lo = simd_min(lo, p)
                hi = simd_max(hi, p)
            }
            return hi.x >= minE && lo.x <= maxE && hi.y >= minN && lo.y <= maxN
        }
    }

    /// The length of a flattened polyline "e, n, e, n, ..." in metres.
    static func polylineLength(_ flat: [Double]) -> Double {
        var total = 0.0
        var i = 2
        while i + 1 < flat.count {
            total += simd_distance(SIMD2(flat[i - 2], flat[i - 1]), SIMD2(flat[i], flat[i + 1]))
            i += 2
        }
        return total
    }

    // MARK: the places

    /// A kept locality before simplification: its name and the exterior ring of each polygon, open, in metres.
    struct Candidate {
        let name: String
        let exterior: [[SIMD2<Double>]]
    }

    /// A kept place after simplification: its rings, and the unsimplified exterior rings for the home test.
    struct Outline {
        let name: String
        let rings: [[SIMD2<Double>]]
        let exterior: [[SIMD2<Double>]]
    }

    /// The division ids of the city, town and village points.
    static func placeIDs(raw: URL, isCancelled: () -> Bool) throws -> Set<String> {
        let url = raw.appendingPathComponent(pointsFileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        var ids = Set<String>()
        try FeatureStream.forEach(at: url, isCancelled: isCancelled) { feature in
            guard let id = feature["id"] as? String,
                  let properties = feature["properties"] as? [String: Any],
                  let kind = englishLocalType(properties["local_type"]), placeKinds.contains(kind) else { return }
            ids.insert(id)
        }
        return ids
    }

    /// The English value of a local_type such as [["en", "city"]], or nil.
    static func englishLocalType(_ value: Any?) -> String? {
        guard let pairs = value as? [[Any]] else { return nil }
        for pair in pairs where pair.count == 2 && (pair[0] as? String) == "en" {
            return pair[1] as? String
        }
        return nil
    }

    /// One division area as a candidate place, or nil when it is not kept.
    static func candidate(_ feature: [String: Any], frame: LocalFrame, placeIDs: Set<String>,
                          excluded: [String]) -> Candidate? {
        guard let p = feature["properties"] as? [String: Any],
              (p["subtype"] as? String) == "locality",
              let id = p["division_id"] as? String, placeIDs.contains(id),
              let names = p["names"] as? [String: Any],
              let primary = names["primary"] as? String,
              let geometry = feature["geometry"] as? [String: Any] else { return nil }
        let name = primary.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !RecipeList.isExcluded(name, words: excluded) else { return nil }
        let exterior = PackageWriter.polygons(geometry, frame).compactMap { polygon -> [SIMD2<Double>]? in
            guard var ring = polygon.first else { return nil }
            if ring.count > 1, ring.first == ring.last { ring.removeLast() }
            return ring.count >= 3 ? ring : nil
        }
        guard !exterior.isEmpty else { return nil }
        return Candidate(name: name, exterior: exterior)
    }

    /// A ring simplified at `simplifyM` and rounded to 0.1 m, open. Nil when fewer than three points remain.
    static func simplifiedRing(_ ring: [SIMD2<Double>]) -> [SIMD2<Double>]? {
        let closed = ring + [ring[0]]
        let kept = douglasPeucker(closed, tolerance: simplifyM).dropLast()
        guard kept.count >= 3 else { return nil }
        return kept.map { SIMD2(round01($0.x), round01($0.y)) }
    }

    /// Rounds to 0.1, and gives 0 (not -0) for a value that rounds to zero.
    static func round01(_ value: Double) -> Double {
        let rounded = (value * 10).rounded() / 10
        return rounded == 0 ? 0 : rounded
    }

    /// Douglas-Peucker on a polyline. The first and last points are always kept. Iterative, so a long ring cannot
    /// overflow the stack.
    static func douglasPeucker(_ points: [SIMD2<Double>], tolerance: Double) -> [SIMD2<Double>] {
        guard points.count > 2 else { return points }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var stack: [(Int, Int)] = [(0, points.count - 1)]
        while let range = stack.popLast() {
            let first = range.0, last = range.1
            guard last > first + 1 else { continue }
            var far = first + 1
            var farDistance = -1.0
            for i in (first + 1)..<last {
                let d = distance(points[i], from: points[first], to: points[last])
                if d > farDistance {
                    farDistance = d
                    far = i
                }
            }
            if farDistance > tolerance {
                keep[far] = true
                stack.append((first, far))
                stack.append((far, last))
            }
        }
        return points.indices.filter { keep[$0] }.map { points[$0] }
    }

    /// The distance from a point to a segment. A zero-length segment gives the distance to its start.
    static func distance(_ p: SIMD2<Double>, from a: SIMD2<Double>, to b: SIMD2<Double>) -> Double {
        let ab = b - a
        let length2 = ab.x * ab.x + ab.y * ab.y
        var t = 0.0
        if length2 > 0 {
            let ap = p - a
            t = min(max((ap.x * ab.x + ap.y * ab.y) / length2, 0), 1)
        }
        let d = p - (a + ab * t)
        return (d.x * d.x + d.y * d.y).squareRoot()
    }

    /// The distance from a point to a segment, and whether the nearest point is inside the segment (not one of its ends),
    /// or the point lies exactly on it.
    static func closest(_ p: SIMD2<Double>, from a: SIMD2<Double>, to b: SIMD2<Double>) -> (distance: Double, interior: Bool) {
        let ab = b - a
        let length2 = ab.x * ab.x + ab.y * ab.y
        var t = 0.0
        if length2 > 0 {
            let ap = p - a
            t = (ap.x * ab.x + ap.y * ab.y) / length2
        }
        let clamped = min(max(t, 0), 1)
        let d = simd_distance(p, a + ab * clamped)
        return (d, (t > 0 && t < 1) || d == 0)
    }

    /// Whether a point is inside a closed ring (crossing number). A point on the ring's edge counts as inside, so a
    /// point on a shared border is inside both places and the sorted order decides between them.
    static func contains(_ p: SIMD2<Double>, ring: [SIMD2<Double>]) -> Bool {
        for i in ring.indices where distance(p, from: ring[i], to: ring[(i + 1) % ring.count]) <= 0.01 {
            return true
        }
        var inside = false
        var j = ring.count - 1
        for i in ring.indices {
            let a = ring[i], b = ring[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x {
                inside.toggle()
            }
            j = i
        }
        return inside
    }

    // MARK: the borders

    /// The border polylines, flattened, from every ring. Each run of shared samples is written by the lower-sorted place
    /// of the pair (see the header); runs are simplified and rounded as the outlines are.
    static func borderRuns(outlines: [Outline], edges: EdgeIndex) -> [[Double]] {
        let names = outlines.map(\.name)
        var out: [[Double]] = []
        for (index, outline) in outlines.enumerated() {
            for ring in outline.rings {
                let samples = densify(ring)
                let near = samples.map { edges.neighbours($0, place: index, names: names) }
                let emit = near.map { $0.later && !$0.earlier }
                for run in emittedRuns(samples, emit: emit) {
                    let kept = douglasPeucker(run, tolerance: simplifyM).map { SIMD2(round01($0.x), round01($0.y)) }
                    if kept.count >= 2 { out.append(flatten(kept)) }
                }
            }
        }
        return out
    }

    /// Points every `sampleM` metres along the ring's edges, starting at each vertex.
    static func densify(_ ring: [SIMD2<Double>]) -> [SIMD2<Double>] {
        var out: [SIMD2<Double>] = []
        for i in ring.indices {
            let a = ring[i], b = ring[(i + 1) % ring.count]
            let n = max(1, Int((simd_distance(a, b) / sampleM).rounded(.up)))
            for k in 0..<n {
                out.append(a + (b - a) * (Double(k) / Double(n)))
            }
        }
        return out
    }

    /// The runs of two or more consecutive emitted samples in ring order. A ring whose samples are all emitted gives one
    /// run that goes once round and back to its first point.
    static func emittedRuns(_ samples: [SIMD2<Double>], emit: [Bool]) -> [[SIMD2<Double>]] {
        guard emit.contains(true) else { return [] }
        if emit.allSatisfy({ $0 }) { return [samples + [samples[0]]] }
        guard let start = emit.firstIndex(of: false) else { return [] }
        var out: [[SIMD2<Double>]] = []
        var run: [SIMD2<Double>] = []
        for step in 0..<samples.count {
            let i = (start + step) % samples.count
            if emit[i] {
                run.append(samples[i])
            } else {
                if run.count >= 2 { out.append(run) }
                run = []
            }
        }
        if run.count >= 2 { out.append(run) }
        return out
    }

    static func flatten(_ points: [SIMD2<Double>]) -> [Double] {
        points.flatMap { [$0.x, $0.y] }
    }

    /// The edges of every place's rings, in a grid, for "is a ring of another place within `sharedM`".
    struct EdgeIndex {
        struct Cell: Hashable {
            let x: Int
            let y: Int
        }

        private var edges: [(a: SIMD2<Double>, b: SIMD2<Double>, place: Int)] = []
        private var cells: [Cell: [Int]] = [:]

        /// Adds an edge to every cell its box, grown by `sharedM`, touches. A point within `sharedM` of the edge then
        /// always lies in one of those cells.
        mutating func add(_ a: SIMD2<Double>, _ b: SIMD2<Double>, place: Int) {
            let id = edges.count
            edges.append((a: a, b: b, place: place))
            let x0 = LabelPlaces.cellIndex(min(a.x, b.x) - sharedM), x1 = LabelPlaces.cellIndex(max(a.x, b.x) + sharedM)
            let y0 = LabelPlaces.cellIndex(min(a.y, b.y) - sharedM), y1 = LabelPlaces.cellIndex(max(a.y, b.y) + sharedM)
            for x in x0...x1 {
                for y in y0...y1 {
                    cells[Cell(x: x, y: y), default: []].append(id)
                }
            }
        }

        /// Whether an edge of another place with a different name is within `sharedM` of the point, measured to a point
        /// inside that edge (see the header), and whether such a place sorts before the point's place (`earlier`) or after
        /// it (`later`).
        func neighbours(_ p: SIMD2<Double>, place: Int, names: [String]) -> (earlier: Bool, later: Bool) {
            var earlier = false, later = false
            let cell = Cell(x: LabelPlaces.cellIndex(p.x), y: LabelPlaces.cellIndex(p.y))
            for id in cells[cell] ?? [] {
                let edge = edges[id]
                guard edge.place != place, names[edge.place] != names[place] else { continue }
                let (d, interior) = LabelPlaces.closest(p, from: edge.a, to: edge.b)
                if interior && d <= sharedM {
                    if edge.place < place { earlier = true } else { later = true }
                }
            }
            return (earlier, later)
        }
    }

    static func cellIndex(_ value: Double) -> Int {
        Int((value / cellM).rounded(.down))
    }
}
