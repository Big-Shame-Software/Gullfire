import Testing
@testable import GullfireKit

@Suite("Key legend")
struct KeyLegendTests {
    @Test func legendNamesExactlyTheKeysTheHandlerAnswersTo() {
        #expect(KeyLegend.namedKeys.subtracting(KeyLegend.heldKeys) == KeyLegend.actionKeys.union(["shift", "ctrl"]))
    }

    @Test func handFlyingKeysAreMarkedManualOnly() {
        let fly = KeyLegend.groups.first { $0.title == "FLY" }?.entries ?? []
        // J (mouse flight on/off) is in FLY but is a toggle, not a hand-flying control.
        let handControls = fly.filter { $0.key != "J" }
        let mouseToggle = fly.filter { $0.key == "J" }
        let handsMarked = handControls.allSatisfy(\.manualOnly)
        let toggleUnmarked = mouseToggle.allSatisfy { !$0.manualOnly }
        #expect(handsMarked)
        #expect(mouseToggle.count == 1)
        #expect(toggleUnmarked)
        let others = KeyLegend.groups.filter { $0.title != "FLY" }.flatMap(\.entries)
        #expect(others.allSatisfy { !$0.manualOnly })
    }

    @Test func newHeightMouseAndEndlessKeysAreActionKeys() {
        #expect(KeyLegend.actionKeys.contains("t"))
        #expect(KeyLegend.actionKeys.contains("v"))
        #expect(KeyLegend.actionKeys.contains("j"))
        #expect(KeyLegend.actionKeys.contains("u"))
        #expect(!KeyLegend.actionKeys.contains("i"))   // I (pick a street) is gone (M2a)
    }

    @Test func newHeightMouseAndEndlessKeysAreNamedInTheLegend() {
        let names = KeyLegend.namedKeys
        #expect(names.contains("t"))
        #expect(names.contains("v"))
        #expect(names.contains("j"))
        #expect(names.contains("u"))
        let flight = KeyLegend.groups.first { $0.title == "FLIGHT" }
        #expect(flight?.entries.contains { $0.key == "T V" && $0.label == "HEIGHT" } == true)
        #expect(flight?.entries.contains { $0.key == "U" && $0.label == "ENDLESS" && !$0.manualOnly } == true)
        #expect(flight?.entries.contains { $0.key == "I" } == false)
        let fly = KeyLegend.groups.first { $0.title == "FLY" }
        #expect(fly?.entries.contains { $0.key == "J" && $0.label == "MOUSE" } == true)
    }

    @Test func gliderRowIsHiddenWithoutAModel() {
        let without = KeyLegend.groups(glider: false).flatMap(\.entries).map(\.key)
        let with = KeyLegend.groups(glider: true).flatMap(\.entries).map(\.key)
        #expect(!without.contains("G"))
        #expect(with.contains("G"))
        #expect(with.count == without.count + 1)
    }

    /// The C row says what C does (D1 A): it names the next route, not just the word ROUTE.
    @Test func cRowSaysItGoesToTheNextRoute() {
        let flight = KeyLegend.groups.first { $0.title == "FLIGHT" }
        #expect(flight?.entries.first { $0.key == "C" }?.label == "NEXT ROUTE")
    }

    /// The Shift-C row sits directly after the C row, and its key is the one PickerKey answers to.
    @Test func shiftCRowIsRightAfterC() {
        let flight = KeyLegend.groups.first { $0.title == "FLIGHT" }?.entries ?? []
        let c = flight.firstIndex { $0.key == "C" }
        #expect(c != nil)
        #expect(c.map { flight[$0 + 1] } == KeyLegend.Entry(key: "SHIFT C", label: "PICK ROUTE", manualOnly: false))
    }

    @Test func noKeyIsBothHeldAndAction() {
        #expect(KeyLegend.heldKeys.isDisjoint(with: KeyLegend.actionKeys))
    }

