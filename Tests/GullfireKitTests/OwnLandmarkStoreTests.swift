import Foundation
import Testing
@testable import GullfireKit

/// P1a (D-0110): own landmarks per map. Every test writes to a temporary folder it makes and removes; none touches the real
/// Landmarks folder.
@Suite("Own landmarks (P1a)")
struct OwnLandmarkStoreTests {
    /// A fresh temporary root, removed when the test ends.
    private final class Scratch {
        let root: URL
        init() {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("gullfire-landmark-tests-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: root) }
    }

    /// A real-position map: Chicago's origin, a 10 km square.
    private let map = LandmarkMap(origin: .init(lon: -87.635, lat: 41.885),
                                  extent: .init(minEast: -5000, maxEast: 5000, minNorth: -5000, maxNorth: 5000))
    /// A map with no real position (the placeholder origin 0,0), 8 km square.
    private let countryMap = LandmarkMap(origin: .init(lon: 0, lat: 0),
                                         extent: .init(minEast: 0, maxEast: 8000, minNorth: 0, maxNorth: 8000))

    private func bytes(_ url: URL) throws -> Data { try Data(contentsOf: url) }
    private func modified(_ url: URL) throws -> Date? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }
    private func fileNames(in root: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
    }

    // MARK: Round trip

    @Test func clickedAndTypedLandmarksListInOrderAndSurviveAFreshStore() throws {
        let scratch = Scratch()
        let store = OwnLandmarkStore(root: scratch.root, mapID: "Chicago")
        let clicked = try store.addClicked(name: "Tower", east: 1200.5, north: -300, on: map)
        let typed = try store.addTyped(name: "Pier", point: CoordinateInput.Point(lat: 41.886, lon: -87.63, reading: .typed), on: map)

        let listed = store.list()
        #expect(listed == [clicked, typed])
        #expect(listed[0].name == "Tower")
        #expect(listed[0].source == .click)
        #expect(listed[0].east == 1200.5 && listed[0].north == -300)
        let coords = map.frame.coordinates(east: 1200.5, north: -300)
        #expect(listed[0].lat == coords.lat && listed[0].lon == coords.lon)
        #expect(listed[1].name == "Pier")
        #expect(listed[1].source == .typed)
        #expect(listed[1].lat == 41.886 && listed[1].lon == -87.63)
        let local = map.local(lat: 41.886, lon: -87.63)
        #expect(listed[1].east == local.x && listed[1].north == local.y)

        let text = String(decoding: try bytes(store.file), as: UTF8.self)
        #expect(text.hasPrefix("{"))
        #expect(text.contains("\"format\" : \"gullfire-landmarks/1\""))
        #expect(text.range(of: "\"format\"")!.lowerBound < text.range(of: "\"landmarks\"")!.lowerBound)

        let fresh = OwnLandmarkStore(root: scratch.root, mapID: "Chicago")
        #expect(fresh.list() == listed)
    }

    // MARK: Names

    @Test func namesAreTrimmedAndControlCharactersBecomeSpaces() throws {
        let scratch = Scratch()
        let store = OwnLandmarkStore(root: scratch.root, mapID: "Chicago")
        let trimmed = try store.addClicked(name: "  Tower \n", east: 0, north: 0, on: map)
        #expect(trimmed.name == "Tower")
        let controls = try store.addClicked(name: "a\tb\u{1}c", east: 0, north: 0, on: map)
        #expect(controls.name == "a b c")
        #expect(OwnLandmarkStore.cleanName("x\r\ny") == "x y")
        #expect(OwnLandmarkStore.cleanName("  \t") == nil)
        #expect(store.list().map(\.name) == ["Tower", "a b c"])
    }

    @Test func aLongNameIsCutToSixtyCharacters() throws {
        let scratch = Scratch()
        let store = OwnLandmarkStore(root: scratch.root, mapID: "Chicago")
        let long = String(repeating: "x", count: 70)
        let added = try store.addClicked(name: long, east: 0, north: 0, on: map)
        #expect(added.name.count == OwnLandmarkStore.maxNameLength)
        #expect(OwnLandmarkStore.cleanName(long)?.count == 60)
    }

    @Test func aWhitespaceOnlyNameIsRefusedAndNothingIsWritten() throws {
        let scratch = Scratch()
        let store = OwnLandmarkStore(root: scratch.root, mapID: "Chicago")
        #expect(throws: OwnLandmarkStore.StoreError.emptyName) { _ = try store.addClicked(name: " \n\t ", east: 0, north: 0, on: map) }
        #expect(throws: OwnLandmarkStore.StoreError.emptyName) {
            _ = try store.addTyped(name: "  ", point: CoordinateInput.Point(lat: 41.886, lon: -87.63, reading: .typed), on: map)
        }
        #expect(!FileManager.default.fileExists(atPath: store.file.path))
        #expect(store.list().isEmpty)
    }

