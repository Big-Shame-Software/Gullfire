import AppKit
import Foundation
import GullfireKit
import Observation
import QuartzCore
import UniformTypeIdentifiers
import UniformTypeIdentifiers

/// What the HUD shows. Values come from the current pilot (the orbit until M3).
struct HUDReadout: Equatable {
    var mode = "FLIGHT MODE MANUAL"
    var altitudeFt = 0.0
    var speedKt = 0.0
    var headingDeg = 0.0
    var latitude = 0.0
    var longitude = 0.0
    var proximityWarning = false
    var boundaryWarning = false
    /// True while the autopilot has the aircraft (not during the hand-over blend). The key legend uses it.
    var cruising = false
    /// The autopilot's height above the route, in metres (T and V). Zero is the route itself.
    var heightOffsetM = 0.0
    /// While hand flying after T or V: the altitude being flown to, in feet. nil otherwise.
    var heightTargetFt: Double?
    /// The endless line ("ENDLESS LOOP 3 / STATE ST", or building), or "" while endless is off.
    var endless = ""
}

/// Live performance numbers for the overlay.
struct PerfReadout: Equatable {
    var resolution = ""
    var fps = 0.0
    var frameWorstMs = 0.0
    var gpuMs = 0.0
    var footprintMB = 0.0
}

/// Totals for the single log line printed on quit.
struct SessionLog {
    var started = Date()
    var frames = 0
    var worstFrameMs = 0.0
    var gpuTotal = 0.0
    var peakFootprintMB = 0.0

    func line(now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(started)
        let fps = seconds > 0 ? Double(frames) / seconds : 0
        let gpuAvg = frames > 0 ? gpuTotal / Double(frames) * 1000 : 0
        return String(format: "gullfire: ran %.1f s, %d frames, fps %.1f avg, worst frame %.1f ms, gpu %.2f ms avg, footprint peak %.0f MB",
                      seconds, frames, fps, worstFrameMs, gpuAvg, peakFootprintMB)
    }
}

/// App state shared by the window, the HUD and the renderer. Everything runs on the main actor.
@MainActor
@Observable
final class AppModel {
    var palette: Palette {
        didSet { Self.defaults.set(palette.rawValue, forKey: Self.paletteKey) }
    }
    /// The readout H cycles through (see HUDLevel): off at launch, then the flight info, then the performance lines too.
    /// P still shows or hides the performance lines on their own.
    var showPerformance = false
    var showHUD = false
    var hudLevel: HUDLevel { showHUD ? (showPerformance ? .full : .flight) : .off }

    /// H: off, flight info, flight info with performance, off.
    func cycleHUD() {
        let next = hudLevel.next
        showHUD = next != .off
        showPerformance = next == .full
    }
    private static let showKeysKey = "showKeyCommands"
    /// The key command legend (K). On by default; the choice is kept.
    var showKeys: Bool = true {
        didSet { Self.defaults.set(showKeys, forKey: Self.showKeysKey) }
    }
    private static let showGlobeKey = "showBoundaryGlobe"
    /// The boundary globe (B1, D-0085): on by default (owner, 2026-12-07); the choice is kept, for every map.
    var showGlobe: Bool = true {
        didSet { Self.defaults.set(showGlobe, forKey: Self.showGlobeKey) }
    }
    private static let mouseSensitivityKey = "mouseSensitivity"
    private static let mouseInvertKey = "mouseInvert"
    /// Mouse flight (J) is on. Not saved: the app never starts with the mouse taken.
    var mouseFlight = false
    /// A DualSense is the controller that flies (G1): the key list names its buttons beside the keys. Not saved.
    var padLegend = false
    private static let gameModeKey = "gameMode"
    /// The mode chosen on the start screen (Simple or Advanced). Saved, so the screen opens on it. A flight uses `flightMode`, fixed
    /// when it starts (D-0077: the mode is chosen only on the start screen).
    private(set) var gameMode: GameMode = .default {
        didSet { Self.defaults.set(gameMode.rawValue, forKey: Self.gameModeKey) }
    }
    /// The mode the flight in progress was started in (set once, when its renderer is created; see `FlightRenderer`). The key
    /// handler, the key list and the menus read this, never the preference.
    var flightMode: GameMode = .default
    /// Country maps are parked for a later release (D-0115): off, the start screen lists only Town maps and T does nothing.
    static let countryMapsEnabled = false
    private static let startFamilyKey = "startFamily"
    /// The map family the start screen lists: Town (city maps) or Country (terrain maps), chosen by T or a click. Saved, so the
    /// screen opens on it. While Country maps are parked it stays Town, and the saved choice is neither read nor written.
    private(set) var startFamily: MapFamily = .town {
        didSet { if Self.countryMapsEnabled { Self.defaults.set(startFamily.rawValue, forKey: Self.startFamilyKey) } }
    }

    // MARK: The start screen (S1a, D-0070, D-0077)

    /// The start screen while it shows (no flight), else nil. A change of its settings is saved at once.
    var startScreen: StartScreen? {
        didSet {
            if let settings = startScreen?.settings, settings != oldValue?.settings, oldValue != nil, !loadingStartLabels {
                saveStartSettings(settings)
            }
        }
    }
    /// True while a map's switches are being loaded into the screen (browsing a map writes nothing, C5 review).
    private var loadingStartLabels = false
    /// The MAP field's list is open (a click on the field).
    var startMapMenuOpen = false
    /// The LANDMARKS list for the chosen map (P1b, D-0111), open while it is non-nil. Its keys and clicks go through
    /// `startLandmarksKey` and `startMapClick`.
    var startLandmarks: OwnLandmarkList?
    /// The chosen map's own landmarks, as its store has them (reloaded when the map changes and after every change).
    private(set) var startOwnLandmarks: [OwnLandmark] = []
    /// The maps in the start screen's order: the map flown last first, then the catalog's order. All families.
    private var startAllMaps: [CityEntry] = []
    /// The maps the start screen lists: `startAllMaps` of the chosen family, in the same order. The screen's `mapIndex` indexes it.
    private(set) var startMaps: [CityEntry] = []
    /// The chosen map's preview, once read off the main thread (nil while it loads or if it can't be read).
    private(set) var startPreview: StartPreview?
    /// What the preview draws for the selected row.
    private(set) var startOverlay: StartPreview.Overlay = .none
    private var previewTask: Task<Void, Never>?
    /// The detached read itself, so a new map or Fly stops it (a detached task doesn't inherit cancellation).
    private var previewJob: Task<(preview: StartPreview?, city: CityPackage?), Never>?
    /// The chosen map's package, opened with its preview: a click on the preview is checked against its roofs and extent
    /// (F1b). Nil while it loads.
    private(set) var startCity: CityPackage?
    /// What the next flight starts with, read once when its renderer is created (`FlightRenderer.begin`).
    var pendingStart: StartRequest?
    /// The start screen's Display choice; FlightView goes full screen at the start of a flight unless this is false.
    var flightGoesFullScreen = true

    private static let displayKey = "startDisplay"
    private static let pilotKey = "startPilot"
    private static let hudKey = "startHUD"

    /// The settings column as last left (each is a preference; the key list is `showKeys`).
    var savedStartSettings: StartSettings {
        var s = StartSettings()
        s.display = Self.defaults.string(forKey: Self.displayKey).flatMap(StartSettings.Display.init(rawValue:)) ?? .fullScreen
        s.pilot = Self.defaults.string(forKey: Self.pilotKey).flatMap(StartSettings.Pilot.init(rawValue:)) ?? .cruise
        switch Self.defaults.string(forKey: Self.hudKey) {
        case "flight": s.hud = .flight
        case "full": s.hud = .full
        default: s.hud = .off
        }
        s.keyList = showKeys
        return s
    }

