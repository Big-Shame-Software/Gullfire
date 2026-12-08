import CoreGraphics
import Foundation
import Testing
import simd
@testable import GullfireKit

/// The big map's whole view with borders (1.5, C2): one name per place that fits, biggest first, at the place's centre,
/// none overlapping, all inside the map; and the real packages at the two capture sizes.
@Suite("town names on the big map's whole view")
struct PlaceNamesWholeTests {
    static let metrics = TextMetrics(advance: 8, lineHeight: 16, ascent: 12)

    static func box(_ name: String, _ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> PlaceShape {
        PlaceShape(name: name, rings: [[SIMD2(x0, y0), SIMD2(x1, y0), SIMD2(x1, y1), SIMD2(x0, y1)]])
    }

    @Test("a convex place is anchored at its centre; a U-shaped one, whose centre is outside it, inside it")
    func anchors() throws {
        let square = try #require(PlaceNames.wholeAnchor(of: Self.box("A", 0, 0, 1000, 1000)))
        #expect(simd_distance(square.point, SIMD2(500, 500)) < 1e-6)
        #expect(abs(square.area - 1_000_000) < 1e-6)
        // A U: the bowl is open to the north, so the area centre falls in the gap.
        let u = PlaceShape(name: "U", rings: [[SIMD2(0, 0), SIMD2(3000, 0), SIMD2(3000, 3000), SIMD2(2000, 3000),
                                               SIMD2(2000, 1000), SIMD2(1000, 1000), SIMD2(1000, 3000), SIMD2(0, 3000)]])
        let a = try #require(PlaceNames.wholeAnchor(of: u))
        #expect(PlaceIndex.evenOdd(a.point, rings: u.rings), "anchor \(a.point) is outside the place")
        #expect(PlaceNames.wholeAnchor(of: PlaceShape(name: "none", rings: [])) == nil)
    }

    @Test("the bigger place wins a clash; a place smaller on the map than its name is left out")
    func biggestFirstAndThinned() {
        let window = MapBox(minEast: 0, maxEast: 10_000, minNorth: 0, maxNorth: 10_000)
        let rect = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let projection = CornerMapProjection(box: window, in: rect)
        // Two places whose centres are 100 m (10 px) apart: their names clash. The big one is listed second.
        let small = Self.box("SMALLTOWN", 4600, 4000, 5200, 6000)
        let big = Self.box("BIG", 2000, 2000, 8000, 8000)
        // 100 m square = 10 x 10 px, much less than its plate.
        let tiny = Self.box("TINY", 500, 500, 600, 600)
        let names = PlaceNames.wholeLayout(index: PlaceIndex(places: [small, big, tiny]), window: window, projection: projection,
                                           rect: rect, metrics: Self.metrics, padding: 4)
        #expect(names.map(\.text) == ["BIG"])
    }

    @Test("a name under a mark (the aircraft, a plan ring) is hidden; one beside it is not")
    func hiddenByMarks() {
        let name = PlacedName(text: "X", centre: CGPoint(x: 50, y: 50), textOrigin: CGPoint(x: 46, y: 42),
                              plate: CGRect(x: 42, y: 38, width: 16, height: 24))
        #expect(PlaceNames.hidden(name, by: [CGRect(x: 55, y: 55, width: 20, height: 20)]))
        #expect(!PlaceNames.hidden(name, by: [CGRect(x: 80, y: 80, width: 20, height: 20)]))
        #expect(!PlaceNames.hidden(name, by: []))
    }

    @Test("only the big and full whole view and the near view can draw names; the small whole map is as 1.4 had it (L1: which names follow the switches)")
    func whichViews() {
        for size in CornerMapSize.allCases {
            #expect(!CornerMapRenderer.showsNames(mode: .off, size: size))
            #expect(CornerMapRenderer.showsNames(mode: .near, size: size))
        }
        #expect(CornerMapRenderer.showsNames(mode: .whole, size: .big))
        #expect(CornerMapRenderer.showsNames(mode: .whole, size: .full))
        #expect(!CornerMapRenderer.showsNames(mode: .whole, size: .small))
    }

    // MARK: the real packages, at the capture sizes

    static let packages = ["Chicago", "ChicagoCity", "CookCounty"].map {
        LabelDataTests.root.appendingPathComponent("Cities/\($0)", isDirectory: true)
    }.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent(Labels.fileName).path) }

    @Test("on the real packages at 2560 x 1440 and 5760 x 3240 the names are inside the big map and none overlap",
          .enabled(if: !PlaceNamesWholeTests.packages.isEmpty), arguments: PlaceNamesWholeTests.packages)
    func realPackages(directory: URL) throws {
        let city = try CityPackage.open(directory: directory)
        let labels = try #require(try city.labels(), "no labels")
        let index = PlaceIndex(places: labels.places.map(PlaceShape.init))
        let e = city.manifest.extentM
        let window = MapBox(minEast: e.minEast, maxEast: e.maxEast, minNorth: e.minNorth, maxNorth: e.maxNorth)
        for drawable in [CGSize(width: 2560, height: 1440), CGSize(width: 5760, height: 3240)] {
            let scale = CornerMapLayout.scale(drawableHeight: Double(drawable.height))
            let rect = CornerMapLayout.rect(drawable: drawable, scale: scale, size: .big)
            let projection = CornerMapProjection(box: window, in: rect)
            let metrics = TextFont.metrics(pixelSize: CornerMapRenderer.nameSize(scale: scale))
            let names = PlaceNames.wholeLayout(index: index, window: window, projection: projection, rect: rect, metrics: metrics,
                                               padding: PlaceNames.platePt * scale)
            let label = "\(directory.lastPathComponent) at \(Int(drawable.width))"
            print("WHOLENAMES \(label): \(names.count) of \(index.places.count) places named")
            if !index.places.isEmpty { #expect(!names.isEmpty, "\(label): no names placed") }
            for (k, a) in names.enumerated() {
                #expect(rect.contains(a.plate), "\(label): \(a.text) leaves the map")
                for b in names[(k + 1)...] {
                    #expect(!a.plate.intersects(b.plate), "\(label): \(a.text) overlaps \(b.text)")
                }
            }
            #expect(Set(names.map(\.text)).count == names.count, "\(label): a name is placed twice")
        }
    }
}

