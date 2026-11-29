import Foundation
import simd

// labels.json: the names the map draws, written beside map.bin from a package's kept raw data. No network.
//
// Format 1: {"format": 1, "streets": [...], "landmarks": [...], "areas": [...]}
//   street    {"name": display, "full": Overture name, "tier": 0...2, "e": m, "n": m}
//   landmark  {"name", "e", "n", "heightM"}           (from landmarks.json)
//   area      {"name", "kind": "macrohood" | "neighborhood", "e", "n"}
// Format 2 adds the places (cities, towns and villages, 1.4 suburb names):
//   {"format": 2, ..., "places": [{"name", "rings": [[e, n, e, n, ...], ...]}], "borders": [[e, n, ...], ...],
//    "home": name or null}
//   place     one exterior ring per polygon, simplified (Douglas-Peucker, 10 m), open (no repeated first point)
//   border    a polyline along an edge two places share (see LabelPlaces); each shared edge is written once
//   home      the name of the place that contains the package origin, or null
// Coordinates are metres east and north of the package origin, rounded to 1 m (places and borders: 0.1 m). A street
// record is one name in one 1 km grid cell, placed at the middle of the longest run of that name inside the cell.
// `tier` is the highest tier (the lowest number) that the name has in the cell.
// Format 1 files are still read (they have no places, borders or home).
//
// Like map.bin, the file is not listed in manifest.json, so the manifest is never rewritten. A package without
// either file opens and draws exactly as before.

/// The label data for one package.
public struct Labels: Codable, Sendable, Equatable {
    public struct Street: Codable, Sendable, Equatable {
        /// The display name: abbreviated and uppercase (see `StreetNames.display`).
        public var name: String
        /// The name as Overture gives it.
        public var full: String
        public var tier: Int
        public var e: Double
        public var n: Double
    }

    public struct Landmark: Codable, Sendable, Equatable {
        public var name: String
        public var e: Double
        public var n: Double
        public var heightM: Double
    }

    public struct Area: Codable, Sendable, Equatable {
        public var name: String
        /// The Overture subtype: "macrohood" or "neighborhood".
        public var kind: String
        public var e: Double
        public var n: Double
    }

    /// A city, town or village: its name as the data gives it, and its outline as exterior rings (see the header).
    public struct Place: Codable, Sendable, Equatable {
        public var name: String
        public var rings: [[Double]]

        public init(name: String, rings: [[Double]]) {
            self.name = name
            self.rings = rings
        }
    }

    /// The file name inside a city package.
    public static let fileName = "labels.json"
    /// The format the builder writes.
    public static let currentFormat = 2
    /// The formats the reader accepts.
    public static let readableFormats = [1, 2]

    public var format: Int
    public var streets: [Street]
    public var landmarks: [Landmark]
    public var areas: [Area]
    /// The sources of the kept area names, as "dataset (licence)", for the credits: the area layer is not in the
    /// package's own credit line when it was added by the labels step alone. Optional: nil when there are no areas.
    public var areaCredits: [String]?
    /// The places (format 2): empty for format 1 files and for packages without `raw/division.geojsonl`.
    public var places: [Place]
    /// The shared edges of the places as polylines "e, n, e, n, ..." (format 2). Empty when there are none.
    public var borders: [[Double]]
    /// The name of the place that contains the package origin (format 2), or nil.
    public var home: String?

    public init(format: Int, streets: [Street], landmarks: [Landmark], areas: [Area], areaCredits: [String]? = nil,
                places: [Place] = [], borders: [[Double]] = [], home: String? = nil) {
        self.format = format
        self.streets = streets
        self.landmarks = landmarks
        self.areas = areas
        self.areaCredits = areaCredits
        self.places = places
        self.borders = borders
        self.home = home
    }

    private enum CodingKeys: String, CodingKey {
        case format, streets, landmarks, areas, areaCredits, places, borders, home
    }