    @Test func zPausesAndIsListedAfterSpace() {
        #expect(KeyLegend.actionKeys.contains("z"))
        #expect(KeyLegend.namedKeys.contains("z"))
        let flight = KeyLegend.groups.first { $0.title == "FLIGHT" }?.entries ?? []
        let space = flight.firstIndex { $0.key == "SPACE" }
        #expect(space != nil)
        #expect(space.map { flight[$0 + 1] } == KeyLegend.Entry(key: "Z", label: "PAUSE", manualOnly: false))
    }

    @Test func pauseKeyIsPlainZOnly() {
        #expect(PauseKey.isPauseKey("z"))
        #expect(PauseKey.isPauseKey("Z"))
        #expect(!PauseKey.isPauseKey("l"))
        #expect(PauseKey.pauses(key: "z", command: false, control: false, option: false))
        #expect(!PauseKey.pauses(key: "z", command: true, control: false, option: false))
        #expect(!PauseKey.pauses(key: "z", command: false, control: true, option: false))
        #expect(!PauseKey.pauses(key: "z", command: false, control: false, option: true))
    }
}

@Suite("Start Screen (⌘O, was Choose Map)")
struct ChooseMapTests {
    @Test func shortcutIsCommandOAndIsListedInTheKeyList() {
        #expect(ChooseMap.shortcutKey == "o")
        #expect(KeyLegend.chooseMapKey == "⌘O")
        let flight = KeyLegend.groups(glider: false).first { $0.title == "FLIGHT" }
        #expect(flight?.entries.contains { $0.key == "⌘O" && $0.label == "START SCREEN" && !$0.manualOnly } == true)
        // It is a menu shortcut, so the flight view's key handler does not answer to ⌘O. (Plain O is Loop, 1.5: it is an action
        // key, and `LoopKey` consumes it with ⌘, ⌃ or ⌥ so the menu alone sees ⌘O; see `LoopKeyTests`.)
        #expect(!KeyLegend.heldKeys.contains("o"))
        #expect(!LoopKey.toggles(key: "o", command: true, control: false, option: false))
    }

    @Test func keyListHidesTheRowWithOneMap() {
        let one = KeyLegend.groups(glider: false, chooseMap: false).flatMap(\.entries).map(\.key)
        let two = KeyLegend.groups(glider: false, chooseMap: true).flatMap(\.entries).map(\.key)
        #expect(!one.contains("⌘O"))
        #expect(two.contains("⌘O"))
        #expect(two.count == one.count + 1)
    }

    @Test func commandIsEnabledWheneverThereIsAMap() {
        // S1a: in flight it opens the start screen; on the start screen it goes to the MAP field. One map is enough.
        #expect(ChooseMap.isAvailable(mapCount: 1))
        #expect(ChooseMap.isAvailable(mapCount: 4))
        #expect(!ChooseMap.isAvailable(mapCount: 0))
    }

    @Test func theMenuItemIsStartScreen() {
        #expect(ChooseMap.menuTitle == "Start Screen…")
    }
}

@Suite("Choose Map availability")
@MainActor
struct ChooseMapAvailabilityTests {
    @Test func followsTheRuleAsTheWindowStateChanges() {
        let state = ChooseMapAvailability()
        #expect(!state.isAvailable)                                  // nothing known yet
        state.update(mapCount: 1)
        #expect(state.isAvailable)                                   // one map: the start screen is there to open
        state.update(mapCount: 0)
        #expect(!state.isAvailable)                                  // no map found: the empty state, nothing to open
    }
}

@Suite("Endless flight and the mouse")
struct ModeExclusionTests {
    @Test func turningEndlessOnGivesTheMouseBack() {
        #expect(ModeExclusion.givesBackMouse(endlessTurningOn: true, mouseOn: true))
        #expect(!ModeExclusion.givesBackMouse(endlessTurningOn: true, mouseOn: false))
        #expect(!ModeExclusion.givesBackMouse(endlessTurningOn: false, mouseOn: true))   // U turning endless off leaves the mouse alone
    }

