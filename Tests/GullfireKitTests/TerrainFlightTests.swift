import Foundation
import Testing
import simd
@testable import GullfireKit

/// TM3: a Country (terrain) map listed, opened and flown. Everything runs on a small map built here in Swift (no Chicago, no
/// Python): 4 x 4 km, one broad peak of about 1,690 m at (1000, 0), so the map's ceiling is 3,200 m, above the city 1,500 m.
@Suite("Terrain flight (TM3)")
struct TerrainFlightTests {
    static let peak = SIMD2(1000.0, 0.0)

    /// 1,690 m at the peak, falling to 0 at the corners.
    static func height(_ e: Double, _ n: Double) -> Float {
        let d2 = (e - peak.x) * (e - peak.x) + (n - peak.y) * (n - peak.y)
        return Float(1690 * exp(-d2 / (900 * 900)))
    }

    /// The map, packed once for the run into a temporary folder (left to the system's temporary-file cleanup).
    static let map: (directory: URL, rebase: Float, manifest: Manifest) = {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TerrainFlightTests-\(UUID().uuidString)", isDirectory: true)
        let packed = try! TerrainWriterTests.pack(root, cols: 161, rows: 161, cellSizeM: 25, minEast: -2000, minNorth: -2000,
                                                  height: { height($0, $1) })
        return (packed.out, packed.rebase, packed.manifest)
    }()

    static func open() throws -> CityPackage { try CityPackage.openTerrain(directory: map.directory) }

