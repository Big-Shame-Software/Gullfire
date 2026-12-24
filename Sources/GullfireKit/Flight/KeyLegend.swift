import Foundation

/// The key that pauses the flight. Z with no ⌘, ⌃ or ⌥ only, as L steps the labels (`LabelKey`).
public enum PauseKey {
    public static let key = "z"

    /// True when a key press with these modifiers pauses or resumes the flight.
    public static func pauses(key: String, command: Bool, control: Bool, option: Bool) -> Bool {
        key.lowercased() == Self.key && !command && !control && !option
    }

    /// True when the key is Z at all (with or without modifiers), so the caller can consume it.
    public static func isPauseKey(_ key: String) -> Bool {
        key.lowercased() == Self.key
    }
}

/// The key that turns Loop on or off for flight plans: O with no ⌘, ⌃ or ⌥ only (⌘O is Start Screen…, a menu command).
public enum LoopKey {
    public static let key = "o"

    /// True when a key press with these modifiers toggles Loop.
    public static func toggles(key: String, command: Bool, control: Bool, option: Bool) -> Bool {
        key.lowercased() == Self.key && !command && !control && !option
    }

    /// True when the key is O at all (with or without modifiers), so the caller can consume it.
    public static func isLoopKey(_ key: String) -> Bool {
        key.lowercased() == Self.key
    }
}

/// The mouse and keys that edit a flight plan on the big corner map (1.5): Shift-click adds a point, Backspace removes the last
/// one, ⌘Backspace clears the plan. A click or a key with ⌘, ⌃ or ⌥ does nothing and is consumed.
public enum PlanKey {
    public static let backspaceKeyCode: UInt16 = 51

    public enum Click: Equatable, Sendable {
        /// A plain click: a new one-point plan (fly to the point).
        case plain
        /// Shift-click: a point added to the plan.
        case addPoint
        /// Any click with ⌘, ⌃ or ⌥: nothing, but the click is consumed.
        case ignored
    }

    public static func click(shift: Bool, command: Bool, control: Bool, option: Bool) -> Click {
        if command || control || option { return .ignored }
        return shift ? .addPoint : .plain
    }

    /// True when Backspace with these modifiers removes the plan's last point.
    public static func removesPoint(keyCode: UInt16, command: Bool, control: Bool, option: Bool) -> Bool {
        keyCode == backspaceKeyCode && !command && !control && !option
    }

    /// True when Backspace with ⌘ (and no ⌃ or ⌥) clears the whole plan. Esc never touches a plan.
    public static func clearsPlan(keyCode: UInt16, command: Bool, control: Bool, option: Bool) -> Bool {
        keyCode == backspaceKeyCode && command && !control && !option
    }

    /// Backspace with any modifier but the ⌘ clear: nothing, consumed.
    public static func isBackspace(_ keyCode: UInt16) -> Bool { keyCode == backspaceKeyCode }
}

/// The key that opens the route picker: Shift-C with no ⌘, ⌃ or ⌥. Plain C still steps the route (`cycleRoute`).
public enum PickerKey {
    /// True when a key press with these modifiers opens the route picker.
    public static func opens(key: String, shift: Bool, command: Bool, control: Bool, option: Bool) -> Bool {
        key.lowercased() == "c" && shift && !command && !control && !option
    }
}

/// The keys the flight view answers to, grouped for the on-screen legend. One list, so the legend
/// and the key handler cannot drift apart (the tests check it).
public enum KeyLegend {
    public struct Entry: Equatable, Sendable {
        public let key: String
        public let label: String
        /// True for keys that fly the aircraft by hand; the legend marks them while the autopilot flies.
        public let manualOnly: Bool
    }

    public struct Group: Equatable, Sendable {
        public let title: String
        public let entries: [Entry]
    }

    /// Keys held down to fly (W A S D Q E). The key handler treats exactly these as held controls.
    public static let heldKeys: Set<String> = ["w", "a", "s", "d", "q", "e"]

    /// Keys that act once on a press. Space is spelled "space".
    public static let actionKeys: Set<String> = ["b", "p", "h", "k", "g", "f", "r", "c", "t", "v", "j", "u", "space", "n", "m", ",", "tab", "l", "z", "o"]

    /// Legend rows that name the mouse or a key that is not a letter (Shift-click, Backspace, ⌘Backspace): the key handler answers to
    /// them by key code or by the mouse, so they are not in `actionKeys` and `namedKeys` leaves them out.
    static let nonLetterRows: Set<String> = ["SHIFT CLICK", "⌫", "⌘⌫"]