    @Test func takingTheMouseLeavesEndless() {
        #expect(ModeExclusion.leavesEndless(mouseTurningOn: true, endlessOn: true))
        #expect(!ModeExclusion.leavesEndless(mouseTurningOn: true, endlessOn: false))
        #expect(!ModeExclusion.leavesEndless(mouseTurningOn: false, endlessOn: true))
    }
}

@Suite("Save Plan")
struct SavePlanKeyTests {
    @Test func shortcutIsCommandSAndIsListedInTheFlightGroupBesideChooseMap() {
        #expect(SavePlan.shortcutKey == "s")
        #expect(KeyLegend.savePlanKey == "⌘S")
        let flight = KeyLegend.groups(glider: false).first { $0.title == "FLIGHT" }
        #expect(flight?.entries.contains { $0.key == "⌘S" && $0.label == "SAVE PLAN" && !$0.manualOnly } == true)
        // Not in the PLAN group: that group lists the plan keys the flight view answers to.
        #expect(KeyLegend.groups(glider: false).first { $0.title == "PLAN" }?.entries.contains { $0.key == "⌘S" } == false)
        // A menu shortcut, not a flight key: plain S is still pitch, and the key handler has no action for it.
        #expect(KeyLegend.heldKeys.contains("s"))
        #expect(!KeyLegend.actionKeys.contains("s"))
        #expect(KeyLegend.namedKeys.contains("s"))   // from the W S row, not from the ⌘S row
        // The row stays with one map installed (Save Plan does not depend on the map count).
        let one = KeyLegend.groups(glider: false, chooseMap: false).flatMap(\.entries).map(\.key)
        #expect(one.contains("⌘S"))
    }
}

@Suite("Controller legend names")
struct PadLegendTests {
    private static var allEntries: [KeyLegend.Entry] { KeyLegend.groups.flatMap(\.entries) }

    /// With no controller, every row reads exactly as the legend has always drawn it.
    @Test func rowTextWithoutAPadIsTheOldFormat() {
        for entry in Self.allEntries {
            #expect(KeyLegend.rowText(entry, pad: false, idle: false) == "\(entry.key)  \(entry.label)")
            #expect(KeyLegend.rowText(entry, pad: false, idle: true) == "\(entry.key)  \(entry.label)  (MANUAL ONLY)")
        }
    }

    /// With a DualSense exactly the 14 named rows get a bracket; every other row is unchanged.
    @Test func onlyTheNamedRowsGetABracketWithAPad() {
        let names = KeyLegend.padNames
        #expect(names.count == 14)
        for key in names.keys {
            #expect(Self.allEntries.contains { $0.key == key }, "\(key) is not a legend row")
        }
        for entry in Self.allEntries {
            let plain = KeyLegend.rowText(entry, pad: false, idle: false)
            let padded = KeyLegend.rowText(entry, pad: true, idle: false)
            if let name = names[entry.key] {
                #expect(padded == "\(plain)  [\(name)]")
            } else {
                #expect(padded == plain)
            }
        }
    }

    /// Each action the controller presses is named on a legend row, so the legend shows where each button goes.
    @Test func everyControllerActionIsNamedOnItsLegendRow() {
        for (button, action) in PadMapping.actions {
            let row = Self.allEntries.first { entry in
                let parts = entry.key.split(separator: " ").map { part -> String in
                    part == "SPACE" ? "space" : part == "TAB" ? "tab" : part.lowercased()
                }
                return parts.contains(action) && KeyLegend.padNames[entry.key] != nil
            }
            #expect(row != nil, "\(button) (\(action)) has no named legend row")
        }
    }

    @Test func sampleRowsReadAsTheyAreShown() {
        let space = Self.allEntries.first { $0.key == "SPACE" }
        #expect(space.map { KeyLegend.rowText($0, pad: true, idle: false) } == "SPACE  CRUISE / MANUAL  [CROSS]")
        let pitch = Self.allEntries.first { $0.key == "W S" }
        #expect(pitch.map { KeyLegend.rowText($0, pad: true, idle: true) } == "W S  PITCH  [L STICK]  (MANUAL ONLY)")
    }
}