/// C2 round 2: the home place's districts on the big whole view, after the towns.
@Suite("district names on the big map's whole view")
struct DistrictNamesTests {
    static let metrics = TextMetrics(advance: 8, lineHeight: 16, ascent: 12)
    static let window = MapBox(minEast: 0, maxEast: 10_000, minNorth: 0, maxNorth: 10_000)
    static let rect = CGRect(x: 0, y: 0, width: 1000, height: 1000)
    static var projection: CornerMapProjection { CornerMapProjection(box: window, in: rect) }
    /// The home place covers the middle of the map; a town sits beside it.
    static let home = PlaceNamesWholeTests.box("Metro", 2000, 2000, 8000, 8000)
    static let town = PlaceNamesWholeTests.box("Ville", 8200, 4000, 9900, 6000)

    static func layout(_ places: [PlaceShape], _ districts: [DistrictPoint]) -> [PlacedName] {
        PlaceNames.wholeLayout(index: PlaceIndex(places: places), window: window, projection: projection, rect: rect,
                               metrics: metrics, padding: 4, districts: districts, home: "Metro")
    }

    @Test("districts are placed after the towns, and the home place's name gives way to them")
    func homeNameGivesWay() {
        let names = Self.layout([Self.home, Self.town], [DistrictPoint(name: "North", point: SIMD2(5000, 7000)),
                                                         DistrictPoint(name: "South", point: SIMD2(5000, 3000))])
        #expect(Set(names.filter { !$0.isDistrict }.map(\.text)) == ["VILLE"])
        #expect(Set(names.filter(\.isDistrict).map(\.text)) == ["NORTH", "SOUTH"])
    }