    private func saveStartSettings(_ s: StartSettings) {
        showKeys = s.keyList
        Self.defaults.set(s.display.rawValue, forKey: Self.displayKey)
        Self.defaults.set(s.pilot.rawValue, forKey: Self.pilotKey)
        Self.defaults.set(s.hud == .full ? "full" : s.hud == .flight ? "flight" : "off", forKey: Self.hudKey)
        // The label switches are the chosen map's (L1): kept under its manifest name.
        if let screen = startScreen, startMaps.indices.contains(screen.mapIndex) {
            s.labels.save(mapName: startMaps[screen.mapIndex].key, to: Self.defaults)
        }
    }

    /// The name a person reads for a map: from the recipe list, or the folder name.
    func displayName(_ entry: CityEntry) -> String {
        recipes.displayName(forFolder: entry.directory.lastPathComponent)
    }

    /// The names the start screen lists: the display name, and where two would read alike (only possible for packages in two
    /// searched folders), the folder each is in, in brackets: "Chicago (Application Support)", "Chicago (project)" (C5).
    func listNames(_ maps: [CityEntry]) -> [String] {
        let names = maps.map(displayName)
        let counts = Dictionary(names.map { ($0, 1) }, uniquingKeysWith: +)
        let labelled = zip(maps, names).map { entry, name in
            counts[name, default: 0] > 1 ? "\(name) (\(Self.locationLabel(entry.directory)))" : name
        }
        // Still alike (two searched folders in like-named places): a number tells them apart.
        var seen: [String: Int] = [:]
        let repeats = Dictionary(labelled.map { ($0, 1) }, uniquingKeysWith: +)
        return labelled.map { label in
            guard repeats[label, default: 0] > 1 else { return label }
            seen[label, default: 0] += 1
            return "\(label) \(seen[label]!)"
        }
    }

    /// Where a package is, in a word or two: the folder holding its searched folder, and the searched folder ("Gullfire/Cities",
    /// "Gullfire-private/Cities"). Paths are as found, links resolved, so a package reached through a link reads as where it is.
    static func locationLabel(_ directory: URL) -> String {
        let root = directory.deletingLastPathComponent()
        let parent = root.deletingLastPathComponent().lastPathComponent
        return parent.isEmpty || parent == "/" ? root.lastPathComponent : "\(parent)/\(root.lastPathComponent)"
    }

    /// The open map's keys (C5, D-0080): what its plans and label switches are kept under, and the old manifest-name key read as
    /// a fallback. Set when a map opens.
    private(set) var mapKey = ""
    private(set) var mapLegacyKey: String?

    /// Changes on every Fly from the start screen over a flight on the same map (S1b): the flight's view is keyed on it, so a new
    /// flight gets a new renderer while the open package is reused.
    private(set) var flightGeneration = 0

    /// Shows the start screen: at launch, and from Flight ▸ Start Screen… (⌘O). In flight the screen opens over the flight, which
    /// is paused behind it (S1b, D-0078): Esc goes back to it, Fly starts a new one. On the start screen itself, ⌘O goes to the
    /// MAP field.
    func openStartScreen() {
        if startScreen != nil {
            _ = startScreen?.handle(.commandO)
            return
        }
        // A launch with GULLFIRE_CITY scanned nothing; the screen needs the maps.
        if catalog.isEmpty { catalog = Self.scanShownMaps() }
        let last = lastCityPath
        var maps = catalog.filter { $0.directory.path == last } + catalog.filter { $0.directory.path != last }
        // The paused flight's map is the one shown. A map opened from outside the searched folders is added to the list.
        var flownEntry: CityEntry?
        if let current = city {
            let here = Self.sameFolder(current.directory)
            if let entry = maps.first(where: { Self.sameFolder($0.directory) == here }) {
                flownEntry = entry
            } else if let entry = CityCatalog.describe(current.directory) {
                let known = CityCatalog.identify(entry, among: maps)
                maps.insert(known, at: 0)
                flownEntry = known
            }
        }
        // Parked Country maps (D-0115): with the flag off, neither the list nor the kept map can be a Country map.
        if !Self.countryMapsEnabled {
            maps = maps.filter { $0.family == .town }
            if flownEntry?.family == .country { flownEntry = nil }
        }
        guard !maps.isEmpty else { return }
        startAllMaps = maps
        // The family the screen opens on: the one kept, or the paused flight's own (its map must be in the list).
        var family = startFamily
        if let flown = flownEntry { family = flown.family }
        startFamily = family
        startMaps = maps.filter { $0.family == family }
        let flying = city != nil
        if flying { flight?.pauseForConsole() }
        var screen = StartScreen(maps: listNames(startMaps), mapIndex: mapIndex(of: flownEntry, in: startMaps),
                                 mode: flying ? flightMode : gameMode, settings: savedStartSettings, family: family,
                                 countryEnabled: Self.countryMapsEnabled)
        screen.flightBehind = flying
        startScreen = screen
        if startMaps.isEmpty { clearStartPreview() } else { startMapChanged() }
        if flying, let key = flight?.flownRouteKey {
            startScreen?.select(activity: .route(key: key))
            startSelectionChanged()
        }
    }

