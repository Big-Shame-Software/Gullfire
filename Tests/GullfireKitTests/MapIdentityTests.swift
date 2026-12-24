import Foundation
import Testing
@testable import GullfireKit

/// C5 (D-0080): converted maps on the app side. Same-named maps are both listed and kept apart; one package reached twice is
/// listed once; maps at the placeholder origin 0,0 are never related by position; plans and label switches are kept under the
/// package's folder name, and what was kept under the manifest name before is still found, read only, and never rewritten.
/// Every test builds scratch packages: Chicago's manifest with its name, origin and box changed, and empty binary files.
@Suite("map identity (C5)")
struct MapIdentityTests {
    static let template = CityCatalogTests.citiesFolder.appendingPathComponent("Chicago/manifest.json")
    static var available: Bool { FileManager.default.fileExists(atPath: template.path) }

    /// A scratch folder, removed by the caller.
    static func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("c5-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Writes a package folder `folder` in `root` with manifest `name`, origin and box.
    @discardableResult
    static func package(_ folder: String, in root: URL, name: String, origin: (lat: Double, lon: Double) = (41.885, -87.635),
                        box: (Double, Double, Double, Double) = (-87.7, 41.85, -87.6, 41.92)) throws -> URL {
        let dir = root.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: template)) as? [String: Any])
        json["name"] = name
        json["origin"] = ["lat": origin.lat, "lon": origin.lon]
        json["bbox"] = ["minLon": box.0, "minLat": box.1, "maxLon": box.2, "maxLat": box.3]
        try JSONSerialization.data(withJSONObject: json).write(to: dir.appendingPathComponent("manifest.json"))
        for bin in ["solids.bin", "lines.bin", "obstacles.bin"] {
            try Data().write(to: dir.appendingPathComponent(bin))
        }
        return dir
    }

    static func plan(_ name: String) -> FlightPlan { FlightPlan(points: [SIMD2(0, 0), SIMD2(800, 0), SIMD2(400, 700)], loop: true) }

    @Test("two packages with the same manifest name are both listed, each with its own folder and key", .enabled(if: available))
    func sameNameBothListed() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.package("Metropolis A", in: root, name: "Metropolis")
        try Self.package("Metropolis B", in: root, name: "Metropolis")
        let entries = CityCatalog.scan(roots: [root])
        #expect(entries.count == 2)
        #expect(Set(entries.map(\.name)) == ["Metropolis"])
        #expect(entries.map(\.key) == ["Metropolis A", "Metropolis B"])
        #expect(Set(entries.map(\.id)).count == 2)
        // Each opens its own: the entry's folder is the package's.
        for entry in entries { #expect(CityCatalog.describe(entry.directory)?.key == entry.key) }
    }

    @Test("one package reached twice (a root that is a link, a folder that is a link) is listed once", .enabled(if: available))
    func linksListedOnce() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let real = root.appendingPathComponent("real", isDirectory: true)
        try Self.package("Chicago", in: real, name: "Chicago")
        let linkedRoot = root.appendingPathComponent("linked-root")
        try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: real)
        let other = root.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: other.appendingPathComponent("Chicago again"),
                                                   withDestinationURL: real.appendingPathComponent("Chicago"))
        let entries = CityCatalog.scan(roots: [real, linkedRoot, other])
        #expect(entries.count == 1)
        #expect(entries.first?.key == "Chicago")
    }

    @Test("a folder name already used in an earlier root gets a stable suffix; the earlier one keeps the plain name", .enabled(if: available))
    func folderClashAcrossRoots() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first", isDirectory: true), second = root.appendingPathComponent("second", isDirectory: true)
        try Self.package("Chicago", in: first, name: "Chicago")
        try Self.package("Chicago", in: second, name: "Chicago")
        let entries = CityCatalog.scan(roots: [first, second])
        #expect(entries.count == 2)
        #expect(entries[0].key == "Chicago")
        #expect(entries[1].key.hasPrefix("Chicago#") && entries[1].key.count == "Chicago#".count + 6)
        #expect(CityCatalog.scan(roots: [first, second])[1].key == entries[1].key)   // the same on every launch
        // Two Chicagos: neither falls back to the shared name.
        #expect(entries.allSatisfy { $0.legacyKey == nil })
    }

    @Test("maps at the placeholder origin 0,0 are never related by position; real maps still are", .enabled(if: available))
    func placeholderOrigin() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        // Two game maps at 0,0, one box inside the other.
        try Self.package("Game Big", in: root, name: "Game Big", origin: (0, 0), box: (-0.02, -0.02, 0.02, 0.02))
        try Self.package("Game Small", in: root, name: "Game Small", origin: (0, 0), box: (-0.01, -0.01, 0.01, 0.01))
        // Two real maps, one inside the other.
        try Self.package("Wide", in: root, name: "Wide", box: (-87.8, 41.8, -87.5, 42.0))
        try Self.package("Narrow", in: root, name: "Narrow", box: (-87.7, 41.85, -87.6, 41.92))
        let entries = CityCatalog.scan(roots: [root])
        let byKey = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0) })
        #expect(byKey["Game Big"]?.contains == [] && byKey["Game Small"]?.containedIn == [])
        #expect(byKey["Game Small"]?.hasPlaceholderOrigin == true)
        #expect(byKey["Narrow"]?.containedIn == ["Wide"] && byKey["Wide"]?.contains == ["Narrow"])
        let small = try #require(byKey["Game Small"])
        #expect(StartScreen.sizeLine(small, catalog: entries) { $0.key }.hasPrefix("about "))
        #expect(!StartScreen.sizeLine(small, catalog: entries) { $0.key }.contains("piece of"))
    }

    @Test("today's maps (folder name = manifest name) keep their plans and switches where they are, with no fallback",
          .enabled(if: available))
    func todaysMapsUnchanged() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.package("Chicago", in: root.appendingPathComponent("maps"), name: "Chicago")
        let entry = try #require(CityCatalog.scan(roots: [root.appendingPathComponent("maps")]).first)
        #expect(entry.key == "Chicago" && entry.legacyKey == nil)
        let plans = root.appendingPathComponent("Plans", isDirectory: true)
        try PlanStore(root: plans, mapID: "Chicago").save(name: "Loop run", plan: Self.plan("Loop run"), altitudes: [])
        #expect(PlanStore(root: plans, mapID: entry.key, legacyMapID: entry.legacyKey).list().map(\.name) == ["Loop run"])
    }

    // MARK: The PM's three cases (C5 answers)

    /// A converted map whose folder was renamed: its plans and switches were kept under the manifest name before C5.
    private func renamedMap(_ root: URL, defaults: UserDefaults) throws -> (entry: CityEntry, plans: URL, oldPlan: URL) {
        let maps = root.appendingPathComponent("maps", isDirectory: true)
        try Self.package("Metropolis A", in: maps, name: "Metropolis", origin: (0, 0))
        let plans = root.appendingPathComponent("Plans", isDirectory: true)
        try PlanStore(root: plans, mapID: "Metropolis").save(name: "Harbour", plan: Self.plan("Harbour"), altitudes: [120, 130, 140])
        LabelSwitches(streets: true, neighbourhoods: true).save(mapName: "Metropolis", to: defaults)
        let entry = try #require(CityCatalog.scan(roots: [maps]).first)
        return (entry, plans, plans.appendingPathComponent("Metropolis/Harbour.json"))
    }

    @Test("a renamed folder still finds its old plans and switches", .enabled(if: available))
    func renamedFolderFindsOld() throws {
        let root = try Self.scratch()
        let suite = "gullfire-test-c5-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let (entry, plans, _) = try renamedMap(root, defaults: defaults)
        #expect(entry.key == "Metropolis A" && entry.legacyKey == "Metropolis")
        let store = PlanStore(root: plans, mapID: entry.key, legacyMapID: entry.legacyKey)
        #expect(store.list().map(\.name) == ["Harbour"])
        #expect(LabelSwitches.load(mapName: entry.key, legacyName: entry.legacyKey, from: defaults)
                == LabelSwitches(streets: true, neighbourhoods: true))
    }

    @Test("a second map with the same manifest name blocks that fallback", .enabled(if: available))
    func secondSameNameBlocksFallback() throws {
        let root = try Self.scratch()
        let suite = "gullfire-test-c5-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let (_, plans, _) = try renamedMap(root, defaults: defaults)
        try Self.package("Metropolis B", in: root.appendingPathComponent("maps"), name: "Metropolis", origin: (0, 0))
        let entries = CityCatalog.scan(roots: [root.appendingPathComponent("maps")])
        #expect(entries.count == 2)
        for entry in entries {
            #expect(entry.legacyKey == nil, "\(entry.key) falls back to a shared name")
            #expect(PlanStore(root: plans, mapID: entry.key, legacyMapID: entry.legacyKey).list().isEmpty)
            #expect(LabelSwitches.load(mapName: entry.key, legacyName: entry.legacyKey, from: defaults) == .firstLaunch)
        }
    }

    @Test("a save after the fallback lands in the folder key, and the old files stay untouched", .enabled(if: available))
    func saveLandsInFolderKey() throws {
        let root = try Self.scratch()
        let suite = "gullfire-test-c5-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let (entry, plans, oldPlan) = try renamedMap(root, defaults: defaults)
        let oldBytes = try Data(contentsOf: oldPlan)
        let oldDate = try FileManager.default.attributesOfItem(atPath: oldPlan.path)[.modificationDate] as? Date
        let store = PlanStore(root: plans, mapID: entry.key, legacyMapID: entry.legacyKey)
        // Replacing the old plan by name writes a new file in the map's own folder; a new name goes there too.
        #expect(store.exists(name: "Harbour"))
        try store.save(name: "Harbour", plan: FlightPlan(points: [SIMD2(10, 10)], loop: false), altitudes: [99], replacing: true)
        try store.save(name: "Second", plan: Self.plan("Second"), altitudes: [])
        let own = plans.appendingPathComponent("Metropolis A", isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: own.appendingPathComponent("Harbour.json").path))
        #expect(FileManager.default.fileExists(atPath: own.appendingPathComponent("Second.json").path))
        #expect(try Data(contentsOf: oldPlan) == oldBytes)
        #expect((try FileManager.default.attributesOfItem(atPath: oldPlan.path)[.modificationDate] as? Date) == oldDate)
        #expect(try FileManager.default.contentsOfDirectory(atPath: oldPlan.deletingLastPathComponent().path) == ["Harbour.json"])
        // The list shows each name once: the map's own Harbour wins over the old one.
        let listed = store.list()
        #expect(listed.map(\.name) == ["Harbour", "Second"])
        #expect(listed.first?.points.count == 1)
        // Switches: a save goes under the folder key; the old key keeps what it had.
        let flipped = LabelSwitches(landmarks: true)
        flipped.save(mapName: entry.key, to: defaults)
        #expect(LabelSwitches.load(mapName: entry.key, legacyName: entry.legacyKey, from: defaults) == flipped)
        #expect(LabelSwitches.load(mapName: "Metropolis", from: defaults) == LabelSwitches(streets: true, neighbourhoods: true))
    }

    @Test("the size line names the folder when it differs from the manifest name", .enabled(if: available))
    func sizeLineNamesTheFolder() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.package("Metropolis A", in: root, name: "Metropolis", origin: (0, 0))
        try Self.package("Chicago", in: root, name: "Chicago")
        let entries = CityCatalog.scan(roots: [root])
        let line = { (key: String) in StartScreen.sizeLine(entries.first { $0.key == key }!, catalog: entries) { $0.key } }
        #expect(line("Metropolis A").hasSuffix(" · folder Metropolis A"))
        #expect(!line("Chicago").contains("folder"))
    }

    // MARK: From the independent review of C5

    @Test("a save never writes over an own plan the question didn't name; an old plan sharing only a file name is no clash",
          .enabled(if: available))
    func clashAsksTheOwnFolderFirst() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let plans = root.appendingPathComponent("Plans", isDirectory: true)
        // The old folder's "Plan 1.json" holds a plan named Alpha; the own folder's "Plan 1.json" holds Harbour.
        try PlanStore(root: plans, mapID: "Metropolis").save(name: "Plan 1", plan: Self.plan("x"), altitudes: [])
        let oldFile = plans.appendingPathComponent("Metropolis/Plan 1.json")
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: oldFile)) as? [String: Any])
        json["name"] = "Alpha"
        try JSONSerialization.data(withJSONObject: json).write(to: oldFile)
        try PlanStore(root: plans, mapID: "Metropolis A").save(name: "Plan 1", plan: Self.plan("y"), altitudes: [])
        let ownFile = plans.appendingPathComponent("Metropolis A/Plan 1.json")
        json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: ownFile)) as? [String: Any])
        json["name"] = "Harbour"
        try JSONSerialization.data(withJSONObject: json).write(to: ownFile)
        let store = PlanStore(root: plans, mapID: "Metropolis A", legacyMapID: "Metropolis")
        // Saving "Plan 1" would write the own Plan 1.json: the question names Harbour, the plan in it, not Alpha.
        #expect(store.clash(name: "Plan 1")?.name == "Harbour")
        #expect(throws: PlanStore.StoreError.exists) { try store.save(name: "Plan 1", plan: Self.plan("z"), altitudes: []) }
        // An old plan named "Alpha" is a clash by name; saving over it writes a new own file and leaves the old one.
        #expect(store.clash(name: "Alpha")?.url.resolvingSymlinksInPath().path == oldFile.resolvingSymlinksInPath().path)
        let oldBytes = try Data(contentsOf: oldFile)
        try store.save(name: "Alpha", plan: Self.plan("w"), altitudes: [], replacing: true)
        #expect(try Data(contentsOf: oldFile) == oldBytes)
        #expect(FileManager.default.fileExists(atPath: plans.appendingPathComponent("Metropolis A/Alpha.json").path))
        // An invalid file in the old folder is left out of the list and is no clash.
        try Data("not a plan".utf8).write(to: plans.appendingPathComponent("Metropolis/broken.json"))
        #expect(!store.list().contains { $0.url.lastPathComponent == "broken.json" })
        #expect(store.clash(name: "broken") == nil)
    }

    @Test("the old key is never another package's own key", .enabled(if: available))
    func legacyKeyNeverAnotherKey() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.package("Metropolis A", in: root, name: "Metropolis", origin: (0, 0))
        try Self.package("Metropolis", in: root, name: "Other", origin: (0, 0))
        let entries = CityCatalog.scan(roots: [root])
        #expect(entries.first { $0.key == "Metropolis A" }?.legacyKey == nil)
        #expect(entries.first { $0.key == "Metropolis" }?.legacyKey == "Other")
    }

    @Test("a package opened from outside the list is keyed by the list's rules", .enabled(if: available))
    func identifyOutsideTheList() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let listed = root.appendingPathComponent("listed", isDirectory: true), outside = root.appendingPathComponent("outside", isDirectory: true)
        try Self.package("Metropolis A", in: listed, name: "Metropolis", origin: (0, 0))
        try Self.package("Chicago", in: listed, name: "Chicago")
        let catalog = CityCatalog.scan(roots: [listed])
        // The same package: its listed entry.
        let same = try #require(CityCatalog.describe(listed.appendingPathComponent("Metropolis A")))
        #expect(CityCatalog.identify(same, among: catalog).key == "Metropolis A")
        // Another package with the same manifest name: no fallback to the shared name.
        let b = try #require(CityCatalog.describe(try Self.package("Metropolis B", in: outside, name: "Metropolis", origin: (0, 0))))
        #expect(b.legacyKey == "Metropolis")
        #expect(CityCatalog.identify(b, among: catalog).legacyKey == nil)
        // A folder name the list already has: suffixed, as a later root's would be.
        let chicago2 = try #require(CityCatalog.describe(try Self.package("Chicago", in: outside, name: "Chicago")))
        #expect(CityCatalog.identify(chicago2, among: catalog).key.hasPrefix("Chicago#"))
    }

    @Test("a package first reached through a link keeps its real folder's name as its key", .enabled(if: available))
    func keyFromTheRealFolder() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let real = root.appendingPathComponent("real", isDirectory: true)
        try Self.package("Chicago", in: real, name: "Chicago")
        let links = root.appendingPathComponent("links", isDirectory: true)
        try FileManager.default.createDirectory(at: links, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: links.appendingPathComponent("Chicago again"),
                                                   withDestinationURL: real.appendingPathComponent("Chicago"))
        let entries = CityCatalog.scan(roots: [links, real])
        #expect(entries.count == 1)
        #expect(entries.first?.key == "Chicago")
    }

    // MARK: Display names (TM5d)

    @Test("a display name that differs from the folder keeps the map's saved data, and new saves use the folder key",
          .enabled(if: available))
    func displayNameKeepsSavedData() throws {
        // The helper writes a city (formatVersion 1) package. The keying code is shared with terrain maps, so this
        // covers a Country map whose manifest name is its display name, "Grand Canyon", in folder "GrandCanyon".
        let root = try Self.scratch()
        let suite = "gullfire-test-tm5d-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let maps = root.appendingPathComponent("maps", isDirectory: true)
        try Self.package("GrandCanyon", in: maps, name: "Grand Canyon")
        // Saved under the folder name, as the app saves them, before the scan.
        let plans = root.appendingPathComponent("Plans", isDirectory: true)
        try PlanStore(root: plans, mapID: "GrandCanyon").save(name: "Rim run", plan: Self.plan("Rim run"), altitudes: [])
        LabelSwitches(landmarks: true).save(mapName: "GrandCanyon", to: defaults)
        let spot = StartSpot(east: 120, north: -40, headingDeg: 90)
        spot.save(mapName: "GrandCanyon", to: defaults)

        let entry = try #require(CityCatalog.scan(roots: [maps]).first)
        #expect(entry.key == "GrandCanyon" && entry.name == "Grand Canyon" && entry.legacyKey == "Grand Canyon")
        // Found through the entry's key, as the app passes it.
        #expect(PlanStore(root: plans, mapID: entry.key, legacyMapID: entry.legacyKey).list().map(\.name) == ["Rim run"])
        #expect(LabelSwitches.load(mapName: entry.key, legacyName: entry.legacyKey, from: defaults) == LabelSwitches(landmarks: true))
        #expect(StartSpot.load(mapName: entry.key, from: defaults) == spot)

        // Saving through the entry's key writes under "GrandCanyon", not under "Grand Canyon".
        try PlanStore(root: plans, mapID: entry.key, legacyMapID: entry.legacyKey)
            .save(name: "Second", plan: Self.plan("Second"), altitudes: [])
        #expect(FileManager.default.fileExists(atPath: plans.appendingPathComponent("GrandCanyon/Second.json").path))
        #expect(!FileManager.default.fileExists(atPath: plans.appendingPathComponent("Grand Canyon").path))
        let moved = LabelSwitches(streets: true)
        moved.save(mapName: entry.key, to: defaults)
        #expect(LabelSwitches.load(mapName: entry.key, from: defaults) == moved)
        #expect(defaults.data(forKey: LabelSwitches.defaultsKey(mapName: "Grand Canyon")) == nil)
        let newSpot = StartSpot(east: -30, north: 60, headingDeg: 180)
        newSpot.save(mapName: entry.key, to: defaults)
        #expect(StartSpot.load(mapName: entry.key, from: defaults) == newSpot)
        #expect(defaults.data(forKey: StartSpot.defaultsKey(mapName: "Grand Canyon")) == nil)
    }
}
