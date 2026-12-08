import Testing
@testable import GullfireKit

@Suite("Simple and Advanced")
struct ModeKeysTests {
    /// Every key the handler answers to is in the mode table: held keys, action keys, and the keys it spells out itself.
    @Test func everyHeldAndActionKeyIsInAMode() {
        let known = ModeKeys.both.union(ModeKeys.advancedOnly)
        for key in KeyLegend.heldKeys.union(KeyLegend.actionKeys) {
            #expect(known.contains(key), "\(key) is in no mode")
        }
        for key in ["shift-tab", "backspace", "cmd-backspace", "shift-c", "throttle", "save-plan"] {
            #expect(known.contains(key), "\(key) is in no mode")
        }
    }

    /// A key is Advanced only, or in both modes: never in both sets, and Advanced has all of Simple's keys.
    @Test func eachKeyIsInOneModeSetOrBoth() {
        #expect(ModeKeys.both.isDisjoint(with: ModeKeys.advancedOnly))
        #expect(ModeKeys.keys(for: .simple).isSubset(of: ModeKeys.keys(for: .advanced)))
        for key in ModeKeys.both.union(ModeKeys.advancedOnly) {
            let simple = ModeKeys.allows(key: key, mode: .simple), advanced = ModeKeys.allows(key: key, mode: .advanced)
            #expect(advanced, "\(key) is not in Advanced")
            #expect(simple == ModeKeys.both.contains(key))
        }
    }

    @Test func simpleHasTheListedKeysAndAdvancedHasMore() {
        for key in ["w", "a", "s", "d", "q", "e", "space", "z", "r", "u", "o", "backspace", "cmd-backspace",
                    "k", "h", "f", "tab", "shift-tab", "l", "n", "m", ","] {
            #expect(ModeKeys.allows(key: key, mode: .simple), "\(key) missing in Simple")
        }
        for key in ["c", "shift-c", "t", "v", "j", "b", "p", "g", "throttle", "save-plan"] {
            #expect(!ModeKeys.allows(key: key, mode: .simple), "\(key) works in Simple")
            #expect(ModeKeys.allows(key: key, mode: .advanced), "\(key) missing in Advanced")
        }
        #expect(!ModeKeys.allows(key: "i", mode: .advanced))   // pick a street is gone
    }

    private func keys(_ mode: GameMode, glider: Bool = true, chooseMap: Bool = true) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: KeyLegend.groups(glider: glider, chooseMap: chooseMap, mode: mode).map { ($0.title, $0.entries.map(\.key)) })
    }

    @Test func simpleListShowsOnlySimplesKeys() {
        let simple = keys(.simple)
        #expect(simple["FLY"] == ["W S", "A D", "Q E"])
        #expect(simple["FLIGHT"] == ["SPACE", "Z", "R", "U", "⌘O"])
        #expect(simple["PLAN"] == ["SHIFT CLICK", "⌫", "⌘⌫", "O"])
        #expect(simple["VIEW"] == ["H", "F", "TAB", "SHIFT TAB", "L", "K"])
        #expect(simple["MUSIC"] == ["N", "M", ","])
        #expect(simple.count == 5)
        // Without a second map the Choose Map row goes in Simple too.
        #expect(keys(.simple, chooseMap: false)["FLIGHT"] == ["SPACE", "Z", "R", "U"])
    }

    @Test func advancedListIsTheWholeList() {
        #expect(KeyLegend.groups(glider: true, chooseMap: true, mode: .advanced) == KeyLegend.groups(glider: true, chooseMap: true))
        let advanced = keys(.advanced)
        #expect(advanced["FLY"] == ["W S", "A D", "Q E", "SHIFT CTRL", "J"])
        #expect(advanced["FLIGHT"] == ["SPACE", "Z", "R", "C", "SHIFT C", "T V", "U", "⌘O", "⌘S"])
        #expect(advanced["VIEW"]?.contains("G") == true && advanced["VIEW"]?.contains("B") == true && advanced["VIEW"]?.contains("P") == true)
    }

    /// Every row the Simple list shows names only keys Simple answers to, and every Advanced-only row is hidden there.
    @Test func simpleListNamesOnlyKeysSimpleAnswersTo() {
        let rowKeys: [String: [String]] = [
            "W S": ["w", "s"], "A D": ["a", "d"], "Q E": ["q", "e"], "SPACE": ["space"], "Z": ["z"], "R": ["r"], "U": ["u"],
            "SHIFT CLICK": [], "⌫": ["backspace"], "⌘⌫": ["cmd-backspace"], "O": ["o"], "H": ["h"], "F": ["f"], "TAB": ["tab"],
            "SHIFT TAB": ["shift-tab"], "L": ["l"], "K": ["k"], "N": ["n"], "M": ["m"], ",": [","], "⌘O": [],
        ]
        for entry in KeyLegend.groups(glider: true, mode: .simple).flatMap(\.entries) {
            guard let named = rowKeys[entry.key] else {
                Issue.record("row \(entry.key) is not expected in Simple")
                continue
            }
            for key in named { #expect(ModeKeys.allows(key: key, mode: .simple), "\(key) is listed but does nothing") }
        }
        let simpleRows = KeyLegend.groups(glider: true, mode: .simple).flatMap(\.entries).map(\.key)
        for row in ["SHIFT CTRL", "J", "C", "SHIFT C", "T V", "B", "P", "G", "⌘S"] { #expect(!simpleRows.contains(row), "\(row) is listed in Simple") }
    }

    @Test func theDefaultModeAndItsSavedNames() {
        // The "FROM THE NEXT MAP YOU OPEN" notice went with Flight ▸ Mode (S1a, D-0077): the mode is chosen on the start screen.
        #expect(GameMode.default == .advanced)
        #expect(GameMode(rawValue: "simple") == .simple && GameMode(rawValue: "nonsense") == nil)
    }

    @MainActor @Test func menuAvailabilityFollowsTheFlightModeNotThePreference() {
        let state = ModeAvailability()
        #expect(state.allows("c") && state.allows("save-plan"))                 // Advanced at launch
        state.update(flightMode: .simple, preference: .advanced)
        #expect(!state.allows("c") && !state.allows("save-plan") && !state.allows("b") && !state.allows("p") && !state.allows("g"))
        #expect(state.allows("r") && state.allows("z") && state.allows("space") && state.allows("m") && state.allows("k"))
        #expect(state.preference == .advanced)
        state.update(flightMode: .advanced, preference: .simple)
        #expect(state.allows("c"))
        #expect(state.preference == .simple)
    }
}
