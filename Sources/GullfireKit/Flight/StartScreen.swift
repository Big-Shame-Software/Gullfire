import Foundation

// The start screen (S1a, D-0070, D-0077): the three-column console of mockup 02. Left: the map, Simple or Advanced, and what to
// fly. Middle: the chosen map with the chosen route or plan. Right: the settings and the labels. Everything the screen decides is
// here, as a value with a key handler, so it can be tested without a window; the SwiftUI view only draws it and forwards keys.

/// What the start screen can fly.
public enum StartActivity: Equatable, Sendable {
    /// A packaged route, by its file key (`scenic`, `river`). In Simple, Scenic is the "Sample route".
    case route(key: String)
    /// A plan saved for this map (C4b), flown as it was saved, Loop included.
    case savedPlan(SavedPlan)
    /// Hand flying from the start, whatever the Pilot setting says.
    case freePilot
    /// Endless flight (U) from the start.
    case endless
    /// Opens the flight straight into the full map, paused, ready for Shift-clicks (D-0076).
    case pointAndLoop
}

/// What a press of Fly starts: everything the flight needs from the screen.
public struct StartRequest: Equatable, Sendable {
    public var mapIndex: Int
    public var mode: GameMode
    public var activity: StartActivity
    public var settings: StartSettings
}

/// The right column's settings. Kept between launches by the app (each is a preference).
public struct StartSettings: Equatable, Sendable {
    public enum Display: String, CaseIterable, Sendable { case fullScreen, window }
    public enum Pilot: String, CaseIterable, Sendable { case cruise, manual }

    public var display: Display = .fullScreen
    /// The pilot at start for a route, a plan or point-and-loop. Free pilot starts by hand whatever this says; endless needs cruise.
    public var pilot: Pilot = .cruise
    public var hud: HUDLevel = .off
    public var keyList = true
    /// The chosen map's five label switches (L1). Kept per map, not with the other settings: the app loads them when the map
    /// changes and saves them under the map's name.
    public var labels: LabelSwitches = .firstLaunch

    public init(display: Display = .fullScreen, pilot: Pilot = .cruise, hud: HUDLevel = .off, keyList: Bool = true,
                labels: LabelSwitches = .firstLaunch) {
        self.display = display
        self.pilot = pilot
        self.hud = hud
        self.keyList = keyList
        self.labels = labels
    }

    /// The rows, top to bottom: SETTINGS (display, pilot, HUD, key list), then LABELS (the five switches, L1).
    public enum Row: Int, CaseIterable, Sendable {
        case display, pilot, hud, keyList, streets, landmarks, towns, neighbourhoods, borders

        /// The label switch a LABELS row stands for, nil for the SETTINGS rows.
        public var labelSwitch: LabelSwitches.Switch? {
            switch self {
            case .streets: .streets
            case .landmarks: .landmarks
            case .towns: .towns
            case .neighbourhoods: .neighbourhoods
            case .borders: .borders
            default: nil
            }
        }

        public static let settingsRows: [Row] = [.display, .pilot, .hud, .keyList]
        public static let labelRows: [Row] = [.streets, .landmarks, .towns, .neighbourhoods, .borders]

        public var title: String {
            if let labelSwitch { return labelSwitch.title }
            switch self {
            case .display: return "Display"
            case .pilot: return "Pilot"
            case .hud: return "HUD"
            default: return "Key list"
            }
        }
    }

    /// The value a row shows.
    public func value(_ row: Row) -> String {
        switch row {
        case .display: display == .fullScreen ? "Full screen" : "Window"
        case .pilot: pilot == .cruise ? "Cruise" : "Manual"
        case .hud:
            switch hud {
            case .off: "Off"
            case .flight: "On"
            case .full: "On, with performance"
            }
        case .keyList: keyList ? "On" : "Off"
        case .streets, .landmarks, .towns, .neighbourhoods, .borders:
            labels[row.labelSwitch!] ? "On" : "Off"
        }
    }

    /// Steps a row's value forward (`step` > 0) or back, wrapping round.
    public mutating func step(_ row: Row, by step: Int) {
        func wrap<T: CaseIterable & Equatable>(_ value: T) -> T where T.AllCases: RandomAccessCollection, T.AllCases.Index == Int {
            let all = Array(T.allCases)
            let i = all.firstIndex(of: value) ?? 0
            return all[((i + step) % all.count + all.count) % all.count]
        }
        switch row {
        case .display: display = wrap(display)
        case .pilot: pilot = wrap(pilot)
        case .hud:
            let order: [HUDLevel] = [.off, .flight, .full]
            let i = order.firstIndex(of: hud) ?? 0
            hud = order[((i + step) % order.count + order.count) % order.count]
        case .keyList: keyList.toggle()
        case .streets, .landmarks, .towns, .neighbourhoods, .borders: labels[row.labelSwitch!].toggle()
        }
    }
}

