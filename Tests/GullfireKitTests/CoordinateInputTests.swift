import Foundation
import Testing
@testable import GullfireKit

/// P1a coordinate and map-link parsing (D-0110). The 50 fixtures come from the P1 research: T for typed coordinates, A for
/// Apple, G for Google, O for OpenStreetMap, R for geo:, B for Bing and E for the tricky cases. Every case here is offline:
/// the parser never fetches, follows, resolves or hands on a link, and one test checks the sources for network APIs.
@Suite("Coordinate input")
struct CoordinateInputTests {
    /// What a fixture must give: a point with its reading, or a refusal.
    enum Outcome: Sendable, Equatable {
        case reads(lat: Double, lon: Double, reading: CoordinateInput.Reading)
        case refuses(CoordinateInput.Refusal)
    }

    struct Fixture: Sendable, CustomTestStringConvertible {
        let id: String
        let input: String
        let outcome: Outcome
        var testDescription: String { id }
    }

    /// Fixture tolerance for computed values, in degrees.
    static let tolerance = 0.0000001

    private static let nycTyped = Outcome.reads(lat: 40.7527, lon: -73.9772, reading: .typed)
    private static let nycPin = Outcome.reads(lat: 40.7527, lon: -73.9772, reading: .pin)
    private static let nycCentre = Outcome.reads(lat: 40.7527, lon: -73.9772, reading: .mapCentre)

    // MARK: - The 50 fixtures

