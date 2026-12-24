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
    /// The map's kept start spot (F1b), when one is kept. The heading step's spot is never in a request.
    public var spot: StartSpot? = nil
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
        /// False for a row shown but not flyable yet (greyed on a Country map): the selection skips it, a click does nothing, and
        /// Return does nothing on it.
        public var enabled: Bool = true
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
        /// Return in the heading step keeps the spot (F1b): the app saves it for the map.
        case spotKept(StartSpot)
        /// X clears the kept spot (F1b): the app removes it for the map.
        case spotCleared
        /// T (or a click on Town / Country) chooses the other map family: the app swaps the map list (`setMaps`) and loads the new
        /// map.
        case familyChanged(MapFamily)
    }

    /// The map family the list shows: Town (city maps) or Country (terrain maps). Chosen by T or a click; the app keeps it.
    public private(set) var family: MapFamily = .town
    /// False while Country maps are parked (D-0115): T does nothing, `setFamily(.country)` changes nothing, and the family stays Town.
    public let countryEnabled: Bool
    /// The maps' display names, in the screen's order (the map flown last first).
    public private(set) var maps: [String]
    public private(set) var mapIndex: Int
    public private(set) var mode: GameMode
    public private(set) var routeKeys: [String] = []
    /// The display names of the routes, by key: a Country map's manifest names (TM4). Empty for a Town.
    public private(set) var routeNames: [String: String] = [:]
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
    /// The spot kept for the chosen map (F1b), and its altitude for the console line. Set by the app when a map loads
    /// (`setSpot`), by Return in the heading step, and cleared by X.
    public private(set) var spot: StartSpot?
    public private(set) var spotAltitude: Double?
    /// A spot being turned (the heading step): on while non-nil. Its altitude comes with it.
    public private(set) var headingStep: StartSpot?
    public private(set) var headingStepAltitude: Double?
    /// One line for the console about the spot: a refusal's words, or that a kept spot was dropped. Cleared by the next pick,
    /// Return, X, or a map change.
    public var spotNote: String?
    /// True while the heading step is on.
    public var inHeadingStep: Bool { headingStep != nil }

    public init(maps: [String], mapIndex: Int = 0, mode: GameMode, settings: StartSettings = StartSettings(),
                family: MapFamily = .town, countryEnabled: Bool = true) {
        self.maps = maps
        self.mapIndex = maps.isEmpty ? 0 : min(max(mapIndex, 0), maps.count - 1)
        self.mode = mode
        self.settings = settings
        self.countryEnabled = countryEnabled
        self.family = countryEnabled ? family : .town
    }

    /// The chosen map's routes (file keys, in C's order), their display names and saved plans. The selection goes to the first
    /// flyable row.
    public mutating func load(routeKeys: [String], plans: [SavedPlan], routeNames: [String: String]) {
        self.routeKeys = routeKeys
        self.routeNames = routeNames
        self.plans = plans
        selection = firstEnabled
    }

    /// The map's routes and plans with no route names (a Town: its routes are Scenic and River).
    public mutating func load(routeKeys: [String], plans: [SavedPlan]) {
        load(routeKeys: routeKeys, plans: plans, routeNames: [:])
    }

    /// The first row that can be flown, or 0 when there is none.
    private var firstEnabled: Int {
        items.firstIndex { $0.enabled } ?? 0
    }

    /// The app swaps the map list after a family change: the names of the new family's maps, and the index to show (clamped; 0
    /// when the list is empty). Like `chooseMap`, the spot, its altitude, any heading step and the note are cleared; the selection
    /// goes to the first flyable row. `load` follows with the map's routes and plans.
    public mutating func setMaps(_ names: [String], mapIndex: Int) {
        maps = names
        self.mapIndex = names.isEmpty ? 0 : min(max(mapIndex, 0), names.count - 1)
        spot = nil
        spotAltitude = nil
        headingStep = nil
        headingStepAltitude = nil
        spotNote = nil
        selection = firstEnabled
    }

    /// Chooses the map family (a click). A change returns `.familyChanged`, and the app swaps the map list (`setMaps`); the same
    /// family returns `.none`.
    public mutating func setFamily(_ newFamily: MapFamily) -> Outcome {
        guard countryEnabled || newFamily == .town, newFamily != family else { return .none }
        family = newFamily
        return .familyChanged(newFamily)
    }

    /// The route's name as people read it: its name in `names` (a Country map's manifest name) when there is one, else the key
    /// with a capital ("scenic" is "Scenic", the Town routes' names).
    public static func routeName(_ key: String, names: [String: String] = [:]) -> String {
        names[key] ?? key.prefix(1).uppercased() + key.dropFirst()
    }

    private static let freeItem = Item(activity: .freePilot, title: "Free pilot", detail: "Fly by hand.", section: .activities,
                                       flyTitle: "Fly by hand")
    private static let endlessItem = Item(activity: .endless, title: "Endless spiral", detail: "One made loop after another.",
                                          section: .activities, flyTitle: "Fly endless")
    private static let loopItem = Item(activity: .pointAndLoop, title: "Point-and-loop", detail: "Your points, once or as a loop.",
                                       section: .activities, flyTitle: "Plan a flight")

    private static func planItem(_ plan: SavedPlan) -> Item {
        let points = plan.points.count == 1 ? "One point" : "\(plan.points.count) points"
        return Item(activity: .savedPlan(plan), title: plan.name, detail: plan.loop ? "\(points) · loop" : points,
                    section: .plans, flyTitle: "Fly \(plan.name)")
    }

    /// The left list for a mode (mockups 02 and 03), for the Town maps.
    /// - Simple: Sample route (Scenic), Free pilot, Endless spiral, Point-and-loop.
    /// - Advanced: the routes, the saved plans, then Free pilot, Endless spiral and Point-and-loop ("includes all four Simple activities").
    /// A map without routes has no route rows and no Point-and-loop (a plan needs a route to go back to, D-0075).
    public static func items(mode: GameMode, routeKeys: [String], plans: [SavedPlan]) -> [Item] {
        items(mode: mode, routeKeys: routeKeys, plans: plans, family: .town)
    }

    /// The left list for a mode and a map family. `routeNames` gives a Country map's route names (the manifest's); a Town ignores it.
    /// A Country map with routes lists them, like a Town, with Endless spiral enabled (see `countryItems`). A Country map with no
    /// routes keeps its greyed rows, which say the routes and endless come in a later version.
    public static func items(mode: GameMode, routeKeys: [String], plans: [SavedPlan], family: MapFamily,
                             routeNames: [String: String] = [:]) -> [Item] {
        if family == .country {
            return routeKeys.isEmpty ? greyedCountryItems(mode: mode, plans: plans)
                : countryItems(mode: mode, routeKeys: routeKeys, plans: plans, routeNames: routeNames)
        }
        let hasRoutes = !routeKeys.isEmpty
        var out: [Item] = []
        let free = freeItem, endless = endlessItem, loop = loopItem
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
            out += plans.map(planItem)
            out += [free, endless]
            if hasRoutes { out.append(loop) }
        }
        return out
    }

    /// The Country map's rows with routes (TM4): the same order as a Town's, with the valley routes named by the manifest.
    /// - Simple: Sample route (the first valley route), Free pilot, Endless spiral, Point-and-loop.
    /// - Advanced: the valley routes, the saved plans, then Free pilot, Endless spiral and Point-and-loop.
    private static func countryItems(mode: GameMode, routeKeys: [String], plans: [SavedPlan],
                                     routeNames: [String: String]) -> [Item] {
        let free = freeItem, endless = endlessItem, loop = loopItem
        func routeItem(_ key: String, section: Section) -> Item {
            let name = routeName(key, names: routeNames)
            return Item(activity: .route(key: key), title: name, detail: "Packaged route", section: section, flyTitle: "Fly \(name)")
        }
        switch mode {
        case .simple:
            let key = routeKeys[0], name = routeName(key, names: routeNames)
            let sample = Item(activity: .route(key: key), title: "Sample route", detail: "Follow the map's \(name).",
                              section: .activities, flyTitle: "Fly \(name)")
            return [sample, free, endless, loop]
        case .advanced:
            return routeKeys.map { routeItem($0, section: .routes) } + plans.map(planItem) + [free, endless, loop]
        }
    }

    /// The Country map's rows with no routes: the greyed rows say why they are not flyable (TM3's rows, unchanged).
    private static func greyedCountryItems(mode: GameMode, plans: [SavedPlan]) -> [Item] {
        let later = "ROUTES AND ENDLESS COME IN A LATER VERSION"
        func greyed(_ title: String, _ activity: StartActivity) -> Item {
            Item(activity: activity, title: title, detail: later, section: .activities, flyTitle: "Not yet", enabled: false)
        }
        switch mode {
        case .simple:
            return [freeItem, loopItem, greyed("Sample route", .route(key: "scenic")), greyed("Endless spiral", .endless)]
        case .advanced:
            return plans.map(planItem) + [freeItem, loopItem, greyed("Packaged routes", .route(key: "")), greyed("Endless spiral", .endless)]
        }
    }

    public var items: [Item] { Self.items(mode: mode, routeKeys: routeKeys, plans: plans, family: family, routeNames: routeNames) }

    /// The selected row, or nil when the list is empty.
    public var selected: Item? {
        let list = items
        return list.indices.contains(selection) ? list[selection] : nil
    }

    /// The Fly button's words.
    public var flyTitle: String { selected?.flyTitle ?? "Fly" }

    /// What Fly starts now, or nil with no map, no row, or a greyed row.
    public var request: StartRequest? {
        guard !maps.isEmpty, let item = selected, item.enabled else { return nil }
        return StartRequest(mapIndex: mapIndex, mode: mode, activity: item.activity, settings: settings, spot: spot)
    }

    /// The kept spot has been checked against the map and is still good: its altitude for the console line. A heading step in
    /// progress is left alone.
    public mutating func keptSpotChecked(altitude: Double) {
        if spot != nil { spotAltitude = altitude }
    }

    /// The map refuses the kept spot now (a rebuilt map, say): it is dropped, and `note` says so. A heading step in progress is
    /// left alone.
    public mutating func dropKeptSpot(note: String) {
        spot = nil
        spotAltitude = nil
        spotNote = note
    }

    /// The app sets the kept spot of the map it loaded (nil for none); ends any heading step.
    public mutating func setSpot(_ spot: StartSpot?, altitude: Double?) {
        self.spot = spot
        spotAltitude = altitude
        headingStep = nil
        headingStepAltitude = nil
    }

    /// A click on the map preview at (east, north): checked with `FlightStart.check` facing the centre (`StartSpot.facingCentre`).
    /// Accepted: the heading step begins with it (`headingStep`, its altitude), `spotNote` nil; returns nil. Refused: nothing
    /// changes except `spotNote` = the refusal's `reason`; returns the refusal. Ignored (returns nil, nothing changes) when
    /// there are no maps.
    public mutating func pick(east: Double, north: Double, obstacles: ObstacleSource, extent: Manifest.Extent,
                              tuning: FlightTuning = FlightTuning()) -> FlightStart.Refusal? {
        guard !maps.isEmpty else { return nil }
        let candidate = StartSpot.facingCentre(east: east, north: north, extent: extent)
        switch candidate.check(obstacles: obstacles, extent: extent, tuning: tuning) {
        case .success(let start):
            headingStep = candidate
            headingStepAltitude = start.altitude
            spotNote = nil
            return nil
        case .failure(let refusal):
            spotNote = refusal.reason
            return refusal
        }
    }

    /// Chooses the mode. The same activity stays selected when the new mode has it and it is flyable (Simple's Sample route is
    /// Advanced's Scenic); otherwise the first flyable row.
    public mutating func setMode(_ newMode: GameMode) {
        guard newMode != mode else { return }
        let keep = selected?.activity
        mode = newMode
        selection = keep.flatMap { activity in items.firstIndex { $0.activity == activity && $0.enabled } } ?? firstEnabled
    }

    /// Selects a row of the left list (a click), clamped to the list. A greyed row moves on to the nearest flyable row in the
    /// direction of the click; with none that way, the selection stays.
    public mutating func select(_ index: Int) {
        let count = items.count
        let target = count == 0 ? 0 : min(max(index, 0), count - 1)
        moveSelection(to: target, direction: target < selection ? -1 : 1)
    }

    /// Moves the selection to `target`, or past it in `direction` (±1) to the first flyable row. With none that way, it stays.
    private mutating func moveSelection(to target: Int, direction: Int) {
        let list = items
        var i = target
        while list.indices.contains(i) {
            if list[i].enabled {
                selection = i
                return
            }
            i += direction
        }
    }

    /// Selects the row for an activity (the one the paused flight is flying), when the list has it and it is flyable; otherwise
    /// leaves the selection.
    public mutating func select(activity: StartActivity) {
        if let i = items.firstIndex(where: { $0.activity == activity && $0.enabled }) { selection = i }
    }

    /// Selects a settings row (a click).
    public mutating func selectSetting(_ row: StartSettings.Row) {
        settingRow = row
    }

    /// Chooses a map by its index (a click in the MAP menu). Returns the outcome the app acts on.
    public mutating func chooseMap(_ index: Int) -> Outcome {
        guard maps.indices.contains(index), index != mapIndex else { return .none }
        mapIndex = index
        spot = nil
        spotAltitude = nil
        headingStep = nil
        headingStepAltitude = nil
        spotNote = nil
        return .mapChanged(index)
    }

    /// The keyboard flow (the mockup's foot line): ↑↓ select in the focused column; ←→ switch the mode in the list, change the
    /// value in the settings, and step the map in the MAP field; Tab and Shift-Tab move between the three; S and A choose Simple
    /// and Advanced; T chooses Town or Country maps; Return flies; ⌘O goes to the MAP field; K shows or hides the keys; Esc closes the keys, then goes back to a
    /// paused flight behind the screen. While the heading step (F1b) is on, ← → turn the spot, Return keeps it, and Esc cancels
    /// the pick; every other key does nothing. Outside the step, X clears the kept spot when there is one.
    public mutating func handle(_ key: Key) -> Outcome {
        if let step = headingStep {
            switch key {
            case .left:
                headingStep = step.turned(by: -1)
            case .right:
                headingStep = step.turned(by: 1)
            case .returnKey:
                spot = step
                spotAltitude = headingStepAltitude
                headingStep = nil
                headingStepAltitude = nil
                spotNote = nil
                return .spotKept(step)
            case .escape:
                headingStep = nil
                headingStepAltitude = nil
            default:
                break
            }
            return .none
        }
        if spot != nil, case .character(let c) = key, c.lowercased() == "x" {
            spot = nil
            spotAltitude = nil
            spotNote = nil
            return .spotCleared
        }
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
            case "t": return countryEnabled ? setFamily(family == .town ? .country : .town) : .none
            default: break
            }
            return .none
        case .up, .down:
            let step = key == .up ? -1 : 1
            switch focus {
            case .map:
                return maps.isEmpty ? .none : chooseMap(min(max(mapIndex + step, 0), maps.count - 1))
            case .list:
                moveSelection(to: selection + step, direction: step)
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