/// The start screen's state and its key handling.
public struct StartScreen: Equatable, Sendable {
    /// The three things Tab moves between: the MAP field, the left list, the settings column.
    public enum Focus: Int, CaseIterable, Sendable { case map, list, settings }

    /// A heading in the left list.
    public enum Section: String, Sendable {
        case activities = "ACTIVITIES"
        case routes = "ROUTE PICKER"
        case plans = "SAVED PLANS"
    }

    /// One row of the left list.
    public struct Item: Equatable, Sendable {
        public var activity: StartActivity
        public var title: String
        public var detail: String
        public var section: Section
        /// The Fly button's words for this row.
        public var flyTitle: String
    }

    /// A key, as the view reports it.
    public enum Key: Equatable, Sendable {
        case up, down, left, right, tab, backTab, returnKey, escape, commandO
        case character(Character)
    }

    /// What the app must do after a key.
    public enum Outcome: Equatable, Sendable {
        case none
        /// A different map is chosen: the app loads its routes and plans (`load`) and its preview.
        case mapChanged(Int)
        /// Fly is pressed.
        case fly(StartRequest)
        /// Esc with a paused flight behind the screen (S1b): back to it, unchanged.
        case back
    }

    /// The maps' display names, in the screen's order (the map flown last first).
    public private(set) var maps: [String]
    public private(set) var mapIndex: Int
    public private(set) var mode: GameMode
    public private(set) var routeKeys: [String] = []
    public private(set) var plans: [SavedPlan] = []
    /// The selected row in the left list.
    public private(set) var selection = 0
    public var focus: Focus = .list
    /// The selected row in the settings column.
    public private(set) var settingRow: StartSettings.Row = .display
    public var settings: StartSettings
    /// K: the middle column shows the mode's keys instead of the map.
    public var showsKeys = false
    /// A flight is paused behind the screen (opened with ⌘O in flight, S1b): Esc goes back to it.
    public var flightBehind = false

    public init(maps: [String], mapIndex: Int = 0, mode: GameMode, settings: StartSettings = StartSettings()) {
        self.maps = maps
        self.mapIndex = maps.isEmpty ? 0 : min(max(mapIndex, 0), maps.count - 1)
        self.mode = mode
        self.settings = settings
    }

    /// The chosen map's routes (file keys, in C's order) and saved plans. The selection goes back to the first row.
    public mutating func load(routeKeys: [String], plans: [SavedPlan]) {
        self.routeKeys = routeKeys
        self.plans = plans
        selection = 0
    }

    /// The route's name as people read it: the key with a capital ("scenic" is "Scenic").
    public static func routeName(_ key: String) -> String {
        key.prefix(1).uppercased() + key.dropFirst()
    }

    /// The left list for a mode (mockups 02 and 03).
    /// - Simple: Sample route (Scenic), Free pilot, Endless spiral, Point-and-loop.
    /// - Advanced: the routes, the saved plans, then Free pilot, Endless spiral and Point-and-loop ("includes all four Simple activities").
    /// A map without routes has no route rows and no Point-and-loop (a plan needs a route to go back to, D-0075).
    public static func items(mode: GameMode, routeKeys: [String], plans: [SavedPlan]) -> [Item] {
        let hasRoutes = !routeKeys.isEmpty
        var out: [Item] = []
        let free = Item(activity: .freePilot, title: "Free pilot", detail: "Fly by hand.", section: .activities, flyTitle: "Fly by hand")
        let endless = Item(activity: .endless, title: "Endless spiral", detail: "One made loop after another.",
                           section: .activities, flyTitle: "Fly endless")
        let loop = Item(activity: .pointAndLoop, title: "Point-and-loop", detail: "Your points, once or as a loop.",
                        section: .activities, flyTitle: "Plan a flight")
        switch mode {
        case .simple:
            if routeKeys.contains("scenic") {
                out.append(Item(activity: .route(key: "scenic"), title: "Sample route", detail: "Follow the included Scenic flight.",
                                section: .activities, flyTitle: "Fly Scenic"))
            }
            out += [free, endless]
            if hasRoutes { out.append(loop) }
        case .advanced:
            out += routeKeys.map { key in
                Item(activity: .route(key: key), title: routeName(key), detail: "Packaged route", section: .routes,
                     flyTitle: "Fly \(routeName(key))")
            }
            out += plans.map { plan in
                let points = plan.points.count == 1 ? "One point" : "\(plan.points.count) points"
                return Item(activity: .savedPlan(plan), title: plan.name, detail: plan.loop ? "\(points) · loop" : points,
                            section: .plans, flyTitle: "Fly \(plan.name)")
            }
            out += [free, endless]
            if hasRoutes { out.append(loop) }
        }
        return out
    }

    public var items: [Item] { Self.items(mode: mode, routeKeys: routeKeys, plans: plans) }