    /// Format 1 files have no places, borders or home; those keys are optional on reading.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(Int.self, forKey: .format)
        streets = try c.decode([Street].self, forKey: .streets)
        landmarks = try c.decode([Landmark].self, forKey: .landmarks)
        areas = try c.decode([Area].self, forKey: .areas)
        areaCredits = try c.decodeIfPresent([String].self, forKey: .areaCredits)
        places = try c.decodeIfPresent([Place].self, forKey: .places) ?? []
        borders = try c.decodeIfPresent([[Double]].self, forKey: .borders) ?? []
        home = try c.decodeIfPresent(String.self, forKey: .home)
    }

    /// `home` is written as null when there is none, so every format 2 file has the key.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(format, forKey: .format)
        try c.encode(streets, forKey: .streets)
        try c.encode(landmarks, forKey: .landmarks)
        try c.encode(areas, forKey: .areas)
        try c.encodeIfPresent(areaCredits, forKey: .areaCredits)
        try c.encode(places, forKey: .places)
        try c.encode(borders, forKey: .borders)
        if let home { try c.encode(home, forKey: .home) } else { try c.encodeNil(forKey: .home) }
    }

    /// Reads `labels.json`. Throws when the file is malformed or of a format the reader does not know.
    public static func read(from url: URL) throws -> Labels {
        let labels = try JSONDecoder().decode(Labels.self, from: Data(contentsOf: url))
        guard readableFormats.contains(labels.format) else { throw LabelsError.unsupportedFormat(labels.format) }
        return labels
    }

    /// The format number a `labels.json` declares, or nil when the file cannot be read as one.
    public static func storedFormat(at url: URL) -> Int? {
        struct FormatOnly: Decodable { let format: Int }
        return try? JSONDecoder().decode(FormatOnly.self, from: Data(contentsOf: url)).format
    }
}

/// Why `labels.json` could not be read.
public enum LabelsError: Error, Equatable {
    case unsupportedFormat(Int)
}

/// Why a label build could not finish its files.
public enum LabelBuildError: Error, Equatable {
    case renameFailed(path: String, reason: String)
    /// The build was asked to stop (the map was closed or another map opened). No file is left behind.
    case cancelled
}

/// Overture full names to the names the 3D view shows. Whole words, case-insensitive, uppercase output.
public enum StreetNames {
    static let suffixes: [String: String] = [
        "STREET": "ST", "AVENUE": "AVE", "DRIVE": "DR", "BOULEVARD": "BLVD", "ROAD": "RD",
        "EXPRESSWAY": "EXPY", "PARKWAY": "PKWY", "PLACE": "PL", "COURT": "CT", "LANE": "LN",
        "HIGHWAY": "HWY", "TERRACE": "TER",
    ]
    static let directions: [String: String] = ["NORTH": "N", "SOUTH": "S", "EAST": "E", "WEST": "W"]

    /// The display name for a full street name.
    ///
    /// Each suffix word becomes its abbreviation. A direction word becomes a letter only when at least two words
    /// follow it: "West Wacker Drive" gives "W WACKER DR", but "North Avenue" gives "NORTH AVE", and "Abbott Road
    /// West" gives "ABBOTT RD WEST". Other words are uppercased and kept. Words are split on whitespace.
    public static func display(_ full: String) -> String {
        let words = full.split(whereSeparator: \.isWhitespace).map(String.init)
        var out: [String] = []
        out.reserveCapacity(words.count)
        for (index, word) in words.enumerated() {
            let key = word.trimmingCharacters(in: CharacterSet(charactersIn: ".,")).uppercased()
            if let letter = directions[key], words.count - index - 1 >= 2 {
                out.append(letter)
            } else if let abbreviation = suffixes[key] {
                out.append(abbreviation)
            } else {
                out.append(word.uppercased())
            }
        }
        return out.joined(separator: " ")
    }
}

/// Builds `map.bin` and `labels.json` for a package from its `raw/` folder, in one streamed pass over the roads and
/// one over the areas. Both files are written to temporary names first and then renamed into place, so a run that
/// fails or is interrupted leaves no partial `map.bin` or `labels.json` behind.
public enum LabelBuilder {
    /// The suffix of the temporary names the files are written under before the rename.
    public static let partialSuffix = ".partial"

    /// What a build wrote, for the tool's report.
    public struct Report: Sendable, Equatable {
        /// Road features of the kept classes that have at least one line part.
        public var roadFeatures = 0
        /// Segments `[level][tier]` in the map.
        public var segments: [[Int]] = []
        public var streetRecords = 0
        /// Street records by tier (0...2).
        public var streetRecordsByTier = [0, 0, 0]
        /// Unique street names that were dropped by the exclusion list.
        public var excludedStreetNames = 0
        public var landmarkRecords = 0
        public var areaRecords = 0
        /// Places kept (format 2); 0 when the package has no raw/division.geojsonl.
        public var placeRecords = 0
        /// Border polylines written (format 2).
        public var borderRuns = 0
        /// The name of the place that holds the origin, or nil.
        public var home: String?
        public var mapBytes = 0
        public var labelsBytes = 0
    }

