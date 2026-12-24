import Foundation

/// Which kind of map a package is: a Town is a city package (format 1); a Country is a generated or real terrain package
/// (format 2, `kind` "terrain"; D-0101).
public enum MapFamily: String, Sendable { case town, country }

/// One city package found on disk, described from its manifest and file sizes alone. The binary
/// files are not mapped, so listing packages costs next to nothing.
public struct CityEntry: Sendable, Identifiable, Equatable {
    public enum SizeClass: String, Sendable, Equatable {
        case small, medium, large
    }

    /// Unique among listed packages (C5: two packages may share a manifest name, never a key).
    public var id: String { key }
    public let directory: URL
    public let name: String
    public let origin: Manifest.Origin
    public let bbox: Manifest.BBox
    /// The footprint in metres from the origin (the Loop), as the package's manifest gives it.
    public let extent: Manifest.Extent
    public let extentWidthM: Double
    public let extentHeightM: Double
    public let areaKm2: Double
    public let segmentCount: Int
    public let solidCount: Int
    /// Sum of solids.bin, lines.bin and obstacles.bin.
    public let sizeOnDiskBytes: Int64
    /// Route keys the app flies, present in routes/: scenic, then river (the order C cycles them). The packaged street-N.json files
    /// are not listed: the app does not load them.
    public let routeKeys: [String]
    public let sizeClass: SizeClass
    /// Packages over 200 km² or over 1.5 M segments draw with a 5 km draw distance by default (`DrawDistancePolicy`).
    public let usesDrawDistance: Bool
    /// Keys (`key`) of the other packages whose bounding box contains this one (same origin, not the placeholder 0,0).
    public var containedIn: [String] = []
    /// Keys of the packages inside this one.
    public var contains: [String] = []
    /// The per-map key (C5, D-0080): what saved plans and label switches are kept under. The package's folder name; when a
    /// package in an earlier root has the same folder name, "<folder>#<6 hex of the resolved path>".
    public var key: String
    /// The key plans and switches were kept under before C5 (the manifest name), read as a fallback, read only, when it differs
    /// from `key` and no other listed package has that manifest name. Nil otherwise.
    public var legacyKey: String?
    /// The package's folder name.
    public var folderName: String { directory.lastPathComponent }
    /// The folder with symbolic links resolved: one package reached two ways is one package.
    public var resolvedPath: String { directory.resolvingSymlinksInPath().standardizedFileURL.path }
    /// True when the origin is the placeholder 0,0 that mesh and game maps use (D-0058): such a map is never related to
    /// another by position.
    public var hasPlaceholderOrigin: Bool { abs(origin.lat) < 1e-6 && abs(origin.lon) < 1e-6 }
    /// Area divided by the smallest area in this package's family (packages linked by containment).
    public var ratioToSmallest: Double = 1
    /// Town (a city package) or Country (a terrain package).
    public var family: MapFamily = .town
    /// The display name of each packaged route, by key. Only a Country map has any: the names come from the manifest's `routes`
    /// list (`routeKeys` keeps that list's order). Empty for a Town: its two routes are always "Scenic" and "River".
    public var routeNames: [String: String] = [:]
}

/// Finds city packages in a list of folders and says how they nest.
public enum CityCatalog {
    /// Segment counts below which a package is Small, and below which it is Medium (larger is Large).
    public static let mediumSegments = 3_000_000
    public static let largeSegments = 20_000_000

