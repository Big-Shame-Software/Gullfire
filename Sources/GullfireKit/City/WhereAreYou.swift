import Foundation
import simd

// The where-you-are line (1.4 step 3, D4): "NEAR <STREET>", with " / <LANDMARK>" when a landmark is close. Built once
// from the street graph and the landmarks, off the main thread; each query reads a few grid cells. Names on the
// exclusion list (recipes.json) never appear: they are dropped when the index is built.
// 1.4 suburb names (D-0008): " / IN <PLACE>" when the aircraft is inside a place other than the package's home place,
// with the place's name upper-cased. It also stands alone ("IN <PLACE>") when no street is in range.

/// The nearest-street and landmark lookup for one package.
public struct WhereAreYou: Sendable {
    /// A street counts when the aircraft is within this many metres of its centre line.
    public static let streetRange = 150.0
    /// A landmark counts when it is within this many metres.
    public static let landmarkRange = 400.0
    /// Metres per grid cell.
    static let cellSize = 250.0

    /// One named stretch: its display name and its centre line.
    struct Named: Sendable {
        var name: String
        var line: [SIMD2<Double>]
    }

    struct Mark: Sendable {
        var name: String
        var point: SIMD2<Double>
    }

    private let named: [Named]
    private let marks: [Mark]
    /// The places (format 2 labels.json), and the name of the home place, which never gets an " IN " part.
    private let placeIndex: PlaceIndex
    private let home: String?
    private let origin: SIMD2<Double>
    private let columns: Int
    private let rows: Int
    private let cellStart: [Int]
    private let items: [Int]