    /// Builds both files into `cityDirectory`, reading `raw/`. `excludedNames` are matched as whole words (see
    /// `RecipeList.isExcluded`) against street full and display names, landmark names and area names; a match
    /// drops that record. Road geometry is kept whatever its name. `progress` gets values from 0 to 1 at a few
    /// phases only, not per feature. Nothing is written unless the whole build succeeds.
    /// `isCancelled` is asked once per road line: when it returns true the build stops, throws `.cancelled`, and removes
    /// its temporary files. `progress` gets the road pass as 0 to 0.7 by bytes read, then 0.7, 0.9 and 1.
    @discardableResult
    public static func build(cityDirectory: URL, excludedNames: [String],
                             progress: (Double) -> Void,
                             isCancelled: () -> Bool = { false }) throws -> Report {
        let fm = FileManager.default
        let raw = cityDirectory.appendingPathComponent("raw", isDirectory: true)
        let frameFile = try JSONDecoder().decode(
            FrameFile.self, from: Data(contentsOf: cityDirectory.appendingPathComponent("manifest.json")))
        let frame = LocalFrame(lon0: frameFile.origin.lon, lat0: frameFile.origin.lat)
        let extent = frameFile.extentM

        let mapPartial = cityDirectory.appendingPathComponent(MapRoads.fileName + partialSuffix)
        let labelsPartial = cityDirectory.appendingPathComponent(Labels.fileName + partialSuffix)
        // A stale temporary file from an earlier interrupted run is removed first, and every temporary file is
        // removed again on the way out, whether the build succeeded or threw.
        for url in [mapPartial, labelsPartial] { try? fm.removeItem(at: url) }
        defer { for url in [mapPartial, labelsPartial] { try? fm.removeItem(at: url) } }

        progress(0)
        var roads = RoadPass(excluded: excludedNames)
        try FeatureStream.forEach(at: raw.appendingPathComponent("segment.geojsonl"),
                                  progress: { progress($0 * 0.7) }, isCancelled: isCancelled) { feature in
            roads.add(feature, frame: frame)
        }
        progress(0.7)

        let landmarks = try landmarkRecords(cityDirectory: cityDirectory, excluded: excludedNames)
        let areas = try areaRecords(raw: raw, frame: frame, extent: extent, excluded: excludedNames,
                                    isCancelled: isCancelled)
        let suburbs = try LabelPlaces.build(raw: raw, frame: frame, extent: extent, excluded: excludedNames,
                                            isCancelled: isCancelled)
        progress(0.9)
        if isCancelled() { throw LabelBuildError.cancelled }

        let mapData = roads.roads.encoded()
        let labels = Labels(format: Labels.currentFormat,
                            streets: roads.streets.records(),
                            landmarks: landmarks,
                            areas: areas.records,
                            areaCredits: areas.credits.isEmpty ? nil : areas.credits,
                            places: suburbs.places, borders: suburbs.borders, home: suburbs.home)
        // Sorted keys, so the same map always gives the same bytes (the default key order can differ between processes).
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let labelsData = try encoder.encode(labels)

        try mapData.write(to: mapPartial)
        try labelsData.write(to: labelsPartial)
        try replaceFile(mapPartial, with: cityDirectory.appendingPathComponent(MapRoads.fileName))
        try replaceFile(labelsPartial, with: cityDirectory.appendingPathComponent(Labels.fileName))
        progress(1)

        var report = Report()
        report.roadFeatures = roads.features
        report.segments = roads.roads.segmentCounts
        report.streetRecords = labels.streets.count
        for street in labels.streets where (0...2).contains(street.tier) {
            report.streetRecordsByTier[street.tier] += 1
        }
        report.excludedStreetNames = roads.streets.excludedNameCount
        report.landmarkRecords = labels.landmarks.count
        report.areaRecords = labels.areas.count
        report.placeRecords = labels.places.count
        report.borderRuns = labels.borders.count
        report.home = labels.home
        report.mapBytes = mapData.count
        report.labelsBytes = labelsData.count
        return report
    }

    struct FrameFile: Decodable {
        let origin: Manifest.Origin
        let extentM: Manifest.Extent
    }