    static let fixtures: [Fixture] = [
        // Coordinate text — source: Google Maps Help, decimal/DMS/DMM, axis order and ranges
        Fixture(id: "T01", input: #"40.7527, -73.9772"#, outcome: nycTyped),
        Fixture(id: "T02", input: #"40.7527,-73.9772"#, outcome: nycTyped),
        Fixture(id: "T03", input: #"151.2152,-33.8569"#, outcome: .reads(lat: -33.8569, lon: 151.2152, reading: .swapped)),
        Fixture(id: "T04", input: #"-73.9772,40.7527"#, outcome: .reads(lat: -73.9772, lon: 40.7527, reading: .typed)),
        Fixture(id: "T05", input: #"73.9772 W, 40.7527 N"#, outcome: nycTyped),
        Fixture(id: "T06", input: #"40.7527,73.9772"#, outcome: .reads(lat: 40.7527, lon: 73.9772, reading: .typed)),
        Fixture(id: "T07", input: #"33°51′24.84″S 151°12′54.72″E"#, outcome: .reads(lat: -33.8569, lon: 151.2152, reading: .typed)),
        Fixture(id: "T08", input: #"40°45'09.72"N 73°58'37.92"W"#, outcome: nycTyped),
        Fixture(id: "T09", input: #"40°45.162′ N, 73°58.632′ W"#, outcome: nycTyped),
        Fixture(id: "T10", input: #"40 45.162, -73 58.632"#, outcome: nycTyped),
        Fixture(id: "T11", input: #"40.7527 N, −73.9772 W"#, outcome: nycTyped),
        Fixture(id: "T12", input: #"40.7527 N, -73.9772 E"#, outcome: .refuses(.ambiguous)),
        Fixture(id: "T13", input: #"91,181"#, outcome: .refuses(.range)),
        Fixture(id: "T14", input: #"40,7527, -73,9772"#, outcome: .refuses(.format)),

        // Apple — Unified Maps URLs and the archived Apple URL Scheme Reference
        Fixture(id: "A01", input: #"https://maps.apple.com/?ll=40.7527,-73.9772"#, outcome: nycCentre),
        Fixture(id: "A02", input: #"https://maps.apple.com/?ll=40.7527%2C-73.9772&q=Terminal+overlook&z=16"#, outcome: nycCentre),
        Fixture(id: "A03", input: #"https://maps.apple.com/?q=40.7527%2C-73.9772"#, outcome: nycPin),
        Fixture(id: "A04", input: #"https://maps.apple.com/?q=Grand+Central+Terminal"#, outcome: .refuses(.lookup)),
        Fixture(id: "A05", input: #"https://maps.apple.com/place?address=89%20E%2042nd%20St%2C%20NY&coordinate=40.7527%2C-73.9772&name=Terminal"#, outcome: nycPin),
        Fixture(id: "A06", input: #"https://maps.apple.com/place?address=89%20E%2042nd%20St%2C%20NY"#, outcome: .refuses(.lookup)),
        Fixture(id: "A07", input: #"https://maps.apple.com/?address=89+E+42nd+St&ll=40.7527,-73.9772"#, outcome: nycCentre),
        Fixture(id: "A08", input: #"https://maps.apple.com/frame?center=40.7527,-73.9772&span=0.02,0.03"#, outcome: nycCentre),
        Fixture(id: "A09", input: #"https://maps.apple/p/U8rE9v8n8iVZjr"#, outcome: .refuses(.lookup)),

        // Google — Maps URLs spec, plus observed browser forms
        Fixture(id: "G01", input: #"https://www.google.com/maps/search/?api=1&query=40.7527%2C-73.9772&utm_source=test"#, outcome: nycPin),
        Fixture(id: "G02", input: #"https://maps.google.com/maps?q=40.7527,-73.9772"#, outcome: nycPin),
        Fixture(id: "G03", input: #"https://www.google.com/maps/@40.7527,-73.9772,17z"#, outcome: nycCentre),
        Fixture(id: "G04", input: #"https://www.google.com/maps/place/Grand+Central/@40.7530,-73.9800,17z"#, outcome: .reads(lat: 40.7530, lon: -73.9800, reading: .mapCentre)),
        Fixture(id: "G05", input: #"https://www.google.com/maps/place/Grand+Central/@40.7530,-73.9800,17z/data=!3m1!4b1!3d40.7527!4d-73.9772"#, outcome: nycPin),
        Fixture(id: "G06", input: #"https://www.google.com/maps/@?api=1&map_action=map&center=40.7527%2C-73.9772&zoom=17"#, outcome: nycCentre),
        Fixture(id: "G07", input: #"https://www.google.com/maps/search/?api=1&query=Grand+Central"#, outcome: .refuses(.lookup)),
        Fixture(id: "G08", input: #"https://maps.app.goo.gl/DLBPfiR8kzCaeBEBA"#, outcome: .refuses(.lookup)),
        Fixture(id: "G09", input: #"https://goo.gl/maps/eEhh3"#, outcome: .refuses(.lookup)),

        // OpenStreetMap — OSM wiki Browsing
        Fixture(id: "O01", input: #"https://www.openstreetmap.org/#map=17/40.7527/-73.9772"#, outcome: nycCentre),
        Fixture(id: "O02", input: #"https://www.openstreetmap.org/?mlat=40.7527&mlon=-73.9772#map=17/40.7530/-73.9800"#, outcome: nycPin),
        Fixture(id: "O03", input: #"https://www.openstreetmap.org/?mlon=-73.9772&mlat=40.7527&layers=N"#, outcome: nycPin),

        // geo: — RFC 5870 and Android Maps intents
        Fixture(id: "R01", input: #"geo:40.7527,-73.9772"#, outcome: nycPin),
        Fixture(id: "R02", input: #"geo:40.7527,-73.9772,12;crs=wgs84;u=10"#, outcome: nycPin),
        Fixture(id: "R03", input: #"geo:0,0?q=40.7527%2C-73.9772"#, outcome: nycPin),
        Fixture(id: "R04", input: #"geo:0,0?q=Grand+Central"#, outcome: .refuses(.lookup)),

        // Bing — Microsoft Learn custom map URL
        Fixture(id: "B01", input: #"https://www.bing.com/maps?cp=40.7527%7E-73.9772&lvl=17"#, outcome: nycCentre),
        Fixture(id: "B02", input: #"https://www.bing.com/maps?cp=40.7530~-73.9800&sp=point.40.7527_-73.9772_Terminal"#, outcome: nycPin),
        Fixture(id: "B03", input: #"https://www.bing.com/maps?where1=89+E+42nd+St%2C+New+York"#, outcome: .refuses(.lookup)),

        // Tricky cases — P1 research
        Fixture(id: "E01", input: #"90°00′00″N 180°00′00″W"#, outcome: .reads(lat: 90, lon: -180, reading: .typed)),
        Fixture(id: "E02", input: #"90°00′01″N 180°00′00″W"#, outcome: .refuses(.range)),
        Fixture(id: "E03", input: #"40°60.000′ N 73°58.632′ W"#, outcome: .refuses(.format)),
        Fixture(id: "E04", input: #"https://www.google.com/maps/search/?api=1&query=151.2152%2C-33.8569"#, outcome: .refuses(.range)),
        Fixture(id: "E05", input: #"https://maps.apple.com/search?query=Pizza&center=40.7527,-73.9772"#, outcome: .refuses(.lookup)),
        Fixture(id: "E06", input: #"https://www.openstreetmap.org/?mlat=40.7527#map=17/40.7530/-73.9800"#, outcome: .refuses(.format)),
        Fixture(id: "E07", input: #"https://www.google.com/maps/search/?api=1&query=40.7527%252C-73.9772"#, outcome: .refuses(.format)),
        Fixture(id: "E08", input: #"https://www.google.com/maps/place/X/data=!3d40.7527!4d-73.9772!3d40.75!4d-73.98"#, outcome: .refuses(.ambiguous)),
    ]

    // MARK: - Helpers

    static func matches(_ result: Result<CoordinateInput.Point, CoordinateInput.Refusal>, _ outcome: Outcome) -> Bool {
        switch (result, outcome) {
        case let (.success(p), .reads(lat: lat, lon: lon, reading: reading)):
            return abs(p.lat - lat) <= tolerance && abs(p.lon - lon) <= tolerance && p.reading == reading
        case let (.failure(refusal), .refuses(expected)):
            return refusal == expected
        default:
            return false
        }
    }

    static func describe(_ outcome: Outcome) -> String {
        switch outcome {
        case let .reads(lat: lat, lon: lon, reading: reading): return "\(lat), \(lon) (\(reading))"
        case let .refuses(refusal): return "refused \(refusal)"
        }
    }

    static func describe(_ result: Result<CoordinateInput.Point, CoordinateInput.Refusal>) -> String {
        switch result {
        case let .success(p): return "\(p.lat), \(p.lon) (\(p.reading))"
        case let .failure(refusal): return "refused \(refusal)"
        }
    }

    /// A map whose origin is at Manhattan, with a 20 km square extent.
    static let nycMap = LandmarkMap(
        origin: .init(lon: -73.98, lat: 40.75),
        extent: .init(minEast: -10000, maxEast: 10000, minNorth: -10000, maxNorth: 10000))

    /// The same extent with the placeholder origin 0,0 (game and mesh maps, generated Country maps).
    static let noPositionMap = LandmarkMap(
        origin: .init(lon: 0, lat: 0),
        extent: .init(minEast: -10000, maxEast: 10000, minNorth: -10000, maxNorth: 10000))

    // MARK: - Fixtures

    @Test(arguments: CoordinateInputTests.fixtures)
    func aResearchFixtureReadsAsSettled(_ fixture: Fixture) {
        let result = CoordinateInput.parse(fixture.input)
        #expect(Self.matches(result, fixture.outcome),
                "\(fixture.id) \(fixture.input): expected \(Self.describe(fixture.outcome)), got \(Self.describe(result))")
    }

    @Test func theTableHasFiftyDistinctFixtures() {
        let ids = Self.fixtures.map(\.id)
        #expect(ids.count == 50)
        #expect(Set(ids).count == 50)
    }

    // MARK: - Hosts and schemes

    @Test(arguments: [
        "https://maps.apple.com.evil.example/?ll=40.7527,-73.9772",
        "https://evil.example/maps?ll=40.7527,-73.9772",
        "https://maps.apple.com@evil.example/?ll=40.7527,-73.9772",
        "ftp://maps.apple.com/?ll=40.7527,-73.9772",
    ])
    func lookAlikeHostsAndOtherSchemesAreUnsupported(_ text: String) {
        #expect(CoordinateInput.parse(text) == .failure(.unsupported), "\(text)")
    }

    // MARK: - Opaque place IDs

    @Test(arguments: [
        "https://www.google.com/maps?cid=1234567890",
        "https://www.openstreetmap.org/node/123456",
    ])
    func opaquePlaceIDsNeedALookup(_ text: String) {
        #expect(CoordinateInput.parse(text) == .failure(.lookup), "\(text)")
    }

    // MARK: - Numbers that are not coordinates

    @Test(arguments: ["nan, inf", "1e5, 2", "", "   ", "40.7527", "forty, seventy"])
    func nonFiniteAndOddNumbersAreFormatErrors(_ text: String) {
        #expect(CoordinateInput.parse(text) == .failure(.format), "'\(text)'")
    }

    // MARK: - Conflicts and duplicates

    @Test func equalPriorityConflictIsAmbiguous() {
        let text = "https://www.google.com/maps/search/?api=1&query=40.7527,-73.9772&q=41,-74"
        #expect(CoordinateInput.parse(text) == .failure(.ambiguous))
    }

    @Test func identicalDuplicatesAreOnePin() {
        let text = "https://www.google.com/maps/search/?api=1&query=40.7527,-73.9772&q=40.7527,-73.9772"
        let result = CoordinateInput.parse(text)
        #expect(Self.matches(result, Self.nycPin), "got \(Self.describe(result))")
    }

    // MARK: - geo: and links without a scheme

    @Test func geoWithAnUnsupportedCRSIsUnsupported() {
        #expect(CoordinateInput.parse("geo:40.7527,-73.9772;crs=nad27") == .failure(.unsupported))
    }

    @Test func aLinkWithoutASchemeIsAcceptedAsACentre() {
        let result = CoordinateInput.parse("maps.apple.com/?ll=40.7527,-73.9772")
        #expect(Self.matches(result, Self.nycCentre), "got \(Self.describe(result))")
    }

    // MARK: - Typed text

    @Test func prefixLettersReadAsHemispheres() {
        let result = CoordinateInput.parse("N 40.7527 W 73.9772")
        #expect(Self.matches(result, Self.nycTyped), "got \(Self.describe(result))")
    }

    @Test func aSpaceSeparatedPairIsTyped() {
        let result = CoordinateInput.parse("40.7527 -73.9772")
        #expect(Self.matches(result, Self.nycTyped), "got \(Self.describe(result))")
    }

    // MARK: - Maps

    @Test func aBareLongitudeFirstPairIsSwappedOnTheMap() {
        let result = CoordinateInput.read("-73.9772,40.7527", on: Self.nycMap)
        #expect(Self.matches(result, .reads(lat: 40.7527, lon: -73.9772, reading: .swapped)), "got \(Self.describe(result))")
    }

    @Test func aBareLatitudeFirstPairIsTypedOnTheMap() {
        let result = CoordinateInput.read("40.7527, -73.9772", on: Self.nycMap)
        #expect(Self.matches(result, Self.nycTyped), "got \(Self.describe(result))")
    }

    @Test func aPointOffTheMapIsOutsideMap() {
        #expect(CoordinateInput.read("-33.8569, 151.2152", on: Self.nycMap) == .failure(.outsideMap))
    }

    @Test func aMapLinkIsReadAsACentreOnTheMap() {
        let result = CoordinateInput.read("https://maps.apple.com/?ll=40.7527,-73.9772", on: Self.nycMap)
        #expect(Self.matches(result, Self.nycCentre), "got \(Self.describe(result))")
    }

    @Test func outOfRangeNumbersOnTheMapAreRange() {
        #expect(CoordinateInput.read("91,181", on: Self.nycMap) == .failure(.range))
    }

    @Test(arguments: ["40.7527, -73.9772", "geo:0,0", "0, 0"])
    func aMapWithNoRealPositionRefusesTypedAndLinkedInput(_ text: String) {
        #expect(CoordinateInput.read(text, on: Self.noPositionMap) == .failure(.noPosition), "\(text)")
    }

    // MARK: - Messages and notes

    @Test func everyRefusalHasADistinctNonEmptyMessage() {
        let all = CoordinateInput.Refusal.allCases
        #expect(all.count == 7)
        #expect(all.allSatisfy { !$0.message.isEmpty })
        #expect(Set(all.map(\.message)).count == all.count)
    }

    @Test func readingNotesAreThePreviewWords() {
        #expect(CoordinateInput.Reading.typed.note == nil)
        #expect(CoordinateInput.Reading.pin.note == "Pin")
        #expect(CoordinateInput.Reading.mapCentre.note == "Map centre")
        #expect(CoordinateInput.Reading.swapped.note == "Read as longitude, latitude")
    }

    // MARK: - From the independent review (P1a)

    /// A Google search for words with a view, or directions, gives no place: the view is only where the search was made.
    @Test(arguments: [
        (#"https://www.google.com/maps/search/Pizza/@40.7527,-73.9772,15z"#, CoordinateInput.Refusal.lookup),
        (#"https://www.google.com/maps/search/?api=1&query=Pizza&center=40.7527,-73.9772"#, .lookup),
        (#"https://www.google.com/maps/dir/40.7527,-73.9772/41,-74"#, .unsupported),
        (#"https://www.google.com/mapsfoo/@40.7527,-73.9772,15z"#, .unsupported),
        (#"https://www.bing.com/mapsfoo?cp=40.7527~-73.9772"#, .unsupported),
        (#"https://www.google.com/maps/search/?api=1&query=10001"#, .lookup),
        (#"https://www.google.com/maps/search/?api=1&query=50%25+off"#, .lookup),
        (#"geo:0,0?z=5"#, .format),
        (#"40.7527-73.9772"#, .format),
        (#"40.7527+73.9772"#, .format),
        (#"40 ß, -73"#, .format),
        (#"40.7527, -73.9772 abc"#, .format),
    ])
    func reviewRefusals(input: String, expected: CoordinateInput.Refusal) {
        #expect(CoordinateInput.parse(input) == .failure(expected), "\(input)")
    }

    /// A named place with a view stays a map centre (G04's form), and host and field names ignore case.
    @Test func placeViewsAndCaseInHostsAndFields() {
        #expect(CoordinateInput.parse("https://WWW.Google.COM/maps/place/X/@40.7527,-73.9772,15z")
                == .success(.init(lat: 40.7527, lon: -73.9772, reading: .mapCentre)))
        #expect(CoordinateInput.parse("https://maps.apple.com/?LL=40.7527,-73.9772")
                == .success(.init(lat: 40.7527, lon: -73.9772, reading: .mapCentre)))
        #expect(CoordinateInput.parse("https://www.google.com/maps/search/?api=1&query=40.7527,+-73.9772")
                == .success(.init(lat: 40.7527, lon: -73.9772, reading: .pin)))
    }

    /// A map built from a catalogue entry at 0,0 (a generated Country map) has no real position.
    @Test func aPlaceholderEntryHasNoPosition() {
        let map = LandmarkMap(manifest: Manifest(formatVersion: 2, name: "Generated Range", origin: .init(lon: 0, lat: 0),
            bbox: .init(minLon: 0, minLat: 0, maxLon: 0.07, maxLat: 0.07),
            extentM: .init(minEast: 0, maxEast: 8000, minNorth: 0, maxNorth: 8000), overtureRelease: "", attribution: "",
            licences: [], files: [], solidCount: 0, solidTriangleCount: 0, segmentCount: 0, lineGroups: [],
            obstacleGrid: .init(cols: 1, rows: 1, cellSizeM: 1, minEast: 0, minNorth: 0),
            heights: .init(measured: 0, floors: 0, defaulted: 0)))
        #expect(!map.hasRealPosition)
        #expect(CoordinateInput.read("40.7527, -73.9772", on: map) == .failure(.noPosition))
    }

    // MARK: - Offline

    @Test func theLandmarkSourcesHaveNoNetworkOrOpeningCode() throws {
        let forbidden = ["URLSession", "NSWorkspace", "import Network", "CFNetwork", "NSURLConnection", "contentsOf: URL(string"]
        // This file is Tests/GullfireKitTests/CoordinateInputTests.swift: three folders up is the package root.
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("Sources/GullfireKit/Landmarks", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty, "no Swift files found in \(folder.path)")
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for word in forbidden {
                #expect(!text.contains(word), "\(file.lastPathComponent) contains \(word)")
            }
        }
    }
}
