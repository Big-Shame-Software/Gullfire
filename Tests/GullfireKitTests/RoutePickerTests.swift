import Testing
@testable import GullfireKit

@Suite("Route picker")
struct RoutePickerTests {
    /// The map's routes in C's order: Scenic, River, then the street routes. `current` is the index of the flying route.
    private func picker(current: Int = 0, extra: [RoutePicker.Item] = []) -> RoutePicker {
        let names: [(String, Double)] = [("Scenic", 9.8), ("River", 7.1), ("Street 1", 3.0), ("Street 2", 3.5),
                                         ("Street 3", 4.2), ("Street 4", 2.2)]
        let items = names.enumerated().map { offset, entry in
            RoutePicker.Item(name: entry.0, lengthKm: entry.1, section: RoutePicker.header, index: offset)
        }
        return RoutePicker(items: items + extra, current: current)
    }

    private func names(_ picker: RoutePicker) -> [String] {
        picker.visible.map(\.name)
    }

    // MARK: Filtering

    @Test func emptyFilterListsEveryRoute() {
        let p = picker()
        #expect(p.filter == "")
        #expect(names(p) == ["Scenic", "River", "Street 1", "Street 2", "Street 3", "Street 4"])
    }

    @Test func filterIgnoresCaseAndSpacesAndHyphens() {
        var p = picker()
        p.type("street3")
        #expect(names(p) == ["Street 3"])

        var spaced = picker()
        spaced.type("street 3")
        #expect(names(spaced) == ["Street 3"])

        var upper = picker()
        upper.type("RIV")
        #expect(names(upper) == ["River"])
    }

    @Test func filterMatchesWordPrefixesInOrder() {
        for typed in ["st3", "st 3", "s3", "street-3"] {
            var p = picker()
            p.type(typed)
            #expect(names(p) == ["Street 3"], "\(typed)")
        }
        var all = picker()
        all.type("st")
        #expect(names(all) == ["Street 1", "Street 2", "Street 3", "Street 4"])
        // Inside a word is not a prefix, and the words must come in order.
        var inside = picker()
        inside.type("tre")
        #expect(inside.visible.isEmpty)
        var reversed = picker()
        reversed.type("3 street")
        #expect(reversed.visible.isEmpty)
    }

    @Test func noMatchListsNothing() {
        var p = picker()
        p.type("zzz")
        #expect(p.visible.isEmpty)
        #expect(p.selected == nil)
        #expect(p.selection == 0)
    }

    @Test func deleteBackwardShortensTheFilterAndWidensTheList() {
        var p = picker()
        p.type("riverx")
        #expect(names(p).isEmpty)
        p.deleteBackward()
        #expect(p.filter == "river")
        #expect(names(p) == ["River"])
    }

    @Test func deleteBackwardOnAnEmptyFilterDoesNothing() {
        var p = picker()
        let before = p
        p.deleteBackward()
        #expect(p == before)
        #expect(p.filter == "")
    }

    // MARK: Selection

    @Test func selectionStartsOnTheFlyingRoute() {
        let p = picker(current: 2)
        #expect(p.selected?.name == "Street 1")
        #expect(p.selection == 2)
        #expect(p.current == 2)
    }

    @Test func selectionFallsToTheFirstMatchWhenTheFlyingRouteIsFilteredOut() {
        var p = picker(current: 0)
        p.type("riv")
        #expect(p.selected?.name == "River")
        #expect(p.selection == 0)
    }

    @Test func selectionStaysOnTheSameRouteWhileItIsStillListed() {
        var p = picker(current: 0)
        p.moveSelection(by: 3)
        #expect(p.selected?.name == "Street 2")
        p.type("s")
        #expect(p.selected?.name == "Street 2")
        p.type("treet")
        #expect(p.selected?.name == "Street 2")
    }

    @Test func selectionFallsToTheFirstMatchWhenItIsFilteredOut() {
        var p = picker(current: 0)
        p.moveSelection(by: 3)
        #expect(p.selected?.name == "Street 2")
        p.type("river")
        #expect(p.selected?.name == "River")
        #expect(p.selection == 0)
    }

    @Test func moveSelectionWrapsAtTheBottom() {
        var p = picker(current: 5)
        #expect(p.selected?.name == "Street 4")
        p.moveSelection(by: 1)
        #expect(p.selected?.name == "Scenic")
        #expect(p.selection == 0)
    }

    @Test func moveSelectionWrapsAtTheTop() {
        var p = picker(current: 0)
        p.moveSelection(by: -1)
        #expect(p.selected?.name == "Street 4")
        #expect(p.selection == 5)
    }