    /// Moves a finished temporary file over its final name in one step.
    static func replaceFile(_ from: URL, with to: URL) throws {
        guard rename(from.path, to.path) == 0 else {
            throw LabelBuildError.renameFailed(path: to.path, reason: String(cString: strerror(errno)))
        }
    }

    static func landmarkRecords(cityDirectory: URL, excluded: [String]) throws -> [Labels.Landmark] {
        let url = cityDirectory.appendingPathComponent("landmarks.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let file = try JSONDecoder().decode(PackageWriter.LandmarkFile.self, from: Data(contentsOf: url))
        return file.landmarks.compactMap { landmark in
            guard !RecipeList.isExcluded(landmark.name, words: excluded) else { return nil }
            return Labels.Landmark(name: landmark.name, e: landmark.east.rounded(), n: landmark.north.rounded(),
                                   heightM: landmark.heightM)
        }
    }

    /// Division areas: macrohoods and neighbourhoods, whose area centroid lies inside the package's extent. Beat
    /// names ("Beat 12") are dropped, and one record is kept per name, the one with the larger area.
    static func areaRecords(raw: URL, frame: LocalFrame, extent: Manifest.Extent, excluded: [String],
                            isCancelled: () -> Bool = { false }) throws -> (records: [Labels.Area], credits: [String]) {
        let url = raw.appendingPathComponent("division_area.geojsonl")
        guard FileManager.default.fileExists(atPath: url.path) else { return ([], []) }
        var best: [String: (area: Double, record: Labels.Area, sources: [String])] = [:]
        try FeatureStream.forEach(at: url, isCancelled: isCancelled) { feature in
            guard let candidate = areaCandidate(feature, frame: frame, extent: extent, excluded: excluded) else { return }
            if let known = best[candidate.record.name], known.area >= candidate.area { return }
            best[candidate.record.name] = (candidate.area, candidate.record, sourceCredits(feature))
        }
        let records = best.values.map(\.record).sorted { ($0.name, $0.e, $0.n) < ($1.name, $1.e, $1.n) }
        return (records, Set(best.values.flatMap(\.sources)).sorted())
    }

    /// A feature's sources as "dataset (licence)"; "licence unstated" when the source gives none.
    static func sourceCredits(_ feature: [String: Any]) -> [String] {
        guard let p = feature["properties"] as? [String: Any], let sources = p["sources"] as? [[String: Any]] else { return [] }
        return sources.compactMap { source in
            guard let dataset = source["dataset"] as? String, !dataset.isEmpty else { return nil }
            let licence = (source["license"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "licence unstated"
            return "\(dataset) (\(licence))"
        }
    }

    /// One division feature as a candidate area record, or nil when it is not kept.
    static func areaCandidate(_ feature: [String: Any], frame: LocalFrame, extent: Manifest.Extent,
                              excluded: [String]) -> (area: Double, record: Labels.Area)? {
        guard let p = feature["properties"] as? [String: Any],
              let subtype = p["subtype"] as? String, subtype == "macrohood" || subtype == "neighborhood",
              let names = p["names"] as? [String: Any],
              let primary = names["primary"] as? String,
              let geometry = feature["geometry"] as? [String: Any] else { return nil }
        let name = primary.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !isBeatName(name), !RecipeList.isExcluded(name, words: excluded) else { return nil }
        guard let shape = areaAndCentroid(PackageWriter.polygons(geometry, frame)) else { return nil }
        let c = shape.centre
        guard c.x >= extent.minEast, c.x <= extent.maxEast, c.y >= extent.minNorth, c.y <= extent.maxNorth else {
            return nil
        }
        return (shape.area, Labels.Area(name: name, kind: subtype, e: c.x.rounded(), n: c.y.rounded()))
    }

    /// True for a police beat name such as "Beat 12": the word "Beat", a space, then digits only.
    static func isBeatName(_ name: String) -> Bool {
        guard name.hasPrefix("Beat ") else { return false }
        let digits = name.dropFirst(5)
        return !digits.isEmpty && digits.allSatisfy { $0 >= "0" && $0 <= "9" }
    }

    /// The area and area centroid of a set of polygons in metres. Holes are subtracted and every polygon of a
    /// multipolygon counts once, so the centroid is the area-weighted centre of the whole shape.
    static func areaAndCentroid(_ polygons: [[[SIMD2<Double>]]]) -> (area: Double, centre: SIMD2<Double>)? {
        var total = 0.0
        var weighted = SIMD2<Double>.zero
        for polygon in polygons {
            for (index, ring) in polygon.enumerated() {
                let (area, centre) = ringAreaAndCentroid(ring)
                let sign: Double = index == 0 ? 1 : -1
                total += sign * area
                weighted += sign * area * centre
            }
        }
        guard total > 0 else { return nil }
        return (total, weighted / total)
    }

    /// Unsigned area and centroid of one ring (the shoelace formula, relative to the ring's first point).
    static func ringAreaAndCentroid(_ ring: [SIMD2<Double>]) -> (Double, SIMD2<Double>) {
        guard ring.count >= 3, let origin = ring.first else { return (0, .zero) }
        var twiceArea = 0.0
        var cx = 0.0, cy = 0.0
        for i in 0..<ring.count {
            let p = ring[i] - origin
            let q = ring[(i + 1) % ring.count] - origin
            let cross = p.x * q.y - q.x * p.y
            twiceArea += cross
            cx += (p.x + q.x) * cross
            cy += (p.y + q.y) * cross
        }
        guard twiceArea != 0 else { return (0, .zero) }
        return (abs(twiceArea) / 2, origin + SIMD2(cx, cy) / (3 * twiceArea))
    }
}

/// Streams a GeoJSON Text Sequence one feature at a time, like `GeoJSONLines.forEachFeature`. Lines are read with
/// C stdio, not `FileHandle`: reading a 390 MB road file through `FileHandle` kept about 450 MB
/// resident, and stdio brought the same pass to about 60 MB. Each line is parsed inside its own autorelease pool so
/// that the parsed objects are released per feature.
enum FeatureStream {
    /// Calls `body` for each feature. `progress` gets the fraction of the file read, every 512 lines; `isCancelled` is
    /// asked on every line and throws `LabelBuildError.cancelled` when it returns true.
    static func forEach(at url: URL, progress: (Double) -> Void = { _ in }, isCancelled: () -> Bool = { false },
                        _ body: ([String: Any]) throws -> Void) throws {
        guard let file = fopen(url.path, "r") else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: url.path])
        }
        defer { fclose(file) }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let total = (attributes?[.size] as? NSNumber)?.doubleValue ?? 0
        var buffer: UnsafeMutablePointer<CChar>? = nil
        var capacity = 0
        defer { free(buffer) }
        var lineNumber = 0
        while true {
            let length = getline(&buffer, &capacity, file)
            if length < 0 { break }
            lineNumber += 1
            if isCancelled() { throw LabelBuildError.cancelled }
            if lineNumber % 512 == 0, total > 0 { progress(min(1, Double(ftell(file)) / total)) }
            let bytes = UnsafeRawBufferPointer(start: buffer, count: length)
            let line = Data(bytes)
            if line.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }) { continue }
            try autoreleasepool {
                guard let object = try JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                    throw GeoJSONError.badLine(offset: lineNumber)
                }
                try body(object)
            }
        }
    }
}

