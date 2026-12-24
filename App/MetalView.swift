import AppKit
import GullfireKit
import Metal
import MetalKit
import QuartzCore
import SwiftUI

/// The package's street graph, as the background load leaves it. `.none`: the package has no streets.json.
enum StreetLoad: Sendable {
    case notLoaded
    case loading
    case ready(StreetGraph)
    case none
}

/// Drives the flight view: one frame per display refresh. Each frame it reads the pilot's input,
/// advances the simulation, follows the aircraft with the chase camera, and draws. It runs on the
/// main actor, as the window does.
@MainActor
final class FlightRenderer: NSObject, MTKViewDelegate {
    private let model: AppModel
    private let renderer: Renderer
    /// The key list's and route list's real sizes, for OverlayLayout (see OverlaySizer in FlightView.swift).
    private let overlaySizer = OverlaySizer()
    private let city: CityPackage
    private let frame: LocalFrame
    private let input: FlightInput
    private var simulation: Simulation
    private var chase = ChaseCamera()
    /// The Gullfire glider model is loaded (it is private, so it may be absent). The glider is drawn only when G has turned it on.
    private var gliderAvailable = false
    private var showsAircraft = false
    /// The two cruise routes (Scenic, River), in the order C cycles them.
    private let routes: [Route]
    /// The flight tuning. `GULLFIRE_FLOOR=10` (metres, 5 or more) lowers the floor and the avoidance clearance together, for
    /// flying the street routes lower; unset it is the usual 15 m.
    private let tuning: FlightTuning
    private var routeIndex = 0
    /// Click to fly (1.5): the open plan being flown, built from a click on the corner map. While it is set it is the flown
    /// route; at its end (an open plan) it carries on along a planned leg to the nearest route (`PlannedFlight.joinCandidates`), which
    /// then takes over, or circles when none can be reached. `flightPlan` holds
    /// the plan's points, which the corner map marks. `planGeneration` voids a plan still being built when anything
    /// else takes over; `planCount` numbers the plans (the route name keys the roof cache, so each is unique).
    private var planned: Route?
    /// The plan on the map (1.5, flight plans): its points, the one being flown to, and Loop. Nil when there is none. A plain
    /// click builds a draft first and sets this only when the plan is built; Shift-click sets it at once.
    private var flightPlan: FlightPlan? {
        didSet {
            // The Flight ▸ Save Plan… item is enabled while a plan is on the map (written only when that changes).
            let on = flightPlan != nil
            if model.planOnMap != on { model.planOnMap = on }
        }
    }
    /// The flown route's altitude at each point of the applied plan, with the points it was made for (saved with the plan).
    private var planPointAltitudes: (points: [SIMD2<Double>], altitudes: [Double]) = ([], [])
    /// The map's saved plans (C4b), where the packaged routes are `routes`: the store reads and writes `Plans/<map id>/`.
    private lazy var planStore = PlanStore(root: AppModel.plansRoot(), mapID: model.mapKey, legacyMapID: model.mapLegacyKey)
    /// The plans the route picker lists (MY PLANS): the picker's plan items count on from `routes.count`.
    private var savedPlans: [SavedPlan] = []
    /// The plan the SAVE PLAN panel is saving, as it was when the panel opened (the flight goes on behind the panel).
    private var planBeingSaved: (plan: FlightPlan, altitudes: [Double])?
    /// Loop (O) is a switch that lasts across plans until it is toggled.
    private var loopSwitch = false
    /// The leg the plan stopped before (it cannot be flown), while the plan stays on the map.
    private var planStop: PlannedFlight.Stop?
    /// For each plan point, the sample of the flown open route at which it is reached (nil: never).
    private var planReached: [Int?] = []
    /// A loop plan: its closed route and each point's sample on it. It is flown once the lead-in (`planned`) is finished.
    private var planLoopRoute: (route: Route, indices: [Int])?
    /// The loop is the flown route, not the lead-in.
    private var planInLoop = false
    /// The way back the applied plan ends with (J1): the planned leg to a route, and that route's place in `routes`. The join's
    /// points are not plan points. Nil for a loop (and when no route could be joined).
    private var planJoin: (plan: PlannedFlight.JoinPlan, route: Int)?
    /// The circling loop the applied plan ends with when no route could be joined (the way back, instead of `planJoin`).
    private var planCircling: PlannedFlight.Circling?
    /// The applied plan's way back could be built neither as a join nor as a circle (`Built.noWayBack`).
    private var planNoWayBack = false
    /// Where the flown plan is: on its own legs, on the planned leg back to a route, or circling.
    private enum PlanStage { case plan, joining, circling }
    private var planStage = PlanStage.plan
    /// The legs built so far, by their two end points. A leg does not depend on the aircraft, so edits reuse them.
    private var legCache: [PlannedFlight.LegKey: Result<PlannedFlight.Leg, PlannedFlight.PlanFailure>] = [:]
    /// Every leg of the applied build, good or not, as the map draws it (X marks for the failed ones).
    private var planStatuses: [PlannedFlight.LegStatus] = []
    /// The plan point each leg of the flown lead-in ends at, and the sample it ends at (a loop's lap passes point 1 twice).
    private var planLeadSteps: [(point: Int, sample: Int)] = []
    /// The last plan that was applied (built and taken over), with what the map knows of it: what comes back when a build for
    /// an edit is voided (`voidPendingBuild`).
    private var appliedPlan: (plan: FlightPlan, stop: PlannedFlight.Stop?, statuses: [PlannedFlight.LegStatus])?
    private var planWorker: Task<Void, Never>?
    private var planProgressShown = false
    /// The notice a progress line covered, and when it would have ended.
    private var noticeUnderProgress: (text: String, until: Double)?
    private var planGeneration = 0
    /// The newest click's plan request, so an older plan that finishes building later is dropped.
    private var planRequest = 0
    /// A plan has been asked for and is still being built.
    private var planPending = false
    private var planCount = 0
    /// The file name of each route in `routes` (scenic, river; a Country map's valley-N), for GULLFIRE_ROUTE.
    private var routeKeys: [String] = []
    /// The display name of each of a Country map's routes, by key (the manifest's `routes`). Empty for a Town.
    private var routeNames: [String: String] = [:]
    private var pilot: Pilot
    private var autopilotHint: Int?
    /// The height the autopilot flies above (or below) the route, in metres: T raises it, V lowers it. Reset on a route change.
    private var heightOffset: Double = 0
    /// A hand-back below the roofs in progress (nil otherwise).
    private var handBack: HandBack?
    /// Whether the current hand-back has already asked for its obstacle pages (reset when no hand-back is in progress).
    private var handBackPrefetched = false
    /// Endless flight (U). `endless` is the loop source; nil means endless is off. `endlessRoute` and `endlessPlan` are the
    /// loop being flown (nil until the first loop is built). `endlessPending` is the next loop, built from `endlessPlan`
    /// so it starts where the aircraft will be at the swap point. `swapTrigger` fires when the route index reaches the
    /// swap point; then the pending loop takes over. `buildingNext` is true while a build runs for the current
    /// `endlessGeneration`; U and OFF change the generation, so a build that finishes after a change is thrown away.
    private var endless: EndlessFlight?
    private var endlessRoute: Route?
    private var endlessPlan: RoutePlan?
    private var endlessPending: (route: Route, plan: RoutePlan, label: String, chained: Bool)?
    private var endlessLabel = ""
    private var swapTrigger = SwapTrigger(swapIndex: 0, count: 1)
    private var buildingNext = false
    private var endlessGeneration = 0
    /// How many loops have been flown this run, for the HUD (the route's own name carries the seed offset, which jumps).
    private var endlessCount = 0
    /// After a forced hand-back onto a street loop ends, the aircraft flies high for a minute and settles onto the route.
    private var entryPending = false
    private var entryClock: Double?
    /// The package's street graph, loaded on a background task when the map opens (startStreetLoad). Endless flight (U) builds its
    /// loops from it.
    private var streetState: StreetLoad = .notLoaded
    /// The Metal view, which gives the mouse back when endless flight turns on (see releaseMouseForEndless).
    weak var mouseView: FlightMTKView?
    /// The mode this flight was started in: fixed when the renderer is created (`model.gameMode` then, or GULLFIRE_MODE in a Debug
    /// build) and never changed while it flies. A change in Flight ▸ Mode is the preference, and applies to the next flight.
    let flightMode: GameMode
    private var lastSimTime: Double?
    private var lastHUD = 0.0
    private var lastFrameTime: Double?
    private var windowStart = CACurrentMediaTime()
    private var windowFrames = 0
    private var windowWorst = 0.0
    private var recentGPU: [Double] = []
    private var lastPublish = 0.0
    /// The last times the where-you-are line and the HUD's VoiceOver text were refreshed (4 Hz).
    private var lastWhere = 0.0
    /// The label placement (1.4 step 4): its state, the last result, and what the last result was made for.
    private let labelPlacer = LabelPlacer()
    private var labelPlaced: [PlacedLabel] = []
    private var labelLastTime: Double?
    #if DEBUG
    private var labelPlaceMsMax = 0.0
    private var labelPlaceCount = 0
    #endif
    private var lastSpeech = 0.0
    private var lastFootprint = 0.0
    private var firstFrameMarked = false
    /// The launch hint (D6): the route list with its hint line, shown once. Waits for full screen to settle
    /// when the window is going full screen, so the switch does not use up the hold.
    private var launchHintPending = true
    private var fullScreenSettled = false
    /// When the first frame was presented (seconds, the frame clock), for the launch hint's wait.
    private var firstFrameAt: Double?
    /// The flight window, set when the view joins it, so the launch announcement goes to this window and not to whatever is key.
    weak var window: NSWindow?