    /// Lists the packages in each root, in the order given (C5, D-0080). One package reached twice (a root that is a link to
    /// another, a folder that is a link) is listed once, the first time; two different packages with the same manifest name are
    /// both listed. Folders without a readable manifest, or with a missing binary file, are not listed.
    public static func scan(roots: [URL]) -> [CityEntry] {
        var seen = Set<String>()
        var found: [CityEntry] = []
        for root in roots {
            let folders = (try? FileManager.default.contentsOfDirectory(
                at: root.resolvingSymlinksInPath(), includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles])) ?? []
            for folder in folders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                guard let entry = describe(folder), !seen.contains(entry.resolvedPath) else { continue }
                seen.insert(entry.resolvedPath)
                found.append(entry)
            }
        }
        return relate(assignKeys(found))
    }

    /// The keys: the folder name, with a suffix for a later package whose folder name an earlier one already has; and the old
    /// manifest-name key for the fallback, only for a manifest name no other listed package has.
    static func assignKeys(_ input: [CityEntry]) -> [CityEntry] {
        var entries = input
        var used = Set<String>()
        for i in entries.indices {
            if used.contains(entries[i].key) { entries[i].key = suffixed(entries[i].key, path: entries[i].resolvedPath) }
            used.insert(entries[i].key)
        }
        // The fallback only for a manifest name no other package has, and that is no package's own key (C5 review).
        let counts = Dictionary(entries.map { ($0.name, 1) }, uniquingKeysWith: +)
        for i in entries.indices {
            let name = entries[i].name
            entries[i].legacyKey = name != entries[i].key && counts[name] == 1 && !used.contains(name) ? name : nil
        }
        return entries
    }

    /// A package opened from outside the list (`GULLFIRE_CITY`, "Choose a map folder…") keyed by the same rules as the list: the
    /// listed entry when it is the same package; otherwise its folder name (suffixed if a listed package has it), with the
    /// fallback only when no listed package has its manifest name or uses that name as its key.
    public static func identify(_ entry: CityEntry, among catalog: [CityEntry]) -> CityEntry {
        if let listed = catalog.first(where: { $0.resolvedPath == entry.resolvedPath }) { return listed }
        var out = entry
        let keys = Set(catalog.map(\.key))
        if keys.contains(out.key) { out.key = suffixed(out.key, path: out.resolvedPath) }
        let name = out.name
        out.legacyKey = name != out.key && !catalog.contains(where: { $0.name == name }) && !keys.contains(name) ? name : nil
        return out
    }

    /// "<folder>#<6 hex>": the hex is FNV-1a of the resolved path, so it is the same on every launch.
    static func suffixed(_ folder: String, path: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in path.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        return folder + "#" + String(format: "%06x", hash & 0xFF_FFFF)
    }

    /// Describes one package folder from its manifest. Nil when it is not a usable package.
    public static func describe(_ folder: URL) -> CityEntry? {
        let fm = FileManager.default
        let binaries = ["solids.bin", "lines.bin", "obstacles.bin"]
        guard binaries.allSatisfy({ fm.fileExists(atPath: folder.appendingPathComponent($0).path) }),
              let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              (manifest.formatVersion == 1 || (manifest.formatVersion == 2 && manifest.kind == "terrain")) else { return nil }
        let family: MapFamily = manifest.formatVersion == 2 ? .country : .town

        let e = manifest.extentM
        let width = e.maxEast - e.minEast
        let height = e.maxNorth - e.minNorth
        let area = width * height / 1e6
        let size = binaries.reduce(Int64(0)) { total, name in
            let bytes = (try? fm.attributesOfItem(atPath: folder.appendingPathComponent(name).path)[.size] as? NSNumber)?.int64Value
            return total + (bytes ?? 0)
        }
        let sizeClass: CityEntry.SizeClass = manifest.segmentCount < mediumSegments ? .small
            : manifest.segmentCount < largeSegments ? .medium : .large

        let countryRoutes = family == .country
            ? (manifest.routes ?? []).filter { fm.fileExists(atPath: folder.appendingPathComponent("routes/\($0.key).json").path) }
            : []
        var entry = CityEntry(directory: folder, name: manifest.name, origin: manifest.origin, bbox: manifest.bbox,
                         extent: e, extentWidthM: width, extentHeightM: height, areaKm2: area,
                         segmentCount: manifest.segmentCount, solidCount: manifest.solidCount,
                         sizeOnDiskBytes: size,
                         // A Country map lists the routes its manifest names (TM4), in that order, when their files are there.
                         routeKeys: family == .country ? countryRoutes.map(\.key) : routeKeys(in: folder.appendingPathComponent("routes")),
                         sizeClass: sizeClass,
                         usesDrawDistance: family == .country
                            ? DrawDistancePolicy.terrainDistance(segments: manifest.segmentCount) != nil
                            : DrawDistancePolicy.applies(areaKm2: area, segments: manifest.segmentCount),
                         // The key is the real folder's name, so a package reached through a link keeps one key (C5 review).
                         key: folder.resolvingSymlinksInPath().lastPathComponent,
                         legacyKey: manifest.name != folder.resolvingSymlinksInPath().lastPathComponent ? manifest.name : nil)
        entry.family = family
        entry.routeNames = Dictionary(countryRoutes.map { ($0.key, $0.name) }, uniquingKeysWith: { first, _ in first })
        return entry
    }

    /// The route keys in a routes folder, in the order the app cycles them: scenic, river. The app loads exactly these
    /// (App/MetalView.swift); any street-N.json beside them is left alone.
    public static func routeKeys(in routesFolder: URL) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: routesFolder.path)) ?? []
        return ["scenic", "river"].filter { files.contains("\($0).json") }
    }

    /// Fills `contains`, `containedIn` and `ratioToSmallest`. Two packages are related when they share an
    /// origin and one bounding box lies inside the other; a family is every package linked that way. A package at the
    /// placeholder origin 0,0 is never related (C5): its box says nothing about where it is.
    static func relate(_ input: [CityEntry]) -> [CityEntry] {
        var entries = input
        var parent = Array(input.indices)
        func find(_ i: Int) -> Int {
            var i = i
            while parent[i] != i {
                parent[i] = parent[parent[i]]
                i = parent[i]
            }
            return i
        }
        for i in input.indices {
            for j in input.indices where i != j {
                guard input[i].family == .town, input[j].family == .town,   // a Country map is never related to a Town (or to another)
                      !input[i].hasPlaceholderOrigin, !input[j].hasPlaceholderOrigin, input[i].origin == input[j].origin,
                      bboxContains(outer: input[j].bbox, inner: input[i].bbox) else { continue }
                entries[i].containedIn.append(input[j].key)
                entries[j].contains.append(input[i].key)
                parent[find(i)] = find(j)
            }
        }
        var smallest: [Int: Double] = [:]
        for i in input.indices {
            let root = find(i)
            smallest[root] = min(smallest[root] ?? .infinity, input[i].areaKm2)
        }
        for i in input.indices {
            entries[i].ratioToSmallest = input[i].areaKm2 / (smallest[find(i)] ?? input[i].areaKm2)
        }
        return entries
    }

    /// True when `inner` lies within `outer` and the two boxes are not equal.
    static func bboxContains(outer: Manifest.BBox, inner: Manifest.BBox) -> Bool {
        guard outer != inner else { return false }
        let eps = 1e-9
        return outer.minLon <= inner.minLon + eps && inner.maxLon <= outer.maxLon + eps
            && outer.minLat <= inner.minLat + eps && inner.maxLat <= outer.maxLat + eps
    }
}