    @Test("the home place's name stays when no district fits")
    func homeNameStaysWhenNoDistrictFits() {
        // The only district is off the map, so nothing is placed for it.
        let names = Self.layout([Self.home, Self.town], [DistrictPoint(name: "Gone", point: SIMD2(20_000, 5000))])
        #expect(Set(names.map(\.text)) == ["METRO", "VILLE"])
        #expect(names.allSatisfy { !$0.isDistrict })
        // And with no districts at all, the layout is round 1's.
        let plain = PlaceNames.wholeLayout(index: PlaceIndex(places: [Self.home, Self.town]), window: Self.window,
                                           projection: Self.projection, rect: Self.rect, metrics: Self.metrics, padding: 4)
        #expect(Self.layout([Self.home, Self.town], []) == plain)
    }

    @Test("a district never displaces a town: one on top of a town's name is left out, and the towns are as without districts")
    func neverDisplacesATown() {
        let towns = PlaceNames.wholeLayout(index: PlaceIndex(places: [Self.home, Self.town]), window: Self.window,
                                           projection: Self.projection, rect: Self.rect, metrics: Self.metrics, padding: 4)
            .filter { $0.text != "METRO" }
        let ville = towns.first { $0.text == "VILLE" }!
        let onVille = DistrictPoint(name: "Clash", point: SIMD2(9050, 5000))
        let names = Self.layout([Self.home, Self.town], [onVille, DistrictPoint(name: "Free", point: SIMD2(4000, 4000))])
        #expect(names.filter { !$0.isDistrict } == towns)
        #expect(names.first { $0.text == "VILLE" } == ville)
        #expect(!names.contains { $0.text == "CLASH" })
        #expect(names.contains { $0.text == "FREE" })
    }

    @Test("the district with the most room is placed first when two clash")
    func mostRoomFirst() {
        // A and B clash (100 m apart); C is far from both, so A and B have the least room, and B (nearest C) loses to A.
        let a = DistrictPoint(name: "AAAA", point: SIMD2(3000, 5000))
        let b = DistrictPoint(name: "BBBB", point: SIMD2(3100, 5000))
        let c = DistrictPoint(name: "CCCC", point: SIMD2(7000, 5000))
        let names = Self.layout([Self.home], [b, a, c]).map(\.text)
        #expect(names.contains("CCCC"))
        #expect(names.filter { $0 == "AAAA" || $0 == "BBBB" }.count == 1)
    }

    @Test("districts are the macrohoods inside the home place, not neighbourhoods and not those outside it")
    func whichAreasAreDistricts() {
        let place = Labels.Place(name: "Metro", rings: [[2000, 2000, 8000, 2000, 8000, 8000, 2000, 8000]])
        let labels = Labels(format: 2, streets: [], landmarks: [],
                            areas: [Labels.Area(name: "In", kind: "macrohood", e: 5000, n: 5000),
                                    Labels.Area(name: "Out", kind: "macrohood", e: 9000, n: 5000),
                                    Labels.Area(name: "Small", kind: "neighborhood", e: 5000, n: 4000)],
                            places: [place], home: "Metro")
        #expect(DistrictPoint.of(labels).map(\.name) == ["In"])
        var noHome = labels
        noHome.home = nil
        #expect(DistrictPoint.of(noHome).isEmpty)
    }

    // MARK: the real packages