    /// A copy of the map's folder with its manifest changed by `edit`.
    static func copy(editing edit: (inout [String: Any]) -> Void) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TerrainFlightTests-copy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = root.appendingPathComponent("a-map", isDirectory: true)
        try FileManager.default.copyItem(at: map.directory, to: folder)
        let url = folder.appendingPathComponent("manifest.json")
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        edit(&json)
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        return folder
    }

    // MARK: The map's ceiling

    @Test func theTestMapHasTheTallerCeiling() {
        #expect(Self.map.manifest.ceilingM == 3200)
        #expect(FlightTuning.forMap(Self.map.manifest).ceiling == 3200)
        #expect(FlightTuning.forMap(Self.map.manifest).floor == FlightTuning().floor)
    }

    @Test func aManifestWithNoCeilingGivesTheCityTuning() {
        var city = Self.map.manifest
        city.ceilingM = nil
        city.kind = nil
        #expect(FlightTuning.forMap(city).ceiling == 1500)
        #expect(FlightTuning.forMap(city) == FlightTuning())
    }

    // MARK: The failing default: a terrain path given the default tuning is refused

    @Test func aSpotNearTheTopIsRefusedByTheDefaultAndAcceptedByTheMapsTuning() throws {
        let pkg = try Self.open()
        let extent = pkg.manifest.extentM
        let spot = StartSpot(east: Self.peak.x, north: Self.peak.y, headingDeg: 0)
        guard case .failure(let why) = spot.check(obstacles: pkg, extent: extent) else {
            Issue.record("the default tuning accepted a spot at 1,690 m"); return
        }
        #expect(why == .tooTall)
        let start = try spot.check(obstacles: pkg, extent: extent, tuning: .forMap(pkg.manifest)).get()
        #expect(start.altitude > 1500 && start.altitude <= 3200)
    }

    @Test func aFirstLegFromTheTopIsRefusedByTheDefaultAndPlannedWithTheMapsTuning() throws {
        let pkg = try Self.open()
        let extent = pkg.manifest.extentM
        let tuning = FlightTuning.forMap(pkg.manifest)
        let start = try StartSpot(east: 700, north: 0, headingDeg: 90).check(obstacles: pkg, extent: extent, tuning: tuning).get()
        let points = [SIMD2(1300.0, 0.0), SIMD2(1300.0, 400.0)]
        let withMap = start.plan(points: points, loop: false, obstacles: pkg, joinRoutes: [], extent: extent, tuning: tuning,
                                 legFor: FlightStart.directLegs(obstacles: pkg, extent: extent, tuning: tuning))
        #expect(withMap.built.route != nil)
        #expect(withMap.built.stop == nil)
        let withDefault = start.plan(points: points, loop: false, obstacles: pkg, joinRoutes: [], extent: extent,
                                     legFor: FlightStart.directLegs(obstacles: pkg, extent: extent))
        #expect(withDefault.built.stop != nil)
        #expect(withDefault.built.hasPlanLegs == false)
    }

    @Test func aPlanBetweenTwoHighPointsIsRefusedByTheDefaultAndBuiltWithTheMapsTuning() throws {
        let pkg = try Self.open()
        let extent = pkg.manifest.extentM
        let tuning = FlightTuning.forMap(pkg.manifest)
        let start = try StartSpot(east: 500, north: 0, headingDeg: 90).check(obstacles: pkg, extent: extent, tuning: tuning).get()
        let points = [SIMD2(800.0, 0.0), SIMD2(1300.0, 0.0)]   // across the summit
        var refused: PlannedFlight.PlanFailure?
        if case .failure(let why) = PlannedFlight.plan(from: start.state, points: points, obstacles: pkg, extent: extent) { refused = why }
        #expect(refused == .tooTall)
        let route = try PlannedFlight.plan(from: start.state, points: points, obstacles: pkg, extent: extent, tuning: tuning).get()
        #expect(route.samples.allSatisfy { $0.altitude <= tuning.ceiling })
        let top = route.samples.map(\.altitude).max() ?? 0
        #expect(top > 1500)
    }

    // MARK: The default start

    @Test func theCountryDefaultStartIsAboveTheGroundAtTheCentreByTheSpotRule() throws {
        let pkg = try Self.open()
        let tuning = FlightTuning.forMap(pkg.manifest)
        let state = FlightStart.countryDefault(package: pkg, tuning: tuning)
        #expect(state.east == 0 && state.north == 0 && state.heading == 0)
        let roof = PlannedFlight.tallestRoof(near: SIMD2(0, 0), radius: FlightStart.roofRadius, obstacles: pkg)
        #expect(roof > 100)   // the centre is on the mountain's flank, not flat
        // TM4: the Country rule (highest ground within 1 km plus 100 m, capped), never below the city rule.
        #expect(state.altitude == FlightStart.countryAltitude(at: SIMD2(0, 0), obstacles: pkg, tuning: tuning))
        #expect(state.altitude >= max(tuning.floor, roof + tuning.clearance))
        #expect(state.altitude >= tuning.floor && state.altitude <= tuning.ceiling)
        #expect(state.altitude > Double(pkg.obstacleHeight(east: 0, north: 0)))
    }

    @Test func aRefusedCentreFallsBackToTheSameRingSpotEveryTime() throws {
        let pkg = try Self.open()
        var tuning = FlightTuning.forMap(pkg.manifest)
        tuning.ceiling = 450   // the centre's flank needs more
        let a = FlightStart.countryDefault(package: pkg, tuning: tuning)
        let b = FlightStart.countryDefault(package: pkg, tuning: tuning)
        #expect(a == b)
        #expect(a.east != 0 || a.north != 0)
        #expect(hypot(a.east, a.north) <= FlightStart.countryRings.max()! + 1e-6)
        #expect(a.altitude <= tuning.ceiling && a.heading == 0)
        // Every spot refused (ceiling under the floor): the last resort is the centre, clamped to the ceiling, never the city's 350 m.
        tuning.ceiling = 10
        let last = FlightStart.countryDefault(package: pkg, tuning: tuning)
        #expect(last.east == 0 && last.north == 0 && last.heading == 0 && last.altitude == 10)
        // A low ceiling: whichever spot is taken, never above it.
        tuning.ceiling = 30
        #expect(FlightStart.countryDefault(package: pkg, tuning: tuning).altitude <= 30)
    }

    // MARK: What a map without routes may do

    @Test func aTerrainMapWithoutRoutesMayCruiseOnlyForAPlanAndLeaveCruiseAnytime() {
        #expect(PlanPolicy.canCruise(isTerrain: true, hasRoutes: false, planActive: true))
        #expect(!PlanPolicy.canCruise(isTerrain: true, hasRoutes: false, planActive: false))
        #expect(PlanPolicy.canCruise(isTerrain: true, hasRoutes: false, planActive: false, inCruise: true))
        // Cities: unchanged, routes decide and a plan alone does not.
        #expect(PlanPolicy.canCruise(isTerrain: false, hasRoutes: true, planActive: false))
        #expect(!PlanPolicy.canCruise(isTerrain: false, hasRoutes: false, planActive: true, inCruise: true))
    }

    @Test func mapClicksNeedRoutesOnATownAndNotOnACountryMap() {
        #expect(PlanPolicy.acceptsMapClicks(isTerrain: true, hasRoutes: false))
        #expect(PlanPolicy.acceptsMapClicks(isTerrain: false, hasRoutes: true))
        #expect(!PlanPolicy.acceptsMapClicks(isTerrain: false, hasRoutes: false))
    }

    @Test func cyclingRoutesNeverDividesByZero() {
        #expect(PlanPolicy.nextRoute(after: 0, count: 0) == nil)
        #expect(PlanPolicy.nextRoute(after: 0, count: 2) == 1)
        #expect(PlanPolicy.nextRoute(after: 1, count: 2) == 0)
    }

    // MARK: The HUD

    @Test func theHUDAltitudeAddsTheDatumOffset() {
        #expect(HUDText.displayAltitude(altitude: 120, datumOffsetM: nil) == 120)
        #expect(HUDText.displayAltitude(altitude: 120, datumOffsetM: 0) == 120)
        #expect(HUDText.displayAltitude(altitude: 120, datumOffsetM: 250.5) == 370.5)
        #expect(HUDText.displayAltitude(altitude: 120, datumOffsetM: -30) == 90)
    }

    // MARK: The preview

    @Test func theTerrainPreviewHasContoursAndDotsAndNoRoadsWaterOrLandmarks() throws {
        let preview = try StartPreview.load(directory: Self.map.directory)
        let terrain = try #require(preview.terrain)
        #expect(!terrain.contour.isEmpty)
        #expect(!terrain.index.isEmpty)
        #expect(!terrain.dots.isEmpty)
        #expect(preview.roads.isEmpty && preview.water.isEmpty && preview.landmarks.isEmpty)
        #expect(preview.box.width > 3900)
    }

    @Test func thinningKeepsTheLimitAndTheOrder() {
        #expect(StartPreview.thinned([1, 2, 3], to: 10) == [1, 2, 3])
        let out = StartPreview.thinned(Array(0..<1000), to: 100)
        #expect(out.count <= 100 && out.first == 0 && out == out.sorted())
    }

    // MARK: The auto-orbit

    @Test func theAutoOrbitsSafeAltitudeOverThePeakClearsItAndStaysUnderTheCeiling() throws {
        let pkg = try Self.open()
        let top = pkg.manifest.heightRange!.max
        let safe = AutoOrbit.safeAltitude(package: pkg, centre: Self.peak, radius: 30)
        #expect(safe >= top - 10 + 50)
        #expect(safe <= pkg.manifest.ceilingM!)
    }

    // MARK: Opening

    @Test func openMapOpensATerrainPackageAndOpenStillRefusesIt() throws {
        let pkg = try CityPackage.openMap(directory: Self.map.directory)
        #expect(pkg.isTerrain && pkg.points != nil && pkg.mapPoints != nil)
        #expect(throws: PackageError.unsupportedFormat(2)) { _ = try CityPackage.open(directory: Self.map.directory) }
    }

    @Test func openMapSendsFormatOneToOpenAndRefusesTheRest() throws {
        let one = try Self.copy { $0["formatVersion"] = 1 }
        let city = try CityPackage.openMap(directory: one)
        #expect(city.points == nil && city.mapPoints == nil)   // `open` made it, not `openTerrain`
        let three = try Self.copy { $0["formatVersion"] = 3 }
        #expect(throws: PackageError.unsupportedFormat(3)) { _ = try CityPackage.openMap(directory: three) }
        let noKind = try Self.copy { $0.removeValue(forKey: "kind") }
        #expect(throws: PackageError.unsupportedFormat(2)) { _ = try CityPackage.openMap(directory: noKind) }
    }

    // MARK: The catalog

    @Test func theCatalogListsATerrainPackageAsCountryAndOnlyThatKind() throws {
        let country = try Self.copy { _ in }
        let entry = try #require(CityCatalog.describe(country))
        #expect(entry.family == .country)
        #expect(entry.key == "a-map" && entry.routeKeys.isEmpty)
        #expect(entry.usesDrawDistance == false)
        #expect(DrawDistancePolicy.terrainDistance(segments: Self.map.manifest.segmentCount) == nil)
        // Routes beside a Country map are not listed until TM4.
        let routes = country.appendingPathComponent("routes", isDirectory: true)
        try FileManager.default.createDirectory(at: routes, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: routes.appendingPathComponent("scenic.json").path, contents: Data())
        #expect(try #require(CityCatalog.describe(country)).routeKeys.isEmpty)
        // Format 1 is a Town, exactly as before, with its routes.
        let town = try Self.copy { $0["formatVersion"] = 1 }
        let townRoutes = town.appendingPathComponent("routes", isDirectory: true)
        try FileManager.default.createDirectory(at: townRoutes, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: townRoutes.appendingPathComponent("scenic.json").path, contents: Data())
        let townEntry = try #require(CityCatalog.describe(town))
        #expect(townEntry.family == .town && townEntry.routeKeys == ["scenic"])
        // Everything else is skipped.
        #expect(CityCatalog.describe(try Self.copy { $0["formatVersion"] = 3 }) == nil)
        #expect(CityCatalog.describe(try Self.copy { $0.removeValue(forKey: "kind") }) == nil)
        #expect(CityCatalog.describe(try Self.copy { $0["kind"] = "other" }) == nil)
    }

    @Test func aCountryMapIsKeyedLikeATownAndScanFindsIt() throws {
        let one = try Self.copy { _ in }
        let two = try Self.copy { _ in }
        let entries = CityCatalog.scan(roots: [one.deletingLastPathComponent(), two.deletingLastPathComponent()])
        #expect(entries.count == 2 && entries.allSatisfy { $0.family == .country })
        #expect(entries[0].key == "a-map" && entries[1].key.hasPrefix("a-map#"))
    }

    @Test func aCountryMapIsNeverRelatedToATown() throws {
        let base = try #require(CityCatalog.describe(try Self.copy { $0["formatVersion"] = 1 }))
        let origin = Manifest.Origin(lon: -87.6, lat: 41.9)
        let wide = Manifest.BBox(minLon: -88, minLat: 41, maxLon: -87, maxLat: 42)
        let narrow = Manifest.BBox(minLon: -87.8, minLat: 41.5, maxLon: -87.4, maxLat: 41.8)
        func entry(_ key: String, _ box: Manifest.BBox, _ family: MapFamily) -> CityEntry {
            var e = CityEntry(directory: base.directory.deletingLastPathComponent().appendingPathComponent(key), name: key, origin: origin,
                              bbox: box, extent: base.extent, extentWidthM: base.extentWidthM, extentHeightM: base.extentHeightM,
                              areaKm2: base.areaKm2, segmentCount: 1, solidCount: 1, sizeOnDiskBytes: 1, routeKeys: [],
                              sizeClass: .small, usesDrawDistance: false, key: key, legacyKey: nil)
            e.family = family
            return e
        }
        // Control: two Towns that nest are related.
        let towns = CityCatalog.relate([entry("big", wide, .town), entry("small", narrow, .town)])
        #expect(towns[1].containedIn == ["big"] && towns[0].contains == ["small"])
        // A Country map inside a Town's box, or holding one, is related to nothing.
        for pair in [(MapFamily.country, MapFamily.town), (.town, .country)] {
            let out = CityCatalog.relate([entry("big", wide, pair.0), entry("small", narrow, pair.1)])
            #expect(out.allSatisfy { $0.containedIn.isEmpty && $0.contains.isEmpty && $0.ratioToSmallest == 1 })
        }
    }
}