    @Test func moveSelectionStepsWithinTheFilteredList() {
        var p = picker(current: 0)
        p.type("street")
        #expect(p.selected?.name == "Street 1")
        p.moveSelection(by: 1)
        #expect(p.selected?.name == "Street 2")
        p.moveSelection(by: -2)
        #expect(p.selected?.name == "Street 4")
    }

    @Test func moveSelectionWithNoMatchDoesNothing() {
        var p = picker()
        p.type("zzz")
        let before = p
        p.moveSelection(by: 1)
        #expect(p == before)
    }

    // MARK: Window

    @Test func shortListShowsEveryRow() {
        #expect(picker().rowsShown == 0..<6)
    }

    @Test func longListKeepsTheSelectionInAWindowOfTwelveRows() {
        let items = (0..<20).map { RoutePicker.Item(name: "Route \($0)", lengthKm: 1, section: RoutePicker.header, index: $0) }
        var p = RoutePicker(items: items, current: 0)
        #expect(p.rowsShown == 0..<12)
        for _ in 0..<15 { p.moveSelection(by: 1) }
        #expect(p.selection == 15)
        #expect(p.rowsShown == 4..<16)
        p.moveSelection(by: -1)
        #expect(p.rowsShown == 4..<16, "a move inside the window does not scroll it")
        p.moveSelection(by: -10)
        #expect(p.selection == 4)
        #expect(p.rowsShown == 4..<16)
        p.moveSelection(by: -1)
        #expect(p.rowsShown == 3..<15, "moving above the window scrolls it up")
        // 3 - 6 wraps to 17, which is below the window: the window jumps down to keep 17 at its bottom row.
        p.moveSelection(by: -6)
        #expect(p.selection == 17)
        #expect(p.rowsShown == 6..<18)
        // 17 + 3 wraps to 0, back at the top.
        p.moveSelection(by: 3)
        #expect(p.selection == 0)
        #expect(p.rowsShown == 0..<12)
    }

    @Test func filteringShrinksTheWindowToTheMatches() {
        let items = (0..<20).map { RoutePicker.Item(name: "Route \($0)", lengthKm: 1, section: RoutePicker.header, index: $0) }
        var p = RoutePicker(items: items, current: 19)
        #expect(p.rowsShown == 8..<20)
        p.type("route 1")
        #expect(p.visible.count == 11)
        #expect(p.selected?.name == "Route 19")
        #expect(p.rowsShown == 0..<11)
    }

    // MARK: Rows and text

    @Test func rowMarksTheSelectionAndTheFlyingRoute() {
        var p = picker(current: 1)
        p.moveSelection(by: 1)
        // River flies (NOW) and is not selected; Street 1 is selected.
        let river = p.items[1]
        let street1 = p.items[2]
        #expect(p.row(for: river) == "  RIVER  7.1 KM   NOW")
        #expect(p.row(for: street1) == "▶ STREET 1  3.0 KM")
        #expect(p.row(for: p.items[0]) == "  SCENIC  9.8 KM")
    }

    @Test func rowMarksTheSelectedFlyingRouteWithBothMarks() {
        let p = picker(current: 0)
        #expect(p.row(for: p.items[0]) == "▶ SCENIC  9.8 KM   NOW")
    }

    @Test func rowLengthsAreOneDecimalPlace() {
        let p = picker()
        #expect(p.row(for: p.items[3]).hasSuffix("3.5 KM"))
    }

    @Test func headerFilterLineAndHintMatchTheSpec() {
        var p = picker()
        #expect(RoutePicker.header == "ROUTES")
        #expect(p.filterLine == "FILTER  _")
        p.type("ri")
        #expect(p.filterLine == "FILTER  ri_")
        #expect(RoutePicker.hintLine == "TYPE TO FILTER   ↑↓ CHOOSE   RETURN FLY   ESC CLOSE")
    }

    @Test func sectionsGroupTheListedRows() {
        let p = picker()
        #expect(p.sections.map(\.title) == ["ROUTES"])
        #expect(p.sections.first?.rows.map(\.position) == [0, 1, 2, 3, 4, 5])
    }

    @Test func aSecondSectionIsListedUnderItsOwnHeading() {
        let plan = RoutePicker.Item(name: "Canal", lengthKm: 1.0, section: "MY PLANS", index: 6)
        let p = picker(current: 0, extra: [plan])
        #expect(p.sections.map(\.title) == ["ROUTES", "MY PLANS"])
        #expect(p.sections.last?.rows.map(\.position) == [6])
        var filtered = p
        filtered.type("canal")
        #expect(filtered.sections.map(\.title) == ["MY PLANS"])
        #expect(filtered.announcement == "Canal, 1 of 1")
    }