/// The street part of a build: one record per name per 1 km cell, with the longest run's middle.
struct StreetAccumulator {
    /// A name in a cell: the full name and the cell's grid index.
    struct Key: Hashable {
        let full: String
        let cellE: Int
        let cellN: Int
    }

    struct Best {
        var length: Double
        var e: Double
        var n: Double
        var tier: Int
    }

    /// One straight stretch of a road that stays in one cell.
    struct Run {
        let cellE: Int
        let cellN: Int
        let length: Double
        let e: Double
        let n: Double
    }

    private enum Verdict {
        case kept(display: String)
        case dropped
    }

    let excluded: [String]
    private var verdicts: [String: Verdict] = [:]
    private var cells: [Key: Best] = [:]

    init(excluded: [String]) {
        self.excluded = excluded
    }

    /// Names dropped by the exclusion list, unique by full name.
    var excludedNameCount: Int {
        verdicts.values.reduce(0) { count, verdict in
            if case .dropped = verdict { return count + 1 }
            return count
        }
    }

    mutating func add(name: String, tier: Int, points: [SIMD2<Double>]) {
        guard case .kept = verdict(for: name) else { return }
        for run in Self.runs(points) {
            let key = Key(full: name, cellE: run.cellE, cellN: run.cellN)
            if var best = cells[key] {
                if run.length > best.length {
                    best.length = run.length
                    best.e = run.e
                    best.n = run.n
                }
                best.tier = min(best.tier, tier)
                cells[key] = best
            } else {
                cells[key] = Best(length: run.length, e: run.e, n: run.n, tier: tier)
            }
        }
    }