    /// A folder as a comparable path: symbolic links resolved, so a map reached through a link is the same map.
    static func sameFolder(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// The index of a map in the start screen's list: the given map's, else 0.
    private func mapIndex(of entry: CityEntry?, in list: [CityEntry]) -> Int {
        guard let entry, let i = list.firstIndex(where: { Self.sameFolder($0.directory) == Self.sameFolder(entry.directory) }) else {
            return 0
        }
        return i
    }

    /// The start screen's family was chosen (T or a click, the screen already switched it): the MAP list shows that family's maps,
    /// the last flown map of the family when it is one, else the first; its routes, plans and preview load as for any map change.
    /// With no maps of the family, the preview is cleared and the screen says so.
    func startFamilyChanged(_ family: MapFamily) {
        guard var screen = startScreen else { return }
        startFamily = family
        startMaps = startAllMaps.filter { $0.family == family }
        let last = lastCityPath.flatMap { path in startMaps.firstIndex { $0.directory.path == path } } ?? 0
        screen.setMaps(listNames(startMaps), mapIndex: last)
        startScreen = screen
        if startMaps.isEmpty { clearStartPreview() } else { startMapChanged() }
    }

    /// The start screen's family is set by a click: the screen changes, and the list and preview follow.
    func chooseStartFamily(_ family: MapFamily) {
        guard var screen = startScreen else { return }
        let outcome = screen.setFamily(family)
        startScreen = screen
        if case .familyChanged(let changed) = outcome { startFamilyChanged(changed) }
    }

    /// No map to show: the preview, its package and its overlay go, and any read in progress is cancelled.
    private func clearStartPreview() {
        previewTask?.cancel()
        previewJob?.cancel()
        startPreview = nil
        startCity = nil
        startOverlay = .none
        // No map, so no routes or saved plans of the map shown before (a Town's plans must not list under an empty Country).
        startScreen?.load(routeKeys: [], plans: [])
    }

    /// Esc on the start screen with a flight behind it: back to the flight, unchanged.
    func closeStartScreen() {
        guard startScreen?.flightBehind == true else { return }
        dropStartScreen()
        // The label switches may have been changed on the screen for this map (they are saved at once): the flight takes them.
        if city != nil { labelSwitches = LabelSwitches.load(mapName: mapKey, legacyName: mapLegacyKey, from: Self.defaults) }
        flight?.resumeFromConsole()
    }

    private func dropStartScreen() {
        startScreen = nil
        startPreview = nil
        startCity = nil
        startMapMenuOpen = false
        startLandmarks = nil
        startOwnLandmarks = []
        previewTask?.cancel()
        previewJob?.cancel()
    }

    /// The chosen map changed (or the screen opened): its routes and plans go into the list, and its preview is read.
    func startMapChanged() {
        guard let screen = startScreen, startMaps.indices.contains(screen.mapIndex) else { return }
        let entry = startMaps[screen.mapIndex]
        // The LANDMARKS list belongs to the map it was opened on (P1b).
        startLandmarks = nil
        startOwnLandmarks = Self.landmarkStore(key: entry.key, legacyKey: entry.legacyKey).list()
        let plans = PlanStore(root: Self.plansRoot(), mapID: entry.key, legacyMapID: entry.legacyKey).list()
        startScreen?.load(routeKeys: entry.routeKeys, plans: plans, routeNames: entry.routeNames)
        // Each map keeps its own label switches (L1).
        loadingStartLabels = true
        startScreen?.settings.labels = LabelSwitches.load(mapName: entry.key, legacyName: entry.legacyKey, from: Self.defaults)
        loadingStartLabels = false
        startPreview = nil
        startCity = nil
        // The start spot kept for this map (F1b): shown at once, checked against the map when its package is open.
        startScreen?.setSpot(StartSpot.load(mapName: entry.key, from: Self.defaults), altitude: nil)
        startSelectionChanged()
        previewTask?.cancel()
        previewJob?.cancel()
        let directory = entry.directory
        let job = Task.detached(priority: .userInitiated) { () -> (preview: StartPreview?, city: CityPackage?) in
            // A quick switch to another map cancels this job: the package is then not opened at all.
            let preview = try? StartPreview.load(directory: directory)
            if Task.isCancelled { return (preview, nil) }
            return (preview, try? CityPackage.openMap(directory: directory))
        }
        previewJob = job
        previewTask = Task { [weak self] in
            let made = await job.value
            guard !Task.isCancelled, let self, self.startScreen?.mapIndex == screen.mapIndex,
                  self.startMaps.indices.contains(screen.mapIndex), self.startMaps[screen.mapIndex].directory == directory else { return }
            self.startPreview = made.preview
            self.startCity = made.city
            self.checkKeptSpot(entry: entry)
        }
    }

    /// The kept spot against the map as it is now (F1b, D-0090): its altitude for the console line, or, when the map refuses
    /// it (a rebuilt map, say), it is dropped, with a note on the console.
    private func checkKeptSpot(entry: CityEntry) {
        guard let city = startCity, let spot = startScreen?.spot else { return }
        switch spot.check(obstacles: city, extent: city.manifest.extentM, tuning: FlightTuning.forMap(city.manifest)) {
        case .success(let start):
            startScreen?.keptSpotChecked(altitude: start.altitude)
        case .failure(let why):
            StartSpot.clear(mapName: entry.key, from: Self.defaults)
            startScreen?.dropKeptSpot(note: "START SPOT CLEARED: \(why.reason)")
        }
    }

    /// A click on the start screen's map preview, at (east, north) metres: checked against the map (F1b). Accepted, the heading
    /// step begins; refused, the console says why.
    func startMapClick(east: Double, north: Double) {
        // With the LANDMARKS list open, a click places a landmark and nothing else happens (P1b).
        if var list = startLandmarks {
            list.click(east: east, north: north)
            startLandmarks = list
            return
        }
        guard var screen = startScreen else { return }
        startMapMenuOpen = false
        guard let city = startCity else {
            // The map's package is still being opened, or could not be (the preview read, the package not).
            screen.spotNote = startPreview == nil ? "READING THE MAP — TRY AGAIN IN A MOMENT" : "THIS MAP CAN'T TAKE A START SPOT"
            startScreen = screen
            return
        }
        _ = screen.pick(east: east, north: north, obstacles: city, extent: city.manifest.extentM,
                        tuning: FlightTuning.forMap(city.manifest))
        startScreen = screen
    }

    /// L on the start screen: opens the LANDMARKS list for the chosen map (P1b). Nothing opens in the heading step or with no map.
    func openStartLandmarks() {
        guard let screen = startScreen, startMaps.indices.contains(screen.mapIndex), !screen.inHeadingStep else { return }
        let entry = startMaps[screen.mapIndex]
        startMapMenuOpen = false
        let store = Self.landmarkStore(key: entry.key, legacyKey: entry.legacyKey)
        startLandmarks = OwnLandmarkList(items: store.list(), map: LandmarkMap(entry: entry))
    }

    /// A key while the LANDMARKS list is open. The list does the key's work; the store carries out what it asks, and the list
    /// then shows the store's result (or the store's refusal).
    func startLandmarksKey(_ key: OwnLandmarkList.Key) {
        guard var list = startLandmarks else { return }
        let outcome = list.handle(key)
        startLandmarks = list
        switch outcome {
        case .none:
            return
        case .close:
            startLandmarks = nil
            return
        case .addClicked, .addTyped, .rename, .delete:
            break
        }
        guard let screen = startScreen, startMaps.indices.contains(screen.mapIndex) else { startLandmarks = nil; return }
        let entry = startMaps[screen.mapIndex]
        let store = Self.landmarkStore(key: entry.key, legacyKey: entry.legacyKey)
        do {
            var select: UUID?
            switch outcome {
            case .addClicked(let name, let east, let north):
                select = try store.addClicked(name: name, east: east, north: north, on: LandmarkMap(entry: entry)).id
            case .addTyped(let name, let point):
                select = try store.addTyped(name: name, point: point, on: LandmarkMap(entry: entry)).id
            case .rename(let id, let name):
                try store.rename(id: id, to: name)
                select = id
            case .delete(let id):
                try store.delete(id: id)
            default:
                return
            }
            let items = store.list()
            list.saved(items: items, select: select)
            startOwnLandmarks = items
            ownLandmarksChanged(key: entry.key)
        } catch {
            list.failed(error)
        }
        startLandmarks = list
    }

    /// The selected row changed: the preview's route or plan follows it.
    func startSelectionChanged() {
        guard let screen = startScreen, startMaps.indices.contains(screen.mapIndex) else { startOverlay = .none; return }
        startOverlay = StartPreview.overlay(for: screen.selected?.activity, directory: startMaps[screen.mapIndex].directory)
    }

    /// A key on the start screen.
    func startKey(_ key: StartScreen.Key) {
        guard var screen = startScreen else { return }
        let before = screen.selected?.activity
        let outcome = screen.handle(key)
        startScreen = screen
        switch outcome {
        case .none: if screen.selected?.activity != before { startSelectionChanged() }
        case .mapChanged: startMapChanged()
        case .familyChanged(let family): startFamilyChanged(family)
        case .fly(let request): fly(request)
        case .back: closeStartScreen()
        case .spotKept(let spot):
            if startMaps.indices.contains(screen.mapIndex) { spot.save(mapName: startMaps[screen.mapIndex].key, to: Self.defaults) }
        case .spotCleared:
            if startMaps.indices.contains(screen.mapIndex) { StartSpot.clear(mapName: startMaps[screen.mapIndex].key, from: Self.defaults) }
        }
    }

    /// Fly: keeps the choices (mode and settings), applies the settings, and opens the map; the flight's renderer reads
    /// `pendingStart` when it is created and starts the activity.
    func fly(_ request: StartRequest) {
        guard startMaps.indices.contains(request.mapIndex) else { return }
        // A Fly to another map is opening on the next turn of the run loop: a second press waits for it.
        guard !(pendingStart != nil && city == nil) else { return }
        gameMode = request.mode
        saveStartSettings(request.settings)
        showKeys = request.settings.keyList
        showHUD = request.settings.hud != .off
        showPerformance = request.settings.hud == .full
        labelSwitches = request.settings.labels
        flightGoesFullScreen = request.settings.display == .fullScreen
        let entry = startMaps[request.mapIndex]
        if let current = city {
            // Fly over a paused flight (S1b): a new flight. Its view is rebuilt; the old flight goes with the old view.
            if Self.sameFolder(current.directory) == Self.sameFolder(entry.directory) {
                // The same map: the open package (and its names and where-you-are index) is reused.
                dropStartScreen()
                flight = nil
                flightPaused = false
                routePicker = nil
                savePlan = nil
                planOnMap = false
                routeList = nil
                labelPanel = nil
                notice = nil
                problem = nil
                Self.defaults.set(entry.directory.path, forKey: Self.lastCityKey)
                mapKey = entry.key
                mapLegacyKey = entry.legacyKey
                pendingStart = request
                flightGeneration += 1
            } else {
                // Another map: the old flight is dropped first, and the new map opens on the next turn of the run loop, so the
                // two are never resident together. The screen stays up meanwhile, as at launch.
                startScreen?.flightBehind = false
                leaveFlight()
                pendingStart = request
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.pendingStart == request else { return }
                    self.chooseCity(entry)
                    if self.city != nil { self.dropStartScreen() } else { self.pendingStart = nil }
                }
            }
            return
        }
        pendingStart = request
        chooseCity(entry)
        if city != nil {
            startScreen = nil
            startLandmarks = nil
            startPreview = nil
            startCity = nil
            previewTask?.cancel()
            previewJob?.cancel()
        } else {
            pendingStart = nil
        }
    }
    /// Stick travel per point of pointer movement, 0.25 to 4 (1 is the default). Saved.
    var mouseSensitivity: Double = 1.0 {
        didSet { Self.defaults.set(mouseSensitivity, forKey: Self.mouseSensitivityKey) }
    }
    /// Pitch inverted for the mouse, as on a joystick. Saved.
    var mouseInvert: Bool = false {
        didSet { Self.defaults.set(mouseInvert, forKey: Self.mouseInvertKey) }
    }
    /// The renderer, so menu items and keys can reach the flight (set when the view starts).
    weak var flight: FlightRenderer?
    /// Z: the flight is frozen (the PAUSED label). Set by FlightRenderer.togglePause; a new flight starts unpaused. Not the music's pause.
    var flightPaused = false
    /// Native 5K by default; half resolution trades sharpness for about a quarter of the cost.
    var renderScale: RenderScale
    var hud = HUDReadout()
    /// The route list shown when C cycles the route (D1). Nil until the first cycle.
    var routeList: RouteList?
    /// The route picker (Shift-C), nil when it is closed. While it is open, the flight view's keys go to it (FlightInput.swift).
    var routePicker: RoutePicker?
    /// The SAVE PLAN panel (⌘S), nil when it is closed. While it is open, the flight view's keys go to it (FlightInput.swift).
    var savePlan: SavePlanPrompt?
    /// A flight plan is on the corner map (set by the renderer); the Save Plan menu item reads it through `canSavePlan`.
    var planOnMap = false
    /// The where-you-are line (1.4 step 3), 4 Hz, from the index below. Nil when nothing is within range.
    var whereLine: String?
    /// The street and landmark index of the open map, built off the main thread when the map opens.
    private(set) var whereIndex: WhereAreYou?
    /// The labels (1.4 step 4; L1): the open map's five switches, the L panel while it is open, the names of the open map (read
    /// off the main thread when it opens), and whether the "no street names" notice has been shown for this map.
    var labelSwitches = LabelSwitches.firstLaunch
    var labelPanel: LabelPanel?
    /// The names the 3D view draws: the package's own (`packageLabelSet`) with the open map's own landmarks after them (P1b).
    private(set) var labelSet: LabelSet?
    private var packageLabelSet: LabelSet?
    /// The open map's own landmarks (P1b, D-0111), for the 3D labels and the corner and full maps.
    private(set) var ownLandmarks: [OwnLandmark] = []
    var labelNoStreetsSaid = false
    /// Backing pixels per point of the flight view. The HUD and the overlays are placed in drawable pixels.
    var pixelsPerPoint = 2.0
    /// Where the overlays sit, in drawable pixels (the HUD pass sets it each frame; SwiftUI places the lists by it).
    var overlayLayout: OverlayLayout?
    /// The text the HUD's VoiceOver element reads, updated at 4 Hz.
    var hudSpeech = ""