    /// Capture builds only: GULLFIRE_OFFSCREEN=1 draws the real renderer into an offscreen texture on a frame clock of 1/60 s per frame, with no
    /// drawable, so an occluded window or a sleeping display cannot throttle a memory run. Always false in the shipped app.
    static var offscreenRun: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["GULLFIRE_OFFSCREEN"] == "1"
        #else
        false
        #endif
    }

    #if DEBUG
    private var offscreenStarted = false
    private var offscreenBase: Double?
    private var offscreenFrames = 0
    private var offscreenActivity: NSObjectProtocol?
    /// Starts the frame thread for the offscreen run and keeps App Nap and idle sleep off for as long as the app runs.
    func startOffscreenRun(view: MTKView) {
        guard Self.offscreenRun, !offscreenStarted else { return }
        offscreenStarted = true
        offscreenActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Offscreen memory run")
        // GULLFIRE_OFFSCREEN_PIPELINED=1: frames queue up to the in-flight limit, as a window's do, instead of waiting for the GPU.
        if ProcessInfo.processInfo.environment["GULLFIRE_OFFSCREEN_PIPELINED"] == "1" { renderer.waitsForGPU = false }
        // A timer on the main run loop was throttled to about a tenth of its rate once the window was covered, App Nap or no.
        // So a plain thread asks the main queue for each frame and waits for it: no timer, and the pace is the GPU's.
        // The frame clock (see drawFrame) is 1/60 s per frame, so how fast the frames come changes nothing in the run.
        let thread = Thread { [weak self, weak view] in
            while true {
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { if let self, let view { self.drawFrame(view) } }
                    done.signal()
                }
                done.wait()
                if self == nil || view == nil { return }
            }
        }
        thread.qualityOfService = .userInitiated
        thread.name = "Gullfire offscreen frames"
        thread.start()
        model.timing.checkpoint("offscreen run started")
    }
    #endif

    /// `start` is the start screen's request (nil for a launch with `GULLFIRE_CITY`): its route is where the aircraft starts. The
    /// rest of it is started by `begin`, once the renderer exists.
    init(model: AppModel, city: CityPackage, view: MTKView, input: FlightInput, width: Int, height: Int,
         start request: StartRequest? = nil) throws {
        self.model = model
        self.city = city
        self.input = input
        var mode = model.gameMode
        #if DEBUG
        // Capture build: GULLFIRE_MODE=simple|advanced forces this flight's mode at launch, whatever the saved preference says.
        if let forced = ProcessInfo.processInfo.environment["GULLFIRE_MODE"].flatMap(GameMode.init(rawValue:)) { mode = forced }
        #endif
        flightMode = mode
        model.flightMode = mode
        // The map's label switches (L1): the start screen's for this map, or the ones kept for it.
        model.labelSwitches = request?.settings.labels ?? LabelSwitches.load(mapName: model.mapKey, legacyName: model.mapLegacyKey, from: AppModel.defaults)
        model.labelPanel = nil
        renderer = try Renderer(city: city, width: width, height: height, offscreen: Self.offscreenRun,
                                checkpoint: { name in MainActor.assumeIsolated { model.timing.checkpoint(name) } })
        // The wireframe glider: drawn and followed closely when the model file is there; without it the app
        // is as before (nothing drawn, the distant camera).
        if let glider = AircraftModel.installed(), (try? renderer.loadAircraft(glider)) != nil {
            gliderAvailable = true
            model.hasGlider = true
            model.timing.checkpoint("aircraft model loaded (\(glider.name))")
        }
        // Test hook for the tiles runs: GULLFIRE_NO_CULL=1 draws every tile.
        if ProcessInfo.processInfo.environment["GULLFIRE_NO_CULL"] == "1" { renderer.culling = false }
        #if DEBUG
        // Capture build: GULLFIRE_MAP=whole|whole-borders|near opens the corner map at launch, so an offscreen run captures it.
        if let name = ProcessInfo.processInfo.environment["GULLFIRE_MAP"], let mode = CornerMapMode(hookName: name) {
            renderer.mapMode = mode
        }
        // Capture build: GULLFIRE_LABELS=streets,landmarks,towns,neighbourhoods,borders (any of them, or "none") sets the label
        // switches at launch, for this run only (they are not saved).
        if let text = ProcessInfo.processInfo.environment["GULLFIRE_LABELS"] {
            let on = Set(text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
            labelsForced = LabelSwitches(streets: on.contains("streets"), landmarks: on.contains("landmarks"), towns: on.contains("towns"),
                                         neighbourhoods: on.contains("neighbourhoods"), borders: on.contains("borders"))
        }
        #endif
        // A draw distance for a large or dense package (DrawDistancePolicy: over 200 km² or over 1.5 M line segments).
        // GULLFIRE_DRAW_DISTANCE=metres overrides it (0 turns it off).
        let extent = city.manifest.extentM
        let areaKm2 = (extent.maxEast - extent.minEast) * (extent.maxNorth - extent.minNorth) / 1e6
        let drawOverride = ProcessInfo.processInfo.environment["GULLFIRE_DRAW_DISTANCE"].flatMap(Float.init)
        renderer.drawDistance = city.isTerrain
            ? DrawDistancePolicy.terrainDistance(segments: city.manifest.segmentCount, override: drawOverride)
            : DrawDistancePolicy.distance(areaKm2: areaKm2, segments: city.manifest.segmentCount, override: drawOverride)
        #if DEBUG
        // Capture build: GULLFIRE_SEGMENT_BUDGET=thousands of segments in view (an option under test).
        renderer.segmentBudget = ProcessInfo.processInfo.environment["GULLFIRE_SEGMENT_BUDGET"].flatMap(Int.init).map { $0 * 1000 }
        #endif
        // Test hook for level of detail: GULLFIRE_LOD=d1,d2[,s] in metres, with the
        // optional minimum screen fraction s. Off by default.
        if let text = ProcessInfo.processInfo.environment["GULLFIRE_LOD"] {
            let v = text.split(separator: ",").compactMap { Float($0) }
            if v.count == 2 || v.count == 3, v[0] >= 0, v[0] <= v[1], v.count == 2 || v[2] > 0 {
                renderer.levelOfDetail = LevelOfDetail(d1: v[0], d2: v[1], minScreenFraction: v.count == 3 ? v[2] : nil)
            }
        }
        for milestone in renderer.startupTimes { model.timing.mark(milestone.name, at: milestone.t) }
        model.timing.drawableSize = "\(width)x\(height)"
        if let layer = view.layer as? CAMetalLayer { renderer.attach(layer: layer) }
        frame = LocalFrame(lon0: city.manifest.origin.lon, lat0: city.manifest.origin.lat)
        // The routes come from the package. Without them the app flies manually only.
        let dir = city.directory.appendingPathComponent("routes", isDirectory: true)
        // Scenic and River, in the order C cycles them (CityCatalog.routeKeys). A Country map lists its routes in its manifest
        // (TM4), in that order, with their names. Any street-N.json beside them is not loaded.
        let manifestRoutes = city.isTerrain ? (city.manifest.routes ?? []) : []
        routeNames = Dictionary(manifestRoutes.map { ($0.key, $0.name) }, uniquingKeysWith: { first, _ in first })
        let fileKeys = city.isTerrain ? manifestRoutes.map(\.key) : ["scenic", "river"]
        let loaded = fileKeys.compactMap { key in (try? Route.load(dir.appendingPathComponent("\(key).json"))).map { (key, $0.preparedIfStreet(obstacles: city)) } }
        routes = loaded.map { $0.1 }
        routeKeys = loaded.map { $0.0 }
        // The map's own tuning: its ceiling comes from the manifest (`ceilingM`; 1500 m for a city).
        var flightTuning = FlightTuning.forMap(city.manifest)
        if let f = ProcessInfo.processInfo.environment["GULLFIRE_FLOOR"].flatMap(Double.init), f >= 5 {
            flightTuning.floor = f
            flightTuning.clearance = f
        }
        #if DEBUG
        // Capture builds only: GULLFIRE_CEILING=<metres> lowers the ceiling, so a plan leg over tall roofs can be shown failing
        // ("too tall"); with the usual 1500 m no roof in a package is tall enough (C4a's stills).
        if let c = ProcessInfo.processInfo.environment["GULLFIRE_CEILING"].flatMap(Double.init), c >= 100 { flightTuning.ceiling = c }
        #endif
        tuning = flightTuning
        // The boundary globe (B1): centred on the map, every corner inside it, never lower than 1.25 × the ceiling.
        var thinsTop = false
        #if DEBUG
        // Capture build: GULLFIRE_GLOBE_THIN=1 draws the thinned-top option, for the owner's pole question (B1).
        thinsTop = ProcessInfo.processInfo.environment["GULLFIRE_GLOBE_THIN"] == "1"
        #endif
        try renderer.loadGlobe(BoundaryGlobe(extent: city.manifest.extentM, ceiling: flightTuning.ceiling, thinsTop: thinsTop))
        // Start in cruise on Scenic, at the route's first sample.
        pilot = Pilot(mode: routes.isEmpty ? .manual : .auto)
        // Test hook for the M6 runs: GULLFIRE_ROUTE=river starts on River instead of Scenic.
        // GULLFIRE_ROUTE names the route to start on: scenic or river (a test hook; C cycles as before).
        if let name = ProcessInfo.processInfo.environment["GULLFIRE_ROUTE"], let i = routeKeys.firstIndex(of: name) { routeIndex = i }
        // The start screen's route (S1a): the aircraft starts on it.
        if case .route(let key)? = request?.activity, let i = routeKeys.firstIndex(of: key) { routeIndex = i }
        let startRoute = routes.indices.contains(routeIndex) ? routes[routeIndex] : nil
        let first = startRoute?.samples.first
        let second = startRoute.flatMap { $0.samples.count > 1 ? $0.samples[1] : nil }
        var start: FlightState
        if let a = first, let b = second {
            start = FlightState(east: a.east, north: a.north, altitude: a.altitude,
                                heading: atan2(b.east - a.east, b.north - a.north), speed: a.speed)
        } else if city.isTerrain {
            // A Country map with no route: the safe start over the map's centre, in hand flying (TM3).
            start = FlightStart.countryDefault(package: city, tuning: flightTuning)
            pilot = Pilot(mode: .manual)
        } else {
            // No routes: start over the package origin, whichever city this is.
            start = FlightState(east: 0, north: 0, altitude: 350, heading: 0,
                                speed: 85 * FlightTuning.knotsToMetresPerSecond)
        }
        // The start screen's spot (F1b): the aircraft starts there, at the spot's altitude, facing the chosen heading; `begin`
        // then builds the first leg from it. A spot this map now refuses is ignored and the flight starts as without one.
        if let spot = request?.spot, case .success(let checked) = spot.check(obstacles: city, extent: city.manifest.extentM, tuning: flightTuning) {
            startSpot = checked
            start = checked.state
        } else if request?.spot != nil {
            model.timing.checkpoint("start spot refused by this map: the flight starts without it")
        }
        #if DEBUG
        // Capture build: GULLFIRE_START=e,n,altM,headingDeg puts the aircraft there, in manual flight with cruise off (north
        // is 0 degrees, as the heading is elsewhere).
        var begin = start
        if let text = ProcessInfo.processInfo.environment["GULLFIRE_START"] {
            let v = text.split(separator: ",").compactMap { Double($0) }
            if v.count == 4 {
                begin = FlightState(east: v[0], north: v[1], altitude: v[2], heading: v[3] * .pi / 180,
                                    speed: 85 * FlightTuning.knotsToMetresPerSecond)
                pilot = Pilot(mode: .manual)
                // With GULLFIRE_START only: GULLFIRE_THROTTLE=0...1 sets the manual throttle (0.5, 85 kn, is the usual; 1 is full speed, 140 kn) (B1 clips).
                if let th = ProcessInfo.processInfo.environment["GULLFIRE_THROTTLE"].flatMap(Double.init) {
                    input.throttle = min(max(th, 0), 1)
                    begin.speed = flightTuning.speedMin + input.throttle * flightTuning.speedRange
                }
            }
        }
        simulation = Simulation(start: begin, tuning: flightTuning)
        #else
        simulation = Simulation(start: start, tuning: flightTuning)
        #endif
        super.init()
        startStreetLoad()
    }

    /// Level off (R): bank and pitch to zero at once.
    /// G: the glider on or off. On, it is drawn and the camera follows it close; off, the distant view of the aircraft.
    func toggleGlider() {
        guard !consoleOver else { return }   // the start screen is over the flight (S1b): it stays as it was
        guard gliderAvailable else { return }
        showsAircraft.toggle()
        chase = showsAircraft ? .close : ChaseCamera()
    }

    func levelOff() {
        guard !consoleOver else { return }   // the start screen is over the flight (S1b): it stays as it was
        simulation.levelOff()
    }

    /// Z: freezes or resumes the flight. The frame keeps drawing and the state stays where it was; the model mirrors it for the PAUSED label.
    /// On the full map the flight is already paused, so Z chooses whether it stays paused when you leave the map (M2b).
    func togglePause() {
        if fullMapActive {
            fullMapResumes.toggle()
            showNotice(fullMapResumes ? "THE FLIGHT RESUMES WHEN YOU LEAVE THE MAP" : "THE FLIGHT STAYS PAUSED WHEN YOU LEAVE THE MAP")
            return
        }
        simulation.paused.toggle()
        model.flightPaused = simulation.paused
    }

    // MARK: The full map (M2b, D-0076)

    /// True while the map is on at full size: the flight is paused under it.
    private var fullMapActive = false
    /// Whether leaving the full map resumes the flight: true when the full map did the pausing, false when it was already paused
    /// by Z (Z on the full map flips it).
    private var fullMapResumes = false
    /// The size the map had before full: the preview's click and Esc go back to it.
    private var sizeBeforeFullMap: CornerMapSize = .big

    /// Sets the map's size, remembering the size before full, and pauses or resumes the flight as full starts or ends.
    private func setMapSize(_ size: CornerMapSize) {
        if size == .full, renderer.mapSize != .full { sizeBeforeFullMap = renderer.mapSize }
        renderer.mapSize = size
        syncFullMapPause()
    }

    /// The flight is paused exactly while the map is on at full size. Plan edits made meanwhile are already applied; the
    /// aircraft has not moved, so they are flown from where it stopped when the flight carries on.
    private func syncFullMapPause() {
        let active = renderer.drawsFullMap
        guard active != fullMapActive else { return }
        fullMapActive = active
        if active {
            fullMapResumes = !simulation.paused
            simulation.paused = true
        } else {
            if fullMapResumes { simulation.paused = false }
            fullMapResumes = false
        }
        model.flightPaused = simulation.paused
    }

    /// Esc in the flight view, once the mouse is not taken: backs out of the full map one step. Never leaves full screen.
    func escapeKey() {
        leaveFullMap()
    }

    /// The preview's click and Esc: back to the flight, with the map at the size it had before full. False when not at full.
    @discardableResult
    func leaveFullMap() -> Bool {
        guard renderer.mapSize == .full else { return false }
        setMapSize(sizeBeforeFullMap == .full ? .big : sizeBeforeFullMap)
        return true
    }

    /// J turning the mouse on: hand flying, so leave cruise (the autopilot ignores the mouse).
    /// Endless flight is left first: the mouse and endless flight never run together (`ModeExclusion`).
    func handFly() {
        if ModeExclusion.leavesEndless(mouseTurningOn: true, endlessOn: endless != nil) { endlessOff() }
        if pilot.mode == .auto { toggleCruise() }
    }

    /// Space: toggle cruise and manual. Manual to cruise blends over 3 s.
    func toggleCruise(planBeingFlown: Bool = false) {
        // A Country map has no routes: it may cruise while a plan flies (it ends by circling), and leave cruise any time.
        guard PlanPolicy.canCruise(isTerrain: city.isTerrain, hasRoutes: !routes.isEmpty,
                                   planActive: planBeingFlown || planned != nil || planPending, inCruise: pilot.mode == .auto) else { return }
        manualAltTarget = nil
        pilot.toggle()
        // Leaving cruise for the hand ends a plan: it is not resumed when cruise comes back.
        if pilot.mode == .manual { endPlan() }
        // Manual to cruise below the roofs (in a street): climb out and rejoin over the roofs, not straight across the
        // blocks. Above the roofs this is nil and nothing changes.
        handBack = pilot.mode == .auto ? Autopilot.startHandBack(simulation.current, obstacles: city) : nil
        if handBack != nil { autopilotHint = nil }
        if pilot.mode == .auto { prefetchNearRoofs() }
    }

    /// The seed for a new endless run: GULLFIRE_ENDLESS_SEED in a test run, else a random one.
    private static func newEndlessSeed() -> UInt64 {
        ProcessInfo.processInfo.environment["GULLFIRE_ENDLESS_SEED"].flatMap { UInt64($0) }
            ?? UInt64.random(in: 1...999_999)
    }

    #if DEBUG
    /// Capture builds only (GULLFIRE_AUTOSTART_ENDLESS): presses U once the street graph is ready, asking again every 2 s, up to
    /// `tries` times, until endless flight is on. Never in the shipped app.
    func autostartEndless(tries: Int = 30) {
        guard tries > 0, endless == nil else { return }
        toggleEndless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.autostartEndless(tries: tries - 1) }
    }
    #endif

    /// U: endless flight on or off. On, the aircraft flies loops of the package's streets, each built in the background
    /// while the last one is flown. Off, it goes back to the package's routes.
    func toggleEndless() {
        if endless != nil { endlessOff(); return }
        // Endless flies the streets (`streets.json`: a Town's streets, a Country map's valley and contour stretches). Covers U, the
        // script's u and the start wait's fallback.
        if let text = streetNotice(missing: "ENDLESS: NO STREET GRAPH IN THIS PACKAGE") {
            showNotice(text)
            return
        }
        guard let flight = EndlessFlight(city: city, seed: Self.newEndlessSeed(), graph: loadStreetGraph()) else {
            showNotice("ENDLESS: NO STREET GRAPH IN THIS PACKAGE")
            return
        }
        // Endless flight and the mouse never run together: the mouse is given back first.
        if ModeExclusion.givesBackMouse(endlessTurningOn: true, mouseOn: input.mouseOn) { releaseMouseForEndless() }
        // Endless starts from cruise, so the hand-back can climb out of a street first.
        if pilot.mode == .manual { toggleCruise() }
        endPlan()
        endless = flight
        #if DEBUG
        watchLog(String(format: "endless started at %.2f s", watchTime()))
        #endif
        endlessGeneration += 1
        buildLoop(from: flight, after: nil)
    }

    /// Gives the mouse back to the pointer. The view does it when there is one; the input's flag goes off in every case.
    private func releaseMouseForEndless() {
        mouseView?.releaseMouse()
        if input.mouseOn { input.mouseOn = false; model.mouseFlight = false }
    }

    /// U again, or C: endless off. The aircraft returns to the package's routes, climbing out of a street first if it is in one.
    private func endlessOff() {
        endless = nil
        endlessRoute = nil
        endlessPlan = nil
        endlessPending = nil
        endlessLabel = ""
        endlessCount = 0
        buildingNext = false
        endlessGeneration += 1
        autopilotHint = nil
        handBack = pilot.mode == .auto ? Autopilot.startHandBack(simulation.current, obstacles: city) : nil
        prefetchNearRoofs()
    }

    /// Builds a loop from `flight` off the main thread, unless a build is already running. With `plan` nil it is the first
    /// loop (`nextLoop()`); otherwise it is chained from `plan` (`nextLoop(after:)`), so it starts where the plan's second
    /// stretch starts.
    private func buildLoop(from flight: EndlessFlight, after plan: RoutePlan?) {
        guard !buildingNext else { return }
        buildingNext = true
        let generation = endlessGeneration
        let terrain = city.isTerrain
        Task { [weak self] in
            let made = await Task.detached(priority: .userInitiated) { () -> (flight: EndlessFlight, route: Route?, plan: RoutePlan?, label: String, chained: Bool) in
                var next = flight
                let loop: (route: Route, plan: RoutePlan, chained: Bool)?
                if let plan {
                    if terrain {
                        // Country maps: when no loop can be chained, a fresh one elsewhere, entered from where the aircraft is.
                        loop = next.nextLoopOrFresh(after: plan)
                    } else {
                        loop = next.nextLoop(after: plan).map { ($0.route, $0.plan, true) }
                    }
                } else {
                    loop = next.nextLoop().map { ($0.route, $0.plan, true) }
                }
                guard let loop else { return (next, nil, nil, "", true) }
                return (next, loop.route, loop.plan, EndlessFlight.label(for: loop.plan), loop.chained)
            }.value
            self?.loopBuilt(made, generation: generation)
        }
    }

    /// Starts a build of the loop after the one being flown, if endless is on and nothing is being built.
    private func buildNextLoop() {
        guard let flight = endless else { return }
        buildLoop(from: flight, after: endlessPlan)
    }

    /// A build has finished. The first loop becomes the route flown at once and arms the swap trigger; the next one, chained
    /// from it, waits in `endlessPending` for the swap point.
    private func loopBuilt(_ made: (flight: EndlessFlight, route: Route?, plan: RoutePlan?, label: String, chained: Bool), generation: Int) {
        guard generation == endlessGeneration else { return }
        buildingNext = false
        guard endless != nil else { return }
        endless = made.flight
        guard let route = made.route, let plan = made.plan else {
            if endlessRoute == nil {
                endlessOff()
                showNotice("ENDLESS: NO LOOP FOUND")
            }
            return
        }
        if endlessRoute == nil {
            endlessRoute = route
            endlessPlan = plan
            endlessLabel = made.label
            endlessCount = 1
            swapTrigger = SwapTrigger(swapIndex: EndlessFlight.swapIndex(route: route, plan: plan), count: route.count)
            autopilotHint = nil
            // Entering a street loop from anywhere else is always a hand-back, even above the roofs: chasing the nearest point
            // of the new loop dives at buildings (the run tests and a scripted run both showed it).
            handBack = pilot.mode == .auto ? HandBack(heading: simulation.current.heading) : nil
            entryPending = handBack != nil
            entryClock = nil
            _ = nearRoofCache(for: route)
            buildNextLoop()
        } else {
            endlessPending = (route: route, plan: plan, label: made.label, chained: made.chained)
            _ = nearRoofCache(for: route)
        }
    }

    /// The route the aircraft flies: the endless loop while endless is on and its first loop is ready, else the route C chose.
    private var flownRoute: Route? {
        planned ?? endlessRoute ?? (routes.isEmpty ? nil : routes[routeIndex])
    }

    #if DEBUG
    private var mapToggleCount = 0
    /// Capture build, for the open and close check: GULLFIRE_MAP_TOGGLES=N steps the corner map N times, one step every
    /// 20 offscreen frames, as Tab does.
    private func debugMapToggles() {
        guard Self.offscreenRun, let n = ProcessInfo.processInfo.environment["GULLFIRE_MAP_TOGGLES"].flatMap(Int.init),
              mapToggleCount < n, offscreenFrames > 0, offscreenFrames % 20 == 0 else { return }
        mapToggleCount += 1
        stepMap()
    }
    #endif

    /// Tab: the corner map steps off, whole, whole with borders, near, off. The simulation keeps running.
    func stepMap() {
        renderer.mapMode = renderer.mapMode.next
        // Tab to off at full size leaves full, so the map never comes back on at full with the flight paused.
        if !renderer.mapMode.isOn, renderer.mapSize == .full { leaveFullMap() }
        syncFullMapPause()
    }

    /// Shift-Tab: the map steps small, big, full (D-0016, D-0076). The flight runs at small and big and pauses at full.
    func toggleMapSize() {
        setMapSize(renderer.mapSize.next(mapOn: renderer.mapMode.isOn))
    }

    // MARK: The label switches (L1, D-0079)

    #if DEBUG
    /// Capture builds: switches forced by GULLFIRE_LABELS for this run (not saved).
    private var labelsForced: LabelSwitches?
    #endif

    /// L: opens or closes the label panel, whatever the map's size.
    func toggleLabelPanel() {
        #if DEBUG
        // A capture build's forced switches become the map's once the panel is used, so the panel shows what is drawn.
        if let forced = labelsForced { model.labelSwitches = forced; labelsForced = nil }
        #endif
        model.labelPanel = model.labelPanel == nil ? LabelPanel() : nil
    }

    /// Tab, Shift-Tab, ↓ and ↑ in the label panel.
    func labelPanelMove(by step: Int) {
        model.labelPanel?.move(by: step)
    }

    /// Space in the label panel: flips the selected switch, at once and for this map (kept under its name). The notice says
    /// which; a map without a `labels.json` has no street or area names, and the notice says so once for that map.
    func labelPanelFlip() {
        guard let which = model.labelPanel?.selected else { return }
        flipLabel(which)
    }

    func flipLabel(_ which: LabelSwitches.Switch) {
        model.labelSwitches[which].toggle()
        model.labelSwitches.save(mapName: model.mapKey, to: AppModel.defaults)
        let on = model.labelSwitches[which]
        if on, which == .streets || which == .neighbourhoods, let set = model.labelSet, !set.hasLabelFile, !model.labelNoStreetsSaid {
            model.labelNoStreetsSaid = true
            showNotice("LABELS: NO STREET NAMES IN THIS MAP")
        } else {
            showNotice(LabelSwitches.notice(which, on: on))
        }
    }

    /// The L panel's rectangle in the last frame, an obstacle for the 3D labels; nil while it is closed.
    private var labelObstacleExtra: CGRect?

    /// The switches in force this frame: the map's, or a capture build's forced ones.
    private var activeLabels: LabelSwitches {
        #if DEBUG
        if let labelsForced { return labelsForced }
        #endif
        return model.labelSwitches
    }

    /// The labels for this frame (1.4 step 4): placed every frame while labels are on (about 0.1 ms on Chicago), with the
    /// overlays of the HUD layout as obstacles and the obstacle heights of the package for the visibility test, then drawn
    /// by the renderer. Measured on the main thread and logged in DEBUG builds.
    private func updateLabels(camera: Camera, layout: OverlayLayout, ink: SIMD3<Float>, now: Double) {
        let labels = activeLabels
        guard !labels.noneIn3D, let set = model.labelSet else {
            if !renderer.labelRects.isEmpty || !renderer.labelRuns.isEmpty {
                renderer.labelRects.removeAll(keepingCapacity: true)
                renderer.labelRuns.removeAll(keepingCapacity: true)
            }
            labelLastTime = nil
            return
        }
        let elapsed = labelLastTime.map { min(max(now - $0, 0), 0.1) } ?? 1.0 / 60
        labelLastTime = now
        let started = CACurrentMediaTime()
        let package = city
        labelPlacer.place(set: set, labels: labels, camera: camera, drawableWidth: Double(renderer.width),
                          drawableHeight: Double(renderer.height), obstacles: layout.all + [labelObstacleExtra].compactMap { $0 },
                          elapsed: elapsed,
                          heightAt: { Float(package.obstacleHeight(east: $0, north: $1)) },
                          metrics: { TextFont.metrics(pixelSize: $0) }, out: &labelPlaced)
        LabelFrame.make(labelPlaced, ink: ink, rects: &renderer.labelRects, runs: &renderer.labelRuns)
        #if DEBUG
        let ms = (CACurrentMediaTime() - started) * 1000
        labelPlaceMsMax = max(labelPlaceMsMax, ms)
        labelPlaceCount += 1
        if labelPlaceCount % 120 == 0 {
            print(String(format: "gullfire-labels: placed %d labels, placement %.3f ms max over %d runs (%@)",
                         labelPlaced.count, labelPlaceMsMax, labelPlaceCount, "\(labels.kinds.map(\.rawValue).sorted())"))
            let a = labelPlacer.stages[LabelKind.area.rawValue]
            print("gullfire-labels: areas offered \(a.offered) in range \(a.inRange) on screen \(a.onScreen) visible \(a.visible) placed \(a.placed); eye \(camera.eye)")
            labelPlaceMsMax = 0
        }
        #endif
    }

    /// The endless line for the HUD and the notice view. Empty when endless is off.
    private func endlessLine() -> String {
        guard endless != nil else { return "" }
        guard let route = endlessRoute else { return "ENDLESS: BUILDING A LOOP" }
        let number = String(max(1, endlessCount))
        // When the swap to the next loop is due: the route distance from the aircraft to the swap point, at its speed.
        let count = max(1, route.count)
        let here = autopilotHint ?? 0
        let metres = Double((((swapTrigger.swapIndex - here) % count) + count) % count) * route.spacing
        let seconds = Int((metres / max(simulation.current.speed, 1)).rounded())
        let next = endlessPending == nil ? "BUILDING THE NEXT LOOP" : String(format: "NEXT LOOP IN %d:%02d", seconds / 60, seconds % 60)
        return "ENDLESS LOOP \(number) / \(endlessLabel) / \(next)"
    }

    // MARK: The street graph (endless flight)

    /// The street graph, once the background load has finished. Nil while it loads and when the package has none; never waits.
    private func loadStreetGraph() -> StreetGraph? {
        if case .ready(let graph) = streetState { return graph }
        return nil
    }

    /// Starts loading the package's street graph on a utility task, once. The result is handed back to the main actor, so no
    /// frame waits on it.
    private func startStreetLoad() {
        guard case .notLoaded = streetState else { return }
        streetState = .loading
        let directory = city.directory
        Task { [weak self] in
            let made = await Task.detached(priority: .utility) { () -> StreetLoad in
                guard let graph = try? StreetGraph.load(from: directory) else { return .none }
                return .ready(graph)
            }.value
            guard let self else { return }
            self.streetState = made
            // The start screen chose endless flight before the streets were read: it starts now (or says the map has none).
            if self.endlessWhenStreetsLoad {
                self.endlessWhenStreetsLoad = false
                self.toggleEndless()
            }
            // An endless start whose wait reached its limit first (D-0091): the first loop starts now, as U starts it, unless
            // the pilot has chosen anything since.
            if let generationThen = self.startEndlessAfterStreets {
                self.startEndlessAfterStreets = nil
                if self.endless == nil, self.planGeneration == generationThen { self.toggleEndless() }
            }
            // An endless start from the start spot (F1b): its first leg is built now, or the map has no streets.
            if self.startEndlessWhenStreetsLoad {
                self.startEndlessWhenStreetsLoad = false
                if self.endless != nil {
                    // The pilot started endless flight (U) while the streets were read: theirs stands, no start leg.
                    self.startHold = false
                    self.startWait = nil
                    if self.model.notice?.hasPrefix("START: READING THE STREETS") == true { self.model.notice = nil; self.model.noticeUntil = 0 }
                } else if case .ready(let graph) = made, let flight = EndlessFlight(city: self.city, seed: Self.newEndlessSeed(), graph: graph) {
                    self.buildStartLeg(.endless(flight))
                } else {
                    self.startHold = false
                    self.startWait = nil
                    if self.model.notice?.hasPrefix("START: READING THE STREETS") == true { self.model.notice = nil; self.model.noticeUntil = 0 }
                    self.toggleEndless()
                }
            }
        }
    }
    /// Set by `begin` when the start screen chose Endless spiral while the street graph was still loading.
    private var endlessWhenStreetsLoad = false

    // MARK: The start spot (F1b, D-0088, D-0090)

    /// The start screen's spot, checked against this map when the flight was made; nil with no spot (or one the map refuses).
    private var startSpot: FlightStart?
    /// The first leg from the spot is being built: the aircraft waits at the spot (the simulation is not advanced; not a pause).
    private var startHold = false
    /// The newest start leg asked for; an older build is dropped.
    private var startLegGeneration = 0
    /// The wait at the spot (D-0091): its counter in the notice, and its limit, after which the flight leaves the spot under
    /// cruise. Nil when nothing holds the aircraft (point-and-loop never holds).
    private var startWait: StartWait?
    /// `planGeneration` when the wait began: a change means the pilot chose something else meanwhile.
    private var startWaitPlanGeneration = 0
    /// The route a route start was planned to: cruise joins it if the limit is reached.
    private var startWaitRoute: Int?
    /// An endless start whose wait ended before the streets were read: `planGeneration` then. The first loop starts when they are
    /// read only if it is unchanged and endless is not already on (the pilot chose nothing since).
    private var startEndlessAfterStreets: Int?
    /// The wait's limit: `StartWait.limitSeconds`, or GULLFIRE_START_LIMIT (seconds) in a DEBUG build, to show each fallback.
    private static var startWaitLimit: Double {
        #if DEBUG
        if let text = ProcessInfo.processInfo.environment["GULLFIRE_START_LIMIT"], let value = Double(text), value >= 0 { return value }
        #endif
        return StartWait.limitSeconds
    }
    /// The plan route flown now is a start leg (no plan of its own): its notices say START.
    private var startLegActive = false
    /// An endless start: at J1 the loop takes over, as endless flight (`enterEndless`).
    private var startEndlessTarget: (flight: EndlessFlight, route: Route, plan: RoutePlan, label: String)?
    /// Set by `begin` for an endless start while the street graph is still loading.
    private var startEndlessWhenStreetsLoad = false

    private enum StartLegKind: Sendable {
        case route(Int)
        case plan(SavedPlan, joinIndices: [Int])
        case endless(EndlessFlight)
    }

    private enum StartLegMade: Sendable {
        case route(FlightStart.FirstLeg, joinIndex: Int)
        case plan(FlightStart.FirstLeg, SavedPlan, joinIndices: [Int])
        case endless(FlightStart.FirstLeg, flight: EndlessFlight, route: Route, plan: RoutePlan, label: String)
        case noLoop
    }

    /// Builds the first leg from the start spot off the main thread (F1a's `FlightStart`), with the aircraft held at the spot
    /// meanwhile (`hold`; point-and-loop is already paused under the full map).
    private func buildStartLeg(_ kind: StartLegKind, hold: Bool = true) {
        guard let start = startSpot else { return }
        startLegGeneration += 1
        let generation = startLegGeneration, planGenerationThen = planGeneration
        if hold {
            startHold = true
            // While held, a notice says why the aircraft waits, counting the seconds, and the wait has a limit (D-0091).
            // Point-and-loop keeps its own instruction instead. A street read that turns into planning keeps its clock.
            let target: StartWait.Target
            switch kind {
            case .route(let i): target = .route(name: routeTitle(i)); startWaitRoute = i
            case .plan(let plan, _): target = .plan(name: plan.name)
            case .endless: target = .endless
            }
            let wait: StartWait
            if let reading = startWait, !reading.isOver, reading.target == .streets {
                wait = reading.continued(as: target, generation: generation)
            } else {
                // Before the first frame the clock starts at the first frame (`frameNow` is the clock the wait is ticked on).
                wait = StartWait(target: target, began: frameNow, generation: generation, limit: Self.startWaitLimit)
                startWaitPlanGeneration = planGeneration
            }
            startWait = wait
            showNotice(wait.notice(at: noticeClock), seconds: 600)
        }
        let city = self.city, tuning = self.tuning, routes = self.routes
        let extent = city.manifest.extentM
        Task { [weak self] in
            #if DEBUG
            // GULLFIRE_START_BUILD_DELAY=<s>: a slow build, to show the wait's limit and a late leg being dropped (D-0091).
            if let delay = ProcessInfo.processInfo.environment["GULLFIRE_START_BUILD_DELAY"].flatMap(Double.init), delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            #endif
            let made = await Task.detached(priority: .userInitiated) { () -> StartLegMade in
                // The legs are cached for this build: the start's raise rebuilds the leg from a higher state (FirstLeg).
                let direct = FlightStart.directLegs(obstacles: city, extent: extent, tuning: tuning)
                var cache: [PlannedFlight.LegKey: Result<PlannedFlight.Leg, PlannedFlight.PlanFailure>] = [:]
                func legFor(_ r: PlannedFlight.LegRequest) -> Result<PlannedFlight.Leg, PlannedFlight.PlanFailure> {
                    if let hit = cache[r.key] { return hit }
                    let made = direct(r)
                    cache[r.key] = made
                    return made
                }
                switch kind {
                case .route(let i):
                    return .route(start.toRoute([routes[i]], obstacles: city, extent: extent, tuning: tuning, legFor: legFor), joinIndex: i)
                case .plan(let plan, let joinIndices):
                    let leg = start.plan(points: plan.points, loop: plan.loop, obstacles: city, joinRoutes: joinIndices.map { routes[$0] },
                                         extent: extent, tuning: tuning, legFor: legFor)
                    return .plan(leg, plan, joinIndices: joinIndices)
                case .endless(var flight):
                    guard let made = start.toEndless(&flight, obstacles: city, extent: extent, tuning: tuning, legFor: legFor) else { return .noLoop }
                    return .endless(made.leg, flight: flight, route: made.route, plan: made.plan, label: EndlessFlight.label(for: made.plan))
                }
            }.value
            self?.startLegBuilt(made, generation: generation, planGeneration: planGenerationThen)
        }
    }

    /// The first leg is built. It is flown only if nothing else has taken over meanwhile (a route, a plan, U) and the aircraft is
    /// still where the leg starts (paused: held, or under the full map); the aircraft is then put at the leg's own start
    /// (`FirstLeg.state`, which may be higher than the spot's altitude rule). The hold ends either way.
    private func startLegBuilt(_ made: StartLegMade, generation: Int, planGeneration planGenerationThen: Int) {
        guard generation == startLegGeneration else {
            #if DEBUG
            planLog("start leg built after its wait ended or for an older start: dropped")
            #endif
            return
        }
        // A wait past its limit bumped the generation, so its leg never gets here; a held leg is taken by its wait.
        if var wait = startWait {
            guard wait.takes(generation: generation) else { return }
            #if DEBUG
            planLog(String(format: "start wait: leg taken after %.1f s", noticeClock - (wait.began ?? noticeClock)))
            #endif
            startWait = nil
        }
        let held = startHold
        startHold = false
        if model.notice?.hasPrefix("START: PLANNING") == true || model.notice?.hasPrefix("START: READING THE STREETS") == true { model.notice = nil; model.noticeUntil = 0 }
        // Dropped when anything took over meanwhile: C, U or a plan ended plans (`planGeneration`), or points were clicked under
        // the full map (point-and-loop: `flightPlan`, a build pending), or the aircraft has moved from the spot (it is held, or
        // paused under the full map, until then).
        guard planGeneration == planGenerationThen, flightPlan == nil, !planPending, held || simulation.paused else {
            #if DEBUG
            planLog("start leg built, but something else took over: dropped")
            #endif
            return
        }
        /// The aircraft goes to the leg's own start; a pause the pilot or the map set stays as it was.
        func restart(at state: FlightState) {
            let paused = simulation.paused
            simulation = Simulation(start: state, tuning: tuning)
            simulation.paused = paused
        }
        switch made {
        case .route(let leg, let i):
            restart(at: leg.state)
            applyStartLeg(leg.built, joinIndex: i, endless: nil)
        case .plan(let leg, let plan, let joinIndices):
            restart(at: leg.state)
            applyBuilt(leg.built, plan: plan.flightPlan, draft: true, fresh: true, joinIndices: joinIndices)
        case .endless(let leg, let flight, let route, let plan, let label):
            restart(at: leg.state)
            applyStartLeg(leg.built, joinIndex: nil, endless: leg.built.join != nil ? (flight, route, plan, label) : nil)
        case .noLoop:
            showNotice("ENDLESS: NO LOOP FOUND")
        }
        #if DEBUG
        planLog(String(format: "start leg flown from %.0f, %.0f at %.0f m", simulation.current.east, simulation.current.north, simulation.current.altitude))
        #endif
    }

    /// Each frame while the aircraft waits at the spot (D-0091): the notice's counter goes up once a second, and at the limit the
    /// leg is abandoned (a later result is dropped: the generation moves on) and the flight leaves the spot under cruise. A pilot
    /// who chose something else meanwhile (C, a plan, U) ends the wait with no fallback.
    private func tickStartWait(now: Double) {
        guard var wait = startWait else { return }
        let tookOver = planGeneration != startWaitPlanGeneration || flightPlan != nil || planPending || endless != nil
        let tick = wait.tick(now: now, tookOver: tookOver)
        startWait = wait
        switch tick {
        case .waiting(let text):
            // Only the wait's own notice is counted on; another notice shown meanwhile is left to run its time.
            if model.notice != text, model.notice == nil || model.notice?.hasPrefix(wait.noticeBase) == true {
                model.notice = text
                model.noticeUntil = now + 600
            }
        case .over:
            startWait = nil
        case .tookOver:
            endStartWait()
        case .limitReached(let fallback):
            endStartWait()
            #if DEBUG
            planLog(String(format: "start wait: limit reached after %.1f s (%@): leaving the spot under cruise",
                           now - (wait.began ?? now), "\(fallback)"))
            #endif
            switch fallback {
            case .joinChosenRoute, .joinNearestRoute:
                // The older join, as a plan with no way back takes it (`leavePlan`).
                guard !routes.isEmpty else { return }
                leavePlan(at: simulation.current, notice: "START", noWayBack: true,
                          route: fallback == .joinChosenRoute ? startWaitRoute : nil)
                showNotice(wait.limitNotice(joining: routeTitle(routeIndex)))
            case .startEndless:
                switch streetState {
                case .ready:
                    toggleEndless()
                    if endless != nil { showNotice(wait.limitNotice(joining: "")) }
                case .notLoaded, .loading:
                    // Cruise leaves the spot the older way meanwhile (`leavePlan`: the nearest route, climbing out first if
                    // needed), and the first loop starts once the streets are read, unless the pilot has chosen anything since.
                    if !routes.isEmpty { leavePlan(at: simulation.current, notice: "START", noWayBack: true) }
                    startEndlessAfterStreets = planGeneration
                    showNotice(wait.limitNotice(joining: ""))
                case .none:
                    toggleEndless()   // says the map has no street graph
                }
            }
        }
    }

    /// The wait at the spot ends with no leg: the build under way is dropped when it comes in, and the aircraft is free.
    private func endStartWait() {
        startLegGeneration += 1
        startHold = false
        startEndlessWhenStreetsLoad = false
        startWait = nil
        startWaitRoute = nil
        if model.notice?.hasPrefix("START: PLANNING") == true || model.notice?.hasPrefix("START: READING THE STREETS") == true {
            model.notice = nil
            model.noticeUntil = 0
        }
    }

    /// A start leg becomes the flown route, as a plan's way back is (`planStep`'s stages), with no plan of its own: to the route
    /// at `joinIndex`, or to an endless loop (`endless`), or circling when no join could be built.
    private func applyStartLeg(_ built: PlannedFlight.Built, joinIndex: Int?, endless target: (flight: EndlessFlight, route: Route, plan: RoutePlan, label: String)?) {
        takeOver()
        endPlan()
        planNoWayBack = built.noWayBack
        planJoin = joinIndex.flatMap { i in built.join.map { ($0, i) } } ?? (target != nil ? built.join.map { ($0, routeIndex) } : nil)
        planCircling = built.circling
        planStage = .plan
        startEndlessTarget = target
        startLegActive = true
        guard let route = built.route else {
            startLegActive = false
            startEndlessTarget = nil
            leavePlan(at: simulation.current, noWayBack: true)
            return
        }
        planned = route
        autopilotHint = 0
        handBack = nil   // the start is above the roofs by construction
        prefetchNearRoofs()
    }

    /// J1 of an endless start: the loop takes over as endless flight, flown from its own sample there (no hand-back), and the
    /// next loop is built from it, as U's first loop is.
    private func enterEndless(_ target: (flight: EndlessFlight, route: Route, plan: RoutePlan, label: String), at sample: Int) {
        endless = target.flight
        endlessGeneration += 1
        buildingNext = false
        endlessRoute = target.route
        endlessPlan = target.plan
        endlessLabel = target.label
        endlessPending = nil
        endlessCount = 1
        swapTrigger = SwapTrigger(swapIndex: EndlessFlight.swapIndex(route: target.route, plan: target.plan), count: target.route.count)
        autopilotHint = sample
        heightOffset = 0
        handBack = nil
        entryPending = false
        entryClock = nil
        _ = nearRoofCache(for: target.route)
        buildNextLoop()
    }

    /// The name the way back's notices use: the route joined, or the endless loop of an endless start.
    private func wayBackName(_ join: (plan: PlannedFlight.JoinPlan, route: Int)) -> String {
        if startEndlessTarget != nil { return "THE ENDLESS LOOP" }
        return routes.indices.contains(join.route) ? routeTitle(join.route).uppercased() : "THE ROUTE"
    }

    /// The notice for U while the graph is not ready: nil when it is ready, the loading line while it loads,
    /// else `missing` (the package has no street graph).
    private func streetNotice(missing: String) -> String? {
        switch streetState {
        case .ready: return nil
        case .notLoaded, .loading: return "STREETS: LOADING, TRY AGAIN IN A MOMENT"
        case .none: return missing
        }
    }

    /// The route the aircraft flies: the endless loop while endless is on and its first loop is ready, else the route C chose.
    /// A line of text for a few seconds, in the HUD or the notice view, and announced to VoiceOver.
    /// Automatic names (1.4 D8): the progress line while the names build (4 times a second at most), then the result. When
    /// the names are added the corner map takes the new roads and the labels and where-you-are index are read again.
    private func tickNamesBuild(now: Double) {
        guard let job = model.namesBuild else { return }
        switch job.state {
        case .running:
            if now >= model.namesNoticeAt + 0.25 {
                model.namesNoticeAt = now
                model.notice = NamesBuild.progressText(job.fraction)
                model.noticeUntil = .greatestFiniteMagnitude
            }
        case .finished:
            model.namesBuild = nil
            do { try renderer.reloadCornerRoads(city: city) } catch {
                #if DEBUG
                print("gullfire-names: the corner map did not take the new roads: \(error)")
                #endif
            }
            model.startLabelSet(city)
            model.startWhereIndex(city)
            showNotice(NamesBuild.addedText, seconds: NamesBuild.resultSeconds)
        case .failed:
            model.namesBuild = nil
            showNotice(NamesBuild.failedText, seconds: NamesBuild.resultSeconds)
        case .cancelled:
            model.namesBuild = nil
        }
    }

    /// The clock notices run on: the frame clock (`drawFrame`'s `now`), which is the wall clock in a window and the 1/60 s frame
    /// clock in an offscreen capture, so a capture shows a notice for as long as a person would see it.
    private var frameNow: Double?
    private var noticeClock: Double { frameNow ?? CACurrentMediaTime() }

    private func showNotice(_ text: String, seconds: Double = 4) {
        model.notice = text
        model.noticeUntil = noticeClock + seconds
        let target: Any = window.map { $0 as Any } ?? NSApp as Any
        NSAccessibility.post(element: target, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: The start screen over a paused flight (S1b, D-0078)

    /// True while the start screen is over this flight.
    private(set) var consoleOver = false
    /// Whether going back from the start screen resumes the flight: true when the screen did the pausing, false when the flight was
    /// already paused (by Z, or by the full map, which keeps its own pause; D-0076).
    private var consoleResumes = false

    /// ⌘O in flight: the flight freezes behind the start screen, as at the full map. Anything open over the flight closes and
    /// the controls are let go: held keys, mouse flight, the route picker and the Save Plan panel. Nothing else changes.
    func pauseForConsole() {
        guard !consoleOver else { return }
        consoleOver = true
        input.releaseAll()
        releaseMouseForEndless()
        closeRoutePicker()
        model.savePlan = nil
        consoleResumes = !simulation.paused
        simulation.paused = true
        model.flightPaused = true
    }

    /// Esc on the start screen: the flight goes on exactly where it stopped (unless it was paused before ⌘O, or is at the full map).
    func resumeFromConsole() {
        guard consoleOver else { return }
        consoleOver = false
        if consoleResumes { simulation.paused = false }
        consoleResumes = false
        model.flightPaused = simulation.paused
    }

    /// The route the flight is on, for the start screen to select: nil while a plan or endless flight is flown.
    var flownRouteKey: String? {
        guard planned == nil, endless == nil, routeKeys.indices.contains(routeIndex) else { return nil }
        return routeKeys[routeIndex]
    }

    /// The name route `index` shows: the manifest's name on a Country map (its valley routes), else the route file's own name
    /// (Scenic, River; the same as `StartScreen.routeName` gives for those keys). The start screen reads the same manifest names.
    private func routeTitle(_ index: Int) -> String {
        guard routes.indices.contains(index) else { return "" }
        guard routeKeys.indices.contains(index), let name = routeNames[routeKeys[index]] else { return routes[index].name }
        return name
    }

    /// The route list's rows: every route with its loop length, named as `routeTitle` names it.
    private func routeListItems() -> [RouteList.Item] {
        routes.indices.map { RouteList.Item(name: routeTitle($0), lengthKm: routes[$0].length / 1000) }
    }

    // MARK: Starting what the start screen chose (S1a, D-0077)

    /// Called once, right after the renderer is created, with the start screen's request. The route was already chosen in `init`
    /// (the aircraft starts on it); this starts the rest: the pilot at start (routes only), a saved plan, hand flying, endless
    /// flight, or the full map for point-and-loop.
    func begin(_ request: StartRequest) {
        if startSpot != nil {
            beginFromSpot(request)
            #if DEBUG
            planLog("start screen: \(request.mode.rawValue) \(request.activity) pilot \(request.settings.pilot.rawValue) from the start spot")
            #endif
            return
        }
        switch request.activity {
        case .route:
            if request.settings.pilot == .manual, pilot.mode == .auto { toggleCruise() }
        case .savedPlan(let plan):
            // A plan is flown in cruise whatever the Pilot row says: leaving cruise ends a plan (`toggleCruise`).
            loopSwitch = plan.loop
            replan(plan.flightPlan, draft: true, fresh: true)
            showNotice("FLYING PLAN: \(plan.name.uppercased())")
        case .freePilot:
            if pilot.mode == .auto { toggleCruise() }
        case .endless:
            if case .ready = streetState { toggleEndless() } else if case .none = streetState { toggleEndless() } else {
                endlessWhenStreetsLoad = true
                showNotice("ENDLESS: READING THE STREETS")
            }
        case .pointAndLoop:
            // In cruise, as a plan is flown; the points are added on the full map, paused.
            if !renderer.mapMode.isOn { renderer.mapMode = .whole }
            setMapSize(.full)
            showNotice("SHIFT-CLICK THE MAP TO ADD POINTS · ESC TO FLY", seconds: 8)
        }
        #if DEBUG
        planLog("start screen: \(request.mode.rawValue) \(request.activity) pilot \(request.settings.pilot.rawValue)")
        #endif
    }

    /// `begin` with a start spot (F1b, D-0090): the aircraft is at the spot already (`init`). Free pilot, and a route with Pilot set
    /// to Manual, fly by hand from it. A route, a saved plan and endless fly a planned first leg from it (F1a), built while the
    /// aircraft waits there. Point-and-loop opens the full map, paused at the spot, with a leg to the route ready for a flight
    /// left without points.
    private func beginFromSpot(_ request: StartRequest) {
        switch request.activity {
        case .route:
            if request.settings.pilot == .manual {
                if pilot.mode == .auto { toggleCruise() }
            } else if routes.indices.contains(routeIndex) {
                buildStartLeg(.route(routeIndex))
            }
        case .savedPlan(let plan):
            loopSwitch = plan.loop
            buildStartLeg(.plan(plan, joinIndices: joinRouteIndices()))
        case .freePilot:
            if pilot.mode == .auto { toggleCruise() }
        case .endless:
            switch streetState {
            case .ready(let graph):
                if let flight = EndlessFlight(city: city, seed: Self.newEndlessSeed(), graph: graph) { buildStartLeg(.endless(flight)) } else { toggleEndless() }
            case .none:
                toggleEndless()   // says the map has no street graph
            case .notLoaded, .loading:
                startEndlessWhenStreetsLoad = true
                startHold = true
                let wait = StartWait(target: .streets, began: frameNow, generation: startLegGeneration, limit: Self.startWaitLimit)
                startWait = wait
                startWaitPlanGeneration = planGeneration
                showNotice(wait.notice(at: noticeClock), seconds: 600)
            }
        case .pointAndLoop:
            if !renderer.mapMode.isOn { renderer.mapMode = .whole }
            setMapSize(.full)
            showNotice("SHIFT-CLICK THE MAP TO ADD POINTS · ESC TO FLY", seconds: 8)
            if routes.indices.contains(routeIndex) { buildStartLeg(.route(routeIndex), hold: false) }
        }
    }

    /// C: switch between Scenic and River. The autopilot searches the whole route once. C also leaves endless flight.
    func cycleRoute() {
        guard !consoleOver else { return }   // the start screen is over the flight (S1b): it stays as it was
        guard routes.count > 1 || planned != nil || planPending else { return }
        guard let next = PlanPolicy.nextRoute(after: routeIndex, count: routes.count) else { return }
        selectRoute(next)
    }

    /// Flies the route at `index` (its place in `routes`): leaves endless flight, as C does, then resets the height and
    /// the autopilot hint and shows the route list. Used by C and by the route picker.
    func selectRoute(_ index: Int) {
        guard routes.indices.contains(index) else { return }
        if endless != nil { endlessOff() }
        endPlan()
        routeIndex = index
        autopilotHint = nil
        heightOffset = 0
        prefetchNearRoofs()
        showRouteList()
    }

    // MARK: Click to fly (corner map)

    /// A click in the view, `unit` being its place as a share of the view (x from the left, y from the top). True when it was
    /// on the corner map and is handled (even a click in the map's letterbox, which does nothing); false leaves it to the view.
    /// Only while the corner map is on at its big size, the mouse is not taken (J) and no panel is open. The same in both modes.
    func cornerClick(unit: CGPoint, kind: PlanKey.Click = .plain) -> Bool {
        guard renderer.mapSize != .small, !input.mouseOn, model.routePicker == nil, model.savePlan == nil, let geometry = renderer.mapPickGeometry else { return false }
        let pixel = CGPoint(x: unit.x * Double(renderer.width), y: unit.y * Double(renderer.height))
        // The full map's preview: any click on it returns to the flight (M2b).
        if let preview = renderer.mapPreview, preview.panel.contains(pixel) {
            leaveFullMap()
            return true
        }
        guard geometry.rect.contains(pixel) else { return false }
        switch kind {
        case .plain: handleCornerClick(at: pixel, geometry: geometry)
        case .addPoint: handleCornerShiftClick(at: pixel, geometry: geometry)
        case .ignored: break   // ⌘, ⌥ or ⌃ click: nothing, consumed
        }
        return true
    }

    /// What a plain click at `pixel` (drawable pixels, inside the corner) does: fly straight to the point at roofline (a one-point
    /// plan); in the letterbox, nothing. Always a point, whatever street is under it. Returns what it chose, for the script log.
    @discardableResult
    private func handleCornerClick(at pixel: CGPoint, geometry: (projection: CornerMapProjection, rect: CGRect, scale: Double)) -> String {
        guard PlanPolicy.acceptsMapClicks(isTerrain: city.isTerrain, hasRoutes: !routes.isEmpty) else { return "no routes" }
        guard let ground = geometry.projection.ground(at: pixel) else { return "letterbox" }
        flyToPoint(ground)
        return String(format: "point %.0f %.0f", ground.x, ground.y)
    }

    /// Shift-click: adds a point to the plan (a new plan when there is none). Refused when the plan is full or
    /// the point is within 20 m of the last one.
    @discardableResult
    private func handleCornerShiftClick(at pixel: CGPoint, geometry: (projection: CornerMapProjection, rect: CGRect, scale: Double)) -> String {
        guard PlanPolicy.acceptsMapClicks(isTerrain: city.isTerrain, hasRoutes: !routes.isEmpty) else { return "no routes" }
        guard let ground = geometry.projection.ground(at: pixel) else { return "letterbox" }
        let isNew = flightPlan == nil
        var plan = flightPlan ?? FlightPlan(loop: loopSwitch)
        switch plan.append(ground) {
        case .full:
            showNotice("PLAN FULL: \(FlightPlan.maxPoints) POINTS")
            return "plan full"
        case .tooClose:
            showNotice("TOO CLOSE TO THE LAST POINT")
            return "too close"
        case .added: break
        }
        flightPlan = plan
        planStop = nil
        replan(plan, draft: false, fresh: isNew)
        if isNew, plan.loop { showNotice("LOOP: NEEDS 2 POINTS") }
        return String(format: "add point %d: %.0f %.0f", plan.points.count, ground.x, ground.y)
    }

    /// Backspace: removes the plan's last point. The only point gone (or none left to reach) ends the plan and joins.
    func removePlanPoint() {
        guard var plan = flightPlan else { return }
        plan.removeLast()
        planStop = nil
        if plan.isEmpty || plan.isComplete {
            clearPlan()
            return
        }
        flightPlan = plan
        replan(plan, draft: false, fresh: false)
    }

    /// ⌘Backspace: clears the plan, with no confirmation, and carries on to the nearest route. Nothing when there is no plan.
    func clearPlan() {
        guard flightPlan != nil else { return }
        if planned != nil {
            leavePlan(at: simulation.current, notice: "PLAN CLEARED")
        } else {
            endPlan()
            showNotice("PLAN CLEARED")
        }
    }

    /// O: Loop on or off. A plan with two points or more is built again from the aircraft (the newest edit wins).
    func toggleLoop() {
        loopSwitch.toggle()
        var plan = flightPlan
        plan?.setLoop(loopSwitch)
        flightPlan = plan
        if let plan, plan.points.count < 2 {
            showNotice(loopSwitch ? "LOOP: NEEDS 2 POINTS" : "LOOP OFF")
            return
        }
        showNotice(loopSwitch ? "LOOP ON" : "LOOP OFF")
        if let plan {
            planStop = nil
            replan(plan, draft: false, fresh: false)
        }
    }

    /// A plain click on the map's ground: a new one-point plan, built off the main thread (a draft: it is set on the
    /// map when it is built, so a click that gives no plan leaves a running flight and an endless
    /// next-loop build alone). The newest click wins (`planRequest`).
    private func flyToPoint(_ ground: SIMD2<Double>) {
        replan(FlightPlan(points: [ground], loop: loopSwitch), draft: true, fresh: true)
    }

    /// The routes a plan may join, as places in `routes`: Simple flies Scenic only (it has no C and no River); Advanced, any.
    private func joinRouteIndices() -> [Int] {
        guard !routes.isEmpty else { return [] }
        return flightMode == .simple ? [routeKeys.firstIndex(of: "scenic") ?? 0] : Array(routes.indices)
    }

    private enum PlanEvent: Sendable {
        case progress(Int)
        case leg(PlannedFlight.LegRequest, Result<PlannedFlight.Leg, PlannedFlight.PlanFailure>)
        case built(PlannedFlight.Built, joinIndices: [Int])
    }

    /// Builds `plan` again from the aircraft (`start`, or where it is), one leg at a time off the main thread: each missing leg
    /// (the lead-in from the aircraft, and any leg between points not built before) is built and cached by its two end
    /// points, then the flown route is assembled from the cached legs (`PlannedFlight.build`). The newest edit wins: an older
    /// worker is cancelled, and an older result is dropped (`planRequest`). `draft` is a plan not yet on the map (a plain click);
    /// `fresh` a plan whose first build this is, so a lead-in that cannot be flown is only a notice.
    private func replan(_ plan: FlightPlan, draft: Bool, fresh: Bool) {
        planCount += 1
        planRequest = planCount
        planPending = true
        let request = planCount, generation = planGeneration
        let name = "Plan \(planCount)"
        let state = simulation.current
        let joinIndices = joinRouteIndices()
        let joinRoutes = joinIndices.map { routes[$0] }
        let city = self.city
        let tuning = self.tuning
        let extent = city.manifest.extentM
        // The cache is thinned only here, keeping the legs this plan needs (never while a build is filling it).
        if legCache.count > 300 {
            let keep = Set(PlannedFlight.legRequests(aircraft: SIMD2(state.east, state.north), points: plan.points, next: plan.next, loop: plan.loops).map(\.key))
            legCache = legCache.filter { keep.contains($0.key) }
        }
        let cached = legCache
        planWorker?.cancel()
        let (stream, continuation) = AsyncStream.makeStream(of: PlanEvent.self)
        planWorker = Task.detached(priority: .userInitiated) {
            defer { continuation.finish() }
            var have = cached
            let aircraft = SIMD2(state.east, state.north)
            let requests = PlannedFlight.legRequests(aircraft: aircraft, points: plan.points, next: plan.next, loop: plan.loops)
            for r in requests where have[r.key] == nil {
                if Task.isCancelled { return }
                continuation.yield(.progress(r.toPoint + 1))
                let made = PlannedFlight.buildLeg(from: r.from, to: r.to, heading: r.heading, radius: r.radius, obstacles: city, extent: extent, tuning: tuning,
                                                  checkStart: r.fromPoint >= 0, isCancelled: { Task.isCancelled })
                if Task.isCancelled { return }
                have[r.key] = made
                continuation.yield(.leg(r, made))
            }
            if Task.isCancelled { return }
            // The legs of the plan are built above; those of its way back (to a route, or circling) are asked for as the build
            // chooses them, one at a time, cached and cancellable like the rest.
            let built = PlannedFlight.build(from: state, points: plan.points, next: plan.next, loop: plan.loops, obstacles: city,
                                            joinRoutes: joinRoutes, extent: extent, tuning: tuning, name: name) { r in
                if let hit = have[r.key] { return hit }
                let made = PlannedFlight.buildLeg(from: r.from, to: r.to, heading: r.heading, radius: r.radius, obstacles: city, extent: extent, tuning: tuning,
                                                  checkStart: r.fromPoint >= 0, isCancelled: { Task.isCancelled })
                if !Task.isCancelled {
                    have[r.key] = made
                    continuation.yield(.leg(r, made))
                }
                return made
            }
            if Task.isCancelled { return }
            continuation.yield(.built(built, joinIndices: joinIndices))
        }
        Task { [weak self] in
            for await event in stream {
                self?.planEvent(event, plan: plan, draft: draft, fresh: fresh, request: request, generation: generation)
            }
        }
    }

    private func planEvent(_ event: PlanEvent, plan: FlightPlan, draft: Bool, fresh: Bool, request: Int, generation: Int) {
        switch event {
        case .leg(let leg, let result):
            // A leg is good whichever plan asked for it; only a cancelled build (not cached) is lost.
            if case .failure(.noLeg) = result { return }
            legCache[leg.key] = result
        case .progress(let n):
            guard request == planRequest, generation == planGeneration else { return }
            // The notice it covers (LOOP ON, say) comes back when the build is done, if its time has not run out.
            if !planProgressShown, let shown = model.notice, model.noticeUntil > noticeClock { noticeUnderProgress = (shown, model.noticeUntil) }
            model.notice = "PLAN: BUILDING LEG \(n)"
            model.noticeUntil = .greatestFiniteMagnitude
            planProgressShown = true
        case .built(let built, let joinIndices):
            guard request == planRequest, generation == planGeneration else { return }
            clearPlanProgress()
            applyBuilt(built, plan: plan, draft: draft, fresh: fresh, joinIndices: joinIndices)
        }
    }

    private func clearPlanProgress() {
        guard planProgressShown else { return }
        planProgressShown = false
        let covered = noticeUnderProgress
        noticeUnderProgress = nil
        guard model.notice?.hasPrefix("PLAN: BUILDING LEG") == true else { return }
        if let covered, covered.until > noticeClock {
            model.notice = covered.text
            model.noticeUntil = covered.until
        } else {
            model.notice = nil
            model.noticeUntil = 0
        }
    }

    /// The plan is built: it becomes the flown route, from cruise (a hand-back first when the aircraft is below the roofs). It is
    /// void when a later edit has asked for another build, or when anything ended plans since (`endPlan`).
    private func applyBuilt(_ built: PlannedFlight.Built, plan: FlightPlan, draft: Bool, fresh: Bool, joinIndices: [Int]) {
        planPending = false
        // The route picker is open: what is chosen there wins, so the plan is dropped (and what was on the map before comes back).
        guard model.routePicker == nil else { voidPendingBuild(); return }
        // A click that gives no plan: a notice, and nothing else is touched.
        if fresh, !built.hasPlanLegs, built.loop == nil {
            let why: String
            switch built.stop?.failure {
            case .offMap?: why = "CAN'T FLY THERE: OFF THE MAP"
            case .tooTall?: why = "CAN'T FLY THERE: TOO TALL"
            default: why = "CLICK: TOO CLOSE TO FLY TO"
            }
            showNotice(why)
            if !draft { flightPlan = nil; planStop = nil }
            return
        }
        // An edit that leaves nothing to fly and nothing failed (a plan whose points are all within 20 m of the aircraft, say):
        // the plan stays as it is, and so does the flight.
        if !draft, !built.hasPlanLegs, built.loop == nil, built.stop == nil {
            #if DEBUG
            watchLog("plan: a build with nothing to fly and no stop; the plan is kept")
            #endif
            return
        }
        if draft {
            flightPlan = plan
        } else {
            guard let now = flightPlan, now.points == plan.points else { return }   // edited or cleared since: that build is the one that counts
        }
        // Stop -3 is a plan that flew every leg and then found no way back: it is no stop of the plan itself (`planNoWayBack`).
        planStop = built.stop?.leg == -3 ? nil : built.stop
        planNoWayBack = built.noWayBack
        planStatuses = built.legStatuses
        planReached = built.reached
        planLeadSteps = built.leadSteps
        planLoopRoute = built.loop.map { ($0, built.loopIndices) }
        planInLoop = false
        planJoin = built.join.map { ($0, joinIndices[$0.routeIndex]) }
        planCircling = built.circling
        planStage = .plan
        // The altitude the flown route has at each point, to save with the plan (the planner makes its own again on loading).
        planPointAltitudes = (plan.points, plan.points.indices.map { j in
            if let loop = built.loop, built.loopIndices.indices.contains(j), loop.samples.indices.contains(built.loopIndices[j]) {
                return loop.samples[built.loopIndices[j]].altitude
            }
            if let route = built.route, built.reached.indices.contains(j), let r = built.reached[j], route.samples.indices.contains(r) {
                return route.samples[r].altitude
            }
            return 0
        })
        if let now = flightPlan { appliedPlan = (now, planStop, built.legStatuses) }
        if draft, plan.loop, plan.points.count < 2 { showNotice("LOOP: NEEDS 2 POINTS") }
        takeOver()
        guard let route = built.route ?? built.loop else {
            // Stopped before the first leg, and no way back could be built: cruise takes the nearest route now (as C does), the
            // plan staying on the map.
            planned = nil
            leavePlan(at: simulation.current, noWayBack: built.noWayBack)
            return
        }
        planned = route
        if built.route == nil, let loop = planLoopRoute {
            planInLoop = true
            autopilotHint = loop.indices[min(plan.next, loop.indices.count - 1)]
        }
        // Over the roofs there is nothing to climb out of and the plan is followed as it is; in a street, a hand-back first.
        handBack = pilot.mode == .auto && !planInLoop ? Autopilot.startHandBack(simulation.current, obstacles: city) : nil
        #if DEBUG
        watchLog(String(format: "plan %@ started at %.2f s, %.0f m", route.name, watchTime(), route.length))
        if let j = built.join {
            planLog("plan way back: join \(routes[joinIndices[j.routeIndex]].name) offset \(Int(j.offset)) m, J1 sample \(j.j1Sample)")
        } else if let c = built.circling {
            planLog("plan way back: CIRCLING radius \(Int(c.radius)) m (no route could be joined)")
        } else if built.noWayBack {
            planLog("plan way back: NONE (no join and no circle could be built)" + (built.stop?.leg == -3 ? "" : "; the plan had stopped as well"))
        }
        #endif
    }

    /// A build is void (the route picker): the progress line goes, the worker stops, and a plan on the
    /// map whose build never took over (a point just clicked) gives way to the last plan that did, or to none.
    private func voidPendingBuild() {
        planGeneration += 1
        planPending = false
        planWorker?.cancel()
        clearPlanProgress()
        guard let shown = flightPlan else { return }
        if let applied = appliedPlan {
            if shown.points != applied.plan.points || shown.loop != applied.plan.loop {
                var back = applied.plan
                back.setNext(shown.next)
                flightPlan = back
                planStop = applied.stop
                planStatuses = applied.statuses
            }
        } else {
            flightPlan = nil
            planStop = nil
            planStatuses = []
        }
    }

    /// The point being flown to is `next`: the plan on the map, and the copy that comes back after a void, follow.
    private func trackNext(_ next: Int) {
        if flightPlan?.next != next { flightPlan?.setNext(next) }
        if appliedPlan?.plan.points == flightPlan?.points { appliedPlan?.plan.setNext(next) }
    }

    /// A built plan takes over: an endless flight's next loop is void.
    private func takeOver() {
        // A plan built over a start leg is a plan: its notices are a plan's again (applyStartLeg sets the flag after this).
        startLegActive = false
        startEndlessTarget = nil
        endlessGeneration += 1
        if endless != nil { endlessOff() }
        if pilot.mode == .manual { toggleCruise(planBeingFlown: true) }
        autopilotHint = nil
        heightOffset = 0
        entryPending = false
        entryClock = nil
    }

    /// Ends the plan, if there is one (or one is being built): C, U, choosing a route in the picker
    /// (opening it does not), and the hand taking over all do. The aircraft carries on from where it is on whatever route the caller then flies. The plan leaves the map.
    private func endPlan() {
        releasePlanRoute()
        flightPlan = nil
        planStop = nil
        planStatuses = []
        appliedPlan = nil
    }

    /// Stops flying the plan's route (and voids a build), keeping the plan on the map.
    private func releasePlanRoute() {
        planGeneration += 1
        planPending = false
        planWorker?.cancel()
        planned = nil
        planReached = []
        planLeadSteps = []
        planLoopRoute = nil
        planInLoop = false
        planJoin = nil
        planCircling = nil
        planNoWayBack = false
        planStage = .plan
        startLegActive = false
        startEndlessTarget = nil
        clearPlanProgress()
    }

    private func planStopText() -> String {
        guard let stop = planStop else { return "PLAN STOPPED" }
        if stop.leg == -2 { return "PLAN STOPPED: LOOP CAN'T BE BUILT" }
        if stop.leg == -3 { return "PLAN STOPPED: NO WAY BACK TO A ROUTE" }
        let why: String
        switch stop.failure {
        case .tooTall: why = "TOO TALL"
        case .offMap: why = "OFF THE MAP"
        case .noLeg: why = "TOO SHORT"
        }
        return (stop.leg >= 0 ? "PLAN STOPPED AT \(stop.leg + 1)" : "PLAN STOPPED") + ": NEXT LEG \(why)"
    }

    /// Each frame step while a plan flies: the point being flown to follows the aircraft; at the plan's end (E) the planned way back
    /// begins; a flown open plan ends at J1 (the route takes over), or a loop's lead-in lap gives way to the loop at point 1.
    /// `index` is the aircraft's nearest sample on `route`.
    private func planStep(route: Route, index: Int, state s: FlightState) {
        guard let flown = planned, route.name == flown.name else { return }
        if flown.closed {
            // Flying the loop: the next point is the first one ahead on it. (The circling loop has no plan points.)
            guard let loop = planLoopRoute, flightPlan != nil else { return }
            trackNext(loop.indices.firstIndex { $0 > index } ?? 0)
            return
        }
        if planStage == .plan, let plan = flightPlan {
            if planLoopRoute != nil {
                // A loop's lead-in lap: the point being flown to is the end of the first leg not yet flown.
                if let step = planLeadSteps.first(where: { index < $0.sample }) { trackNext(step.point) }
            } else {
                var next = plan.next
                while next < plan.points.count, next < planReached.count, let r = planReached[next], index >= r { next += 1 }
                if next != plan.next { trackNext(next) }
            }
        }
        // E: the aircraft passes the plan's end, and the planned leg back begins (the route is one, so nothing changes in the flying).
        if planStage == .plan, planLoopRoute == nil, let begin = planJoin?.plan.beginSample ?? planCircling?.beginSample, index >= begin {
            beginWayBack()
        }
        guard (planJoin != nil ? PlannedFlight.isJoinReached(route: flown, east: s.east, north: s.north, index: index)
               : PlannedFlight.isFinished(route: flown, east: s.east, north: s.north, index: index)) else { return }
        if planStage == .plan, let loop = planLoopRoute {
            // The lead-in lap is flown: the loop takes over at point 1, where it ends.
            planned = loop.route
            planInLoop = true
            autopilotHint = loop.indices[0]
            handBack = nil
            return
        }
        if let join = planJoin, let target = startEndlessTarget {
            // J1 of an endless start: the loop takes over as endless flight.
            endPlan()
            enterEndless(target, at: join.plan.j1Sample)
            prefetchNearRoofs()
            #if DEBUG
            planLog("start leg: J1 reached, the endless loop takes over")
            #endif
            return
        }
        if let join = planJoin {
            // J1: the route takes over directly, flown from its own sample there (no hand-back). The plan leaves the map, unless it
            // stopped: that one stays, with the reason, as C4a has it.
            let keep = planStop != nil && flightPlan != nil
            if keep { releasePlanRoute() } else { endPlan() }
            routeIndex = join.route
            autopilotHint = join.plan.j1Sample
            heightOffset = 0
            handBack = nil
            entryPending = false
            entryClock = nil
            prefetchNearRoofs()
            #if DEBUG
            planLog("plan way back: J1 reached, \(routes[join.route].name) takes over")
            #endif
            return
        }
        if let circling = planCircling {
            // The entry leg is flown: the circle takes over at its first point and is flown until the pilot chooses anything.
            planned = circling.route
            autopilotHint = circling.entrySample
            handBack = nil
            return
        }
        // No way back was built (it should not happen): the plan has ended, so cruise takes the nearest route as C does.
        if planStop != nil, let leg = planStop?.leg, leg >= 0 { trackNext(leg) }
        leavePlan(at: s, noWayBack: planNoWayBack)
    }

    /// The aircraft is at E: the notice and the HUD line say what comes next. A plan that stopped says why (the point it stopped
    /// before is the one being flown to, as C4a has it); one that flew every point has none left to reach.
    private func beginWayBack() {
        if let plan = flightPlan {
            if let stop = planStop, stop.leg >= 0 { trackNext(stop.leg) } else if planStop == nil { trackNext(plan.points.count) }
        }
        let lead = startLegActive ? "START" : "PLAN FLOWN"
        if let join = planJoin {
            planStage = .joining
            let name = wayBackName(join)
            showNotice(planStop != nil ? planStopText() : (startLegActive ? "START: FLYING TO \(name)" : "\(lead): JOINING \(name)"))
        } else {
            planStage = .circling
            showNotice(planStop != nil ? planStopText() : "\(lead): CIRCLING — CHOOSE A ROUTE OR PLAN")
        }
        #if DEBUG
        planLog(planJoin != nil ? "plan way back begins: joining \(wayBackName(planJoin!))" : "plan way back begins: circling")
        #endif
    }

    /// The plan is over with no planned way back (the plan was cleared, or none could be built): cruise takes the nearest of the
    /// routes, as C does, climbing out first when the aircraft is below the roofs. A plan that has stopped stays on the map, with
    /// the reason in the notice; `notice` is the start of the notice for a plan that is ended (the default is "PLAN FLOWN").
    private func leavePlan(at s: FlightState, notice: String? = nil, noWayBack: Bool = false, route chosen: Int? = nil) {
        let keep = planStop != nil && flightPlan != nil && notice == nil
        if keep { releasePlanRoute() } else { endPlan() }
        // Simple stays on Scenic (it has no C and no River), so it takes Scenic; Advanced takes the nearest route. A start that
        // ran out of time (D-0091) names the route it was planned to instead (`chosen`).
        let indices = joinRouteIndices()
        guard let nearest = chosen.flatMap({ routes.indices.contains($0) ? $0 : nil }) ?? (indices.count == 1 ? indices.first
                : PlannedFlight.nearestRoute(east: s.east, north: s.north, routes: routes)) else {
            // No routes (a Country map): there is nothing to join, so cruise has nothing to fly and the pilot has the aircraft.
            if routes.isEmpty, pilot.mode == .auto {
                pilot.toggle()
                handBack = nil
                showNotice(keep ? planStopText() : "\(notice ?? "PLAN FLOWN"): HAND FLYING")
            }
            return
        }
        routeIndex = nearest
        autopilotHint = nil
        heightOffset = 0
        handBack = pilot.mode == .auto ? Autopilot.startHandBack(s, obstacles: city) : nil
        entryPending = false
        entryClock = nil
        prefetchNearRoofs()
        let name = routeTitle(nearest).uppercased()
        if keep {
            showNotice(planStopText() + (noWayBack ? " · NO WAY BACK" : ""))
        } else {
            showNotice("\(notice ?? "PLAN FLOWN"): " + (noWayBack ? "NO WAY BACK — " : "") + "JOINING \(name)")
        }
    }

    /// What the corner map draws of the plan this frame: a ring with its own number at each point shown, and the legs, those
    /// that cannot be flown marked as such (known once built; until then a leg is dashed as a good one).
    /// The legs are drawn point to point, dashed; the arcs the flown route turns on at each point are a flight detail.
    private func planDraw() -> CornerMapPlan.Draw {
        guard let plan = flightPlan else { return .empty }
        let stopped = planStop != nil
        // The leg from the aircraft is drawn while the plan flies (even toward a stop), and for a stop at the lead-in itself.
        let flying = planned != nil && planStage == .plan
        let aircraftLeg = !stopped || planStop?.leg == -1 || flying
        func failed(_ a: Int, _ b: Int) -> Bool {
            planStatuses.contains { $0.from == a && $0.to == b && $0.failure != nil }
        }
        var crossed = Set<Int>()
        var legs: [CornerMapPlan.Draw.Leg] = []
        for leg in plan.mapLegs(enteringLoop: planLoopRoute != nil && !planInLoop, aircraftLeg: aircraftLeg) {
            let bad = leg.from.map { failed($0, leg.to) } ?? (planStop?.leg == -1)
            if bad { crossed.insert(leg.to) }
            legs.append(.init(from: leg.from.map { plan.points[$0] }, to: plan.points[leg.to], failed: bad))
        }
        let rings = plan.shownPoints.map { CornerMapPlan.Draw.Ring(point: plan.points[$0], number: $0 + 1, crossed: crossed.contains($0)) }
        var draw = CornerMapPlan.Draw(rings: rings, legs: legs)
        // The way back: the dashed path E, J0, J1 (the join's points are not plan points: no rings), or the circling loop.
        if let join = planJoin { draw.joinPath = [join.plan.end] + (join.plan.via.map { [$0] } ?? []) + [join.plan.j0, join.plan.j1] }
        if let circling = planCircling { draw.circle = .init(centre: circling.centre, radius: circling.radius) }
        return draw
    }

    /// Shift-C: the route picker opens over the flight, listing the map's routes with the flying one selected. Every held
    /// flight key is released, so none stays stuck. Does nothing when it is already open.
    func openRoutePicker() {
        guard model.routePicker == nil else { return }
        guard model.savePlan == nil else { return }
        input.releaseAll()
        model.routePicker = RoutePicker(items: pickerItems(), current: routeIndex)
    }

    /// The picker's rows: the map's routes (ROUTES), then its saved plans (MY PLANS) read from the plans folder now. A plan's
    /// `Item.index` is `routes.count` plus its place in `savedPlans`, so no two items share an index.
    private func pickerItems() -> [RoutePicker.Item] {
        savedPlans = planStore.list()
        let routeItems = routes.indices.map { offset in
            RoutePicker.Item(name: routeTitle(offset), lengthKm: routes[offset].length / 1000, section: RoutePicker.header, index: offset)
        }
        let planItems = savedPlans.enumerated().map { offset, plan in
            RoutePicker.Item(name: plan.name, lengthKm: plan.pathLengthKm, section: RoutePicker.plansSection, index: routes.count + offset)
        }
        return routeItems + planItems
    }

    func closeRoutePicker() {
        model.routePicker = nil
    }

    /// Esc in the picker: answers the Trash question with "keep it" when one is up, and otherwise closes the picker.
    func pickerEscape() {
        if model.routePicker?.deleteAsking != nil {
            model.routePicker?.cancelDelete()
        } else {
            closeRoutePicker()
        }
    }

    /// ⌘⌫ in the picker: asks whether to move the selected saved plan to the Trash. Nothing on a route.
    func pickerAskDelete() {
        model.routePicker?.askDelete()
    }

    /// Return on the Trash question: moves that plan's file to the Trash, lists the plans again and says so.
    private func confirmPlanDelete() {
        guard let item = model.routePicker?.confirmDelete() else { return }
        let i = item.index - routes.count
        guard savedPlans.indices.contains(i) else { return }
        let plan = savedPlans[i]
        do {
            try planStore.delete(plan, trash: AppModel.trashPlanFile)
            if let picker = model.routePicker { model.routePicker = picker.replacingItems(pickerItems()) }
            showNotice("MOVED TO THE TRASH: \(plan.name.uppercased())")
        } catch {
            // The file may have gone already (removed in the Finder): the list is read again, so a dead row does not stay.
            if let picker = model.routePicker { model.routePicker = picker.replacingItems(pickerItems()) }
            showNotice("CAN'T MOVE TO THE TRASH: \(plan.name.uppercased())")
        }
    }

    /// Return on a MY PLANS row: the plan is flown as it was planned. It ends any plan now flying, takes the Loop switch the plan was
    /// saved with, and is built again from where the aircraft is (a fresh draft, as a plain click makes), so the lead-in, the turns
    /// and the loop lap are the planner's own. A file that cannot be read says so and changes nothing.
    private func flySavedPlan(_ picked: RoutePicker.Item) {
        let i = picked.index - routes.count
        guard savedPlans.indices.contains(i), let plan = try? planStore.load(savedPlans[i].url) else {
            showNotice("CAN'T OPEN PLAN: \(picked.name.uppercased())")
            return
        }
        endPlan()
        loopSwitch = plan.loop
        closeRoutePicker()
        replan(plan.flightPlan, draft: true, fresh: true)
        showNotice("FLYING PLAN: \(plan.name.uppercased())")
    }

    /// Return in the picker: flies the selected route and closes the picker. With no route listed it does nothing.
    /// The route that already flies just closes the picker, with no reset; with endless flight on, the route is flown afresh,
    /// since endless flight is not that route. On the Trash question, Return moves the plan; on a MY PLANS row it flies the plan.
    func pickerChoose() {
        if model.routePicker?.deleteAsking != nil { confirmPlanDelete(); return }
        guard let picked = model.routePicker?.selected else { return }
        if picked.section == RoutePicker.plansSection { flySavedPlan(picked); return }
        // A plan flying or still being built ends here (selectRoute ends it too, and resets the route state for a flying one).
        let flyingPlan = planned != nil
        endPlan()
        if endless != nil || flyingPlan || picked.index != routeIndex { selectRoute(picked.index) }
        closeRoutePicker()
    }

    func pickerType(_ text: String) {
        model.routePicker?.type(text)
    }

    func pickerDeleteBackward() {
        model.routePicker?.deleteBackward()
    }

    func pickerMoveSelection(by step: Int) {
        model.routePicker?.moveSelection(by: step)
    }

    // MARK: Saving the plan (⌘S)

    /// Flight ▸ Save Plan… (⌘S): opens the SAVE PLAN panel over the flight for the plan on the map, with the next free "Plan N" as
    /// its name. Refused, with a notice, when there is no plan, it is still being built, or a leg of it cannot be flown (a plan that
    /// would not fly as saved). Every held flight key is released, as for the route picker. The flight goes on behind the panel;
    /// what is saved is the plan as it was when the panel opened.
    func savePlan() {
        guard model.savePlan == nil, model.routePicker == nil else { return }
        guard let plan = flightPlan, !plan.isEmpty else {
            showNotice("NO PLAN TO SAVE")
            return
        }
        if planPending {
            showNotice("PLAN STILL BUILDING: TRY AGAIN IN A MOMENT")
            return
        }
        if let refusal = PlanStore.saveRefusal(stop: planStop, statuses: planStatuses) {
            showNotice(refusal)
            return
        }
        input.releaseAll()
        let altitudes = planPointAltitudes.points == plan.points ? planPointAltitudes.altitudes : []
        planBeingSaved = (plan, altitudes)
        model.savePlan = SavePlanPrompt(defaultName: planStore.defaultName())
    }

    func savePlanType(_ text: String) { model.savePlan?.type(text) }
    func savePlanDeleteBackward() { model.savePlan?.deleteBackward() }

    /// Return in the SAVE PLAN panel: saves (asking first when the name is taken), or does nothing on an empty name.
    func savePlanConfirm() {
        guard var prompt = model.savePlan else { return }
        let store = planStore
        let outcome = prompt.returnKey(clash: { store.clash(name: $0)?.name })
        model.savePlan = prompt
        guard case .save(let name, let replacing) = outcome else { return }
        guard let saving = planBeingSaved else { closeSavePlan(); return }
        do {
            try store.save(name: name, plan: saving.plan, altitudes: saving.altitudes, replacing: replacing)
            closeSavePlan()
            showNotice("PLAN SAVED: \(name.uppercased())")
        } catch {
            // The panel stays open with the name kept, so it can be changed and tried again.
            showNotice("CAN'T SAVE PLAN: \(name.uppercased())")
        }
    }

    /// Esc in the SAVE PLAN panel: back from the replace question to the name, and from the name closes the panel unsaved.
    func savePlanEscape() {
        guard var prompt = model.savePlan else { return }
        let outcome = prompt.escape()
        model.savePlan = prompt
        if outcome == .close { closeSavePlan() }
    }

    private func closeSavePlan() {
        model.savePlan = nil
        planBeingSaved = nil
    }

    /// The 30 m roof heights of each route flown lately (see NearRoofCache), each with the samples it was made from. Routes are
    /// matched by their samples, not their names: every endless flight names its first loop "Endless 1".
    private var nearRoofCaches: [(samples: [Route.Sample], cache: NearRoofCache)] = []

    /// The near-roof cache for `route`. A new one starts filling on a background queue, so it is ready before a hand-back needs it.
    private func nearRoofCache(for route: Route) -> NearRoofCache {
        if let hit = nearRoofCaches.first(where: { $0.samples == route.samples }) { return hit.cache }
        if nearRoofCaches.count > 8 { nearRoofCaches.removeAll() }
        let cache = NearRoofCache(count: route.count)
        nearRoofCaches.append((route.samples, cache))
        let city = self.city
        DispatchQueue.global(qos: .utility).async {
            // The obstacle pages under the route first (advise only), so the prefill's reads find them in memory.
            if Self.prefetchEnabled, let box = Self.box(route, margin: 1000) {
                city.prefetchObstacles(minEast: box.minE, maxEast: box.maxE, minNorth: box.minN, maxNorth: box.maxN)
            }
            cache.prefill(route: route, obstacles: city)
        }
        return cache
    }

    /// Whether the obstacle pages are prefetched. Capture builds: GULLFIRE_NO_PREFETCH=1 turns the prefetch off (both the
    /// route's box and the hand-back's box), for before and after in one build. Release builds always prefetch.
    private static let prefetchEnabled: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["GULLFIRE_NO_PREFETCH"] != "1"
        #else
        return true
        #endif
    }()

    /// A box in metres around the route's samples, plus `margin` on every side, and around `aircraft` too when given.
    /// nil for an empty route.
    private static func box(_ route: Route, margin: Double, aircraft: (east: Double, north: Double)? = nil)
        -> (minE: Double, maxE: Double, minN: Double, maxN: Double)? {
        var minE = Double.infinity, maxE = -Double.infinity, minN = Double.infinity, maxN = -Double.infinity
        for sm in route.samples {
            minE = min(minE, sm.east); maxE = max(maxE, sm.east)
            minN = min(minN, sm.north); maxN = max(maxN, sm.north)
        }
        if let a = aircraft {
            minE = min(minE, a.east); maxE = max(maxE, a.east)
            minN = min(minN, a.north); maxN = max(maxN, a.north)
        }
        guard minE <= maxE, minN <= maxN else { return nil }
        return (minE - margin, maxE + margin, minN - margin, maxN + margin)
    }

    /// Starts the near-roof cache of the route being flown, as soon as it becomes the flown route.
    private func prefetchNearRoofs() {
        #if DEBUG
        if Self.noNearRoofCache { return }
        #endif
        if let route = flownRoute { _ = nearRoofCache(for: route) }
    }

    #if DEBUG
    /// Capture builds: GULLFIRE_NO_NEAR_ROOF_CACHE=1 runs the hand-back without the cache (roofs nil, no prefill): the old path,
    /// for before and after in one build.
    private static let noNearRoofCache = ProcessInfo.processInfo.environment["GULLFIRE_NO_NEAR_ROOF_CACHE"] == "1"
    /// The hand-back in progress: when it began, and its steps so far (count, worst step ms, total ms).
    private var handBackTiming: (began: Double, steps: Int, worst: Double, total: Double)?
    /// Seconds since launch, on the same base as the `gullfire-watch:` stall lines.
    private func watchTime(_ media: Double = CACurrentMediaTime()) -> Double { media - model.timing.launchTime }
    private func watchLog(_ text: String) {
        print("gullfire-watch: " + text)
        fflush(stdout)
    }
    #endif

    /// The roof cache of each route flown lately (see RoofCache): lowering reads many of them ahead of the aircraft every step.
    private var roofCaches: [String: RoofCache] = [:]
    private func roofCache(for route: Route) -> RoofCache {
        let key = "\(route.name)#\(route.count)"
        if let cache = roofCaches[key] { return cache }
        if roofCaches.count > 8 { roofCaches.removeAll() }
        let cache = RoofCache(count: route.count)
        roofCaches[key] = cache
        return cache
    }

    /// The altitude (metres) a hand-flown aircraft is climbing or descending to after T or V; nil when none.
    private var manualAltTarget: Double?

    /// T and V. In cruise: the autopilot's height above the route, in steps of 10 m, between -60 and +120 m. Hand flying: a
    /// target altitude 10 m higher or lower than the aircraft (or than the last target), which the aircraft climbs or descends
    /// to and then holds off; touching the pitch controls drops it.
    func stepHeight(_ delta: Double) {
        if pilot.mode == .manual {
            let base = manualAltTarget ?? simulation.current.altitude
            manualAltTarget = min(max(base + delta, tuning.floor + 5), tuning.ceiling)
        } else {
            heightOffset = min(max(heightOffset + delta, -60), 120)
        }
    }

    /// The pitch to add to the hand-flown request to reach `manualAltTarget`, or nil (and the target cleared) when there is
    /// none, it is reached, or the pilot is pitching by hand or by mouse.
    private func manualAltitudeAssist(_ s: FlightState, manual: ControlInput) -> Double? {
        guard let target = manualAltTarget else { return nil }
        let error = target - s.altitude
        if abs(manual.pitch) > 0.1 || (abs(error) < 3 && abs(s.pitch) < 0.05) {
            manualAltTarget = nil
            return nil
        }
        return min(max(error / 40, -0.8), 0.8)
    }

    /// The route list (D1): every route with its loop length, shown for 4 s after the press, and announced to VoiceOver.
    private func showRouteList() {
        let now = CACurrentMediaTime()
        var list = model.routeList ?? RouteList(items: routeListItems())
        list.show(current: routeIndex, at: now, inManual: pilot.mode == .manual)
        model.routeList = list
        if let window = NSApp.keyWindow {
            NSAccessibility.post(element: window, notification: .announcementRequested,
                                 userInfo: [.announcement: list.announcement, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    /// Whether the window is going to full screen at launch: FlightView does that unless GULLFIRE_WINDOWED is set,
    /// and the Debug capture hook never does.
    static var launchGoesFullScreen: Bool {
        let env = ProcessInfo.processInfo.environment
        if env["GULLFIRE_WINDOWED"] != nil { return false }
        #if DEBUG
        if env["GULLFIRE_SNAPSHOT_TO"] != nil { return false }
        #endif
        return true
    }

    /// Called when the window has finished entering full screen (from MetalView).
    func windowFinishedFullScreen() {
        fullScreenSettled = true
    }

    /// The launch hint (D6, D7): the route list with its hint line, held and faded as after C, and announced at low
    /// priority so it waits for the user rather than cutting across the window. Shown once, on the first frame after the
    /// window has settled.
    private func showLaunchHintIfReady(now: Double) {
        // Simple has no C and no River, so the hint ("PRESS C FOR THE NEXT ROUTE", the route list) is not shown there.
        guard flightMode == .advanced, launchHintPending, !routes.isEmpty, let firstFrameAt else { return }
        guard RouteList.launchHintDue(fullScreenSettled: fullScreenSettled, goesFullScreen: Self.launchGoesFullScreen,
                                      secondsSinceFirstFrame: now - firstFrameAt) else { return }
        launchHintPending = false
        var list = model.routeList ?? RouteList(items: routeListItems())
        var shownAt = now
        #if DEBUG
        // D8: the Debug capture keeps the hint up, so it can be checked by eye in a capture.
        if ProcessInfo.processInfo.environment["GULLFIRE_SNAPSHOT_TO"] != nil { shownAt += 3600 }
        #endif
        list.show(current: routeIndex, at: shownAt, inManual: pilot.mode == .manual)
        model.routeList = list
        // The flight window, not whatever is key; NSApp when the view has no window (D7 follow-up).
        let target: Any = window.map { $0 as Any } ?? NSApp as Any
        NSAccessibility.post(element: target, notification: .announcementRequested,
                             userInfo: [.announcement: list.launchAnnouncement, .priority: NSAccessibilityPriorityLevel.low.rawValue])
    }

    /// The mode line: manual, cruise on the current route, or a hand-over in progress.
    private func modeLine() -> String {
        switch pilot.mode {
        case .manual:
            return "FLIGHT MODE MANUAL"
        case .auto:
            if pilot.blend < 1 { return "MANUAL → AUTO" }
            if let plan = flightPlan, planned != nil {
                switch planStage {
                case .joining: if let join = planJoin { return "FLIGHT MODE CRUISE — JOINING \(wayBackName(join))" }
                case .circling: return "FLIGHT MODE CRUISE — CIRCLING"
                case .plan: break
                }
                let n = plan.points.count
                return "FLIGHT MODE CRUISE — PLAN \(min(plan.next + 1, n)) OF \(n)" + (plan.loops ? " · LOOP" : "")
            }
            let name = endless != nil ? "ENDLESS" : (routes.isEmpty ? "" : routeTitle(routeIndex).uppercased())
            if flightPlan != nil, let stop = planStop {
                return "FLIGHT MODE CRUISE — \(name) · PLAN STOPPED" + (stop.leg >= 0 ? " AT \(stop.leg + 1)" : "")
            }
            return "FLIGHT MODE CRUISE — \(name)"
        }
    }

    nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        MainActor.assumeIsolated { self.resize(view, to: size) }
    }

    nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated { if !Self.offscreenRun { self.drawFrame(view) } }
    }

    /// Sets the drawable to the window's pixel size times the render scale, and resizes the renderer
    /// when either changes. Checked every frame, so window moves take effect.
    private func applyDrawableSize(_ view: MTKView) {
        let scale = view.window?.backingScaleFactor ?? 2
        let size = model.renderScale.pixelSize(pointWidth: Double(view.bounds.width),
                                               pointHeight: Double(view.bounds.height),
                                               backingScale: Double(scale))
        guard size.width != renderer.width || size.height != renderer.height else { return }
        model.timing.checkpoint("drawable resize begins to \(size.width)x\(size.height)")
        model.timing.drawableSize = "\(size.width)x\(size.height)"
        view.drawableSize = CGSize(width: size.width, height: size.height)
        do { try renderer.resize(width: size.width, height: size.height) } catch { model.problem = "\(error)" }
        model.timing.checkpoint("drawable resize done")
    }

    private func resize(_ view: MTKView, to size: CGSize) {
        let w = max(1, Int(size.width)), h = max(1, Int(size.height))
        do { try renderer.resize(width: w, height: h) } catch { model.problem = "\(error)" }
    }

    #if DEBUG
    // MARK: - Debug script (Debug builds only)
    // GULLFIRE_SCRIPT="u@10,space@120,quit@200" calls the same functions the keys call, at those seconds after the
    // first frame (u, space, c, t, v, m, mouseon, quit), and GULLFIRE_SCRIPT_LOG=<file> gets a status line every 2 s.
    // It synthesises no keyboard or mouse events, and goes round the mode's key table: it calls the functions, as before.
    private var scriptItems: [(at: Double, cmd: String)]?
    private var scriptStart: Double?
    private var scriptNext = 0
    private var scriptLastLog = -10.0

    /// Flights started in this process. The first flies GULLFIRE_SCRIPT; a later one (Fly from the start screen over a flight,
    /// S1b) flies GULLFIRE_SCRIPT_NEXT instead, so the first flight's script doesn't replay.
    private static var flightsStarted = 0
    private lazy var flightNumber: Int = {
        Self.flightsStarted += 1
        return Self.flightsStarted
    }()

    private static let captureLook = ProcessInfo.processInfo.environment["GULLFIRE_LOOK"].flatMap { ["up", "back"].contains($0) ? $0 : nil }

    private func debugScriptTick(now: Double) {
        let env = ProcessInfo.processInfo.environment
        if scriptItems == nil {
            let source = flightNumber == 1 ? env["GULLFIRE_SCRIPT"] : env["GULLFIRE_SCRIPT_NEXT"]
            scriptItems = (source ?? "").split(separator: ",").compactMap { part in
                let bits = part.split(separator: "@")
                guard bits.count == 2, let t = Double(bits[1]) else { return nil }
                return (t, String(bits[0]))
            }.sorted { $0.at < $1.at }
        }
        guard let items = scriptItems, !items.isEmpty else { return }
        let t0 = scriptStart ?? now
        scriptStart = t0
        let t = now - t0
        while scriptNext < items.count, items[scriptNext].at <= t {
            let cmd = items[scriptNext].cmd
            scriptNext += 1
            debugScriptLog(t, "COMMAND \(cmd)")
            switch cmd {
            case "u": toggleEndless()
            case "h": model.cycleHUD()          // what H does (capture runs: H steps off, flight, full)
            case "k": model.showKeys.toggle()   // what K does (capture runs set GULLFIRE_DEFAULTS_SUITE, so the owner's setting is not touched)
            case "p": model.showPerformance.toggle()   // what P does
            case "space": toggleCruise()
            case "z": togglePause()
            case "c": cycleRoute()
            case "backspace": removePlanPoint()          // what Backspace does
            case "cmdbackspace": clearPlan()             // what ⌘Backspace does
            case "o": toggleLoop()                       // what O does
            case "picker": openRoutePicker()
            case "pdown": pickerMoveSelection(by: 1)
            case "pfly":
                pickerChoose()
                debugScriptLog(t, "PICKER flies route index \(routeIndex) \(routes.indices.contains(routeIndex) ? routes[routeIndex].name : "none")")
            case "pclose": closeRoutePicker()
            case "pdelete": pickerAskDelete()            // what ⌘⌫ does in the picker
            case "preturn": pickerChoose()               // what Return does in the picker
            case "pesc": pickerEscape()                  // what Esc does in the picker
            case "save": savePlan()                      // what ⌘S does
            case "sbksp": savePlanDeleteBackward()       // what Backspace does in the SAVE PLAN panel
            case "sreturn": savePlanConfirm()            // what Return does in the SAVE PLAN panel
            case "sesc": savePlanEscape()                // what Esc does in the SAVE PLAN panel
            case "t": stepHeight(10)
            case "v": stepHeight(-10)
            case "mouseon":   // what J does, without the pointer: leave endless, hand fly, mouse flight on
                handFly(); input.mouseOn = true; model.mouseFlight = true
            case "handfly": handFly()   // what J does before it takes the pointer (the pointer itself is not touched)
            case "m": model.toggleMusic(reason: "script")   // what the M key does
            case "mapbig": setMapSize(.big)              // the corner map at its big size (Shift-Tab, set not toggled)
            case "mapsmall": setMapSize(.small)
            case "mapfull": setMapSize(.full)            // the full map, which pauses the flight (M2b)
            case "startscreen":                          // what ⌘O does in flight (S1b): the start screen over the paused flight
                model.openStartScreen()
                // Offscreen runs keep the main queue busy with frames, so SwiftUI never gets to run the screen's onAppear here;
                // the start screen's capture hook is started directly (it runs once per launch).
                StartScreenHook.run(model: model)
                debugScriptLog(t, "start screen opened over the flight, paused \(simulation.paused)")
            case "esc": escapeKey()                      // what Esc does in the flight view
            case "previewclick":                         // a click on the middle of the full map's preview, by the click's own path
                if let preview = renderer.mapPreview {
                    let unit = CGPoint(x: preview.panel.midX / Double(renderer.width), y: preview.panel.midY / Double(renderer.height))
                    let handled = cornerClick(unit: unit)
                    debugScriptLog(t, "previewclick: handled \(handled), map size now \(renderer.mapSize)")
                } else {
                    debugScriptLog(t, "previewclick: no preview (map size \(renderer.mapSize))")
                }
            case "maptoggle": toggleMapSize()           // Shift-Tab itself
            case "mapstep", "tab": stepMap()            // Tab itself
            case "mapon": renderer.mapMode = .whole; syncFullMapPause()   // for the open and close check
            case "mapoff": renderer.mapMode = .off; if renderer.mapSize == .full { leaveFullMap() }; syncFullMapPause()
            case "mapnear": renderer.mapMode = .near; syncFullMapPause()
            case "mapborders": renderer.mapMode = .whole; syncFullMapPause()   // the old "whole with borders" step is "whole" (L1)
            case "lpanel": toggleLabelPanel()               // what L does (L1)
            case "lnext": labelPanelMove(by: 1)             // what Tab does in the label panel
            case "lflip": labelPanelFlip()                  // what Space does in the label panel
            case "quit": NSApplication.shared.terminate(nil)
            default:
                if cmd.hasPrefix("ptype_") {
                    pickerType(String(cmd.dropFirst("ptype_".count)))
                } else if cmd.hasPrefix("stype_") {
                    savePlanType(String(cmd.dropFirst("stype_".count)))
                } else if cmd.hasPrefix("realkey_") {
                    // realkey_<character>_<keyCode>: a real key-down and key-up sent through NSApp.sendEvent, so it takes the path a
                    // key press takes (the local monitors, then the first responder), unlike the commands above (S1b's check).
                    let bits = cmd.split(separator: "_")
                    if bits.count == 3, let code = UInt16(bits[2]), let window = mouseView?.window {
                        for type in [NSEvent.EventType.keyDown, .keyUp] {
                            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                        windowNumber: window.windowNumber, context: nil, characters: String(bits[1]),
                                                        charactersIgnoringModifiers: String(bits[1]), isARepeat: false, keyCode: code) {
                                NSApp.sendEvent(e)
                            }
                        }
                        debugScriptLog(t, "realkey \(bits[1]) sent; paused \(simulation.paused) route \(flownRouteKey ?? "-") first responder \(window.firstResponder === mouseView)")
                    } else {
                        debugScriptLog(t, "realkey: no window or unreadable \(cmd)")
                    }
                } else if cmd.hasPrefix("click_") || cmd.hasPrefix("sclick_") {
                    debugScriptClick(cmd, at: t)
                } else {
                    debugScriptLog(t, "unknown command \(cmd)")
                }
            }
        }
        if t - scriptLastLog >= 2 {
            scriptLastLog = t
            debugScriptLog(t, "map size=\(renderer.mapSize) on=\(renderer.mapMode.isOn) paused=\(simulation.paused) fullResumes=\(fullMapResumes) console=\(consoleOver)")
            let s = simulation.current
            let h = model.hud
            debugScriptLog(t, String(format: "mode=[%@] endless=[%@] notice=[%@] flightmode=%@ pref=%@ pilot=%@ e=%.0f n=%.0f alt=%.0f m heading=%.0f nudges=%d proximity=%@ height=%+.0f target=%@ mouse=%@ flown=[%@] handback=%@",
                                     h.mode, h.endless, model.notice ?? "", flightMode.rawValue, model.gameMode.rawValue, pilot.mode == .auto ? "auto" : "manual",
                                     s.east, s.north, s.altitude, s.heading * 180 / .pi, simulation.nudges,
                                     simulation.proximityWarning ? "yes" : "no", heightOffset,
                                     manualAltTarget.map { String(format: "%.0f", $0) } ?? "-",
                                     input.mouseOn ? "on" : "off", flownRoute?.name ?? "-", handBack == nil ? "no" : "yes"))
        }
    }

    /// Measurement only: GULLFIRE_GPU_LOG=<file> gets one line per frame, "<frame> <gpu ms> <map mode> <map size>", so a run's
    /// median and 99th percentile can be taken (the perf log keeps only an average and a maximum per bucket).
    private var gpuLogHandle: FileHandle?
    private var gpuLogFrame = 0
    private func debugGPULog(ms: Double) {
        if gpuLogHandle == nil {
            guard let path = ProcessInfo.processInfo.environment["GULLFIRE_GPU_LOG"] else { return }
            FileManager.default.createFile(atPath: path, contents: nil)
            gpuLogHandle = FileHandle(forWritingAtPath: path)
        }
        gpuLogFrame += 1
        let line = String(format: "%d %.4f %@ %@\n", gpuLogFrame, ms, "\(renderer.mapMode)", "\(renderer.mapSize)")
        gpuLogHandle?.write(Data(line.utf8))
    }

    /// The planned way back as it happens: the watch log, and the script log when there is one (route, offset, or circling).
    private func planLog(_ text: String) {
        watchLog(text)
        let now = frameNow ?? 0
        debugScriptLog(max(0, now - (scriptStart ?? now)), text)
    }

    private func debugScriptLog(_ t: Double, _ text: String) {
        guard let path = ProcessInfo.processInfo.environment["GULLFIRE_SCRIPT_LOG"] else { return }
        let line = String(format: "%7.1f ", t) + text + "\n"
        if let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? line.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    /// "click_<x>_<y>": a click on the corner map at x, y in the map's own square, each 0 to 1 (x from the left, y from the top),
    /// through the same handler a mouse click reaches (`handleCornerClick`). Needs the corner map on, with a frame drawn.
    private func debugScriptClick(_ cmd: String, at t: Double) {
        let bits = cmd.split(separator: "_")
        let shift = bits.first == "sclick"
        guard bits.count == 3, let x = Double(bits[1]), let y = Double(bits[2]) else {
            debugScriptLog(t, "click: unreadable command \(cmd)")
            return
        }
        guard let geometry = renderer.mapPickGeometry else {
            debugScriptLog(t, "click: the corner map is off or not drawn yet")
            return
        }
        let pixel = CGPoint(x: Double(geometry.rect.minX) + x * Double(geometry.rect.width),
                            y: Double(geometry.rect.minY) + y * Double(geometry.rect.height))
        let a = simulation.current
        let what = shift ? handleCornerShiftClick(at: pixel, geometry: geometry) : handleCornerClick(at: pixel, geometry: geometry)
        debugScriptLog(t, String(format: "click: pixel %.0f %.0f -> %@ (aircraft at %.0f %.0f)", pixel.x, pixel.y, what, a.east, a.north))
    }
    #endif

    private func drawFrame(_ view: MTKView) {
        let entered = CACurrentMediaTime()
        defer { model.timing.recordDraw(ms: (CACurrentMediaTime() - entered) * 1000) }
        applyDrawableSize(view)
        let drawableStart = CACurrentMediaTime()   // measurement only
        var drawable: CAMetalDrawable?
        var drawableMs = 0.0
        if !Self.offscreenRun {
            drawable = view.currentDrawable
            guard let drawable else { return }
            drawableMs = (CACurrentMediaTime() - drawableStart) * 1000
            // The layer can still hand out a drawable of the previous size for a frame after a resize.
            // Encoding a pass with mismatched sizes is invalid (Metal validation: "texture and
            // resolveTexture size mismatch"), so skip that frame.
            guard drawable.texture.width == renderer.width && drawable.texture.height == renderer.height else { return }
        }
        model.timing.recordWaits(drawableMs: drawableMs, inflightMs: renderer.lastInflightWaitMs,
                                 focused: (view.window?.isKeyWindow ?? false),
                                 visible: (view.window?.occlusionState.contains(.visible) ?? true))
        var now = CACurrentMediaTime()
        #if DEBUG
        if Self.offscreenRun {
            // The frame clock of an offscreen run: exactly 1/60 s per frame, so the flight covers the same ground whatever else
            // the Mac is doing. The run ends after GULLFIRE_SECONDS of this clock.
            if offscreenBase == nil { offscreenBase = now }
            offscreenFrames += 1
            now = offscreenBase! + Double(offscreenFrames) / 60
            // GULLFIRE_FRAME_DIR=<dir> with GULLFIRE_FRAME_EVERY=n writes every nth frame of an offscreen run as f<frame>.png (the video check).
            if let dir = ProcessInfo.processInfo.environment["GULLFIRE_FRAME_DIR"],
               let every = ProcessInfo.processInfo.environment["GULLFIRE_FRAME_EVERY"].flatMap(Int.init), every > 0,
               offscreenFrames % every == 0 {
                try? renderer.writePNG(to: URL(fileURLWithPath: String(format: "%@/f%05d.png", dir, offscreenFrames)))
            }
            if let limit = ProcessInfo.processInfo.environment["GULLFIRE_SECONDS"].flatMap(Double.init),
               Double(offscreenFrames) / 60 >= limit {
                model.writeLog(runSeconds: limit)
                // Capture build: GULLFIRE_FRAME_PNG=<file.png> writes the last frame drawn by the offscreen run.
                if let path = ProcessInfo.processInfo.environment["GULLFIRE_FRAME_PNG"] {
                    try? renderer.writePNG(to: URL(fileURLWithPath: path))
                }
                // GULLFIRE_OVERLAY_PNG=<file.png>: the SwiftUI overlays alone, transparent, for the same frame (see OverlayCapture).
                if let path = ProcessInfo.processInfo.environment["GULLFIRE_OVERLAY_PNG"] {
                    OverlayCapture.write(model: model, size: CGSize(width: Double(renderer.width) / max(1, model.pixelsPerPoint),
                                                                    height: Double(renderer.height) / max(1, model.pixelsPerPoint)),
                                         to: path)
                }
                // GULLFIRE_LAYOUT_PNG=<file.png>: the key list and route list as SwiftUI renders them, composited over the frame (LayoutProbe).
                if let path = ProcessInfo.processInfo.environment["GULLFIRE_LAYOUT_PNG"] {
                    OverlayCapture.layoutProbe(model: model, pixelWidth: renderer.width, pixelHeight: renderer.height,
                                               framePath: ProcessInfo.processInfo.environment["GULLFIRE_FRAME_PNG"], to: path)
                }
                NSApplication.shared.terminate(nil)
            }
        }
        #endif
        model.timing.recordFrame(at: now)
        tickNamesBuild(now: now)
        frameNow = now
        if model.notice != nil, now >= model.noticeUntil { model.notice = nil }
        #if DEBUG
        debugScriptTick(now: now)
        debugMapToggles()
        #endif

        // Fixed-step simulation, fed by the pilot's input for this frame.
        let dt = lastSimTime.map { min(0.1, now - $0) } ?? 0
        lastSimTime = now
        let manual = input.control(dt: dt)
        // The start hold (F1b): while the first leg from the start spot is built, the aircraft is not moved. It is not a pause:
        // Z, the full map and the start screen keep their own pause as ever. The wait counts and ends at its limit (D-0091).
        tickStartWait(now: now)
        simulation.advance(by: startHold ? 0 : dt, obstacles: city, extent: city.manifest.extentM) { s, stepDt in
            // Each fixed step: the autopilot sees the state it is flying from, and the pilot blends.
            pilot.advance(dt: stepDt)
            // With no route there is no autopilot, so this is hand flying: give it the manual response (D-0066), as `Pilot.blended` does.
            guard let route = flownRoute else { var m = manual; m.manualResponse = true; return m }
            if handBack == nil || pilot.mode != .auto { handBackPrefetched = false }
            // A hand-back in progress replaces the pilot's input: the autopilot climbs out of the street first.
            if handBack != nil, pilot.mode == .auto {
                #if DEBUG
                let stepStart = CACurrentMediaTime()
                if handBackTiming == nil {
                    handBackTiming = (began: stepStart, steps: 0, worst: 0, total: 0)
                    watchLog(String(format: "hand-back began at %.2f s", watchTime(stepStart)))
                    // Before this hand-back's own prefetch, so it shows what the route's prefetch left in memory.
                    let pct = Self.box(route, margin: 1000).flatMap {
                        city.obstacleResidency(minEast: $0.minE, maxEast: $0.maxE, minNorth: $0.minN, maxNorth: $0.maxN)
                    }
                    watchLog(pct.map { String(format: "obstacle pages resident %.1f%% (route box)", $0 * 100) }
                             ?? "obstacle pages resident n/a (route box)")
                }
                let roofs: NearRoofCache? = Self.noNearRoofCache ? nil : nearRoofCache(for: route)
                #else
                let roofs = nearRoofCache(for: route)
                #endif
                // Once per hand-back, on the background queue: the pages under the route and the aircraft.
                if !handBackPrefetched {
                    handBackPrefetched = true
                    if Self.prefetchEnabled, let box = Self.box(route, margin: 1000, aircraft: (s.east, s.north)) {
                        let city = self.city
                        DispatchQueue.global(qos: .utility).async {
                            city.prefetchObstacles(minEast: box.minE, maxEast: box.maxE, minNorth: box.minN, maxNorth: box.maxN)
                        }
                    }
                }
                let result = Autopilot.handBackControl(for: s, route: route, obstacles: city, state: &handBack, tuning: tuning, roofs: roofs)
                #if DEBUG
                if var timing = handBackTiming {
                    let ms = (CACurrentMediaTime() - stepStart) * 1000
                    timing.steps += 1
                    timing.worst = max(timing.worst, ms)
                    timing.total += ms
                    if result == nil {
                        watchLog(String(format: "hand-back ended at %.2f s, %d steps, worst step %.2f ms, total %.1f ms",
                                        watchTime(), timing.steps, timing.worst, timing.total))
                        handBackTiming = nil
                    } else {
                        handBackTiming = timing
                    }
                }
                #endif
                if let r = result {
                    autopilotHint = r.index
                    return r.control
                }
            }
            // The hand-back onto a street loop has ended: fly high for the next minute and settle onto the route.
            if entryPending { entryPending = false; entryClock = 0 }
            if let clock = entryClock {
                entryClock = clock + stepDt
                if clock > 60 { entryClock = nil }
            }
            let boost = entryClock.map { Autopilot.entryBoost(secondsSinceHandBack: $0) } ?? 0
            let auto = Autopilot.control(for: s, route: route, hint: autopilotHint, tuning: tuning,
                                         heightOffset: heightOffset + boost, obstacles: city, roofs: roofCache(for: route))
            autopilotHint = auto.index
            // A plan is flown once: at its last point cruise picks up the nearest route, through a hand-back.
            // A loop is flown round and round; a lead-in gives way to it.
            planStep(route: route, index: auto.index, state: s)
            // Endless: the next loop was built from this one, so it starts where the aircraft is at the swap point. When
            // the index reaches the swap point and a loop is ready, the aircraft is already on it: it takes over with no
            // hand-back. With nothing ready, this loop is flown on; the trigger re-arms and tries at the next pass.
            if endlessRoute != nil, swapTrigger.update(index: auto.index) {
                if let pending = endlessPending {
                    endlessRoute = pending.route
                    endlessPlan = pending.plan
                    endlessLabel = pending.label
                    endlessCount += 1
                    endlessPending = nil
                    if pending.chained {
                        autopilotHint = 0
                        handBack = nil
                    } else {
                        // An unchained loop (the Country fallback) starts elsewhere: entered as the first loop is, by a hand-back.
                        autopilotHint = nil
                        handBack = pilot.mode == .auto ? HandBack(heading: s.heading) : nil
                        entryPending = handBack != nil
                        entryClock = nil
                    }
                    swapTrigger.reset(swapIndex: EndlessFlight.swapIndex(route: pending.route, plan: pending.plan),
                                      count: pending.route.count)
                } else {
                    swapTrigger.reset(swapIndex: swapTrigger.swapIndex, count: route.count)
                }
                buildNextLoop()
            }
            var hand = manual
            if pilot.mode == .manual, let assist = manualAltitudeAssist(s, manual: manual) { hand.pitch = assist }
            return pilot.blended(manual: hand, auto: auto.control)
        }
        let state = simulation.interpolated()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #if DEBUG
        var camera = chase.update(state, dt: dt, reduceMotion: reduceMotion)
        // Capture build (B1): GULLFIRE_LOOK=up looks straight up from the camera; back looks the other way, level, for a retreat.
        if let look = Self.captureLook {
            let f = camera.target - camera.eye
            let flat = simd_length(SIMD2(f.x, f.z)) > 1e-3 ? simd_normalize(SIMD3<Float>(f.x, 0, f.z)) : SIMD3<Float>(0, 0, -1)
            camera.target = camera.eye + (look == "up" ? SIMD3<Float>(0, 1000, 0) + 20 * flat : -1000 * flat)
        }
        #else
        let camera = chase.update(state, dt: dt, reduceMotion: reduceMotion)
        #endif
        renderer.aircraft = showsAircraft ? AircraftPose(state) : nil
        if renderer.mapMode.isOn {
            // A plan is drawn by its own rings and legs from the aircraft; the route behind it is not.
            renderer.mapRoute = planned == nil ? flownRoute : nil
            renderer.mapAircraft = AircraftPose(state)
        }
        renderer.mapPlan = planDraw()
        renderer.mapLabels = activeLabels
        renderer.mapOwnLandmarks = model.ownLandmarks
        renderer.showsGlobe = model.showGlobe

        // The HUD for this frame (1.4 step 3): its text and rects go to the renderer, and where the overlays sit to the
        // model, which places the SwiftUI key list and route list by it. Pixels; the points come from the backing scale.
        let ppp = Double(renderer.width) / max(1, Double(view.bounds.width))
        if model.pixelsPerPoint != ppp { model.pixelsPerPoint = ppp }
        // The SwiftUI views' real sizes (points, measured in OverlaySizer when their content changes), in pixels.
        var keySize: CGSize?
        if model.showKeys {
            keySize = overlaySizer.keyList(model).scaled(by: ppp)
        }
        var routeSize: CGSize?
        // The list fades on the wall clock (RouteListView reads CACurrentMediaTime), so the layout asks the same clock.
        if let list = model.routeList, list.opacity(at: CACurrentMediaTime(), reduceMotion: reduceMotion) > 0 {
            routeSize = overlaySizer.routeList(list, line: model.palette.line, pixelsPerPoint: ppp).scaled(by: ppp)
        }
        let hudFrame = HUDFrameBuilder.make(state: model.hudState, level: model.hudLevel,
                                            drawable: CGSize(width: renderer.width, height: renderer.height),
                                            pixelsPerPoint: ppp, ink: model.palette.line, keySize: keySize,
                                            routeSize: routeSize, mapOn: renderer.mapMode.isOn, mapSize: renderer.mapSize)
        renderer.hudRects = hudFrame.rects
        renderer.hudRuns = hudFrame.runs
        // The L panel (L1): drawn with the HUD, top right; the 3D labels keep clear of it as of the other overlays.
        let labelLayout = hudFrame.layout
        if let panel = model.labelPanel {
            let drawable = CGSize(width: renderer.width, height: renderer.height)
            let frame = LabelPanelLayout.frame(drawable: drawable, scale: Double(renderer.height) / 1440, pixelsPerPoint: ppp,
                                               mapOn: renderer.mapMode.isOn, mapSize: renderer.mapSize)
            let parts = LabelPanelLayout.make(frame: frame, pixelsPerPoint: ppp, switches: model.labelSwitches,
                                              panel: panel, ink: model.palette.line)
            renderer.hudRects += parts.rects
            renderer.hudRuns += parts.runs
            labelObstacleExtra = frame
        } else {
            labelObstacleExtra = nil
        }
        // The map's names keep clear of the panel too (it is drawn before them).
        renderer.mapCovered = labelObstacleExtra
        if model.overlayLayout != hudFrame.layout { model.overlayLayout = hudFrame.layout }
        updateLabels(camera: camera, layout: labelLayout, ink: model.palette.line, now: now)

        var gpu = 0.0
        do {
            gpu = try renderer.render(camera: camera, palette: model.palette, drawable: drawable)
        } catch {
            model.problem = "\(error)"
            model.timing.recordGPUError("\(error)")
            return
        }

        if let last = lastFrameTime {
            windowWorst = max(windowWorst, (now - last) * 1000)
            model.session.worstFrameMs = max(model.session.worstFrameMs, (now - last) * 1000)
        }
        model.timing.recordGPU(ms: gpu * 1000)
        #if DEBUG
        debugGPULog(ms: gpu * 1000)
        #endif
        model.timing.recordTiles(drawn: renderer.lastTilesDrawn, total: renderer.lastTilesTotal,
                                 segments: renderer.lastSegmentsDrawn)
        if !firstFrameMarked {
            firstFrameMarked = true
            firstFrameAt = now
            model.timing.mark("first frame presented")
            model.timing.checkpoint("mark 6 first frame presented")
        }
        showLaunchHintIfReady(now: now)
        lastFrameTime = now
        windowFrames += 1
        model.session.frames += 1
        model.session.gpuTotal += gpu
        recentGPU.append(gpu)
        if recentGPU.count > 60 { recentGPU.removeFirst() }

        // HUD text at 10 Hz, as the HUD design asks. Performance numbers at the same rate.
        if now - lastPublish >= 0.1 {
            let window = now - windowStart
            var perf = model.perf
            perf.fps = window > 0 ? Double(windowFrames) / window : 0
            perf.frameWorstMs = windowWorst
            perf.gpuMs = recentGPU.reduce(0, +) / Double(max(1, recentGPU.count)) * 1000
            if now - lastFootprint >= 1 {
                let mb = Footprint.megabytes()
                perf.footprintMB = mb
                model.session.peakFootprintMB = max(model.session.peakFootprintMB, mb)
                lastFootprint = now
            }
            perf.resolution = "\(renderer.width)x\(renderer.height)"
            model.perf = perf

            if let index = model.whereIndex, now - lastWhere >= 0.25 {
                lastWhere = now
                let line = index.line(at: SIMD2(state.east, state.north))
                if line != model.whereLine {
                    model.whereLine = line
                    #if DEBUG
                    print(String(format: "gullfire-where: at e %.0f n %.0f, %@ (%@)", state.east, state.north,
                                 line ?? "no line", index.diagnose(at: SIMD2(state.east, state.north))))
                    #endif
                }
            }
            let geo = frame.coordinates(east: state.east, north: state.north)
            model.hud = HUDReadout(mode: modeLine(),
                                   altitudeFt: HUDText.displayAltitude(altitude: state.altitude, datumOffsetM: city.manifest.datumOffsetM) * 3.280_84,
                                   speedKt: state.speed / FlightTuning.knotsToMetresPerSecond,
                                   headingDeg: wrapTau(state.heading) * 180 / Double.pi,
                                   latitude: geo.lat, longitude: geo.lon,
                                   proximityWarning: simulation.proximityWarning,
                                   boundaryWarning: simulation.boundaryWarning,
                                   cruising: pilot.mode == .auto && pilot.blend >= 1,
                                   heightOffsetM: heightOffset,
                                   heightTargetFt: pilot.mode == .manual ? manualAltTarget.map { $0 * 3.28084 } : nil,
                                   endless: endlessLine())
            if now - lastSpeech >= 0.25 {
                // VoiceOver: the top-left lines and the strip, as one label, at most 4 times a second.
                lastSpeech = now
                let level = model.hudLevel
                var speech = HUDText.topLines(model.hudState, level: level).map(\.text)
                if level != .off { speech += HUDText.stripFields(model.hudState) + [HUDText.positionField(model.hudState)] }
                if let panel = model.labelPanel { speech.append(LabelPanelLayout.speech(switches: model.labelSwitches, panel: panel)) }
                model.hudSpeech = speech.joined(separator: ", ")
            }
            windowStart = now
            windowFrames = 0
            windowWorst = 0
            lastPublish = now
        }
        lastHUD = now
    }
}

/// Hosts the flight view. The view pauses while its window is hidden or minimised.
struct MetalView: NSViewRepresentable {
    let model: AppModel

    @MainActor
    final class Coordinator {
        var flight: FlightRenderer?
        var input: FlightInput?
        var observedWindow: NSWindow?
        var occlusion: NSObjectProtocol?
        var fullScreen: NSObjectProtocol?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> FlightMTKView {
        let view = FlightMTKView()
        view.device = MTLCreateSystemDefaultDevice()
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 60
        view.framebufferOnly = true
        // The drawable size follows the render scale, so it is set by hand (see drawFrame).
        view.autoResizeDrawable = false
        // Three drawables, as before: 60 fps needs them.
        (view.layer as? CAMetalLayer)?.maximumDrawableCount = 3
        view.setAccessibilityElement(true)
        view.setAccessibilityLabel("Flight view")
        let input = FlightInput()
        input.model = model
        context.coordinator.input = input
        view.input = input
        view.model = model
        view.onWindowChange = { [coordinator = context.coordinator, weak view] in
            if let view { self.attach(view, coordinator: coordinator) }
        }
        view.onPicker = { [weak model] key in
            MainActor.assumeIsolated {
                guard let flight = model?.flight else { return }
                switch key {
                case .open: flight.openRoutePicker()
                case .type(let text): flight.pickerType(text)
                case .deleteBackward: flight.pickerDeleteBackward()
                case .up: flight.pickerMoveSelection(by: -1)
                case .down: flight.pickerMoveSelection(by: 1)
                case .choose: flight.pickerChoose()
                case .close: flight.pickerEscape()
                case .askDelete: flight.pickerAskDelete()
                }
            }
        }
        view.onSavePlan = { [weak model] key in
            MainActor.assumeIsolated {
                guard let flight = model?.flight else { return }
                switch key {
                case .type(let text): flight.savePlanType(text)
                case .deleteBackward: flight.savePlanDeleteBackward()
                case .confirm: flight.savePlanConfirm()
                case .escape: flight.savePlanEscape()
                }
            }
        }
        view.onAction = { [weak model, weak view] key in
            MainActor.assumeIsolated {
                guard let model else { return }
                switch key {
                case "b": model.cyclePalette()
                case "p": model.showPerformance.toggle()
                case "h": model.cycleHUD()
                case "k": model.showKeys.toggle()
                case "g": model.flight?.toggleGlider()
                case "f":
                    model.timing.checkpoint("key F: toggle full screen")
                    NSApplication.shared.keyWindow?.toggleFullScreen(nil)
                case "r": model.flight?.levelOff()
                case "c": model.flight?.cycleRoute()
                case "u": model.flight?.toggleEndless()
                case "t": model.flight?.stepHeight(10)
                case "v": model.flight?.stepHeight(-10)
                case "space": model.flight?.toggleCruise()
                case "z": model.flight?.togglePause()
                case "escape": model.flight?.escapeKey()
                case "tab": model.flight?.stepMap()
                case "shift-tab": model.flight?.toggleMapSize()
                case "l": model.flight?.toggleLabelPanel()
                case "n": model.nextTrack()
                case "m": model.toggleMusic()
                case ",": model.togglePause()
                case "o": model.flight?.toggleLoop()
                case "backspace": model.flight?.removePlanPoint()
                case "cmd-backspace": model.flight?.clearPlan()
                case "j":
                    if view?.input?.mouseOn == false { model.flight?.handFly() }
                    view?.toggleMouse()
                default: break
                }
            }
        }
        // The controller's buttons go the same way as their keys (G1); it flies only while the keys would.
        // With the L panel open, the buttons do what its keys do there: D-pad left moves down (Tab), D-pad up and down move (the
        // arrows; Advanced only, as T and V), Cross flips the selected switch (Space). D-pad right still closes it (L).
        input.onPadAction = { [weak view, weak model] name in
            if let flight = model?.flight, model?.labelPanel != nil {
                switch name {
                case "tab", "v": flight.labelPanelMove(by: 1); return
                case "t": flight.labelPanelMove(by: -1); return
                case "space": flight.labelPanelFlip(); return
                default: break
                }
            }
            view?.onAction?(name)
        }
        input.padAllowed = { [weak view, weak model] in
            guard let view, let model else { return false }
            return view.window?.isKeyWindow == true && model.startScreen == nil && model.routePicker == nil && model.savePlan == nil
        }
        input.startController()
        view.onCornerClick = { [weak model] unit, kind in
            MainActor.assumeIsolated { model?.flight?.cornerClick(unit: unit, kind: kind) ?? false }
        }
        // The start screen's request is for this flight only, made or not.
        let start = model.pendingStart
        model.pendingStart = nil
        if let city = model.city, view.device != nil {
            do {
                let flight = try FlightRenderer(model: model, city: city, view: view, input: input,
                                                width: 1280, height: 720, start: start)
                context.coordinator.flight = flight
                model.flight = flight
                model.flightPaused = false   // a new flight starts unpaused
                flight.mouseView = view
                view.delegate = flight
                if let start { flight.begin(start) }
                #if DEBUG
                // Test hooks for the route list screenshots, Debug builds only: GULLFIRE_HUD_AT_LAUNCH=1 starts with the
                // HUD on, and GULLFIRE_CYCLE_AT=<seconds> presses C once after that many seconds (as the key would).
                if ProcessInfo.processInfo.environment["GULLFIRE_HUD_AT_LAUNCH"] == "1" { model.showHUD = true }
                if let seconds = ProcessInfo.processInfo.environment["GULLFIRE_CYCLE_AT"].flatMap(Double.init) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { flight.cycleRoute() }
                }
                // Memory-run hook, capture builds only (Debug, or Release built with the DEBUG condition; never the shipped app):
                // GULLFIRE_AUTOSTART_ENDLESS=<seconds> presses U once after that many seconds, so a run needs no synthetic input.
                // The street graph loads in the background first, so it asks again every 2 s, up to 30 times, until endless is on.
                if let seconds = ProcessInfo.processInfo.environment["GULLFIRE_AUTOSTART_ENDLESS"].flatMap(Double.init) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { flight.autostartEndless() }
                }
                // GULLFIRE_OFFSCREEN=1: draw offscreen on a timer (see `FlightRenderer.offscreenRun`).
                flight.startOffscreenRun(view: view)
                #endif
            } catch {
                model.problem = "Could not start the renderer: \(error)"
            }
        }
        return view
    }

    func updateNSView(_ view: FlightMTKView, context: Context) {
        attach(view, coordinator: context.coordinator)
    }

    /// The flight view is being torn down: the mouse must not stay taken.
    static func dismantleNSView(_ view: FlightMTKView, coordinator: Coordinator) {
        view.releaseMouse()
        // A Fly from the start screen makes the flight's view anew (S1b): the old view's window observers go with it.
        if let o = coordinator.occlusion { NotificationCenter.default.removeObserver(o) }
        if let o = coordinator.fullScreen { NotificationCenter.default.removeObserver(o) }
        coordinator.occlusion = nil
        coordinator.fullScreen = nil
    }

    /// Installs the occlusion pause once the view has a window. Called from the view's
    /// `viewDidMoveToWindow` (updateNSView alone can run before the view has a window and then
    /// never again, so the pause was never installed) and from updateNSView.
    private func attach(_ view: FlightMTKView, coordinator: Coordinator) {
        guard let window = view.window, coordinator.observedWindow !== window else { return }
        coordinator.observedWindow = window
        coordinator.flight?.window = window
        window.makeFirstResponder(view)
        coordinator.occlusion = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak view, weak window] _ in
            MainActor.assumeIsolated {
                guard let view, let window else { return }
                let paused = !window.occlusionState.contains(.visible)
                if view.isPaused != paused {
                    view.isPaused = paused
                    model.timing.viewPausedChanged(paused: paused)
                    model.windowVisibilityChanged(visible: !paused)
                    model.timing.checkpoint("isPaused becomes \(paused)")
                }
            }
        }
        // The launch hint waits for full screen to settle (D6). A window already in full screen (restored) is settled now.
        coordinator.fullScreen = NotificationCenter.default.addObserver(
            forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main
        ) { [weak coordinator] _ in
            MainActor.assumeIsolated { coordinator?.flight?.windowFinishedFullScreen() }
        }
        if window.styleMask.contains(.fullScreen) { coordinator.flight?.windowFinishedFullScreen() }
        view.isPaused = !window.occlusionState.contains(.visible)
        scheduleTestHide(view: view)
        // Test only: a window restored in full screen, in a Space that is not showing, stays
        // hidden (and so paused) when launched from a script. Launching from Finder activates.
        if ProcessInfo.processInfo.environment["GULLFIRE_ACTIVATE"] == "1" {
            NSApp.activate(ignoringOtherApps: true)
        }
        model.timing.checkpoint("window attached, isPaused \(view.isPaused), occlusion \(window.occlusionState.rawValue), key \(window.isKeyWindow), app active \(NSApp.isActive)")
    }

    /// Test only. `GULLFIRE_TEST_HIDE="<hideSec>,<showSec>"` hides the app at the first time and
    /// shows it again at the second, to check the pause when hidden and the resume (like
    /// `GULLFIRE_ROUTE`, it changes nothing when unset). `GULLFIRE_TEST_HIDE_MODE=miniaturize`
    /// uses the window's miniaturize instead of hiding the app.
    private func scheduleTestHide(view: FlightMTKView) {
        let env = ProcessInfo.processInfo.environment
        guard let spec = env["GULLFIRE_TEST_HIDE"] else { return }
        let parts = spec.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 2, !Self.testHideScheduled else { return }
        Self.testHideScheduled = true
        let mini = env["GULLFIRE_TEST_HIDE_MODE"] == "miniaturize"
        let timing = model.timing
        Task { @MainActor [weak view] in
            try? await Task.sleep(for: .seconds(parts[0]))
            timing.checkpoint("test hide called, isPaused \(view?.isPaused ?? false)")
            if mini { view?.window?.miniaturize(nil) } else { NSApp.hide(nil) }
            try? await Task.sleep(for: .seconds(0.5))
            timing.checkpoint("test hide 0.5 s later, isPaused \(view?.isPaused ?? false), occlusion \(view?.window?.occlusionState.rawValue ?? 0)")
            try? await Task.sleep(for: .seconds(max(0, parts[1] - parts[0] - 0.5)))
            timing.checkpoint("test show called, isPaused \(view?.isPaused ?? false)")
            if mini { view?.window?.deminiaturize(nil) } else { NSApp.unhide(nil) }
            NSApp.activate(ignoringOtherApps: true)
            view?.window?.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(0.5))
            timing.checkpoint("test show 0.5 s later, isPaused \(view?.isPaused ?? false), occlusion \(view?.window?.occlusionState.rawValue ?? 0)")
        }
    }
    private static var testHideScheduled = false
}
