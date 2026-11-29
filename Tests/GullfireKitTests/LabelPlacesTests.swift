import Foundation
import Testing
import simd
@testable import GullfireKit

/// Places (city, town and village localities), their shared borders and the home place, for labels.json format 2.
/// Fixtures are temporary folders written by hand; the real Cook County package is read only when it is built.
@Suite("Places and borders")
struct LabelPlacesTests {
    // MARK: fixtures

    static func json(_ object: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    /// A division point of the given English local_type, as the `division` layer writes it.
    static func point(_ id: String, _ kind: String) -> String {
        json([
            "type": "Feature", "id": id,
            "geometry": ["type": "Point", "coordinates": [0, 0]],
            "properties": ["subtype": "locality", "local_type": [["en", kind]], "names": ["primary": "Point \(id)"]],
        ])
    }

    /// A division area with a division_id, a subtype and rings (the first ring is the exterior).
    static func area(_ divisionID: String, _ subtype: String, _ name: String, _ rings: [[(Double, Double)]]) -> String {
        let coords: [[[Double]]] = rings.map { ring in ring.map { LabelDataTests.ll($0.0, $0.1) } }
        return json([
            "type": "Feature",
            "geometry": ["type": "Polygon", "coordinates": coords],
            "properties": ["subtype": subtype, "division_id": divisionID, "names": ["primary": name]],
        ])
    }

    static func square(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> [(Double, Double)] {
        LabelDataTests.square(x0, y0, x1, y1)
    }

    /// A package folder (see LabelDataTests.fixture) with division points and areas as given; the points file is written
    /// only when `points` is not nil.
    static func folder(points: [String]?, areas: [String]) throws -> URL {
        let folder = try LabelDataTests.fixture(segments: LabelDataTests.roadLines, areas: areas)
        if let points {
            let file = folder.appendingPathComponent("raw", isDirectory: true).appendingPathComponent("division.geojsonl")
            try (points.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        }
        return folder
    }

    static func build(_ folder: URL) throws -> Labels {
        try LabelBuilder.build(cityDirectory: folder, excludedNames: ["Trump"], progress: { _ in })
        return try Labels.read(from: folder.appendingPathComponent(Labels.fileName))
    }

    static let kindPoints: [String] = [
        point("p-city", "city"), point("p-town", "town"), point("p-village", "village"),
        point("p-locality", "locality"), point("p-hamlet", "hamlet"), point("p-trump", "city"),
    ]

    // MARK: the rule

    @Test func onlyCityTownAndVillageLocalitiesArePlaces() throws {
        let folder = try Self.folder(points: Self.kindPoints, areas: [
            Self.area("p-city", "locality", "Alpha City", [Self.square(-400, -400, -300, -300)]),
            Self.area("p-town", "locality", "Beta Town", [Self.square(-200, -400, -100, -300)]),
            Self.area("p-village", "locality", "Gamma Village", [Self.square(0, -400, 100, -300)]),
            Self.area("p-locality", "locality", "Delta Township", [Self.square(200, -400, 300, -300)]),
            Self.area("p-hamlet", "locality", "Epsilon Hamlet", [Self.square(400, -400, 500, -300)]),
            Self.area("p-trump", "locality", "Trump Town", [Self.square(600, -400, 700, -300)]),
            // A neighbourhood that happens to share a city's division id is not a place: only localities are.
            Self.area("p-city", "neighborhood", "Zeta Hood", [Self.square(800, -400, 900, -300)]),
            // A locality whose id has no point is not a place.
            Self.area("p-missing", "locality", "Orphan", [Self.square(1000, -400, 1100, -300)]),
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let labels = try Self.build(folder)
        #expect(labels.format == 2)
        #expect(labels.places.map(\.name) == ["Alpha City", "Beta Town", "Gamma Village"])
        #expect(labels.places.allSatisfy { $0.rings.count == 1 && $0.rings[0].count == 8 })
    }

    @Test func aPlaceNamedInTheExcludedListIsDropped() throws {
        let folder = try Self.folder(points: Self.kindPoints, areas: [
            Self.area("p-trump", "locality", "Trump Town", [Self.square(600, -400, 700, -300)]),
            Self.area("p-city", "locality", "Alpha City", [Self.square(-400, -400, -300, -300)]),
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let labels = try Self.build(folder)
        #expect(labels.places.map(\.name) == ["Alpha City"])
    }

    @Test func noPointFileMeansNoPlacesNoBordersAndNoHome() throws {
        let folder = try Self.folder(points: nil, areas: [
            Self.area("p-city", "locality", "Alpha City", [Self.square(-50, -50, 50, 50)]),
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        try LabelBuilder.build(cityDirectory: folder, excludedNames: [], progress: { _ in })
        let text = try String(contentsOf: folder.appendingPathComponent(Labels.fileName), encoding: .utf8)
        #expect(text.contains("\"home\":null"))
        let labels = try Labels.read(from: folder.appendingPathComponent(Labels.fileName))
        #expect(labels.format == 2)
        #expect(labels.places.isEmpty)
        #expect(labels.borders.isEmpty)
        #expect(labels.home == nil)
    }

    // MARK: shared borders

    @Test func twoAdjacentSquaresShareOneBorderAndAnOuterEdgeIsNoBorder() throws {
        let folder = try Self.folder(points: Self.kindPoints, areas: [
            Self.area("p-city", "locality", "Alpha City", [Self.square(0, 0, 100, 100)]),
            Self.area("p-town", "locality", "Beta Town", [Self.square(100, 0, 200, 100)]),
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let labels = try Self.build(folder)
        // The one shared edge, written once (by Alpha City, which sorts first). The outer edges give nothing.
        #expect(labels.borders == [[100, 0, 100, 100]])
    }

    @Test func aSharedEdgeUnder60MetresIsDropped() throws {
        // A 38 m shared edge, the size of a lakeshore sliver, is no border. The 100 m edge above is kept.
        let folder = try Self.folder(points: Self.kindPoints, areas: [
            Self.area("p-city", "locality", "Alpha City", [Self.square(0, 0, 100, 38)]),
            Self.area("p-town", "locality", "Beta Town", [Self.square(100, 0, 200, 38)]),
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let labels = try Self.build(folder)
        #expect(labels.places.count == 2)
        #expect(labels.borders.isEmpty)
    }

    @Test func placesAndBordersOutsideTheExtentAreDroppedAndTheMarginIsKept() throws {
        // The fixture extent is 2,500 m east and 3,500 m north of the origin; 500 m beyond it still counts.
        let folder = try Self.folder(points: Self.kindPoints, areas: [
            Self.area("p-village", "locality", "Near Village", [Self.square(2800, 0, 2900, 100)]),
            Self.area("p-town", "locality", "Far Town", [Self.square(3100, 0, 3200, 100)]),
            Self.area("p-city", "locality", "Inside Edge A", [Self.square(2700, -400, 2800, -300)]),
            Self.area("p-town", "locality", "Inside Edge B", [Self.square(2800, -400, 2900, -300)]),
            Self.area("p-city", "locality", "Far Left", [Self.square(9000, 0, 9100, 100)]),
            Self.area("p-town", "locality", "Far Right", [Self.square(9100, 0, 9200, 100)]),
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let labels = try Self.build(folder)
        #expect(labels.places.map(\.name) == ["Inside Edge A", "Inside Edge B", "Near Village"])
        // The shared edge at east 2800 is inside the margin, so it is a border; the one at 9100 is not.
        #expect(labels.borders == [[2800, -400, 2800, -300]])
    }

    @Test(arguments: [(30.0, 1), (60.0, 0)])
    func aGapOfUpToTheSharedDistanceStillCounts(gap: Double, borders: Int) throws {
        let folder = try Self.folder(points: Self.kindPoints, areas: [
            Self.area("p-city", "locality", "Alpha City", [Self.square(0, 0, 100, 100)]),
            Self.area("p-town", "locality", "Beta Town", [Self.square(100 + gap, 0, 200 + gap, 100)]),
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let labels = try Self.build(folder)
        #expect(labels.borders.count == borders)
    }

    @Test func aRunNeedsTwoSamplesInARowAndKeepsItsEnds() {
        let a = SIMD2<Double>(0, 0), b = SIMD2<Double>(1, 0), c = SIMD2<Double>(2, 0), d = SIMD2<Double>(3, 0)
        let samples: [SIMD2<Double>] = [a, b, c, d]
        #expect(LabelPlaces.emittedRuns(samples, emit: [false, true, false, false]).isEmpty)
        #expect(LabelPlaces.emittedRuns(samples, emit: [false, true, true, false]) == [[b, c]])
        // A run across the end of the list is one run.
        #expect(LabelPlaces.emittedRuns(samples, emit: [true, false, false, true]) == [[d, a]])
        // Every sample emitted: one run round the ring.
        #expect(LabelPlaces.emittedRuns(samples, emit: [true, true, true, true]) == [[a, b, c, d, a]])
    }

    @Test func aVertexAt39MetresIsSharedAndAt41IsNot() {
        // Edges of a place at x = 139 (39 m from x = 100) and x = 141 (41 m), both from y 0 to 100.
        var near = LabelPlaces.EdgeIndex()
        near.add(SIMD2(139, 0), SIMD2(139, 100), place: 1)
        var far = LabelPlaces.EdgeIndex()
        far.add(SIMD2(141, 0), SIMD2(141, 100), place: 1)
        let p = SIMD2<Double>(100, 50)
        #expect(near.neighbours(p, place: 0, names: ["A", "B"]) == (earlier: false, later: true))
        #expect(far.neighbours(p, place: 0, names: ["A", "B"]) == (earlier: false, later: false))
    }

    @Test func aSampleAtACornerDoesNotSpreadAFringe() {
        // The nearest point of the edge from (80, 0) is the corner (100, 0): an end point, not a shared stretch.
        var edges = LabelPlaces.EdgeIndex()
        edges.add(SIMD2(100, 0), SIMD2(100, 100), place: 1)
        #expect(edges.neighbours(SIMD2(80, 0), place: 0, names: ["A", "B"]) == (earlier: false, later: false))
        #expect(edges.neighbours(SIMD2(100, 0), place: 0, names: ["A", "B"]) == (earlier: false, later: true))
    }

    @Test func aLongSparseSideWithASmallNeighbourTouchingItsMiddleGetsTheBorderInEitherOrder() throws {
        // "Long" has four corners only: its top side runs 1,000 m at y = 100. "Small" touches the middle of it, 400 to
        // 500 m. The border is the touching stretch, whichever name sorts first.
        for (longName, smallName) in [("Long Side", "Small Place"), ("Zed Long", "Alpha Small")] {
            let folder = try Self.folder(points: Self.kindPoints, areas: [
                Self.area("p-city", "locality", longName, [Self.square(0, 0, 1000, 100)]),
                Self.area("p-town", "locality", smallName, [Self.square(400, 100, 500, 150)]),
            ])
            defer { try? FileManager.default.removeItem(at: folder) }
            let labels = try Self.build(folder)
            var points: [(Double, Double)] = []
            for line in labels.borders {
                for i in stride(from: 0, to: line.count, by: 2) { points.append((line[i], line[i + 1])) }
            }
            #expect(labels.borders.count == 1, "\(longName) / \(smallName)")
            // The touching stretch is 400 to 500 m. The 40 m reach lets the small place's own sides, within 40 m of the long
            // side, add a short run up from each corner, so the test bounds the points rather than fixing them.
            #expect(points.contains { $0 == (400, 100) } && points.contains { $0 == (500, 100) }, "\(longName) / \(smallName)")
            #expect(points.allSatisfy { $0.0 >= 390 && $0.0 <= 510 }, "\(longName) / \(smallName)")
        }
    }

    @Test func aChordAcrossOpenGroundIsNoBorder() throws {
        // "Long Shore" has a 1,000 m bottom side at y = 0. "Alpha West" touches its west end (0 to 100 m) and "Zulu East" its
        // east end (900 to 1,000 m). The 800 m between them is open ground and must not become a border.
        let folder = try Self.folder(points: Self.kindPoints, areas: [
            Self.area("p-city", "locality", "Long Shore", [Self.square(0, 0, 1000, 100)]),
            Self.area("p-town", "locality", "Alpha West", [Self.square(-100, -100, 100, 0)]),
            Self.area("p-village", "locality", "Zulu East", [Self.square(900, -100, 1100, 0)]),
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let labels = try Self.build(folder)
        var onTheChord: [Double] = []
        for line in labels.borders {
            for i in stride(from: 0, to: line.count, by: 2) where line[i + 1] == 0 && line[i] > 150 && line[i] < 850 {
                onTheChord.append(line[i])
            }
        }
        #expect(onTheChord.isEmpty)
        #expect(labels.borders.count == 2)
    }

    @Test func placesWithTheSameNameDoNotShareABorder() throws {
        let folder = try Self.folder(points: Self.kindPoints, areas: [
            Self.area("p-city", "locality", "Twin", [Self.square(0, 0, 100, 100)]),
            Self.area("p-town", "locality", "Twin", [Self.square(100, 0, 200, 100)]),
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try Self.build(folder).borders.isEmpty)
    }

    @Test func aMultiPolygonPlaceIsOneRingPerPartAndBordersItsTouchingPart() throws {
        // "Archipelago" is two squares; "Beta" touches the first. Archipelago sorts first, so it writes the border.
        let parts: [[[(Double, Double)]]] = [[Self.square(0, 0, 100, 100)], [Self.square(300, 0, 400, 100)]]
        let multi = Self.json([
            "type": "Feature",
            "geometry": ["type": "MultiPolygon", "coordinates": parts.map { poly in
                poly.map { ring in ring.map { LabelDataTests.ll($0.0, $0.1) } } }],
            "properties": ["subtype": "locality", "division_id": "p-city", "names": ["primary": "Archipelago"]],
        ])
        let folder = try Self.folder(points: Self.kindPoints, areas: [
            multi,
            Self.area("p-town", "locality", "Beta", [Self.square(100, 0, 200, 100)]),
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let labels = try Self.build(folder)
        #expect(labels.places.first { $0.name == "Archipelago" }?.rings.count == 2)
        #expect(labels.borders == [[100, 0, 100, 100]])
    }

    @Test func originInsideAHoleIsStillTheHomePlace() throws {
        // A ring with a hole round the origin: the place is the outer ring, so it holds the origin.
        let donut = Self.json([
            "type": "Feature",
            "geometry": ["type": "Polygon", "coordinates": [
                [Self.square(-100, -100, 100, 100)].flatMap { $0 }.map { LabelDataTests.ll($0.0, $0.1) },
                Self.square(-50, -50, 50, 50).map { LabelDataTests.ll($0.0, $0.1) },
            ]],
            "properties": ["subtype": "locality", "division_id": "p-city", "names": ["primary": "Donut Town"]],
        ])
        let folder = try Self.folder(points: Self.kindPoints, areas: [donut])
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try Self.build(folder).home == "Donut Town")
    }

    @Test func originOnASharedBorderGoesToTheLowerSortedPlace() throws {
        let folder = try Self.folder(points: Self.kindPoints, areas: [
            Self.area("p-town", "locality", "Beta Place", [Self.square(0, -50, 100, 50)]),
            Self.area("p-city", "locality", "Alpha Place", [Self.square(-100, -50, 0, 50)]),
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try Self.build(folder).home == "Alpha Place")
    }

    // MARK: Douglas-Peucker and rounding

    @Test func roundingNeverGivesNegativeZero() {
        #expect(LabelPlaces.round01(-0.01).sign == .plus)
        #expect(LabelPlaces.round01(-0.04) == 0)
        #expect(LabelPlaces.round01(-0.26) == -0.3)
    }

    @Test func douglasPeuckerDropsSmallBumpsAndKeepsLargeOnes() {
        let flat: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(50, 5), SIMD2(100, 0)]
        #expect(LabelPlaces.douglasPeucker(flat, tolerance: 10) == [SIMD2(0, 0), SIMD2(100, 0)])
        let bump: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(50, 30), SIMD2(100, 0)]
        #expect(LabelPlaces.douglasPeucker(bump, tolerance: 10) == bump)
    }

    @Test func aRingIsSimplifiedOpenAndRoundedToTenthsOfAMetre() {
        // Notches of 5 m on two sides go; the corners stay; the output has no repeated first point.
        let ring: [SIMD2<Double>] = [SIMD2(0.04, 0.06), SIMD2(50, 5), SIMD2(100, 0), SIMD2(100, 100), SIMD2(50, 95), SIMD2(0, 100)]
        let simplified = LabelPlaces.simplifiedRing(ring)
        #expect(simplified == [SIMD2(0.0, 0.1), SIMD2(100, 0), SIMD2(100, 100), SIMD2(0, 100)])
    }

    // MARK: home

    @Test func homeIsThePlaceThatHoldsTheOrigin() throws {
        let folder = try Self.folder(points: Self.kindPoints, areas: [
            Self.area("p-city", "locality", "Alpha City", [Self.square(-50, -50, 50, 50)]),
            Self.area("p-town", "locality", "Beta Town", [Self.square(1000, 1000, 1100, 1100)]),
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try Self.build(folder).home == "Alpha City")
    }

    @Test func homeIsNilWhenNoPlaceHoldsTheOrigin() throws {
        let folder = try Self.folder(points: Self.kindPoints, areas: [
            Self.area("p-town", "locality", "Beta Town", [Self.square(1000, 1000, 1100, 1100)]),
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try Self.build(folder).home == nil)
    }

    // MARK: format and determinism

    @Test func formatOneFilesStillRead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(Labels.fileName)
        try """
        {"format": 1, "streets": [{"name": "W LAKE ST", "full": "West Lake Street", "tier": 1, "e": 5, "n": 6}],
         "landmarks": [], "areas": [{"name": "River Bend", "kind": "macrohood", "e": 1, "n": 2}]}
        """.write(to: url, atomically: true, encoding: .utf8)
        let labels = try Labels.read(from: url)
        #expect(labels.format == 1)
        #expect(labels.streets.count == 1)
        #expect(labels.places.isEmpty)
        #expect(labels.borders.isEmpty)
        #expect(labels.home == nil)
        #expect(Labels.storedFormat(at: url) == 1)
    }

    @Test func anUnknownFormatIsRefused() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(Labels.fileName)
        try #"{"format": 3, "streets": [], "landmarks": [], "areas": []}"#.write(to: url, atomically: true, encoding: .utf8)
        #expect(throws: LabelsError.unsupportedFormat(3)) { try Labels.read(from: url) }
    }

    @Test func theSameInputGivesTheSameBytes() throws {
        let folder = try Self.folder(points: Self.kindPoints, areas: [
            Self.area("p-city", "locality", "Alpha City", [Self.square(0, 0, 100, 100)]),
            Self.area("p-town", "locality", "Beta Town", [Self.square(100, 0, 200, 100)]),
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(Labels.fileName)
        _ = try Self.build(folder)
        let first = try Data(contentsOf: url)
        _ = try Self.build(folder)
        #expect(try Data(contentsOf: url) == first)
    }

    // MARK: the real Cook County package (enabled only when built with format 2 places)

    static let cook = LabelDataTests.root.appendingPathComponent("Cities/CookCounty", isDirectory: true)
    static var cookBuilt: Bool {
        let url = cook.appendingPathComponent(Labels.fileName)
        return Labels.storedFormat(at: url) == 2 && ((try? Labels.read(from: url))?.places.isEmpty == false)
    }

    @Test(.enabled(if: LabelPlacesTests.cookBuilt))
    func cookCountyKeepsTheSuburbsAndNotTheCommunityAreas() throws {
        let labels = try Labels.read(from: Self.cook.appendingPathComponent(Labels.fileName))
        let names = Set(labels.places.map(\.name))
        for name in ["Evanston", "Skokie", "Oak Park", "Chicago"] {
            #expect(names.contains(name), "\(name) should be a place")
        }
        for name in ["Rogers Park", "Lake View", "Jefferson", "Hyde Park", "Bloom"] {
            #expect(!names.contains(name), "\(name) should not be a place")
        }
        #expect(labels.home == "Chicago")
        // The Chicago and Evanston edge along Howard Street: a border point north near 14,833 m, east between -8,000 and
        // -2,500 m.
        let howard = labels.borders.contains { line in
            stride(from: 0, to: line.count - 1, by: 2).contains { i in
                abs(line[i + 1] - 14_833) < 60 && line[i] > -8_000 && line[i] < -2_500
            }
        }
        #expect(howard, "no border near Howard Street")
    }
}
