import Foundation

/// P1a (D-0110): how a landmark was added: clicked on the map, or typed as a coordinate.
public enum OwnLandmarkSource: String, Codable, Sendable { case click, typed }

/// P1a (D-0110): a landmark the owner added to a map. `east` and `north` are local metres on the map and are always present. `lat`
/// and `lon` are present only on a map with a real position; a landmark on a map without one has no coordinates.
public struct OwnLandmark: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    /// Local metres on the map (always present).
    public var east: Double
    public var north: Double
    /// Present only on a map with a real position.
    public var lat: Double?
    public var lon: Double?
    public var source: OwnLandmarkSource
}

/// P1a (D-0110): the own landmarks of one map, kept in one JSON file per map in the root folder. The app passes its own data folder
/// (for example `Application Support/Gullfire/Landmarks`) as root, never the map package, so a landmark survives a map being
/// rebuilt. The key is `CityEntry.key`, with `CityEntry.legacyKey` as the read-only fallback: a map's landmarks written under the
/// legacy key are listed until the map has a file of its own, and are never written, moved or deleted (D-0080, D-0108).
///
/// Every write takes the current list (which may come from the legacy file), applies the change and writes the whole list to the
/// map's own file atomically. A map's own file that exists but cannot be read is never overwritten: its list is empty and every
/// write throws `.unreadable`.
public struct OwnLandmarkStore: Sendable {
    public enum StoreError: Error, Equatable {
        /// Nothing is left of the name after cleaning.
        case emptyName
        /// The point is off the map's extent.
        case outsideMap
        /// A typed point on a map with no real position.
        case noPosition
        /// No landmark with that id.
        case notFound
        /// The map's own file exists but cannot be read (bad JSON, or another format). It is never overwritten.
        case unreadable
    }

    public static let format = "gullfire-landmarks/1"
    public static let maxNameLength = 60

    /// The map's own file: `<root>/<PlanStore.safeMapID(mapID)>.json`.
    public let file: URL
    /// The file for `legacyMapID` (read only, same naming). Nil when there is no legacy id or it names the same file.
    public let legacyFile: URL?
    private let root: URL

    public init(root: URL, mapID: String, legacyMapID: String? = nil) {
        self.root = root
        file = root.appendingPathComponent(PlanStore.safeMapID(mapID) + ".json")
        let legacy = legacyMapID.map { root.appendingPathComponent(PlanStore.safeMapID($0) + ".json") }
        legacyFile = legacy == file ? nil : legacy
    }

    /// The name as a landmark keeps it: control characters become spaces, the ends are trimmed, and it is cut to `maxNameLength`
    /// characters and trimmed again. Nil when nothing is left.
    public static func cleanName(_ name: String) -> String? {
        let spaced = String(name.map { ch -> Character in
            ch.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || (0x80...0x9F).contains($0.value) }) ? " " : ch
        })
        let cut = String(spaced.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNameLength))
        let clean = cut.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    /// The map's landmarks in stored order. The own file if it exists (empty if it cannot be read); otherwise the legacy file if it
    /// exists and can be read; otherwise empty.
    public func list() -> [OwnLandmark] {
        (try? loaded()) ?? []
    }

    /// Adds a landmark clicked at a point in local metres. Throws `.emptyName` or `.outsideMap`, or `.unreadable` if the own file
    /// cannot be read. Coordinates are stored only on a map with a real position.
    @discardableResult
    public func addClicked(name: String, east: Double, north: Double, on map: LandmarkMap) throws -> OwnLandmark {
        guard let clean = Self.cleanName(name) else { throw StoreError.emptyName }
        guard map.contains(east: east, north: north) else { throw StoreError.outsideMap }
        var lat: Double?
        var lon: Double?
        if map.hasRealPosition {
            let c = map.frame.coordinates(east: east, north: north)
            lat = c.lat
            lon = c.lon
        }
        let landmark = OwnLandmark(id: UUID(), name: clean, east: east, north: north, lat: lat, lon: lon, source: .click)
        try write(try loaded() + [landmark])
        return landmark
    }

    /// Adds a landmark at a typed latitude and longitude (`point.reading` is not stored). Throws `.emptyName`, `.noPosition` (checked
    /// first), or `.outsideMap`, or `.unreadable` if the own file cannot be read.
    @discardableResult
    public func addTyped(name: String, point: CoordinateInput.Point, on map: LandmarkMap) throws -> OwnLandmark {
        guard let clean = Self.cleanName(name) else { throw StoreError.emptyName }
        guard map.hasRealPosition else { throw StoreError.noPosition }
        guard map.contains(lat: point.lat, lon: point.lon) else { throw StoreError.outsideMap }
        let p = map.local(lat: point.lat, lon: point.lon)
        let landmark = OwnLandmark(id: UUID(), name: clean, east: p.x, north: p.y, lat: point.lat, lon: point.lon, source: .typed)
        try write(try loaded() + [landmark])
        return landmark
    }

    /// Renames the landmark with `id`. Throws `.emptyName`, `.notFound` (nothing is written), or `.unreadable`.
    public func rename(id: UUID, to name: String) throws {
        guard let clean = Self.cleanName(name) else { throw StoreError.emptyName }
        var all = try loaded()
        guard let i = all.firstIndex(where: { $0.id == id }) else { throw StoreError.notFound }
        all[i].name = clean
        try write(all)
    }

    /// Deletes the landmark with `id`. Throws `.notFound` (nothing is written) or `.unreadable`.
    public func delete(id: UUID) throws {
        var all = try loaded()
        guard let i = all.firstIndex(where: { $0.id == id }) else { throw StoreError.notFound }
        all.remove(at: i)
        try write(all)
    }

    // MARK: Reading and writing

    private enum Read {
        case missing
        case unreadable
        case landmarks([OwnLandmark])
    }

    private struct LandmarkFile: Codable {
        var format: String
        var landmarks: [OwnLandmark]
    }

    /// The list a write starts from: the own file's, or the legacy file's when there is no own file. Throws `.unreadable` when the
    /// own file exists but cannot be read.
    private func loaded() throws -> [OwnLandmark] {
        switch Self.read(file) {
        case .landmarks(let all):
            return all
        case .unreadable:
            throw StoreError.unreadable
        case .missing:
            if let legacyFile, case .landmarks(let all) = Self.read(legacyFile) { return all }
            return []
        }
    }

    private static func read(_ url: URL) -> Read {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(LandmarkFile.self, from: data),
              decoded.format == format else { return .unreadable }
        return .landmarks(decoded.landmarks.compactMap(valid))
    }

    /// The entry with its name cleaned, or nil (left out) when it has no name, or a position or coordinate that is not finite.
    private static func valid(_ l: OwnLandmark) -> OwnLandmark? {
        guard let name = cleanName(l.name), l.east.isFinite, l.north.isFinite,
              l.lat?.isFinite ?? true, l.lon?.isFinite ?? true else {
            #if DEBUG
            print("gullfire-landmarks: left out \(l.id): no name or a value that is not finite")
            #endif
            return nil
        }
        var out = l
        out.name = name
        return out
    }

    /// Writes the whole list to the map's own file, atomically, creating the root folder if needed. The legacy file is never touched.
    private func write(_ all: [OwnLandmark]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try encoder.encode(LandmarkFile(format: Self.format, landmarks: all)).write(to: file, options: .atomic)
    }
}