    /// The selected row, or nil when the list is empty.
    public var selected: Item? {
        let list = items
        return list.indices.contains(selection) ? list[selection] : nil
    }

    /// The Fly button's words.
    public var flyTitle: String { selected?.flyTitle ?? "Fly" }

    /// What Fly starts now, or nil with no map or no row.
    public var request: StartRequest? {
        guard !maps.isEmpty, let item = selected else { return nil }
        return StartRequest(mapIndex: mapIndex, mode: mode, activity: item.activity, settings: settings)
    }

    /// Chooses the mode. The same activity stays selected when the new mode has it (Simple's Sample route is Advanced's Scenic);
    /// otherwise the first row.
    public mutating func setMode(_ newMode: GameMode) {
        guard newMode != mode else { return }
        let keep = selected?.activity
        mode = newMode
        selection = keep.flatMap { activity in items.firstIndex { $0.activity == activity } } ?? 0
    }

    /// Selects a row of the left list (a click), clamped to the list.
    public mutating func select(_ index: Int) {
        let count = items.count
        selection = count == 0 ? 0 : min(max(index, 0), count - 1)
    }

    /// Selects the row for an activity (the one the paused flight is flying), when the list has it; otherwise leaves the selection.
    public mutating func select(activity: StartActivity) {
        if let i = items.firstIndex(where: { $0.activity == activity }) { selection = i }
    }

    /// Selects a settings row (a click).
    public mutating func selectSetting(_ row: StartSettings.Row) {
        settingRow = row
    }

    /// Chooses a map by its index (a click in the MAP menu). Returns the outcome the app acts on.
    public mutating func chooseMap(_ index: Int) -> Outcome {
        guard maps.indices.contains(index), index != mapIndex else { return .none }
        mapIndex = index
        return .mapChanged(index)
    }

    /// The keyboard flow (the mockup's foot line): ↑↓ select in the focused column; ←→ switch the mode in the list, change the
    /// value in the settings, and step the map in the MAP field; Tab and Shift-Tab move between the three; S and A choose Simple
    /// and Advanced; Return flies; ⌘O goes to the MAP field; K shows or hides the keys; Esc closes the keys, then goes back to a
    /// paused flight behind the screen.
    public mutating func handle(_ key: Key) -> Outcome {
        switch key {
        case .returnKey:
            return request.map { .fly($0) } ?? .none
        case .commandO:
            focus = .map
            return .none
        case .tab:
            focus = Focus(rawValue: (focus.rawValue + 1) % Focus.allCases.count) ?? .list
            return .none
        case .backTab:
            focus = Focus(rawValue: (focus.rawValue + Focus.allCases.count - 1) % Focus.allCases.count) ?? .list
            return .none
        case .escape:
            // One step back: the keys panel first, then (with a flight behind) the flight.
            if showsKeys { showsKeys = false; return .none }
            return flightBehind ? .back : .none
        case .character(let c):
            switch c.lowercased() {
            case "s": setMode(.simple)
            case "a": setMode(.advanced)
            case "k": showsKeys.toggle()
            default: break
            }
            return .none
        case .up, .down:
            let step = key == .up ? -1 : 1
            switch focus {
            case .map:
                return maps.isEmpty ? .none : chooseMap(min(max(mapIndex + step, 0), maps.count - 1))
            case .list:
                select(selection + step)
            case .settings:
                let rows = StartSettings.Row.allCases
                settingRow = rows[min(max(settingRow.rawValue + step, 0), rows.count - 1)]
            }
            return .none
        case .left, .right:
            let step = key == .left ? -1 : 1
            switch focus {
            case .map:
                return maps.isEmpty ? .none : chooseMap(min(max(mapIndex + step, 0), maps.count - 1))
            case .list:
                setMode(step < 0 ? .simple : .advanced)
            case .settings:
                settings.step(settingRow, by: step)
            }
            return .none
        }
    }

    /// The line under the MAP field: the area, and how the map nests in the others, so a piece of a map is never mistaken for a bigger
    /// one (the old picker's diagrams said this with shapes). A map inside others names the largest of them.
    public static func sizeLine(_ entry: CityEntry, catalog: [CityEntry], displayName: (CityEntry) -> String) -> String {
        let area = "about \(Int(entry.areaKm2.rounded()).formatted()) km²"
        // C5: the folder is named when it differs from the manifest name, so two same-named maps are told apart here too.
        let folder = entry.folderName != entry.name ? " · folder \(entry.folderName)" : ""
        let outer = catalog.filter { entry.containedIn.contains($0.key) }.max { $0.areaKm2 < $1.areaKm2 }
        if let outer { return "\(area), a piece of \(displayName(outer))" + folder }
        let inner = catalog.filter { entry.contains.contains($0.key) }.map(displayName).sorted()
        if !inner.isEmpty { return "\(area), includes \(inner.joined(separator: ", "))" + folder }
        return area + folder
    }
}