    /// Flight ▸ Start Screen… (was Choose Map…): a menu shortcut, not a flight key, so it is not in `actionKeys`. Command-O, written as the menu shows it.
    public static let chooseMapKey = "⌘" + ChooseMap.shortcutKey.uppercased()

    /// Flight ▸ Save Plan…: a menu shortcut too (⌘S), listed in the FLIGHT group beside Start Screen and not an action key. Plain S stays pitch.
    public static let savePlanKey = "⌘" + SavePlan.shortcutKey.uppercased()

    /// The controller's name for each legend row it maps (by `Entry.key`). Words, not ✕ △: the legend's monospaced font has no ✕ or △.
    public static let padNames: [String: String] = [
        "W S": "L STICK", "A D": "L STICK", "Q E": "L1 R1", "SHIFT CTRL": "R2 L2",
        "SPACE": "CROSS", "R": "CIRCLE", "C": "SQUARE", "U": "TRIANGLE",
        "T V": "D-PAD UP DOWN", "TAB": "D-PAD LEFT", "L": "D-PAD RIGHT",
        "Z": "OPTIONS", "K": "CREATE", "H": "TOUCHPAD",
    ]

    /// One legend row's text. With no controller it is exactly what the legend has always drawn; with a DualSense the row it maps
    /// gets the controller's name in brackets after the label.
    public static func rowText(_ entry: Entry, pad: Bool, idle: Bool) -> String {
        var text = "\(entry.key)  \(entry.label)"
        if pad, let name = padNames[entry.key] { text += "  [\(name)]" }
        if idle { text += "  (MANUAL ONLY)" }
        return text
    }

    public static let groups: [Group] = [
        Group(title: "FLY", entries: [
            Entry(key: "W S", label: "PITCH", manualOnly: true),
            Entry(key: "A D", label: "ROLL", manualOnly: true),
            Entry(key: "Q E", label: "YAW", manualOnly: true),
            Entry(key: "SHIFT CTRL", label: "THROTTLE", manualOnly: true),
            Entry(key: "J", label: "MOUSE", manualOnly: false),
        ]),
        Group(title: "FLIGHT", entries: [
            Entry(key: "SPACE", label: "CRUISE / MANUAL", manualOnly: false),
            Entry(key: "Z", label: "PAUSE", manualOnly: false),
            Entry(key: "R", label: "LEVEL OFF", manualOnly: false),
            Entry(key: "C", label: "NEXT ROUTE", manualOnly: false),
            Entry(key: "SHIFT C", label: "PICK ROUTE", manualOnly: false),
            Entry(key: "T V", label: "HEIGHT", manualOnly: false),
            Entry(key: "U", label: "ENDLESS", manualOnly: false),
            Entry(key: chooseMapKey, label: "START SCREEN", manualOnly: false),
            Entry(key: savePlanKey, label: "SAVE PLAN", manualOnly: false),
        ]),
        Group(title: "PLAN", entries: [
            Entry(key: "SHIFT CLICK", label: "ADD POINT", manualOnly: false),
            Entry(key: "⌫", label: "REMOVE POINT", manualOnly: false),
            Entry(key: "⌘⌫", label: "CLEAR PLAN", manualOnly: false),
            Entry(key: "O", label: "LOOP", manualOnly: false),
        ]),
        Group(title: "VIEW", entries: [
            Entry(key: "B", label: "PALETTE", manualOnly: false),
            Entry(key: "P", label: "PERFORMANCE", manualOnly: false),
            Entry(key: "H", label: "HUD", manualOnly: false),
            Entry(key: "F", label: "FULL SCREEN", manualOnly: false),
            Entry(key: "TAB", label: "MAP", manualOnly: false),
            Entry(key: "SHIFT TAB", label: "MAP SIZE", manualOnly: false),
            Entry(key: "L", label: "LABELS", manualOnly: false),
            Entry(key: "K", label: "KEYS", manualOnly: false),
            Entry(key: "G", label: "GLIDER", manualOnly: false),
        ]),
        Group(title: "MUSIC", entries: [
            Entry(key: "N", label: "NEXT", manualOnly: false),
            Entry(key: "M", label: "ON / OFF", manualOnly: false),
            Entry(key: ",", label: "PLAY / PAUSE", manualOnly: false),
        ]),
    ]

