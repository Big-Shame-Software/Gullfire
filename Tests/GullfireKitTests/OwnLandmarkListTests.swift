import Foundation
import Testing
@testable import GullfireKit

/// P1b (D-0111): the start screen's LANDMARKS list. The list's keys, clicks, typed text and stage changes; the screen labels;
/// the list's own labels in the package's label set; and that own landmarks survive a restart.
@Suite("Own landmark list (P1b)")
struct OwnLandmarkListTests {
    /// A fresh temporary root, removed when the test ends.
    private final class Scratch {
        let root: URL
        init() {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("gullfire-landmark-list-tests-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: root) }
    }

    /// A real-position map: origin at New York's Times Square area, a 10 km square.
    private let map = LandmarkMap(origin: .init(lon: -73.98, lat: 40.75),
                                  extent: .init(minEast: -5000, maxEast: 5000, minNorth: -5000, maxNorth: 5000))
    /// A map with no real position (the placeholder origin 0,0), 8 km square.
    private let countryMap = LandmarkMap(origin: .init(lon: 0, lat: 0),
                                         extent: .init(minEast: 0, maxEast: 8000, minNorth: 0, maxNorth: 8000))

    /// An own landmark with the given name, at a point in local metres.
    private func landmark(_ name: String, east: Double = 0, north: Double = 0) -> OwnLandmark {
        OwnLandmark(id: UUID(), name: name, east: east, north: north, lat: nil, lon: nil, source: .click)
    }

    /// A fixed-height obstacle source, for the label height tests.
    private struct FixedHeight: ObstacleSource {
        let value: Float
        func height(east: Double, north: Double) -> Float { value }
    }

    /// A list on the real map, with one landmark named "Tower" selected, ready for keys.
    private func listWithOne() -> OwnLandmarkList {
        OwnLandmarkList(items: [landmark("Tower")], map: map)
    }

    /// A list on the real map, in the coordinates stage with the text typed.
    private func coordinatesList(_ text: String) -> OwnLandmarkList {
        var list = OwnLandmarkList(items: [], map: map)
        _ = list.handle(.text("a"))
        _ = list.handle(.text(text))
        return list
    }

    // MARK: Selection and browsing

    @Test func aNewListSelectsRowZeroAndAnEmptyOneSelectsNothing() {
        let list = OwnLandmarkList(items: [landmark("A"), landmark("B"), landmark("C")], map: map)
        #expect(list.selected == 0)
        #expect(list.selectedLandmark?.name == "A")
        #expect(list.stage == .browsing)

        let empty = OwnLandmarkList(items: [], map: map)
        #expect(empty.selected == nil)
        #expect(empty.selectedLandmark == nil)
        #expect(empty.stage == .browsing)
    }

    @Test func upAndDownMoveTheSelectionAndClampAtBothEnds() {
        var list = OwnLandmarkList(items: [landmark("A"), landmark("B"), landmark("C")], map: map)
        do { let r = list.handle(.up) == .none; #expect(r) }
        #expect(list.selected == 0)
        do { let r = list.handle(.down) == .none; #expect(r) }
        #expect(list.selected == 1)
        do { let r = list.handle(.down) == .none; #expect(r) }
        #expect(list.selected == 2)
        do { let r = list.handle(.down) == .none; #expect(r) }
        #expect(list.selected == 2)
        #expect(list.selectedLandmark?.name == "C")
        do { let r = list.handle(.up) == .none; #expect(r) }
        #expect(list.selected == 1)
        do { let r = list.handle(.up) == .none; #expect(r) }
        do { let r = list.handle(.up) == .none; #expect(r) }
        #expect(list.selected == 0)
    }

    @Test func escapeAndLCloseTheListAndReturnDoesNothingWhileBrowsing() {
        var list = listWithOne()
        do { let r = list.handle(.escape) == .close; #expect(r) }
        do { let r = list.handle(.text("l")) == .close; #expect(r) }
        do { let r = list.handle(.text("L")) == .close; #expect(r) }
        do { let r = list.handle(.returnKey) == .none; #expect(r) }
        #expect(list.stage == .browsing)
    }

    @Test func otherLettersDoNothingWhileBrowsing() {
        var list = listWithOne()
        do { let r = list.handle(.text("x")) == .none; #expect(r) }
        do { let r = list.handle(.text("9")) == .none; #expect(r) }
        #expect(list.stage == .browsing)
        #expect(list.text == "")
        #expect(list.note == nil)
    }

    // MARK: Clicks

    @Test func aClickInsideTheMapNamesThePointWithTheDefaultName() {
        var list = OwnLandmarkList(items: [], map: map)
        do { let r = list.click(east: 1000, north: -500); #expect(r) }
        #expect(list.stage == .naming(east: 1000, north: -500))
        #expect(list.text == list.defaultName())
        #expect(list.text == "Landmark 1")
        #expect(list.isTyping)
        #expect(list.pendingPoint?.east == 1000 && list.pendingPoint?.north == -500)
    }

    @Test func theDefaultNameIsTheLowestUnusedNumberIgnoringCase() {
        let list = OwnLandmarkList(items: [landmark("landmark 1"), landmark("Landmark 2")], map: map)
        #expect(list.defaultName() == "Landmark 3")

        var clicked = list
        do { let r = clicked.click(east: 0, north: 0); #expect(r) }
        #expect(clicked.text == "Landmark 3")
    }

    @Test func aClickOutsideTheMapOrANaNClickIsRefusedAndChangesNothing() {
        var list = OwnLandmarkList(items: [], map: map)
        do { let r = !list.click(east: 6000, north: 0); #expect(r) }
        #expect(list.note == CoordinateInput.Refusal.outsideMap.message)
        #expect(list.stage == .browsing)

        do { let r = !list.click(east: .nan, north: 0); #expect(r) }
        #expect(list.note == CoordinateInput.Refusal.outsideMap.message)
        #expect(list.stage == .browsing)
        #expect(list.text == "")
    }

    @Test func aSecondClickWhileNamingMovesThePointAndKeepsTheTypedText() {
        var list = OwnLandmarkList(items: [], map: map)
        do { let r = list.click(east: 1000, north: -500); #expect(r) }
        _ = list.handle(.text(" Tower"))
        #expect(list.text == "Landmark 1 Tower")

        do { let r = list.click(east: 200, north: 300); #expect(r) }
        #expect(list.stage == .naming(east: 200, north: 300))
        #expect(list.text == "Landmark 1 Tower")
        #expect(list.pendingPoint?.east == 200 && list.pendingPoint?.north == 300)
    }

    // MARK: Naming a clicked point

    @Test func typingAppendsAndTheNameIsCutAtSixtyCharacters() {
        var list = OwnLandmarkList(items: [], map: map)
        do { let r = list.click(east: 100, north: 200); #expect(r) }
        _ = list.handle(.text(String(repeating: "x", count: 70)))
        // "Landmark 1" (10 characters) plus the typed x's, cut to 60 characters.
        #expect(list.text == "Landmark 1" + String(repeating: "x", count: 50))
        #expect(list.text.count == OwnLandmarkStore.maxNameLength)
        do { let r = list.handle(.returnKey) == .addClicked(name: "Landmark 1" + String(repeating: "x", count: 50), east: 100, north: 200); #expect(r) }
    }

    @Test func deleteBackwardRemovesOneCharacter() {
        var list = OwnLandmarkList(items: [], map: map)
        do { let r = list.click(east: 100, north: 200); #expect(r) }
        #expect(list.text == "Landmark 1")
        do { let r = list.handle(.deleteBackward) == .none; #expect(r) }
        #expect(list.text == "Landmark ")
        do { let r = list.handle(.deleteBackward) == .none; #expect(r) }
        #expect(list.text == "Landmark")
    }

    @Test func returnSavesTheCleanedClickedName() {
        var list = OwnLandmarkList(items: [], map: map)
        do { let r = list.click(east: 100, north: 200); #expect(r) }
        _ = list.handle(.deleteBackward)
        #expect(list.text == "Landmark ")
        do { let r = list.handle(.returnKey) == .addClicked(name: "Landmark", east: 100, north: 200); #expect(r) }
    }

    @Test func anAllSpacesNameIsRefusedWithANote() {
        var list = OwnLandmarkList(items: [], map: map)
        do { let r = list.click(east: 100, north: 200); #expect(r) }
        for _ in 0..<10 { _ = list.handle(.deleteBackward) }
        #expect(list.text == "")
        do { let r = list.handle(.returnKey) == .none; #expect(r) }
        #expect(list.note == "Type a name.")
        #expect(list.stage == .naming(east: 100, north: 200))

        _ = list.handle(.text("   "))
        do { let r = list.handle(.returnKey) == .none; #expect(r) }
        #expect(list.note == "Type a name.")
        #expect(list.stage == .naming(east: 100, north: 200))
    }

    @Test func escapeGoesBackToBrowsingWithNoText() {
        var list = OwnLandmarkList(items: [landmark("Tower")], map: map)
        do { let r = list.click(east: 100, north: 200); #expect(r) }
        do { let r = list.handle(.escape) == .none; #expect(r) }
        #expect(list.stage == .browsing)
        #expect(list.text == "")
        #expect(list.note == nil)
        #expect(!list.isTyping)
    }

    @Test func clicksDuringOtherStagesAreIgnored() {
        // Coordinates being typed.
        var typing = coordinatesList("40.7527, -73.9772")
        let typingBefore = typing
        do { let r = !typing.click(east: 100, north: 200); #expect(r) }
        #expect(typing == typingBefore)

        // Renaming.
        var renaming = listWithOne()
        _ = renaming.handle(.text("r"))
        let renamingBefore = renaming
        do { let r = !renaming.click(east: 100, north: 200); #expect(r) }
        #expect(renaming == renamingBefore)
        #expect(renaming.stage == .renaming(renamingBefore.selectedLandmark!.id))

        // Confirming a delete.
        var deleting = listWithOne()
        _ = deleting.handle(.deleteBackward)
        let deletingBefore = deleting
        do { let r = !deleting.click(east: 100, north: 200); #expect(r) }
        #expect(deleting == deletingBefore)
    }

    // MARK: Typed coordinates

    @Test func theAKeyOpensTheCoordinatesStageEmptyAndTyping() {
        var list = OwnLandmarkList(items: [], map: map)
        do { let r = list.handle(.text("a")) == .none; #expect(r) }
        #expect(list.stage == .coordinates)
        #expect(list.text == "")
        #expect(list.isTyping)
        #expect(list.previewLine == nil)
        #expect(list.entryLine == "WHERE  _")
    }

    @Test func thePreviewShowsTheReadingForEachKindOfInput() {
        var list = coordinatesList("40.7527, -73.9772")
        #expect(list.previewLine == "40.75270, -73.97720")

        var reversed = coordinatesList("-73.9772,40.7527")
        #expect(reversed.previewLine == "40.75270, -73.97720 · Read as longitude, latitude")

        var centre = coordinatesList("https://maps.apple.com/?ll=40.7527,-73.9772")
        #expect(centre.previewLine == "40.75270, -73.97720 · Map centre")

        var lookup = coordinatesList("maps.app.goo.gl/x")
        #expect(lookup.previewLine == CoordinateInput.Refusal.lookup.message)
        do { let r = lookup.handle(.returnKey) == .none; #expect(r) }
        #expect(lookup.note == CoordinateInput.Refusal.lookup.message)
        #expect(lookup.stage == .coordinates)
    }

    @Test func aRefusedReturnShowsItsMessageAndStaysInCoordinates() {
        var list = coordinatesList("95, 200")
        do { let r = list.handle(.returnKey) == .none; #expect(r) }
        #expect(list.note == CoordinateInput.Refusal.range.message)
        #expect(list.stage == .coordinates)
        #expect(list.text == "95, 200")
    }

    @Test func aGoodReturnGoesOnToNamingTheTypedPoint() {
        var list = coordinatesList("40.7527, -73.9772")
        do { let r = list.handle(.returnKey) == .none; #expect(r) }
        let point = CoordinateInput.Point(lat: 40.7527, lon: -73.9772, reading: .typed)
        #expect(list.stage == .namingTyped(point))
        #expect(list.text == list.defaultName())
        #expect(list.text == "Landmark 1")
        #expect(list.previewLine == "40.75270, -73.97720")
        #expect(list.isTyping)

        // The point is about 236 m east and 299 m north of the map origin.
        let pending = list.pendingPoint
        #expect(pending != nil)
        #expect(abs((pending?.east ?? .nan) - 236.1) < 1)
        #expect(abs((pending?.north ?? .nan) - 298.5) < 1)

        do { let r = list.handle(.returnKey) == .addTyped(name: "Landmark 1", point: point); #expect(r) }
    }

    @Test func typingLettersInCoordinatesIsText() {
        var list = OwnLandmarkList(items: [], map: map)
        _ = list.handle(.text("a"))
        _ = list.handle(.text("a"))
        _ = list.handle(.text("r"))
        _ = list.handle(.text("l"))
        #expect(list.stage == .coordinates)
        #expect(list.text == "arl")
    }

    @Test func theAKeyOnAMapWithoutAPositionIsRefusedAndStaysBrowsing() {
        var list = OwnLandmarkList(items: [], map: countryMap)
        do { let r = list.handle(.text("a")) == .none; #expect(r) }
        #expect(list.stage == .browsing)
        #expect(list.note == CoordinateInput.Refusal.noPosition.message)
    }

    @Test func aClickStillWorksOnAMapWithoutAPosition() {
        var list = OwnLandmarkList(items: [], map: countryMap)
        _ = list.handle(.text("a"))
        do { let r = list.click(east: 4000, north: 4000); #expect(r) }
        #expect(list.stage == .naming(east: 4000, north: 4000))
    }

    // MARK: Renaming and deleting

    @Test func rKeyRenamesTheSelectedLandmark() {
        var list = OwnLandmarkList(items: [landmark("Tower"), landmark("Pier")], map: map)
        _ = list.handle(.down)
        let pier = list.selectedLandmark!
        do { let r = list.handle(.text("r")) == .none; #expect(r) }
        #expect(list.stage == .renaming(pier.id))
        #expect(list.text == "Pier")
        do { let r = list.handle(.returnKey) == .rename(id: pier.id, name: "Pier"); #expect(r) }
    }

    @Test func rKeyWithNoItemsDoesNothing() {
        var list = OwnLandmarkList(items: [], map: map)
        do { let r = list.handle(.text("r")) == .none; #expect(r) }
        #expect(list.stage == .browsing)
        #expect(list.text == "")
    }

    @Test func deleteBackwardAsksAboutTheSelectedLandmarkAndReturnDeletesIt() {
        var list = OwnLandmarkList(items: [landmark("Old tower")], map: map)
        let tower = list.selectedLandmark!
        do { let r = list.handle(.deleteBackward) == .none; #expect(r) }
        #expect(list.stage == .confirmingDelete(tower.id))
        #expect(list.confirmLine == "DELETE \"OLD TOWER\"?")
        do { let r = list.handle(.returnKey) == .delete(id: tower.id); #expect(r) }
    }

    @Test func escapeKeepsTheLandmarkWhenDeleteIsAsked() {
        var list = listWithOne()
        _ = list.handle(.deleteBackward)
        do { let r = list.handle(.escape) == .none; #expect(r) }
        #expect(list.stage == .browsing)
        #expect(list.confirmLine == nil)
    }

    // MARK: After the store's call

    @Test func savedReturnsToBrowsingAndSelectsTheGivenLandmark() {
        var list = OwnLandmarkList(items: [landmark("A")], map: map)
        _ = list.click(east: 100, north: 100)
        let added = landmark("New")
        list.saved(items: [landmark("A"), added], select: added.id)
        #expect(list.stage == .browsing)
        #expect(list.text == "")
        #expect(list.note == nil)
        #expect(list.selected == 1)
    }

    @Test func savedAfterADeleteOfTheLastRowSelectsTheNewLastRow() {
        let a = landmark("A"), b = landmark("B"), c = landmark("C")
        var list = OwnLandmarkList(items: [a, b, c], map: map)
        _ = list.handle(.down)
        _ = list.handle(.down)
        #expect(list.selected == 2)
        list.saved(items: [a, b])
        #expect(list.selected == 1)
        #expect(list.selectedLandmark == b)
    }

    @Test func savedWithNoItemsSelectsNothing() {
        var list = listWithOne()
        list.saved(items: [])
        #expect(list.selected == nil)
        #expect(list.items.isEmpty)
    }

    @Test func aFailedStoreCallShowsItsMessageAndKeepsTheStage() {
        var list = OwnLandmarkList(items: [], map: map)
        do { let r = list.click(east: 100, north: 200); #expect(r) }
        list.failed(OwnLandmarkStore.StoreError.unreadable)
        #expect(list.note == OwnLandmarkList.message(for: OwnLandmarkStore.StoreError.unreadable))
        #expect(list.note == "This map's landmarks file can't be read, so it is left as it is.")
        #expect(list.stage == .naming(east: 100, north: 200))
    }

    // MARK: What the screen shows

    @Test func helpLinesAreNonEmptyForEveryStage() {
        let browsing = listWithOne()

        var naming = OwnLandmarkList(items: [], map: map)
        _ = naming.click(east: 100, north: 200)

        let coordinates = coordinatesList("")

        var namingTyped = coordinatesList("40.7527, -73.9772")
        _ = namingTyped.handle(.returnKey)

        var renaming = listWithOne()
        _ = renaming.handle(.text("r"))

        var deleting = listWithOne()
        _ = deleting.handle(.deleteBackward)

        for list in [browsing, naming, coordinates, namingTyped, renaming, deleting] {
            #expect(!list.helpLines.isEmpty)
        }
    }

    @Test func browsingHelpMentionsItsKeys() {
        let lines = listWithOne().helpLines.joined(separator: "\n")
        #expect(lines.contains("CLICK THE MAP"))
        #expect(lines.contains("A TYPE OR PASTE"))
        #expect(lines.contains("R RENAME"))
        #expect(lines.contains("DELETE"))
        #expect(lines.contains("L OR ESC"))
    }

    // MARK: Labels

    @Test func aTownLandmarkSitsFiftyMetresUpAtAnyPoint() {
        #expect(OwnLandmarkLabel.anchorHeightM(east: 0, north: 0, terrain: nil) == 50)
        #expect(OwnLandmarkLabel.anchorHeightM(east: -4000, north: 3000, terrain: nil) == 50)
    }

    @Test func aCountryLandmarkSitsAboveTheGroundThere() {
        let ground = FixedHeight(value: 812.5)
        #expect(OwnLandmarkLabel.anchorHeightM(east: 100, north: 100, terrain: ground) == 862.5)
    }

    @Test func aNonFiniteGroundGivesFiftyMetres() {
        #expect(OwnLandmarkLabel.anchorHeightM(east: 0, north: 0, terrain: FixedHeight(value: .nan)) == 50)
        #expect(OwnLandmarkLabel.anchorHeightM(east: 0, north: 0, terrain: FixedHeight(value: .infinity)) == 50)
    }

    @Test func ownLandmarksAreAddedAfterTheBuiltInOnesInTheirStyle() {
        let built = [Labels.Landmark(name: "Tower", e: 10, n: 20, heightM: 300),
                     Labels.Landmark(name: "Bridge", e: -10, n: -20, heightM: 40)]
        let base = LabelSet(labels: nil, landmarks: built, excluded: [])
        let own = [landmark("Pier 9", east: 500, north: 600), landmark("cafe", east: -700, north: 800)]
        let set = base.addingOwn(own, terrain: nil)

        #expect(set.landmarks.count == 4)
        #expect(set.landmarks[0] == base.landmarks[0])
        #expect(set.landmarks[1] == base.landmarks[1])
        #expect(set.landmarks[2] == LabelSet.Item(text: "PIER 9", key: "Pier 9", e: 500, n: 600, heightM: 50))
        #expect(set.landmarks[3] == LabelSet.Item(text: "CAFE", key: "cafe", e: -700, n: 800, heightM: 50))
    }

    @Test func anOwnLandmarkNamedOnTheExclusionListIsStillAdded() {
        let built = [Labels.Landmark(name: "Tower", e: 10, n: 20, heightM: 300)]
        let base = LabelSet(labels: nil, landmarks: built, excluded: ["Tower"])
        #expect(base.landmarks.isEmpty)

        let set = base.addingOwn([landmark("Tower", east: 30, north: 40)], terrain: nil)
        #expect(set.landmarks == [LabelSet.Item(text: "TOWER", key: "Tower", e: 30, n: 40, heightM: 50)])
    }

    @Test func addingNoOwnLandmarksGivesTheSameLandmarks() {
        let built = [Labels.Landmark(name: "Tower", e: 10, n: 20, heightM: 300)]
        let base = LabelSet(labels: nil, landmarks: built, excluded: [])
        #expect(base.addingOwn([], terrain: nil).landmarks == base.landmarks)
        // The merged set is a new set of names (review finding 5): its id differs from the package's.
        #expect(base.addingOwn([], terrain: nil).id != base.id)
    }

    // MARK: Restart

    @Test func ownLandmarksSurviveARestart() throws {
        let scratch = Scratch()
        let store = OwnLandmarkStore(root: scratch.root, mapID: "Times Square")
        let clicked = try store.addClicked(name: "Clicked spot", east: 1200, north: -300, on: map)
        let typed = try store.addTyped(name: "Typed spot", point: CoordinateInput.Point(lat: 40.7527, lon: -73.9772, reading: .typed), on: map)

        let restarted = OwnLandmarkStore(root: scratch.root, mapID: "Times Square")
        let list = OwnLandmarkList(items: restarted.list(), map: map)
        #expect(list.items.map(\.id) == [clicked.id, typed.id])
        #expect(list.items.map(\.name) == ["Clicked spot", "Typed spot"])
        #expect(list.items == [clicked, typed])
        #expect(list.selectedLandmark == clicked)
    }
}