    /// Builds the index. `excluded` are whole words to drop (see `RecipeList.isExcluded`); a stretch whose names are all
    /// excluded is not indexed. Landmarks are `(name, east, north)`.
    /// `places` are the package's places in labels.json order (empty for format 1 packages); `home` is the name of the
    /// place that holds the package origin, which is left out of the line.
    public init(graph: StreetGraph, landmarks: [(name: String, east: Double, north: Double)], excluded: [String],
                places: [Labels.Place] = [], home: String? = nil) {
        var named: [Named] = []
        for stretch in graph.stretches {
            guard let name = stretch.names.first(where: { !$0.isEmpty && !RecipeList.isExcluded($0, words: excluded) }) else { continue }
            let line = stretch.polyline
            guard !line.isEmpty else { continue }
            named.append(Named(name: StreetNames.display(name), line: line))
        }
        self.named = named
        self.marks = landmarks.filter { !RecipeList.isExcluded($0.name, words: excluded) }
            .map { Mark(name: $0.name.uppercased(), point: SIMD2($0.east, $0.north)) }
        self.placeIndex = PlaceIndex(places: places.map(PlaceShape.init))
        self.home = home

        let size = Self.cellSize
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        for entry in named {
            for p in entry.line {
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
        }
        guard minX.isFinite, minY.isFinite else {
            origin = .zero; columns = 1; rows = 1; cellStart = [0, 0]; items = []
            return
        }
        let cols = Int(((maxX - minX) / size).rounded(.down)) + 1
        let rowCount = Int(((maxY - minY) / size).rounded(.down)) + 1
        origin = SIMD2(minX, minY)
        columns = cols
        rows = rowCount
        func column(_ x: Double) -> Int { min(max(Int(((x - minX) / size).rounded(.down)), 0), cols - 1) }
        func row(_ y: Double) -> Int { min(max(Int(((y - minY) / size).rounded(.down)), 0), rowCount - 1) }

        // Each stretch is filed under every cell its segments' boxes touch, so a query never misses one in range.
        var perStretch: [(index: Int, cells: [Int])] = []
        for (index, entry) in named.enumerated() {
            var cells = Set<Int>()
            let line = entry.line
            let segments = line.count == 1 ? [(line[0], line[0])] : (1..<line.count).map { (line[$0 - 1], line[$0]) }
            for (a, b) in segments {
                for r in row(min(a.y, b.y))...row(max(a.y, b.y)) {
                    for c in column(min(a.x, b.x))...column(max(a.x, b.x)) { cells.insert(r * cols + c) }
                }
            }
            perStretch.append((index, cells.sorted()))
        }
        var counts = [Int](repeating: 0, count: cols * rowCount)
        for entry in perStretch { for cell in entry.cells { counts[cell] += 1 } }
        var start = [Int](repeating: 0, count: cols * rowCount + 1)
        for cell in 0..<(cols * rowCount) { start[cell + 1] = start[cell] + counts[cell] }
        var fill = start
        var filled = [Int](repeating: 0, count: start[cols * rowCount])
        for entry in perStretch {
            for cell in entry.cells {
                filled[fill[cell]] = entry.index
                fill[cell] += 1
            }
        }
        cellStart = start
        items = filled
    }

    /// How many named stretches the index holds (for the capture log).
    public var stretchCount: Int { named.count }

    /// The nearest named street and its distance from a point, whatever the range (for the capture log).
    public func diagnose(at p: SIMD2<Double>) -> String {
        var best: (name: String, d: Double)?
        for entry in named {
            let d = Self.distance(from: p, to: entry.line)
            if d < (best?.d ?? .infinity) { best = (entry.name, d) }
        }
        guard let best else { return "no named stretches" }
        return String(format: "nearest %@ at %.0f m", best.name, best.d)
    }

    /// The line for an aircraft at (east, north) metres: the nearest street within `streetRange` (or nil when there is
    /// none), a landmark within `landmarkRange`, then " / IN <PLACE>" when the aircraft is in a place that is not home.
    /// With no street in range, the line is "IN <PLACE>" when it is in such a place, and nil otherwise.
    public func line(at p: SIMD2<Double>) -> String? {
        let inPlace = placeName(at: p)
        guard let street = nearestStreet(to: p) else { return inPlace.map { "IN \($0)" } }
        var text = "NEAR \(street)"
        var best: (name: String, d: Double)?
        for mark in marks {
            let d = simd_distance(p, mark.point)
            if d <= Self.landmarkRange, d < (best?.d ?? .infinity) { best = (mark.name, d) }
        }
        if let best { text += " / \(best.name)" }
        if let inPlace { text += " / IN \(inPlace)" }
        return text
    }

    /// The upper-cased name of the first place in labels.json order that holds the point, unless that place is home.
    func placeName(at p: SIMD2<Double>) -> String? {
        guard let index = placeIndex.firstPlace(containing: p) else { return nil }
        let name = placeIndex.places[index].name
        return name == home ? nil : name.uppercased()
    }

    /// The display name of the nearest named stretch within range, or nil.
    func nearestStreet(to p: SIMD2<Double>) -> String? {
        let r = Self.streetRange, size = Self.cellSize
        func column(_ x: Double) -> Int { Int(((x - origin.x) / size).rounded(.down)) }
        func row(_ y: Double) -> Int { Int(((y - origin.y) / size).rounded(.down)) }
        let c0 = max(column(p.x - r), 0), c1 = min(column(p.x + r), columns - 1)
        let r0 = max(row(p.y - r), 0), r1 = min(row(p.y + r), rows - 1)
        guard c0 <= c1, r0 <= r1 else { return nil }
        var best: (index: Int, d: Double)?
        var seen = Set<Int>()
        for rr in r0...r1 {
            for cc in c0...c1 {
                let cell = rr * columns + cc
                for index in items[cellStart[cell]..<cellStart[cell + 1]] where seen.insert(index).inserted {
                    let d = Self.distance(from: p, to: named[index].line)
                    if d <= r, d < (best?.d ?? .infinity) || (d == best?.d && index < (best?.index ?? Int.max)) {
                        best = (index, d)
                    }
                }
            }
        }
        return best.map { named[$0.index].name }
    }

    /// The distance from a point to a polyline (a single point is its own distance).
    static func distance(from p: SIMD2<Double>, to line: [SIMD2<Double>]) -> Double {
        guard line.count > 1 else { return line.first.map { simd_distance(p, $0) } ?? .infinity }
        var best = Double.infinity
        for i in 1..<line.count {
            let a = line[i - 1], b = line[i]
            let ab = b - a
            let len2 = simd_dot(ab, ab)
            let t = len2 > 0 ? min(max(simd_dot(p - a, ab) / len2, 0), 1) : 0
            best = min(best, simd_distance(p, a + ab * t))
        }
        return best
    }
}