    /// The legend's groups for a mode, without the G row when there is no glider model (D1): G does nothing without one. With no map
    /// found the Start Screen row goes too (`chooseMap: false`): the command then does nothing. Simple leaves out the rows whose
    /// keys it does not have (`ModeKeys.advancedOnlyRows`), so the list shows only the keys that work; a group left empty is dropped.
    public static func groups(glider: Bool, chooseMap: Bool = true, mode: GameMode = .advanced) -> [Group] {
        groups.compactMap { group in
            let entries = group.entries.filter {
                (glider || $0.key != "G") && (chooseMap || $0.key != chooseMapKey)
                    && !(mode == .simple && ModeKeys.advancedOnlyRows.contains($0.key))
            }
            return entries.isEmpty ? nil : Group(title: group.title, entries: entries)
        }
    }

    /// Every single-letter key the legend names, lowercased (the menu shortcut is not a key the flight view answers to), so a test can compare it with the handler.
    public static var namedKeys: Set<String> {
        var keys = Set<String>()
        for entry in groups.flatMap(\.entries) where entry.key != chooseMapKey && entry.key != savePlanKey && !nonLetterRows.contains(entry.key) {
            for part in entry.key.split(separator: " ") {
                keys.insert(part == "SPACE" ? "space" : part == "TAB" ? "tab" : part.lowercased())
            }
        }
        return keys
    }
}

/// Gullfire's two ways to fly (M2a). Simple has the keys a first flight needs; Advanced has all of them. Chosen on the start screen
/// (D-0077) and kept as a setting; a flight keeps the mode it started in.
public enum GameMode: String, CaseIterable, Sendable {
    case simple
    case advanced

    /// The mode a new install starts in.
    public static let `default`: GameMode = .advanced

    /// The menu item's title and the word in the notice.
    public var title: String { self == .simple ? "Simple" : "Advanced" }

}

/// Which keys each mode answers to, in one place: the key handler (`FlightMTKView.keyDown`, through `onAction`) and the menus both
/// ask `allows`. A key the mode does not have does nothing, and the key handler still consumes it. Keys are named as the key handler
/// names them: `KeyLegend.heldKeys` and `actionKeys`, plus the ones it spells out ("shift-tab", "backspace", "cmd-backspace",
/// "shift-c"), throttle (Shift and Ctrl held) and the Save Plan menu command.
public enum ModeKeys {
    /// Keys that work in both modes.
    public static let both: Set<String> = [
        "w", "a", "s", "d", "q", "e",
        "space", "z", "r", "u", "o", "backspace", "cmd-backspace",
        "h", "k", "f", "tab", "shift-tab", "l",
        "n", "m", ",",
    ]

    /// Keys that work in Advanced only: the route keys (C, Shift-C), height (T V), the mouse (J), palette (B), performance (P), the
    /// glider (G), throttle, and the Save Plan menu command.
    public static let advancedOnly: Set<String> = ["c", "shift-c", "t", "v", "j", "b", "p", "g", "throttle", "save-plan"]

    /// Every key the mode answers to.
    public static func keys(for mode: GameMode) -> Set<String> {
        mode == .simple ? both : both.union(advancedOnly)
    }

    /// Whether `key` does anything in `mode`.
    public static func allows(key: String, mode: GameMode) -> Bool {
        keys(for: mode).contains(key)
    }

    /// The legend rows (by `Entry.key`) that Simple does not show: the rows whose keys it does not have.
    static let advancedOnlyRows: Set<String> = ["SHIFT CTRL", "J", "C", "SHIFT C", "T V", "B", "P", "G", KeyLegend.savePlanKey]
}

/// What the menus read for the mode: the flight's mode (to grey out the Advanced-only commands in Simple), and the saved
/// preference (read by nothing in the menus since Flight ▸ Mode went, D-0077; kept for its tests). Like `SavePlanAvailability`, it exists because a menu command that read the app model directly never saw it
/// change: the window copies the two values here and the menu observes this object.
@MainActor
public final class ModeAvailability: ObservableObject {
    @Published public private(set) var flightMode: GameMode = .default
    @Published public private(set) var preference: GameMode = .default

    public init() {}

    public func update(flightMode: GameMode, preference: GameMode) {
        if flightMode != self.flightMode { self.flightMode = flightMode }
        if preference != self.preference { self.preference = preference }
    }

    /// Whether the menu item for `key` is on in the flight's mode.
    public func allows(_ key: String) -> Bool { ModeKeys.allows(key: key, mode: flightMode) }
}
