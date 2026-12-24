import Foundation
import simd

// The names the 3D view can draw, read once per map (1.4 step 4): landmarks, streets and areas, with the exclusion list
// (recipes.json `excludedNames`, whole words) applied at read time, so a package built before the filter existed is
// covered too. Streets are bucketed in 1 km cells so a frame looks only at the cells near the camera.

public struct LabelSet: Sendable {
    /// One name to draw: its display text, its dedupe key, its place in package metres, and the height of its anchor.
    public struct Item: Sendable, Equatable {
        public var text: String
        /// Streets: the Overture full name (one label per name on screen). Others: the name.
        public var key: String
        public var e: Double
        public var n: Double
        /// Metres above the ground at the anchor: a landmark's building top, a street's 10 m, an area's 150 m.
        public var heightM: Double
    }

    /// The landmarks, areas and streets, each in its package's order.
    public private(set) var landmarks: [Item]
    public private(set) var areas: [Item]
    public private(set) var streets: [Item]
    /// True when the package has a `labels.json` (streets and areas exist only then).
    public let hasLabelFile: Bool
    /// Identifies this set, so a frame knows when the map's names changed.
    public private(set) var id = UUID()

    /// Streets by 1 km cell; values are indices into `streets`.
    private var streetCells: [CellKey: [Int]]

    public struct CellKey: Hashable, Sendable {
        public let x: Int
        public let y: Int
    }

    /// The cell size of the street grid, in metres.
    public static let cellSize = 1000.0

    /// Builds the set from an optional `labels.json` and the landmarks (from `labels.json` when it exists, else from
    /// `landmarks.json`). Names on the exclusion list are dropped. Reads no files.
    public init(labels: Labels?, landmarks: [Labels.Landmark], excluded: [String]) {
        hasLabelFile = labels != nil
        self.landmarks = landmarks.compactMap { mark in
            guard !RecipeList.isExcluded(mark.name, words: excluded) else { return nil }
            return Item(text: mark.name.uppercased(), key: mark.name, e: mark.e, n: mark.n, heightM: mark.heightM)
        }
        areas = (labels?.areas ?? []).compactMap { area in
            guard !RecipeList.isExcluded(area.name, words: excluded) else { return nil }
            return Item(text: area.name.uppercased(), key: area.name, e: area.e, n: area.n, heightM: 150)
        }
        streets = (labels?.streets ?? []).compactMap { street in
            guard !RecipeList.isExcluded(street.full, words: excluded),
                  !RecipeList.isExcluded(street.name, words: excluded) else { return nil }
            return Item(text: street.name.uppercased(), key: street.full, e: street.e, n: street.n, heightM: 10)
        }
        streetCells = [:]
        for (index, street) in self.streets.enumerated() {
            let key = CellKey(x: Int((street.e / Self.cellSize).rounded(.down)), y: Int((street.n / Self.cellSize).rounded(.down)))
            streetCells[key, default: []].append(index)
        }
    }

    /// Reads a package folder's names: `labels.json` when present; landmarks from `landmarks.json` when `labels.json` is
    /// missing. Reads files only, so it can run off the main thread.
    public static func load(directory: URL, excluded: [String]) throws -> LabelSet {
        let fm = FileManager.default
        let labelsURL = directory.appendingPathComponent(Labels.fileName)
        let labels: Labels? = fm.fileExists(atPath: labelsURL.path) ? try Labels.read(from: labelsURL) : nil
        let marks: [Labels.Landmark]
        if let labels {
            marks = labels.landmarks
        } else {
            let url = directory.appendingPathComponent("landmarks.json")
            if fm.fileExists(atPath: url.path) {
                struct File: Decodable { let landmarks: [Landmark] }
                let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
                marks = file.landmarks.map { Labels.Landmark(name: $0.name, e: $0.east, n: $0.north, heightM: $0.heightM) }
            } else {
                marks = []
            }
        }
        return LabelSet(labels: labels, landmarks: marks, excluded: excluded)
    }

    /// The indices into `streets` of the streets in the cells that a circle of `radius` metres around (e, n) touches.
    /// A superset of the streets within the radius: the caller checks distance.
    public func streetIndices(nearE e: Double, n: Double, radius: Double, into out: inout [Int]) {
        out.removeAll(keepingCapacity: true)
        let x0 = Int(((e - radius) / Self.cellSize).rounded(.down)), x1 = Int(((e + radius) / Self.cellSize).rounded(.down))
        let y0 = Int(((n - radius) / Self.cellSize).rounded(.down)), y1 = Int(((n + radius) / Self.cellSize).rounded(.down))
        guard x1 >= x0, y1 >= y0, (x1 - x0 + 1) * (y1 - y0 + 1) <= 400 else {
            // A huge radius: every street.
            out.append(contentsOf: streets.indices)
            return
        }
        for x in x0...x1 {
            for y in y0...y1 {
                if let cell = streetCells[CellKey(x: x, y: y)] { out.append(contentsOf: cell) }
            }
        }
    }

    /// Adds landmarks after the package's own (P1b, D-0111: own landmarks; `addingOwn`).
    mutating func appendLandmarks(_ items: [Item]) {
        landmarks.append(contentsOf: items)
    }

    /// A new id, for a set whose names changed.
    mutating func renew() { id = UUID() }

    /// Whether the set has any name of the kind (for the "no street names" notice).
    public func hasNames(for kind: LabelKind) -> Bool {
        switch kind {
        case .landmark: !landmarks.isEmpty
        case .area: !areas.isEmpty
        case .street: !streets.isEmpty
        }
    }
}

extension CityPackage {
    /// The label set for this package, with the exclusion list applied. Throws only when `labels.json` is malformed.
    public func labelSet(excluding words: [String]) throws -> LabelSet {
        try LabelSet.load(directory: directory, excluded: words)
    }
}