    /// The HUD's text inputs, from the readout and the flight state.
    var hudState: HUDTextState {
        var s = HUDTextState()
        s.mode = hud.mode
        s.endless = hud.endless
        s.altitudeFt = hud.altitudeFt
        s.heightTargetFt = hud.heightTargetFt
        s.heightOffsetM = hud.heightOffsetM
        s.speedKt = hud.speedKt
        s.headingDeg = hud.headingDeg
        s.latitude = hud.latitude
        s.longitude = hud.longitude
        s.proximityWarning = hud.proximityWarning
        s.boundaryWarning = hud.boundaryWarning
        s.mouseFlight = mouseFlight
        s.notice = notice
        s.perf = HUDTextState.Perf(resolution: perf.resolution, fps: perf.fps, frameWorstMs: perf.frameWorstMs,
                                   gpuMs: perf.gpuMs, footprintMB: perf.footprintMB)
        s.problem = problem
        s.whereLine = whereLine
        return s
    }

    /// Reads the open map's label names (streets, areas, landmarks) off the main thread (1.4 step 4).
    func startLabelSet(_ package: CityPackage) {
        labelSet = nil
        packageLabelSet = nil
        labelNoStreetsSaid = false
        reloadOwnLandmarks()
        let directory = package.directory
        let excluded = recipes.excludedNames ?? []
        Task.detached(priority: .utility) { [weak self] in
            var loaded: LabelSet?
            do { loaded = try LabelSet.load(directory: directory, excluded: excluded) } catch {
                #if DEBUG
                print("gullfire-labels: names did not load: \(error)")
                #endif
            }
            // A map whose names don't load still gets its own landmarks in 3D (P1b): an empty set to add them to.
            let set = loaded ?? LabelSet(labels: nil, landmarks: [], excluded: [])
            await MainActor.run {
                guard let self, self.city?.directory == directory else { return }
                self.packageLabelSet = set
                self.rebuildLabelSet()
            }
        }
    }

    // MARK: Own landmarks (P1b, D-0111)

    /// Where own landmarks are kept: `~/Library/Application Support/Gullfire/Landmarks`, one file per map. Debug builds only:
    /// `GULLFIRE_LANDMARKS_DIR=<folder>` replaces it, for tests and captures.
    static func landmarksRoot() -> URL {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["GULLFIRE_LANDMARKS_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Gullfire/Landmarks", isDirectory: true)
    }

    /// The own-landmark store for a map key (`CityEntry.key`, with `legacyKey` as the read-only fallback).
    static func landmarkStore(key: String, legacyKey: String?) -> OwnLandmarkStore {
        OwnLandmarkStore(root: landmarksRoot(), mapID: key, legacyMapID: legacyKey)
    }

    /// Reads the open map's own landmarks again and redraws its labels. The start screen calls it after a change to the map
    /// that is open behind it (`ownLandmarksChanged`).
    func reloadOwnLandmarks() {
        guard city != nil, !mapKey.isEmpty else { ownLandmarks = []; rebuildLabelSet(); return }
        ownLandmarks = Self.landmarkStore(key: mapKey, legacyKey: mapLegacyKey).list()
        rebuildLabelSet()
    }

    /// A map's own landmarks changed (on the start screen): the open map's labels follow when it is that map.
    func ownLandmarksChanged(key: String) {
        if city != nil, key == mapKey { reloadOwnLandmarks() }
    }

    private func rebuildLabelSet() {
        guard let base = packageLabelSet else { labelSet = nil; return }
        let terrain: ObstacleSource? = (city?.isTerrain ?? false) ? city : nil
        labelSet = ownLandmarks.isEmpty ? base : base.addingOwn(ownLandmarks, terrain: terrain)
    }

    // MARK: Automatic names (1.4 D8)

    /// Builds run one at a time on this queue, at utility priority, so the flight keeps its frames.
    private static let namesQueue = DispatchQueue(label: "Gullfire.names", qos: .utility)
    /// The names build running for the open map, if any. The flight reads it each frame (`FlightRenderer`).
    var namesBuild: NamesBuildJob?
    /// When the progress notice was last set, on the CACurrentMediaTime clock (the notice updates 4 times a second).
    var namesNoticeAt = 0.0

