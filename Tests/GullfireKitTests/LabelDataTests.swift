import Foundation
import Testing
@testable import GullfireKit

/// Street display names, the label builder on a small fixture, and the real Chicago package (when built).
@Suite("Label data")
struct LabelDataTests {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let chicago = root.appendingPathComponent("Cities/Chicago", isDirectory: true)
    static var chicagoBuilt: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: chicago.appendingPathComponent("map.bin").path)
            && fm.fileExists(atPath: chicago.appendingPathComponent("labels.json").path)
    }

    // MARK: display names

    @Test(arguments: [
        ("Street", "ST"), ("Avenue", "AVE"), ("Drive", "DR"), ("Boulevard", "BLVD"), ("Road", "RD"),
        ("Expressway", "EXPY"), ("Parkway", "PKWY"), ("Place", "PL"), ("Court", "CT"), ("Lane", "LN"),
        ("Highway", "HWY"), ("Terrace", "TER"),
    ])
    func suffixWordsAbbreviate(word: String, abbreviation: String) {
        #expect(StreetNames.display("Oak \(word)") == "OAK \(abbreviation)")
    }

    @Test(arguments: [
        ("West Wacker Drive", "W WACKER DR"),
        ("East 99th Street", "E 99TH ST"),
        ("North Avenue", "NORTH AVE"),
        ("Abbott Road West", "ABBOTT RD WEST"),
        ("South Delano Court East", "S DELANO CT EAST"),
        ("19th Street South", "19TH ST SOUTH"),
        ("Shortcut to Glenbrook North", "SHORTCUT TO GLENBROOK NORTH"),
        ("Broadway", "BROADWAY"),
        ("Northwest Highway", "NORTHWEST HWY"),
        ("Eastern Parkway", "EASTERN PKWY"),
        ("Route 66", "ROUTE 66"),
        ("Park Place", "PARK PL"),
        ("Place", "PL"),
        ("west", "WEST"),
        ("North Shore Channel Trail", "N SHORE CHANNEL TRAIL"),
        ("Trumpet Avenue", "TRUMPET AVE"),
        ("", ""),
    ])
    func directionAndEdgeCases(full: String, display: String) {
        #expect(StreetNames.display(full) == display)
    }

    // MARK: fixture build

    /// Metres east and north to longitude and latitude, for an origin at 0, 0 (LocalFrame gives back the metres).
    static func ll(_ e: Double, _ n: Double) -> [Double] { [e / 111_320, n / 110_574] }

    static func line(_ cls: String, _ name: String?, _ points: [(Double, Double)], subtype: String = "road") -> String {
        var properties: [String: Any] = ["subtype": subtype, "class": cls]
        if let name { properties["names"] = ["primary": name] }
        let data = try! JSONSerialization.data(withJSONObject: [
            "type": "Feature",
            "properties": properties,
            "geometry": ["type": "LineString", "coordinates": points.map { ll($0.0, $0.1) }],
        ] as [String: Any], options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    static func polygon(_ subtype: String, _ name: String, _ rings: [[(Double, Double)]], multi: Bool = false) -> String {
        let coords: [[[[Double]]]] = [rings.map { ring in ring.map { ll($0.0, $0.1) } }]
        let geometry: [String: Any] = multi
            ? ["type": "MultiPolygon", "coordinates": coords]
            : ["type": "Polygon", "coordinates": coords[0]]
        let data = try! JSONSerialization.data(withJSONObject: [
            "type": "Feature",
            "properties": ["subtype": subtype, "names": ["primary": name]],
            "geometry": geometry,
        ] as [String: Any], options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    static func square(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> [(Double, Double)] {
        [(x0, y0), (x1, y0), (x1, y1), (x0, y1), (x0, y0)]
    }

    /// A package folder with a manifest (origin and extent only, which is all the builder reads), a raw roads file,
    /// a landmarks file and a division file, written by hand.
    static func fixture(segments: [String], areas: [String]?) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let raw = folder.appendingPathComponent("raw", isDirectory: true)
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        let manifest = """
        {"origin": {"lon": 0, "lat": 0},
         "extentM": {"minEast": -2500, "maxEast": 2500, "minNorth": -3500, "maxNorth": 3500}}
        """
        try manifest.write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try (segments.joined(separator: "\n") + "\n").write(
            to: raw.appendingPathComponent("segment.geojsonl"), atomically: true, encoding: .utf8)
        if let areas {
            try (areas.joined(separator: "\n") + "\n").write(
                to: raw.appendingPathComponent("division_area.geojsonl"), atomically: true, encoding: .utf8)
        }
        let landmarks = """
        {"formatVersion": 1, "minHeightM": 150, "landmarks": [
          {"name": "Tall Tower", "east": 1234.56, "north": -789.4, "heightM": 210.3},
          {"name": "Trump Tower", "east": 1, "north": 2, "heightM": 300}]}
        """
        try landmarks.write(to: folder.appendingPathComponent("landmarks.json"), atomically: true, encoding: .utf8)
        return folder
    }

    /// The segments of the fixture, one per line. Expected results are worked out in the tests below.
    static let roadLines: [String] = [
        // Two runs in two cells: the middle of each is at e 975 and e 1125 (1 km cells 0 and 1).
        line("primary", "West Lake Street", [(900, 500), (1050, 500), (1200, 500)]),
        // Same name, same cell, a longer run (400 m, middle at e 500) and tier 2: the cell keeps the longer run and the
        // higher tier (1).
        line("tertiary", "West Lake Street", [(300, 200), (500, 200), (700, 200)]),
        // Not a tier 0-2 class: no map segment, no street.
        line("service", "Alley Court", [(100, 100), (200, 100)]),
        // Excluded by the list: the map keeps the road, the street record is dropped.
        line("secondary", "Trump Plaza Road", [(2000, 100), (2300, 100)]),
        // "Trumpet" contains "Trump" but is not the word: kept.
        line("residential", "Trumpet Avenue", [(2000, -1500), (2300, -1500)]),
        // A bent unnamed road: kept at 2 m, dropped at 8 m and 32 m.
        line("unclassified", nil, [(0, 3000), (100, 3005), (200, 3000)]),
        // Motorway, in two cells, with a longer run of its own.
        line("motorway", "Harbor Expressway", [(0, -3000), (1000, -3000), (2000, -3000)]),
        // Not a road at all.
        line("primary", "Water Street", [(0, 0), (10, 0)], subtype: "water"),
    ]

    static let areaLines: [String] = [
        polygon("neighborhood", "River Bend", [square(0, 0, 100, 100)]),
        polygon("macrohood", "River Bend", [square(0, 0, 1000, 1000)]),
        polygon("neighborhood", "Beat 12", [square(1000, 1000, 1200, 1200)]),
        polygon("neighborhood", "Beat Plaza", [square(1000, -1200, 1200, -1000)]),
        polygon("county", "Cook Fixture", [square(-100, -100, 100, 100)]),
        polygon("neighborhood", "Far Field", [square(3000, 3000, 3200, 3200)]),
        // A square with a hole, centred on the same point as the outer square.
        polygon("neighborhood", "Mill Yard", [square(-2000, -2000, -1000, -1000), square(-1900, -1900, -1100, -1100)],
                multi: false),
    ]

    @Test func buildsExactRecordsFromTheFixture() throws {
        let folder = try Self.fixture(segments: Self.roadLines, areas: Self.areaLines)
        defer { try? FileManager.default.removeItem(at: folder) }
        let report = try LabelBuilder.build(cityDirectory: folder, excludedNames: ["Trump"], progress: { _ in })

        let labels = try Labels.read(from: folder.appendingPathComponent(Labels.fileName))
        #expect(labels.format == 2)
        #expect(labels.streets == [
            Labels.Street(name: "HARBOR EXPY", full: "Harbor Expressway", tier: 0, e: 500, n: -3000),
            Labels.Street(name: "HARBOR EXPY", full: "Harbor Expressway", tier: 0, e: 1500, n: -3000),
            Labels.Street(name: "TRUMPET AVE", full: "Trumpet Avenue", tier: 2, e: 2150, n: -1500),
            Labels.Street(name: "W LAKE ST", full: "West Lake Street", tier: 1, e: 500, n: 200),
            Labels.Street(name: "W LAKE ST", full: "West Lake Street", tier: 1, e: 1125, n: 500),
        ])
        #expect(labels.landmarks == [
            Labels.Landmark(name: "Tall Tower", e: 1235, n: -789, heightM: 210.3),
        ])
        #expect(labels.areas == [
            Labels.Area(name: "Beat Plaza", kind: "neighborhood", e: 1100, n: -1100),
            Labels.Area(name: "Mill Yard", kind: "neighborhood", e: -1500, n: -1500),
            Labels.Area(name: "River Bend", kind: "macrohood", e: 500, n: 500),
        ])

        // Straight parts are one segment at every level. The bent unclassified road is two segments at 2 m and one
        // at 8 m and 32 m. Tier 0: the motorway. Tier 1: two primary/secondary roads. Tier 2: tertiary, residential
        // and the bent road.
        #expect(report.segments == [[1, 2, 4], [1, 2, 3], [1, 2, 3]])
        #expect(report.streetRecords == 5)
        #expect(report.streetRecordsByTier == [2, 2, 1])
        #expect(report.excludedStreetNames == 1)
        #expect(report.landmarkRecords == 1)
        #expect(report.areaRecords == 3)

        let map = try MapRoads.read(from: folder.appendingPathComponent(MapRoads.fileName))
        #expect(map.levels.map(\.segmentCount) == [7, 6, 6])
        #expect(map.levels[0].tierCount == [1, 2, 4])
        #expect(map.levels[2].tierCount == [1, 2, 3])
        #expect(map.segments(level: 0, tier: 0).count == 1)
        #expect(map.segments(level: 2, tier: 2).count == 3)
    }

    @Test func noTemporaryFilesRemainAfterASuccessfulBuild() throws {
        let folder = try Self.fixture(segments: Self.roadLines, areas: nil)
        defer { try? FileManager.default.removeItem(at: folder) }
        try LabelBuilder.build(cityDirectory: folder, excludedNames: ["Trump"], progress: { _ in })
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names.contains(MapRoads.fileName))
        #expect(names.contains(Labels.fileName))
        #expect(!names.contains { $0.hasSuffix(LabelBuilder.partialSuffix) })
    }

    @Test func aStaleTemporaryFileFromAnEarlierRunIsRemoved() throws {
        let folder = try Self.fixture(segments: Self.roadLines, areas: nil)
        defer { try? FileManager.default.removeItem(at: folder) }
        let stale1 = folder.appendingPathComponent(MapRoads.fileName + LabelBuilder.partialSuffix)
        let stale2 = folder.appendingPathComponent(Labels.fileName + LabelBuilder.partialSuffix)
        try Data("stale".utf8).write(to: stale1)
        try Data("stale".utf8).write(to: stale2)
        try LabelBuilder.build(cityDirectory: folder, excludedNames: [], progress: { _ in })
        #expect(!FileManager.default.fileExists(atPath: stale1.path))
        #expect(!FileManager.default.fileExists(atPath: stale2.path))
        #expect(try MapRoads.read(from: folder.appendingPathComponent(MapRoads.fileName)).levels.count == 3)
    }

    @Test func aFailedBuildLeavesNoPartialFiles() throws {
        let broken = Self.roadLines + ["this line is not json"]
        let folder = try Self.fixture(segments: broken, areas: nil)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(throws: (any Error).self) {
            try LabelBuilder.build(cityDirectory: folder, excludedNames: [], progress: { _ in })
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(!names.contains(MapRoads.fileName))
        #expect(!names.contains(Labels.fileName))
        #expect(!names.contains { $0.hasSuffix(LabelBuilder.partialSuffix) })
    }

    @Test func areaCentroidTakesHolesOut() {
        // A 4 by 4 square with a 2 by 2 hole in its middle has the same centre as the square.
        func p(_ x: Double, _ y: Double) -> SIMD2<Double> { SIMD2<Double>(x, y) }
        let shape = LabelBuilder.areaAndCentroid([[
            [p(0, 0), p(4, 0), p(4, 4), p(0, 4), p(0, 0)],
            [p(1, 1), p(3, 1), p(3, 3), p(1, 3), p(1, 1)],
        ]])
        #expect(shape != nil)
        #expect(abs((shape?.area ?? 0) - 12) < 1e-9)
        #expect(abs((shape?.centre.x ?? 0) - 2) < 1e-9)
        #expect(abs((shape?.centre.y ?? 0) - 2) < 1e-9)
    }

    @Test func beatNamesAreRecognised() {
        #expect(LabelBuilder.isBeatName("Beat 12"))
        #expect(LabelBuilder.isBeatName("Beat 2511"))
        #expect(!LabelBuilder.isBeatName("Beat Plaza"))
        #expect(!LabelBuilder.isBeatName("Beat 12 Annex"))
        #expect(!LabelBuilder.isBeatName("Beat "))
    }

    // MARK: the real Chicago package (enabled only when built, as PackageTests is)

    @Test(.enabled(if: LabelDataTests.chicagoBuilt))
    func chicagoMapMatchesTheSpikeCounts() throws {
        let map = try MapRoads.read(from: Self.chicago.appendingPathComponent(MapRoads.fileName))
        // Per level (2, 8, 32 m) and tier (0, 1, 2), from the build of Overture 2026-11-18.0, the pinned release (D-0018).
        // The 1.4 figures, from 2026-10-21.0, were [[1126, 2214, 3402], [600, 1894, 2870], [391, 1850, 2724]].
        let expected: [[Int]] = [[1132, 2214, 3401], [604, 1891, 2869], [395, 1848, 2723]]
        for level in 0..<3 {
            for tier in 0..<3 {
                let want = Double(expected[level][tier])
                let got = Double(map.levels[level].tierCount[tier])
                #expect(abs(got - want) <= want * 0.01, "level \(level) tier \(tier): \(got) vs \(want)")
            }
        }
    }

    @Test(.enabled(if: LabelDataTests.chicagoBuilt))
    func chicagoStreetsAndNamesMatchTheSpike() throws {
        let labels = try Labels.read(from: Self.chicago.appendingPathComponent(Labels.fileName))
        // The spike wrote 1,008 name records for this package.
        #expect(abs(Double(labels.streets.count) - 1008) <= 1008 * 0.02)
        for street in labels.streets {
            #expect(!RecipeList.isExcluded(street.full, words: ["Trump"]))
            #expect(!RecipeList.isExcluded(street.name, words: ["Trump"]))
        }
        for landmark in labels.landmarks {
            #expect(!RecipeList.isExcluded(landmark.name, words: ["Trump"]))
        }
        #expect(labels.streets.allSatisfy { (0...2).contains($0.tier) })
    }

    @Test(.enabled(if: LabelDataTests.chicagoBuilt))
    func anOldPackageWithoutTheFilesStillOpens() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["manifest.json", "solids.bin", "lines.bin", "obstacles.bin", "landmarks.json"] {
            try FileManager.default.copyItem(at: Self.chicago.appendingPathComponent(name),
                                             to: folder.appendingPathComponent(name))
        }
        let package = try CityPackage.open(directory: folder)
        #expect(try package.mapRoads() == nil)
        #expect(try package.labels() == nil)
        #expect(package.manifest.segmentCount > 0)
    }
}