    private mutating func verdict(for name: String) -> Verdict {
        if let known = verdicts[name] { return known }
        let display = StreetNames.display(name)
        let verdict: Verdict = RecipeList.isExcluded(name, words: excluded) || RecipeList.isExcluded(display, words: excluded)
            ? .dropped : .kept(display: display)
        verdicts[name] = verdict
        return verdict
    }

    /// The records, sorted by full name, then east, then north.
    func records() -> [Labels.Street] {
        var out: [Labels.Street] = []
        out.reserveCapacity(cells.count)
        for (key, best) in cells {
            guard case .kept(let display)? = verdicts[key.full] else { continue }
            out.append(Labels.Street(name: display, full: key.full, tier: best.tier,
                                     e: best.e.rounded(), n: best.n.rounded()))
        }
        return out.sorted { ($0.full, $0.e, $0.n) < ($1.full, $1.e, $1.n) }
    }

    /// Splits a polyline at 1 km cell changes. A segment belongs to the cell of its midpoint. Each run is one
    /// maximal group of consecutive segments in one cell; its length and its middle point are reported.
    static func runs(_ points: [SIMD2<Double>]) -> [Run] {
        let m = points.count - 1
        guard m >= 1 else { return [] }
        var cum = [Double](repeating: 0, count: m + 1)
        var cellE = [Int](repeating: 0, count: m)
        var cellN = [Int](repeating: 0, count: m)
        for k in 0..<m {
            let mid = (points[k] + points[k + 1]) / 2
            cellE[k] = Int((mid.x / 1000).rounded(.down))
            cellN[k] = Int((mid.y / 1000).rounded(.down))
            let d = points[k + 1] - points[k]
            cum[k + 1] = cum[k] + (d.x * d.x + d.y * d.y).squareRoot()
        }
        var out: [Run] = []
        var a = 0
        while a < m {
            var b = a + 1
            while b < m && cellE[b] == cellE[a] && cellN[b] == cellN[a] { b += 1 }
            let length = cum[b] - cum[a]
            if length > 0 {
                let at = cum[a] + length / 2
                var k = a
                while k < b - 1 && cum[k + 1] < at { k += 1 }
                let segment = cum[k + 1] - cum[k]
                let t = segment > 0 ? min(max((at - cum[k]) / segment, 0), 1) : 0
                let middle = points[k] + (points[k + 1] - points[k]) * t
                out.append(Run(cellE: cellE[a], cellN: cellN[a], length: length, e: middle.x, n: middle.y))
            }
            a = b
        }
        return out
    }
}

/// The road part of a build: every kept road feature goes to the map, and named ones to the street records.
struct RoadPass {
    var roads = MapRoadsAccumulator()
    var streets: StreetAccumulator
    var features = 0

    init(excluded: [String]) {
        streets = StreetAccumulator(excluded: excluded)
    }

    mutating func add(_ feature: [String: Any], frame: LocalFrame) {
        guard let p = feature["properties"] as? [String: Any],
              (p["subtype"] as? String) == "road",
              let roadClass = p["class"] as? String,
              let tier = RoadTiers.tier(of: roadClass),
              let geometry = feature["geometry"] as? [String: Any] else { return }
        let parts: [[[Double]]]
        switch geometry["type"] as? String {
        case "LineString": parts = (geometry["coordinates"] as? [[Double]]).map { [$0] } ?? []
        case "MultiLineString": parts = geometry["coordinates"] as? [[[Double]]] ?? []
        default: return
        }
        let name = ((p["names"] as? [String: Any])?["primary"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var counted = false
        for coords in parts where coords.count >= 2 {
            let points = coords.map { frame.metres(lon: $0[0], lat: $0[1]) }
            roads.add(points, tier: tier)
            if let name, !name.isEmpty {
                streets.add(name: name, tier: tier, points: points)
            }
            counted = true
        }
        if counted { features += 1 }
    }
}

extension CityPackage {
    /// The overview map's roads, memory-mapped. Nil when the package has no `map.bin` (packages made before it).
    public func mapRoads() throws -> MapRoads? {
        let url = directory.appendingPathComponent(MapRoads.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try MapRoads.read(from: url)
    }

    /// The street, landmark and area names. Nil when the package has no `labels.json`.
    public func labels() throws -> Labels? {
        let url = directory.appendingPathComponent(Labels.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Labels.read(from: url)
    }
}