    /// Starts the names build when the map lacks map.bin or labels.json and has its raw roads. Any build still running
    /// for another map is cancelled first; builds queue behind each other on `namesQueue`.
    /// Every open first removes `.partial` files left by a build that was interrupted (the app quit mid-build). It runs
    /// on `namesQueue`, so it waits for any earlier build of this map to stop and never races one.
    func startNamesBuild(_ package: CityPackage) {
        cancelNamesBuild()
        let directory = package.directory
        Self.namesQueue.async { NamesBuild.removeLeftovers(directory: directory) }
        guard NamesBuild.needsBuild(directory: package.directory) else { return }
        let job = NamesBuildJob(directory: package.directory)
        namesBuild = job
        namesNoticeAt = CACurrentMediaTime()
        notice = NamesBuild.progressText(0)
        noticeUntil = .greatestFiniteMagnitude
        let excluded = recipes.excludedNames ?? []
        Self.namesQueue.async { job.run(excludedNames: excluded) }
    }

    /// Asks the running names build to stop, and forgets it. Its temporary files are removed by the build itself.
    func cancelNamesBuild() {
        guard let job = namesBuild else { return }
        job.cancel()
        namesBuild = nil
        notice = nil
        noticeUntil = 0
    }

    /// Builds the where-you-are index for the open map, off the main thread. Replaced when another map opens.
    func startWhereIndex(_ package: CityPackage) {
        startLabelSet(package)
        whereIndex = nil
        whereLine = nil
        let directory = package.directory
        let excluded = recipes.excludedNames ?? []
        let landmarks = ((try? package.landmarks()) ?? []).map { (name: $0.name, east: $0.east, north: $0.north) }
        Task.detached(priority: .utility) { [weak self] in
            let graph: StreetGraph?
            do { graph = try StreetGraph.load(from: directory) } catch {
                #if DEBUG
                print("gullfire-where: streets.json did not load: \(error)")
                #endif
                return
            }
            guard let graph else {
                #if DEBUG
                print("gullfire-where: no streets.json in \(directory.path)")
                #endif
                return
            }
            let started = Date()
            // The places (1.4 suburb names) come from labels.json: none for a format 1 file, which keeps the line as it was.
            let labels = try? Labels.read(from: directory.appendingPathComponent(Labels.fileName))
            let index = WhereAreYou(graph: graph, landmarks: landmarks, excluded: excluded,
                                    places: labels?.places ?? [], home: labels?.home)
            #if DEBUG
            let ms = Date().timeIntervalSince(started) * 1000
            print(String(format: "gullfire-where: index ready (%d stretches, %d landmarks, %d places) after %.0f ms",
                         index.stretchCount, landmarks.count, labels?.places.count ?? 0, ms))
            #endif
            await MainActor.run {
                guard let self else { return }
                guard self.city?.directory == directory else {
                    #if DEBUG
                    print("gullfire-where: index dropped, the map changed")
                    #endif
                    return
                }
                self.whereIndex = index
            }
        }
    }
    /// Whether the Gullfire glider model is installed. The G legend row and the View menu item appear only when it is.
    var hasGlider = false
    var perf = PerfReadout()
    var problem: String?
    /// A short line of text over the flight (such as endless being unavailable), shown until `noticeUntil`
    /// (CACurrentMediaTime seconds). The HUD shows it, or the notice view when the HUD is off.
    var notice: String?
    var noticeUntil = 0.0

    private(set) var city: CityPackage?
    /// The maps the picker lists. Empty when `GULLFIRE_CITY` chose the map, or when none were found.
    private(set) var catalog: [CityEntry] = []
    /// The installed maps the app shows: the catalog scan, less Country maps while they are parked (D-0115), so the empty
    /// states, ⌘O and Settings treat a Country-only install as having no maps.
    private static func scanShownMaps() -> [CityEntry] {
        let all = CityCatalog.scan(roots: cityRoots())
        return countryMapsEnabled ? all : all.filter { $0.family == .town }
    }
    /// The display names for the picker, from the shipped recipe list. Empty if the file is missing, so
    /// the picker falls back to the folder names.
    let recipes: RecipeList = {
        guard let url = Bundle.main.url(forResource: "recipes", withExtension: "json"),
              let list = try? RecipeList.load(url) else { return RecipeList(format: 1, recipes: []) }
        return list
    }()
    private static let lastCityKey = "lastCity"
    /// The folder of the map flown last, so the picker can preselect it.
    var lastCityPath: String? { Self.defaults.string(forKey: Self.lastCityKey) }
    var session = SessionLog()
    let timing = PerfLog()

    /// Background music (Settings has the folder). Nothing plays at launch.
    let music = CrossfadePlayer()
    /// The MIDI piece, played as a pad through the same engine and bus as `music`. Nil if the pad could not attach.
    private(set) var midi: MIDIMusic?
    /// The MIDI piece the music keys play: endless or loop, and the file (nil: the bundled Satie). Saved like the
    /// other music settings.
    private static let midiModeKey = "midiMode"
    private static let midiFileKey = "midiFile"
    var midiMode: MIDIMusic.Mode? {
        didSet { Self.defaults.set(midiMode?.rawValue, forKey: Self.midiModeKey) }
    }
    var midiFile: URL? {
        didSet { Self.defaults.set(midiFile?.path, forKey: Self.midiFileKey) }
    }
    /// Where the app keeps its settings. Release always uses the standard domain. Debug builds can point test and
    /// automated runs at a separate suite named by an environment variable, so they never touch the owner's settings.
    static let defaults: UserDefaults = {
        #if DEBUG
        if let suite = ProcessInfo.processInfo.environment["GULLFIRE_DEFAULTS_SUITE"], let store = UserDefaults(suiteName: suite) {
            return store
        }
        #endif
        return .standard
    }()
    /// The bundled demo piece: Satie's Gymnopédie No. 1 and its loop map, both shipped in the app.
    static var bundledPiece: (midi: URL, sidecar: URL)? {
        guard let midi = Bundle.main.url(forResource: "gymnopedie_1", withExtension: "mid"),
              let sidecar = Bundle.main.url(forResource: "gymnopedie_1.loopmap", withExtension: "json") else { return nil }
        return (midi, sidecar)
    }
    private static let musicFolderKey = "musicFolder"
    private static let crossfadeKey = "crossfadeSeconds"
    var musicFolder: URL? {
        didSet { Self.defaults.set(musicFolder?.path, forKey: Self.musicFolderKey) }
    }
    var crossfadeSeconds: Double = 5 {
        didSet {
            Self.defaults.set(crossfadeSeconds, forKey: Self.crossfadeKey)
            music.fadeSeconds = crossfadeSeconds
        }
    }
    private static let pauseWhenHiddenKey = "pauseMusicWhenHidden"
    /// Pause the music while the window is hidden (another Space, minimised, covered). On by default.
    var pauseMusicWhenHidden: Bool = true {
        didSet { Self.defaults.set(pauseMusicWhenHidden, forKey: Self.pauseWhenHiddenKey) }
    }
    private var hiddenTask: Task<Void, Never>?
    private var musicPausedByHide = false
    /// What the last scan found, for Settings to show.
    var musicStatus = ""

    // MARK: Cathedral mode

    private static let cathedralPathKey = "cathedralPath"
    private static let cathedralFadeKey = "cathedralFade"
    private static let useCathedralKey = "useCathedral"
    /// The track cathedral mode loops, and the fade it uses. Kept between launches. `useCathedral`
    /// is kept apart from them, so "back to my music folder" loses nothing.
    var cathedralFile: URL? {
        didSet { Self.defaults.set(cathedralFile?.path, forKey: Self.cathedralPathKey) }
    }
    var cathedralFade: Double = 0 {
        didSet { Self.defaults.set(cathedralFade, forKey: Self.cathedralFadeKey) }
    }
    var useCathedral = false {
        didSet { Self.defaults.set(useCathedral, forKey: Self.useCathedralKey) }
    }
    /// What the cathedral sheet offers, best first. Empty while looking, or when nothing was found.
    var cathedralOffers: [CathedralFinder.Match] = []
    /// Why the sheet has no offer. Empty while looking.
    var cathedralSearchNote = ""
    /// Shown in Settings when cathedral mode could not start (the track moved or will not open).
    var cathedralNotice = ""
    var showCathedralSheet = false