    /// Chicago's 77 official community areas (City of Chicago).
    static let communityAreas: Set<String> = [
        "Rogers Park", "West Ridge", "Uptown", "Lincoln Square", "North Center", "Lake View", "Lincoln Park", "Near North Side",
        "Edison Park", "Norwood Park", "Jefferson Park", "Forest Glen", "North Park", "Albany Park", "Portage Park", "Irving Park",
        "Dunning", "Montclare", "Belmont Cragin", "Hermosa", "Avondale", "Logan Square", "Humboldt Park", "West Town", "Austin",
        "West Garfield Park", "East Garfield Park", "Near West Side", "North Lawndale", "South Lawndale", "Lower West Side", "Loop",
        "Near South Side", "Armour Square", "Douglas", "Oakland", "Fuller Park", "Grand Boulevard", "Kenwood", "Washington Park",
        "Hyde Park", "Woodlawn", "South Shore", "Chatham", "Avalon Park", "South Chicago", "Burnside", "Calumet Heights",
        "Roseland", "Pullman", "South Deering", "East Side", "West Pullman", "Riverdale", "Hegewisch", "Garfield Ridge",
        "Archer Heights", "Brighton Park", "McKinley Park", "Bridgeport", "New City", "West Elsdon", "Gage Park", "Clearing",
        "West Lawn", "Chicago Lawn", "West Englewood", "Englewood", "Greater Grand Crossing", "Ashburn", "Auburn Gresham",
        "Beverly", "Washington Heights", "Mount Greenwood", "Morgan Park", "O'Hare", "Edgewater",
    ]

    @Test("the list of community areas has 77 names")
    func seventySeven() { #expect(Self.communityAreas.count == 77) }

    @Test("on the real packages: towns and districts inside the big map, none overlapping, and the match with the 77",
          .enabled(if: !PlaceNamesWholeTests.packages.isEmpty), arguments: PlaceNamesWholeTests.packages)
    func realPackages(directory: URL) throws {
        let city = try CityPackage.open(directory: directory)
        let labels = try #require(try city.labels(), "no labels")
        let districts = DistrictPoint.of(labels)
        let names = Set(districts.map(\.name))
        let matched = names.intersection(Self.communityAreas)
        print("DISTRICTS \(directory.lastPathComponent): \(districts.count) districts, \(matched.count) of 77 community areas; " +
              "not in the 77: \(names.subtracting(Self.communityAreas).sorted()); of the 77 missing: " +
              "\(directory.lastPathComponent == "Chicago" ? "(small box)" : "\(Self.communityAreas.subtracting(names).sorted())")")
        let index = PlaceIndex(places: labels.places.map(PlaceShape.init))
        let e = city.manifest.extentM
        let window = MapBox(minEast: e.minEast, maxEast: e.maxEast, minNorth: e.minNorth, maxNorth: e.maxNorth)
        for drawable in [CGSize(width: 2560, height: 1440), CGSize(width: 5760, height: 3240)] {
            let scale = CornerMapLayout.scale(drawableHeight: Double(drawable.height))
            let rect = CornerMapLayout.rect(drawable: drawable, scale: scale, size: .big)
            let projection = CornerMapProjection(box: window, in: rect)
            let placed = PlaceNames.wholeLayout(
                index: index, window: window, projection: projection, rect: rect,
                metrics: TextFont.metrics(pixelSize: CornerMapRenderer.nameSize(scale: scale)), padding: PlaceNames.platePt * scale,
                districts: districts, home: labels.home,
                districtMetrics: TextFont.metrics(pixelSize: CornerMapRenderer.districtSize(scale: scale)))
            let townsOnly = PlaceNames.wholeLayout(
                index: index, window: window, projection: projection, rect: rect,
                metrics: TextFont.metrics(pixelSize: CornerMapRenderer.nameSize(scale: scale)), padding: PlaceNames.platePt * scale)
            let label = "\(directory.lastPathComponent) at \(Int(drawable.width))"
            let d = placed.filter(\.isDistrict)
            let home = labels.home?.uppercased()
            print("DISTRICTS \(label): \(placed.count - d.count) towns, \(d.count) districts, home name \(placed.contains { $0.text == home } ? "kept" : "dropped")")
            // The towns are round 1's, less the home place's name when a district is placed.
            #expect(placed.filter { !$0.isDistrict } == townsOnly.filter { d.isEmpty || $0.text != home }, "\(label): a town moved")
            for (k, a) in placed.enumerated() {
                #expect(rect.contains(a.plate), "\(label): \(a.text) leaves the map")
                for b in placed[(k + 1)...] { #expect(!a.plate.intersects(b.plate), "\(label): \(a.text) overlaps \(b.text)") }
            }
        }
    }
}