    // MARK: Announcement

    @Test func announcementNamesTheSelectionAndItsPlace() {
        var p = picker(current: 1)
        #expect(p.announcement == "River, 2 of 6")
        p.moveSelection(by: 1)
        #expect(p.announcement == "Street 1, 3 of 6")
        p.type("street 3")
        #expect(p.announcement == "Street 3, 1 of 1")
    }

    @Test func announcementSaysWhenNothingMatches() {
        var p = picker()
        p.type("zzz")
        #expect(p.announcement == "No routes match")
    }

    // MARK: Choosing

    @Test func choosingReturnsTheSelectedItemsRouteIndex() {
        var p = picker(current: 0)
        p.type("street 2")
        #expect(p.selected?.index == 3)
    }

    @Test func emptyPickerHasNoSelection() {
        let p = RoutePicker(items: [], current: 0)
        #expect(p.selected == nil)
        #expect(p.announcement == "No routes match")
    }
}

@Suite("Route picker key")
struct PickerKeyTests {
    @Test func shiftCOpensThePicker() {
        #expect(PickerKey.opens(key: "c", shift: true, command: false, control: false, option: false))
        #expect(PickerKey.opens(key: "C", shift: true, command: false, control: false, option: false))
    }

    @Test func plainCDoesNotOpenThePicker() {
        #expect(!PickerKey.opens(key: "c", shift: false, command: false, control: false, option: false))
    }

    @Test func shiftCWithCommandControlOrOptionDoesNotOpenThePicker() {
        #expect(!PickerKey.opens(key: "c", shift: true, command: true, control: false, option: false))
        #expect(!PickerKey.opens(key: "c", shift: true, command: false, control: true, option: false))
        #expect(!PickerKey.opens(key: "c", shift: true, command: false, control: false, option: true))
    }

    @Test func otherKeysWithShiftDoNotOpenThePicker() {
        #expect(!PickerKey.opens(key: "w", shift: true, command: false, control: false, option: false))
    }
}

@Suite("Route picker, saved plans")
struct RoutePickerPlansTests {
    private func picker() -> RoutePicker {
        let routes = [RoutePicker.Item(name: "Scenic", lengthKm: 9.8, section: RoutePicker.header, index: 0),
                      RoutePicker.Item(name: "River", lengthKm: 7.1, section: RoutePicker.header, index: 1)]
        let plans = [RoutePicker.Item(name: "Canal", lengthKm: 1.04, section: RoutePicker.plansSection, index: 2),
                     RoutePicker.Item(name: "Pier", lengthKm: 2.5, section: RoutePicker.plansSection, index: 3)]
        return RoutePicker(items: routes + plans, current: 0)
    }

    @Test func plansSectionIsMyPlansAfterRoutes() {
        let p = picker()
        #expect(RoutePicker.plansSection == "MY PLANS")
        #expect(p.sections.map(\.title) == ["ROUTES", "MY PLANS"])
        #expect(p.row(for: p.sections[1].rows[0].item) == "  CANAL  1.0 KM")
    }

    @Test func theDeleteAskNeedsAPlanRowAndAnswersToReturnAndEsc() {
        var p = picker()
        let notAsked = p.askDelete(); #expect(!notAsked)           // a route is selected
        p.moveSelection(by: 2)            // Canal
        let asked = p.askDelete(); #expect(asked)
        #expect(p.deleteAsking?.name == "Canal")
        p.cancelDelete()
        #expect(p.deleteAsking == nil)
        let askedAgain = p.askDelete(); #expect(askedAgain)
        let confirmed = p.confirmDelete(); #expect(confirmed?.name == "Canal")
        #expect(p.deleteAsking == nil)
        let again = p.confirmDelete(); #expect(again == nil)
    }

    @Test func theDeleteAskFreezesTheListAndSpeaksTheQuestion() {
        var p = picker()
        p.moveSelection(by: 3)
        let asked = p.askDelete(); #expect(asked)
        p.type("x"); p.deleteBackward(); p.moveSelection(by: -1)
        #expect(p.filter == "" && p.selected?.name == "Pier")
        #expect(p.deleteAskLines?.first == "MOVE \"PIER\" TO THE TRASH?")
        #expect(p.announcement.contains("Move Pier to the Trash"))
    }

    @Test func theHintLineIsUnchanged() {
        #expect(RoutePicker.hintLine == "TYPE TO FILTER   ↑↓ CHOOSE   RETURN FLY   ESC CLOSE")
    }
}