    @Test func duplicateNamesAreAllowed() throws {
        let scratch = Scratch()
        let store = OwnLandmarkStore(root: scratch.root, mapID: "Chicago")
        let a = try store.addClicked(name: "Tower", east: 0, north: 0, on: map)
        let b = try store.addClicked(name: "Tower", east: 10, north: 10, on: map)
        #expect(a.id != b.id)
        #expect(store.list().map(\.name) == ["Tower", "Tower"])
    }

    // MARK: Extent

    @Test func pointsOffTheMapAreRefusedAndNothingIsWritten() throws {
        let scratch = Scratch()
        let store = OwnLandmarkStore(root: scratch.root, mapID: "Chicago")
        #expect(throws: OwnLandmarkStore.StoreError.outsideMap) { _ = try store.addClicked(name: "Far", east: 5000.5, north: 0, on: map) }
        #expect(throws: OwnLandmarkStore.StoreError.outsideMap) { _ = try store.addClicked(name: "NaN", east: .nan, north: 0, on: map) }
        #expect(throws: OwnLandmarkStore.StoreError.outsideMap) { _ = try store.addClicked(name: "Inf", east: 0, north: .infinity, on: map) }
        #expect(throws: OwnLandmarkStore.StoreError.outsideMap) {
            _ = try store.addTyped(name: "Far north", point: CoordinateInput.Point(lat: 42.885, lon: -87.635, reading: .typed), on: map)
        }
        #expect(!FileManager.default.fileExists(atPath: store.file.path))
        #expect(store.list().isEmpty)
    }

    @Test func theEdgesOfTheMapAreInside() throws {
        let scratch = Scratch()
        let store = OwnLandmarkStore(root: scratch.root, mapID: "Chicago")
        _ = try store.addClicked(name: "NE corner", east: 5000, north: 5000, on: map)
        _ = try store.addClicked(name: "SW corner", east: -5000, north: -5000, on: map)
        #expect(store.list().count == 2)
    }

    // MARK: Map without a real position

    @Test func aMapWithoutAPositionStoresClickedPointsWithoutCoordinates() throws {
        let scratch = Scratch()
        let store = OwnLandmarkStore(root: scratch.root, mapID: "Country")
        let added = try store.addClicked(name: "Hill", east: 4000, north: 4000, on: countryMap)
        #expect(added.lat == nil && added.lon == nil)
        let text = String(decoding: try bytes(store.file), as: UTF8.self)
        #expect(!text.contains("\"lat\""))
        #expect(!text.contains("\"lon\""))
        #expect(store.list() == [added])
    }

    @Test func aTypedPointOnAMapWithoutAPositionIsRefused() throws {
        let scratch = Scratch()
        let store = OwnLandmarkStore(root: scratch.root, mapID: "Country")
        #expect(throws: OwnLandmarkStore.StoreError.noPosition) {
            _ = try store.addTyped(name: "Nowhere", point: CoordinateInput.Point(lat: 0.001, lon: 0.001, reading: .typed), on: countryMap)
        }
        #expect(!FileManager.default.fileExists(atPath: store.file.path))
    }

    // MARK: Rename and delete

    @Test func renameAndDeleteWorkByID() throws {
        let scratch = Scratch()
        let store = OwnLandmarkStore(root: scratch.root, mapID: "Chicago")
        let a = try store.addClicked(name: "Tower", east: 0, north: 0, on: map)
        let b = try store.addClicked(name: "Pier", east: 100, north: 100, on: map)

        try store.rename(id: a.id, to: "  Old Tower  ")
        #expect(store.list().map(\.name) == ["Old Tower", "Pier"])
        #expect(store.list()[0].id == a.id)

        try store.delete(id: a.id)
        #expect(store.list() == [b])
        let fresh = OwnLandmarkStore(root: scratch.root, mapID: "Chicago")
        #expect(fresh.list() == [b])
    }

    @Test func anUnknownIDIsNotFoundAndWritesNothing() throws {
        let scratch = Scratch()
        let store = OwnLandmarkStore(root: scratch.root, mapID: "Chicago")
        let a = try store.addClicked(name: "Tower", east: 0, north: 0, on: map)
        let before = try bytes(store.file)
        #expect(throws: OwnLandmarkStore.StoreError.notFound) { try store.rename(id: UUID(), to: "Other") }
        #expect(throws: OwnLandmarkStore.StoreError.notFound) { try store.delete(id: UUID()) }
        #expect(try bytes(store.file) == before)
        #expect(store.list() == [a])
    }

    @Test func renameToAnEmptyNameIsRefused() throws {
        let scratch = Scratch()
        let store = OwnLandmarkStore(root: scratch.root, mapID: "Chicago")
        let a = try store.addClicked(name: "Tower", east: 0, north: 0, on: map)
        let before = try bytes(store.file)
        #expect(throws: OwnLandmarkStore.StoreError.emptyName) { try store.rename(id: a.id, to: " \n ") }
        #expect(try bytes(store.file) == before)
    }

    // MARK: Legacy fallback

    @Test func theLegacyFileIsListedUntilTheMapHasOneOfItsOwnAndIsNeverWritten() throws {
        let scratch = Scratch()
        let old = OwnLandmarkStore(root: scratch.root, mapID: "Chicago old")
        let oldTower = try old.addClicked(name: "Old tower", east: 0, north: 0, on: map)

        let store = OwnLandmarkStore(root: scratch.root, mapID: "Chicago", legacyMapID: "Chicago old")
        #expect(store.legacyFile == old.file)
        #expect(store.list() == [oldTower])

        let legacyBytes = try bytes(old.file)
        let legacyDate = try modified(old.file)
        let added = try store.addClicked(name: "New", east: 50, north: 50, on: map)
        #expect(store.list() == [oldTower, added])
        #expect(try bytes(old.file) == legacyBytes)
        #expect(try modified(old.file) == legacyDate)

        // Once the own file exists it wins: a later change to the legacy file does not show.
        _ = try old.addClicked(name: "Later", east: 60, north: 60, on: map)
        #expect(store.list() == [oldTower, added])
        #expect(OwnLandmarkStore(root: scratch.root, mapID: "Chicago").list() == [oldTower, added])
    }

    @Test func theSameLegacyIDGivesNoLegacyFile() throws {
        let scratch = Scratch()
        let store = OwnLandmarkStore(root: scratch.root, mapID: "Chicago", legacyMapID: "Chicago")
        #expect(store.legacyFile == nil)
        let none = OwnLandmarkStore(root: scratch.root, mapID: "Chicago")
        #expect(none.legacyFile == nil)
    }

    // MARK: Unreadable own file

    @Test func anUnreadableOwnFileListsEmptyAndIsNeverOverwritten() throws {
        let scratch = Scratch()
        let legacy = OwnLandmarkStore(root: scratch.root, mapID: "Chicago old")
        _ = try legacy.addClicked(name: "Old tower", east: 0, north: 0, on: map)
        let store = OwnLandmarkStore(root: scratch.root, mapID: "Chicago", legacyMapID: "Chicago old")

        let garbage = Data("this is not json {".utf8)
        try garbage.write(to: store.file)
        #expect(store.list().isEmpty)
        #expect(throws: OwnLandmarkStore.StoreError.unreadable) { _ = try store.addClicked(name: "New", east: 0, north: 0, on: map) }
        #expect(throws: OwnLandmarkStore.StoreError.unreadable) { try store.rename(id: UUID(), to: "New") }
        #expect(throws: OwnLandmarkStore.StoreError.unreadable) { try store.delete(id: UUID()) }
        #expect(try bytes(store.file) == garbage)
    }

    @Test func anotherFormatIsUnreadableAndIsNeverOverwritten() throws {
        let scratch = Scratch()
        let store = OwnLandmarkStore(root: scratch.root, mapID: "Chicago")
        let other = Data("{\"format\": \"gullfire-landmarks/2\", \"landmarks\": []}".utf8)
        try FileManager.default.createDirectory(at: scratch.root, withIntermediateDirectories: true)
        try other.write(to: store.file)
        #expect(store.list().isEmpty)
        #expect(throws: OwnLandmarkStore.StoreError.unreadable) { _ = try store.addTyped(name: "Pier", point: CoordinateInput.Point(lat: 41.886, lon: -87.63, reading: .typed), on: map) }
        #expect(throws: OwnLandmarkStore.StoreError.unreadable) { try store.delete(id: UUID()) }
        #expect(try bytes(store.file) == other)
    }

    // MARK: Maps and file names

    @Test func twoMapsOnOneRootStayApart() throws {
        let scratch = Scratch()
        let chicago = OwnLandmarkStore(root: scratch.root, mapID: "Chicago")
        let grand = OwnLandmarkStore(root: scratch.root, mapID: "Grand Canyon")
        _ = try chicago.addClicked(name: "Tower", east: 0, north: 0, on: map)
        #expect(chicago.list().count == 1)
        #expect(grand.list().isEmpty)
        #expect(chicago.file != grand.file)
    }

    @Test func aMapIDWithSlashOrColonGetsASafeFileName() throws {
        let scratch = Scratch()
        let store = OwnLandmarkStore(root: scratch.root, mapID: "Lake/Michigan:west")
        #expect(store.file.lastPathComponent == PlanStore.safeMapID("Lake/Michigan:west") + ".json")
        #expect(store.file.lastPathComponent == "Lake-Michigan-west.json")
        #expect(store.file.deletingLastPathComponent().standardizedFileURL == scratch.root.standardizedFileURL)
        _ = try store.addClicked(name: "Tower", east: 0, north: 0, on: map)
        #expect(try fileNames(in: scratch.root) == ["Lake-Michigan-west.json"])
    }

    @Test func noTemporaryFilesAreLeftBesideTheFile() throws {
        let scratch = Scratch()
        let store = OwnLandmarkStore(root: scratch.root, mapID: "Chicago")
        let a = try store.addClicked(name: "Tower", east: 0, north: 0, on: map)
        _ = try store.addTyped(name: "Pier", point: CoordinateInput.Point(lat: 41.886, lon: -87.63, reading: .typed), on: map)
        try store.rename(id: a.id, to: "Tall tower")
        try store.delete(id: a.id)
        #expect(try fileNames(in: scratch.root) == ["Chicago.json"])
    }
}