    private static let paletteKey = "palette"
    private static let scaleKey = "renderScale"

    init() {
        timing.checkpoint("mark 0 process start")
        timing.mark("app model created")
        timing.startStartupSampler()
        let saved = Self.defaults.string(forKey: Self.paletteKey)
        palette = saved.flatMap(Palette.init(rawValue:)) ?? .standard
        renderScale = Self.defaults.string(forKey: Self.scaleKey).flatMap(RenderScale.init(rawValue:)) ?? .native
        if Self.defaults.object(forKey: Self.showKeysKey) != nil {
            showKeys = Self.defaults.bool(forKey: Self.showKeysKey)
        }
        if Self.defaults.object(forKey: Self.showGlobeKey) != nil {
            showGlobe = Self.defaults.bool(forKey: Self.showGlobeKey)
        }
        if Self.defaults.object(forKey: Self.mouseSensitivityKey) != nil {
            mouseSensitivity = min(4, max(0.25, Self.defaults.double(forKey: Self.mouseSensitivityKey)))
        }
        mouseInvert = Self.defaults.bool(forKey: Self.mouseInvertKey)
        // Unset or unreadable: Advanced, as every install before M2a flew.
        gameMode = Self.defaults.string(forKey: Self.gameModeKey).flatMap(GameMode.init(rawValue:)) ?? .default
        flightMode = gameMode
        // Unset or unreadable: Town, the maps every install had before Country. Parked (D-0115): always Town, the saved choice not read.
        startFamily = Self.countryMapsEnabled
            ? Self.defaults.string(forKey: Self.startFamilyKey).flatMap(MapFamily.init(rawValue:)) ?? .town
            : .town
        if ProcessInfo.processInfo.environment["GULLFIRE_CITY"] != nil && !Self.startScreenHook {
            // A named map flies straight away, as before: no picker, so scripts and renders are unchanged.
            do {
                city = try CityPackage.openMap(directory: Self.cityDirectory())
                // Keyed as the list would key it (C5): its own entry there, or by the list's rules.
                if let entry = CityCatalog.describe(Self.cityDirectory()) {
                    let known = CityCatalog.identify(entry, among: CityCatalog.scan(roots: Self.cityRoots()))
                    mapKey = known.key
                    mapLegacyKey = known.legacyKey
                } else {
                    mapKey = Self.cityDirectory().lastPathComponent
                }
                if let city { startWhereIndex(city); startNamesBuild(city) }
                timing.mark("city package opened")
                timing.checkpoint("mark 1 CityPackage.open")
            } catch {
                problem = "Could not open the city package: \(error)"
            }
        } else {
            catalog = Self.scanShownMaps()
            timing.mark("city catalog scanned")
            // The start screen, with one map as with many (S1a): the mode and what to fly are chosen there.
            openStartScreen()
        }
        if let path = Self.defaults.string(forKey: Self.musicFolderKey) {
            musicFolder = URL(fileURLWithPath: path, isDirectory: true)
        }
        if Self.defaults.object(forKey: Self.crossfadeKey) != nil {
            crossfadeSeconds = Self.defaults.double(forKey: Self.crossfadeKey)
        }
        if Self.defaults.object(forKey: Self.pauseWhenHiddenKey) != nil {
            pauseMusicWhenHidden = Self.defaults.bool(forKey: Self.pauseWhenHiddenKey)
        }
        music.fadeSeconds = crossfadeSeconds
        if let path = Self.defaults.string(forKey: Self.cathedralPathKey) {
            cathedralFile = URL(fileURLWithPath: path)
        }
        if Self.defaults.object(forKey: Self.cathedralFadeKey) != nil {
            cathedralFade = Self.defaults.double(forKey: Self.cathedralFadeKey)
        }
        useCathedral = Self.defaults.bool(forKey: Self.useCathedralKey)
        if let raw = Self.defaults.string(forKey: Self.midiModeKey) { midiMode = MIDIMusic.Mode(rawValue: raw) }
        if let path = Self.defaults.string(forKey: Self.midiFileKey) { midiFile = URL(fileURLWithPath: path) }
        // Test only (like GULLFIRE_ROUTE): GULLFIRE_MUSIC_FOLDER plays that folder without saving it,
        // and GULLFIRE_MUSIC_MUTE=1 runs the engine with the output at zero, so a run makes no sound.
        let env = ProcessInfo.processInfo.environment
        if let folder = env["GULLFIRE_MUSIC_FOLDER"] { musicFolder = URL(fileURLWithPath: folder, isDirectory: true) }
        if env["GULLFIRE_MUSIC_MUTE"] == "1" { music.outputVolume = 0 }
        #if DEBUG
        // Test hooks, Debug builds only: the MIDI mode for this run, and an autostart that turns music on as M would.
        if let mode = env["GULLFIRE_MUSIC_MIDI"].flatMap(MIDIMusic.Mode.init(rawValue:)) { midiMode = mode }
        if env["GULLFIRE_MUSIC_AUTOSTART"] == "1" { DispatchQueue.main.async { self.toggleMusic(reason: "debug autostart") } }
        #endif
        // Silent at launch: nothing plays until M.
        print("gullfire[pid \(ProcessInfo.processInfo.processIdentifier)]: started")
        do {
            midi = try MIDIMusic(engine: music.sharedEngine, output: music.musicBus)
        } catch {
            midi = nil
            print("midiloop: the pad could not attach: \(error)")
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                print("gullfire: quit requested: \((QuitSource.shared?.described ?? "menu or key"))")   // every quit, in every build
                guard let self, !self.logWritten else { return }
                self.writeLog(runSeconds: nil)
            }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didEnterFullScreenNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.timing.fullScreenAt = CACurrentMediaTime()
                self.timing.mark("entered full screen")
                self.timing.checkpoint("mark 7 full screen entered")
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(5))
                    self.timing.checkpoint("mark 8 5 s after full screen")
                    try? await Task.sleep(for: .seconds(15))
                    self.timing.checkpoint("mark 9 20 s after full screen")
                }
            }
        }
        // An offscreen run ends on its own frame clock instead (FlightRenderer.drawFrame), so a slow Mac does not shorten it.
        if !FlightRenderer.offscreenRun, let limit = ProcessInfo.processInfo.environment["GULLFIRE_SECONDS"].flatMap(Double.init) {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(limit))
                // Log before leaving full screen, so the quit transition is not in the run's numbers.
                self.writeLog(runSeconds: limit)
                NSApplication.shared.terminate(nil)
            }
        }
    }

    /// The folders the start screen searches, in order (one package reached twice is listed once, C5): `GULLFIRE_CITIES`
    /// (a folder of packages, or several separated by ":", optional), then `~/Library/Application Support/Gullfire/Cities`, then the
    /// relative `Cities` folder when running from the project.
    static func cityRoots() -> [URL] {
        var roots: [URL] = []
        if let paths = ProcessInfo.processInfo.environment["GULLFIRE_CITIES"] {
            // One folder, or several separated by ":" (searched in that order).
            roots += paths.split(separator: ":").map { URL(fileURLWithPath: String($0), isDirectory: true) }
            // Capture builds: GULLFIRE_CITIES_ONLY=1 searches that folder alone, so a capture shows the maps it names.
            #if DEBUG
            if ProcessInfo.processInfo.environment["GULLFIRE_CITIES_ONLY"] == "1" { return roots }
            #endif
        }
        roots.append(FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Gullfire/Cities", isDirectory: true))
        roots.append(URL(fileURLWithPath: "Cities", isDirectory: true))
        return roots
    }

    /// Opens a map and flies it. On failure the picker stays up and says why.
    func chooseCity(_ entry: CityEntry) {
        do {
            city = try CityPackage.openMap(directory: entry.directory)
            let known = CityCatalog.identify(entry, among: catalog)
            mapKey = known.key
            mapLegacyKey = known.legacyKey
            if let city { startWhereIndex(city); startNamesBuild(city) }
            problem = nil
            startScreen = nil
            startLandmarks = nil
            Self.defaults.set(entry.directory.path, forKey: Self.lastCityKey)
        } catch {
            problem = "Could not open \(entry.name): \(error)"
        }
    }

    /// Asks for any map folder and opens it, for maps outside the searched folders.
    func chooseCityFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose a map folder: one that holds manifest.json and the solids, lines and obstacles files."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let entry = CityCatalog.describe(url) {
            chooseCity(entry)
        } else {
            problem = "\(url.lastPathComponent) is not a map package: it needs manifest.json, solids.bin, lines.bin and obstacles.bin."
        }
    }

    /// Capture builds: GULLFIRE_START_SCREEN=1 shows the start screen even when GULLFIRE_CITY names a map (which otherwise flies
    /// straight away, so scripts and renders are unchanged).
    static var startScreenHook: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["GULLFIRE_START_SCREEN"] == "1"
        #else
        false
        #endif
    }

    /// Whether Flight ▸ Start Screen… (Command-O) does anything: with a map to choose, in flight or on the screen.
    var canChooseMap: Bool { ChooseMap.isAvailable(mapCount: city != nil ? max(1, catalog.count) : catalog.count) }

    /// Whether Flight ▸ Save Plan… (Command-S) does anything: in flight, with a plan on the map, and no panel open over the flight.
    var canSavePlan: Bool {
        SavePlanAvailability.isAvailable(inFlight: city != nil, planOnMap: planOnMap,
                                         panelOpen: routePicker != nil || savePlan != nil || startScreen != nil)
    }

    /// Where saved flight plans live: `~/Library/Application Support/Gullfire/Plans`, one folder per map inside. Debug builds only:
    /// `GULLFIRE_PLANS_DIR=<folder>` replaces it, for tests and captures.
    static func plansRoot() -> URL {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["GULLFIRE_PLANS_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Gullfire/Plans", isDirectory: true)
    }

    /// Moves a saved plan's file to the Trash. In a Debug build with `GULLFIRE_PLANS_DIR` set (a test or capture run) the file goes to
    /// a `.test-trash` folder beside the plans instead, so a run never touches the real Trash.
    static func trashPlanFile(_ url: URL) throws {
        #if DEBUG
        if ProcessInfo.processInfo.environment["GULLFIRE_PLANS_DIR"]?.isEmpty == false {
            let bin = plansRoot().appendingPathComponent(".test-trash", isDirectory: true)
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: bin.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent))
            return
        }
        #endif
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    /// Ends the flight in progress (S1a: the start screen replaces it; S1b will pause it behind the screen instead). Dropping the
    /// city drops the flight view, and with it the renderer and its buffers, so two maps are never resident at once.
    private func leaveFlight() {
        pendingStart = nil
        labelPanel = nil
        routeList = nil
        flight = nil
        flightPaused = false
        // A panel left open would meet the next map's flight (and a plan is not on the next map).
        routePicker = nil
        savePlan = nil
        planOnMap = false
        city = nil
        whereIndex = nil
        whereLine = nil
        labelSet = nil
        packageLabelSet = nil
        ownLandmarks = []
        cancelNamesBuild()
        problem = nil
        catalog = Self.scanShownMaps()
    }

    /// Where the package is. `GULLFIRE_CITY` wins. Otherwise the first folder that holds a
    /// manifest: `~/Library/Application Support/Gullfire/Cities/Chicago` (a Finder launch has no
    /// project folder), then the relative `Cities/Chicago` (running from the project folder).
    /// If neither exists, the Application Support path, which the empty state names.
    static func cityDirectory() -> URL {
        if let path = ProcessInfo.processInfo.environment["GULLFIRE_CITY"] {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        let support = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Gullfire/Cities/Chicago", isDirectory: true)
        let relative = URL(fileURLWithPath: "Cities/Chicago", isDirectory: true)
        for candidate in [support, relative]
        where FileManager.default.fileExists(atPath: candidate.appendingPathComponent("manifest.json").path) {
            return candidate
        }
        return support
    }

    private(set) var logWritten = false

    /// Writes the run's summary once. Called when the run's timer fires, or at quit if no timer ran.
    func writeLog(runSeconds: Double?) {
        guard !logWritten else { return }
        logWritten = true
        timing.mark("log written")
        timing.printBucket()   // the final, partial 15 s bucket
        print(session.line())
        print("gullfire-gpu: errors \(timing.gpuErrorCount), first at \(timing.firstGPUErrorAt.map { String(format: "%.3f s", $0) } ?? "none")")
        for line in timing.phaseSummary(runSeconds: runSeconds) { print(line) }
        print("gullfire-perf: quit begins at epoch \(timing.wallClock(CACurrentMediaTime()))")  // exit peak is sampled after this
    }

    /// Toggles the resolution. Moved off the R key in M3, which is level off.
    func toggleResolutionFromMenu() {
        toggleRenderScale()
    }

    func toggleRenderScale() {
        renderScale = renderScale.toggled
        Self.defaults.set(renderScale.rawValue, forKey: Self.scaleKey)   // saved only on a user press
    }

    /// B cycles default, brand, lime and back to default.
    func cyclePalette() {
        switch palette {
        case .standard: palette = .brand
        case .brand: palette = .lime
        case .lime: palette = .standard
        }
    }

    // MARK: Music

    /// Scans the chosen folder off the main thread, then plays its tracks in a random order.
    /// Does nothing when no folder has been chosen. Files that will not open are logged and skipped.
    /// Whether any music source is on, and whether sound is coming out.
    var isMusicOn: Bool { music.isOn || (midi?.isOn ?? false) }
    var isMusicPlaying: Bool { music.isPlaying || (midi?.isPlaying ?? false) }
    /// The title of what is playing, for Settings.
    var nowPlayingTitle: String { midi?.isOn == true ? (midi?.title ?? "") : music.currentTitle }

    /// Stops every music source. Only one plays at a time.
    func stopAllMusic() {
        music.stop()
        midi?.stop()
    }

    /// The comma key: play or pause whichever source is on.
    func togglePause() {
        if midi?.isOn == true { midi?.togglePlayPause() } else { music.togglePlayPause() }
    }

    /// Starts the MIDI piece: the chosen file or the bundled Satie, endless or loop, with a new seed each start.
    func startMIDI(reason: String) {
        let mode = midiMode ?? .endless
        let chosenPiece: (midi: URL, sidecar: URL)? = midiFile.map { (midi: $0, sidecar: MIDIMusic.sidecarURL(for: $0)) } ?? Self.bundledPiece
        // D9 guard (4.2): the same piece already playing in this mode is ignored, so a stray second call cannot restart it.
        // Checked before anything stops. Logged with the reason, as the start is.
        if let chosenPiece, let midi, midi.isAlreadyPlaying(chosenPiece.midi, mode: mode) {
            print("midiloop[pid \(ProcessInfo.processInfo.processIdentifier)]: start ignored, already playing, reason \(reason)")
            return
        }
        stopAllMusic()
        guard let midi else { musicStatus = "The MIDI pad is not available."; return }
        guard let piece = chosenPiece else {
            musicStatus = "The demo piece is missing from the app."
            return
        }
        do {
            try midi.start(midi: piece.midi, sidecar: piece.sidecar, mode: mode, seed: UInt64.random(in: 1...UInt64.max), reason: reason)
            musicStatus = "MIDI piece, \(mode == .endless ? "endless" : "looping")"
        } catch {
            musicStatus = "The MIDI piece would not play: \(error)"
        }
    }

    func startMusic() {
        stopAllMusic()
        if useCathedral { startCathedral(); return }
        music.fadeSeconds = crossfadeSeconds
        guard let folder = musicFolder else { musicStatus = ""; return }
        musicStatus = "Looking for music…"
        Task { @MainActor in
            let result = await Task.detached(priority: .utility) { MusicLibrary.scan(folder: folder) }.value
            // The folder may have been changed while scanning.
            guard folder == self.musicFolder else { return }
            for skipped in result.skipped { print("gullfire-music: skipped \(skipped.url.lastPathComponent): \(skipped.reason)") }
            if result.tracks.isEmpty {
                self.musicStatus = "No playable music in this folder."
                return
            }
            var generator = SystemRandomNumberGenerator()
            let order = MusicLibrary.shuffled(result.tracks, using: &generator)
            self.musicStatus = "\(result.tracks.count) tracks" + (result.skipped.isEmpty ? "" : ", \(result.skipped.count) skipped")
            self.music.start(tracks: order)
        }
    }

    /// Plays the cathedral track alone on a loop with its fade. A track that has moved or will not
    /// open turns cathedral mode off and falls back to the music folder, with a note in Settings.
    private func startCathedral() {
        guard let url = cathedralFile else { useCathedral = false; startMusic(); return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            cathedralNotice = "The cathedral track has moved. Playing your music folder instead."
            useCathedral = false
            startMusic()
            return
        }
        musicStatus = "Looking for the cathedral track…"
        Task { @MainActor in
            let seconds = await Task.detached(priority: .utility) { MusicLibrary.length(of: url) }.value
            // The mode may have been left, or another track chosen, while the file was opening.
            guard self.useCathedral, self.cathedralFile == url else { return }
            guard let seconds else {
                self.cathedralNotice = "The cathedral track will not open. Playing your music folder instead."
                self.useCathedral = false
                self.startMusic()
                return
            }
            let longest = CrossfadePlan.longestLoopFade(duration: seconds)
            self.music.fadeSeconds = self.cathedralFade > 0 ? min(self.cathedralFade, longest) : longest
            self.music.start(tracks: [url])
            if self.music.isOn {
                self.cathedralNotice = ""
                self.musicStatus = "Cathedral track, looping"
            } else {
                self.cathedralNotice = "The cathedral track would not play."
            }
        }
    }

    /// The cathedral button: looks for the track by its length in the music folder and the Music
    /// library. The sheet then offers what it finds.
    func findCathedral() {
        cathedralOffers = []
        cathedralSearchNote = "Looking…"
        showCathedralSheet = true
        let folders = searchFolders()
        Task { @MainActor in
            let lengths = await Task.detached(priority: .utility) { MusicLibrary.lengths(in: folders) }.value
            let matches = CathedralFinder.rank(lengths)
            self.cathedralOffers = matches
            self.cathedralSearchNote = matches.isEmpty
                ? "No track about \(CathedralFinder.clock(CathedralFinder.targetSeconds)) long was found in your music folder or your Music library. You can choose the file yourself."
                : ""
        }
    }

    /// The chosen music folder, then the Music library folder (skipped if it is missing).
    private func searchFolders() -> [URL] {
        var folders: [URL] = []
        if let musicFolder { folders.append(musicFolder) }
        if let library = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first {
            folders.append(library.appendingPathComponent("Music"))
        }
        var seen = Set<String>()
        return folders.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    /// The sheet's "Choose a File…": any playable file, with its own length.
    func chooseCathedralFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio]
        panel.prompt = "Choose"
        panel.message = "Choose the track to loop. Its length sets the longest fade."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        cathedralOffers = []
        cathedralSearchNote = "Looking…"
        Task { @MainActor in
            let seconds = await Task.detached(priority: .utility) { MusicLibrary.length(of: url) }.value
            if let seconds {
                self.cathedralOffers = [CathedralFinder.Match(url: url, seconds: seconds, nameHit: false)]
                self.cathedralSearchNote = ""
            } else {
                self.cathedralSearchNote = "That file will not open."
            }
        }
    }

    /// The sheet's "Play on Loop": the chosen track and fade start cathedral mode.
    func useCathedralTrack(_ match: CathedralFinder.Match, fade: Double) {
        midiMode = nil
        cathedralFile = match.url
        cathedralFade = fade
        useCathedral = true
        cathedralNotice = ""
        showCathedralSheet = false
        startMusic()
    }

    /// "Back to my music folder": the shuffle again. The track and fade are kept.
    func leaveCathedral() {
        useCathedral = false
        cathedralNotice = ""
        startMusic()
    }

    /// What M plays now, as the Settings radio shows it.
    var musicSource: MusicSource {
        MusicState(useCathedral: useCathedral, midiMode: midiMode,
                   hasMIDIFile: midiFile != nil, hasMusicFolder: musicFolder != nil).source
    }

    /// The Settings choice of what M plays. A source with nothing chosen yet (no folder, track or file) asks for it
    /// first and changes nothing until then. If music is on, the new choice starts at once.
    func chooseSource(_ source: MusicSource) {
        switch source {
        case .folder where musicFolder == nil:
            midiMode = nil
            useCathedral = false
            chooseMusicFolder()
            return
        case .cathedral where cathedralFile == nil:
            midiMode = nil
            findCathedral()
            return
        case .midiFile(let loop) where midiFile == nil:
            midiMode = loop ? .loop : .endless
            useCathedral = false
            chooseMIDIFile()
            return
        default:
            break
        }
        let wasOn = isMusicOn
        if wasOn { stopAllMusic() }
        switch source {
        case .demo(let loop):
            midiFile = nil
            midiMode = loop ? .loop : .endless
            useCathedral = false
        case .folder:
            midiMode = nil
            useCathedral = false
        case .cathedral:
            midiMode = nil
            useCathedral = true
        case .midiFile(let loop):
            midiMode = loop ? .loop : .endless
            useCathedral = false
        }
        cathedralNotice = ""
        if wasOn { toggleMusic(reason: "Settings: source change") }
    }

    /// The Settings resolution choice. Saved on each choice, as the View menu toggle is.
    func setRenderScale(_ scale: RenderScale) {
        renderScale = scale
        Self.defaults.set(scale.rawValue, forKey: Self.scaleKey)
    }

    /// N: the next track. A cathedral loop has only its one track, and the MIDI piece has none, so N does nothing there.
    func nextTrack() {
        if !useCathedral, midi?.isOn != true { music.next() }
    }

    /// Called when the window becomes visible or hidden. Hidden for more than 1.5 s pauses the music (if the
    /// setting is on); the short hide while entering full screen does not. Visible again resumes it, but only
    /// if it was this that paused it, never a pause the user chose.
    func windowVisibilityChanged(visible: Bool) {
        hiddenTask?.cancel()
        if visible {
            if musicPausedByHide {
                musicPausedByHide = false
                if isMusicOn, !isMusicPlaying { togglePause(); print("gullfire-music: resumed, window visible") }
            }
            return
        }
        guard pauseMusicWhenHidden else { return }
        hiddenTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, self.isMusicOn, self.isMusicPlaying else { return }
            self.togglePause()
            self.musicPausedByHide = true
            print("gullfire-music: paused, window hidden")
        }
    }

    /// M: music on or off. The last choice plays (the MIDI piece, the cathedral, or the folder). With nothing
    /// chosen, the bundled Satie plays endlessly.
    func toggleMusic(reason: String = "M key") {
        if isMusicOn { stopAllMusic(); return }
        if midiMode != nil { startMIDI(reason: reason); return }
        if useCathedral || musicFolder != nil { startMusic(); return }
        startMIDI(reason: reason)
    }

    /// Asks for a MIDI file and plays it endlessly.
    func chooseMIDIFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "mid") ?? .data]
        panel.prompt = "Choose"
        panel.message = "Choose a MIDI file. It plays as a soft pad, endlessly, with its loop map saved beside it."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        midiFile = url
        midiMode = midiMode ?? .endless
        useCathedral = false
        showCathedralSheet = false
        startMIDI(reason: "Choose MIDI File")
    }

    /// Asks for the music folder (folders only) and starts playing from it.
    func chooseMusicFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder that holds your music. Subfolders are included."
        if panel.runModal() == .OK, let url = panel.url {
            musicFolder = url
            midiMode = nil
            startMusic()
        }
    }
}
