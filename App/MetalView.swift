import AppKit
import GullfireKit
import Metal
import MetalKit
import QuartzCore
import SwiftUI

/// The package's street graph and its index, as the background load leaves them. `.none`: the package has no streets.json.
enum StreetLoad: Sendable {
    case notLoaded
    case loading
    case ready(StreetGraph, StreetIndex)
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
    /// The file name of each route in `routes` (scenic, river, street-1, ...), for GULLFIRE_ROUTE.
    private var routeKeys: [String] = []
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
    private var endlessPending: (route: Route, plan: RoutePlan, label: String)?
    private var endlessLabel = ""
    private var swapTrigger = SwapTrigger(swapIndex: 0, count: 1)
    private var buildingNext = false
    private var endlessGeneration = 0
    /// How many loops have been flown this run, for the HUD (the route's own name carries the seed offset, which jumps).
    private var endlessCount = 0
    /// After a forced hand-back onto a street loop ends, the aircraft flies high for a minute and settles onto the route.
    private var entryPending = false
    private var entryClock: Double?
    /// Pick mode (I): the street under the pointer is flown on a click. `lastCamera` is the last frame's camera, which the
    /// pick ray uses. `streetState` is the package's street graph and its index, loaded on a background task when the map
    /// opens (startStreetLoad). `pickTarget` is the picked street and its label,
    /// for the JOINING / ON line; it is cleared at the first swap to a new loop. `pickBuilding` is true while the first loop
    /// of a pick is built off the main thread.
    private var lastCamera = Camera(eye: SIMD3(0, 100, 0), target: SIMD3(0, 0, -1))
    private var streetState: StreetLoad = .notLoaded
    private var pickTarget: (stretch: StreetStretch, label: String)?
    private var pickBuilding = false
    /// Pick-mode street overlays (updatePickOverlays). `pickAvailable` is the nearby streets' segments at 4 m, rebuilt when
    /// pick mode starts or the aircraft has moved 500 m from `pickAvailableCentre`. `pickHoverIndex` and `pickHoverSegments`
    /// are the street under the pointer at 5 m (nil and empty when none). `pickedLabel` and `pickedSegments`
    /// is the street flown by the last pick (its label and its segments at 6 m); they stay until I or Esc leaves pick mode.
    private var pickAvailable: [Float] = []
    private var pickAvailableCentre: SIMD2<Double>?
    private var pickHoverIndex: Int?
    private var pickHoverSegments: [Float] = []
    private var pickedLabel: String?
    private var pickedSegments: [Float] = []
    /// The Metal view, which takes the mouse off for pick mode the way J does (see togglePick).
    weak var mouseView: FlightMTKView?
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

    init(model: AppModel, city: CityPackage, view: MTKView, input: FlightInput, width: Int, height: Int) throws {
        self.model = model
        self.city = city
        self.input = input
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
        // Capture build: GULLFIRE_LABELS=0|1|2|3 sets the label level at launch (off, landmarks, landmarks and streets, all).
        if let text = ProcessInfo.processInfo.environment["GULLFIRE_LABELS"], let n = Int(text),
           let level = LabelLevel(rawValue: n) {
            model.labelLevel = level
        }
        #endif
        // A draw distance for a large or dense package (DrawDistancePolicy: over 200 km² or over 1.5 M line segments).
        // GULLFIRE_DRAW_DISTANCE=metres overrides it (0 turns it off).
        let extent = city.manifest.extentM
        let areaKm2 = (extent.maxEast - extent.minEast) * (extent.maxNorth - extent.minNorth) / 1e6
        renderer.drawDistance = DrawDistancePolicy.distance(
            areaKm2: areaKm2, segments: city.manifest.segmentCount,
            override: ProcessInfo.processInfo.environment["GULLFIRE_DRAW_DISTANCE"].flatMap(Float.init))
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
        // Scenic and River, then any street routes the route maker wrote (street-1.json, street-2.json, ...), in the
        // order C cycles them.
        let streetNames = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasPrefix("street-") && $0.hasSuffix(".json") && !$0.hasSuffix(".report.json") }
            .map { String($0.dropLast(5)) }
            .sorted { (Int($0.dropFirst(7)) ?? 0) < (Int($1.dropFirst(7)) ?? 0) }
        // The routes in the order C cycles them: Scenic, River, then the street routes by number.
        let keys = ["scenic", "river"] + streetNames
        let loaded = keys.compactMap { key in (try? Route.load(dir.appendingPathComponent("\(key).json"))).map { (key, $0.preparedIfStreet(obstacles: city)) } }
        routes = loaded.map { $0.1 }
        routeKeys = loaded.map { $0.0 }
        var flightTuning = FlightTuning()
        if let f = ProcessInfo.processInfo.environment["GULLFIRE_FLOOR"].flatMap(Double.init), f >= 5 {
            flightTuning.floor = f
            flightTuning.clearance = f
        }
        tuning = flightTuning
        // Start in cruise on Scenic, at the route's first sample.
        pilot = Pilot(mode: routes.isEmpty ? .manual : .auto)
        // Test hook for the M6 runs: GULLFIRE_ROUTE=river starts on River instead of Scenic.
        // GULLFIRE_ROUTE names the route to start on: scenic, river, or street-1, street-2, ... (a test hook; C cycles as before).
        if let name = ProcessInfo.processInfo.environment["GULLFIRE_ROUTE"], let i = routeKeys.firstIndex(of: name) { routeIndex = i }
        let startRoute = routes.indices.contains(routeIndex) ? routes[routeIndex] : nil
        let first = startRoute?.samples.first
        let second = startRoute.flatMap { $0.samples.count > 1 ? $0.samples[1] : nil }
        let start: FlightState
        if let a = first, let b = second {
            start = FlightState(east: a.east, north: a.north, altitude: a.altitude,
                                heading: atan2(b.east - a.east, b.north - a.north), speed: a.speed)
        } else {
            // No routes: start over the package origin, whichever city this is.
            start = FlightState(east: 0, north: 0, altitude: 350, heading: 0,
                                speed: 85 * FlightTuning.knotsToMetresPerSecond)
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
        guard gliderAvailable else { return }
        showsAircraft.toggle()
        chase = showsAircraft ? .close : ChaseCamera()
    }

    func levelOff() {
        simulation.levelOff()
    }

    /// J turning the mouse on: hand flying, so leave cruise (the autopilot ignores the mouse).
    /// Endless flight is left first: the mouse and endless flight never run together (`ModeExclusion`).
    func handFly() {
        if ModeExclusion.leavesEndless(mouseTurningOn: true, endlessOn: endless != nil) { endlessOff() }
        if pilot.mode == .auto { toggleCruise() }
    }

    /// Space: toggle cruise and manual. Manual to cruise blends over 3 s.
    func toggleCruise() {
        guard !routes.isEmpty else { return }
        manualAltTarget = nil
        pilot.toggle()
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
        pickTarget = nil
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
        Task { [weak self] in
            let made = await Task.detached(priority: .userInitiated) { () -> (flight: EndlessFlight, route: Route?, plan: RoutePlan?, label: String) in
                var next = flight
                let loop: (route: Route, plan: RoutePlan)?
                if let plan {
                    loop = next.nextLoop(after: plan)
                } else {
                    loop = next.nextLoop()
                }
                guard let loop else { return (next, nil, nil, "") }
                return (next, loop.route, loop.plan, EndlessFlight.label(for: loop.plan))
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
    private func loopBuilt(_ made: (flight: EndlessFlight, route: Route?, plan: RoutePlan?, label: String), generation: Int) {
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
            endlessPending = (route: route, plan: plan, label: made.label)
            _ = nearRoofCache(for: route)
        }
    }

    /// The route the aircraft flies: the endless loop while endless is on and its first loop is ready, else the route C chose.
    private var flownRoute: Route? {
        endlessRoute ?? (routes.isEmpty ? nil : routes[routeIndex])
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
    }

    /// L: the labels step off, landmarks, landmarks and streets, all. The notice says the level. A map without a
    /// `labels.json` has no street or area names: the notice says so, once for that map.
    func stepLabels() {
        model.labelLevel = model.labelLevel.next
        let level = model.labelLevel
        if level.showsStreets, let set = model.labelSet, !set.hasLabelFile, !model.labelNoStreetsSaid {
            model.labelNoStreetsSaid = true
            showNotice("LABELS: NO STREET NAMES IN THIS MAP")
        } else {
            showNotice(level.notice)
        }
    }

    /// The labels for this frame (1.4 step 4): placed every frame while labels are on (about 0.1 ms on Chicago), with the
    /// overlays of the HUD layout as obstacles and the obstacle heights of the package for the visibility test, then drawn
    /// by the renderer. Measured on the main thread and logged in DEBUG builds.
    private func updateLabels(camera: Camera, layout: OverlayLayout, ink: SIMD3<Float>, now: Double) {
        let level = model.labelLevel
        guard level != .off, let set = model.labelSet else {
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
        labelPlacer.place(set: set, level: level, camera: camera, drawableWidth: Double(renderer.width),
                          drawableHeight: Double(renderer.height), obstacles: layout.all, elapsed: elapsed,
                          heightAt: { Float(package.obstacleHeight(east: $0, north: $1)) },
                          metrics: { TextFont.metrics(pixelSize: $0) }, out: &labelPlaced)
        LabelFrame.make(labelPlaced, ink: ink, rects: &renderer.labelRects, runs: &renderer.labelRuns)
        #if DEBUG
        let ms = (CACurrentMediaTime() - started) * 1000
        labelPlaceMsMax = max(labelPlaceMsMax, ms)
        labelPlaceCount += 1
        if labelPlaceCount % 120 == 0 {
            print(String(format: "gullfire-labels: placed %d labels, placement %.3f ms max over %d runs (level %d)",
                         labelPlaced.count, labelPlaceMsMax, labelPlaceCount, level.rawValue))
            let a = labelPlacer.stages[LabelKind.area.rawValue]
            print("gullfire-labels: areas offered \(a.offered) in range \(a.inRange) on screen \(a.onScreen) visible \(a.visible) placed \(a.placed); eye \(camera.eye)")
            labelPlaceMsMax = 0
        }
        #endif
    }

    /// The endless line for the HUD and the notice view. Empty when endless is off. While a picked street is being joined it
    /// says JOINING until the aircraft (`aircraft`: east, north, metres) is within 30 m of that street, then ON.
    private func endlessLine(aircraft: SIMD2<Double>) -> String {
        guard endless != nil else { return "" }
        guard let route = endlessRoute else { return "ENDLESS: BUILDING A LOOP" }
        let number = String(max(1, endlessCount))
        // When the swap to the next loop is due: the route distance from the aircraft to the swap point, at its speed.
        let count = max(1, route.count)
        let here = autopilotHint ?? 0
        let metres = Double((((swapTrigger.swapIndex - here) % count) + count) % count) * route.spacing
        let seconds = Int((metres / max(simulation.current.speed, 1)).rounded())
        let next = endlessPending == nil ? "BUILDING THE NEXT LOOP" : String(format: "NEXT LOOP IN %d:%02d", seconds / 60, seconds % 60)
        if let target = pickTarget {
            let near = StreetPicker.distance(from: aircraft, to: target.stretch) <= 30
            return "ENDLESS LOOP \(number) / \(near ? "ON" : "JOINING") \(target.label) / \(next)"
        }
        return "ENDLESS LOOP \(number) / \(endlessLabel) / \(next)"
    }

    // MARK: Pick a street (I)

    /// The line shown while pick mode is armed, and again after a build that did not take.
    private static let pickArmedLine = "PICK A STREET: CLICK ONE / I OR ESC TO CANCEL"

    /// The line when the pointer is over no street: the flown street's line once a pick has flown, else the no-street line.
    private var pickIdleLine: String {
        if let label = pickedLabel { return "PICK: FLYING \(label) / CLICK ANOTHER / I OR ESC TO LEAVE" }
        return "PICK: NO STREET HERE / CLICK ONE / I OR ESC TO CANCEL"
    }

    /// The street graph, once the background load has finished. Nil while it loads and when the package has none; never waits.
    private func loadStreetGraph() -> StreetGraph? {
        if case .ready(let graph, _) = streetState { return graph }
        return nil
    }

    /// The street index, once the background load has finished. Nil while it loads and when the package has none.
    private var streetIndex: StreetIndex? {
        if case .ready(_, let index) = streetState { return index }
        return nil
    }

    /// Starts loading the package's street graph and building its index on a utility task, once. The result is handed back
    /// to the main actor, so no frame waits on it.
    private func startStreetLoad() {
        guard case .notLoaded = streetState else { return }
        streetState = .loading
        let directory = city.directory
        Task { [weak self] in
            let made = await Task.detached(priority: .utility) { () -> StreetLoad in
                guard let graph = try? StreetGraph.load(from: directory) else { return .none }
                return .ready(graph, StreetIndex(graph: graph))
            }.value
            self?.streetState = made
        }
    }

    /// The notice for a street key (U or I) while the graph is not ready: nil when it is ready, the loading line while it loads,
    /// else `missing` (the package has no street graph).
    private func streetNotice(missing: String) -> String? {
        switch streetState {
        case .ready: return nil
        case .notLoaded, .loading: return "STREETS: LOADING, TRY AGAIN IN A MOMENT"
        case .none: return missing
        }
    }

    /// I: pick mode on or off. On, the pointer is free and a click flies the street under it. Mouse flight is given up first,
    /// since the two never run together. While the streets load, or without a street graph, it says so and does nothing else.
    func togglePick() {
        if model.pickMode { cancelPick(); return }
        if let text = streetNotice(missing: "PICK: NO STREET GRAPH IN THIS PACKAGE") {
            showNotice(text)
            return
        }
        if input.mouseOn { mouseView?.releaseMouse() }
        model.pickMode = true
        model.pickLine = Self.pickArmedLine
        pickAvailableCentre = nil
        window?.acceptsMouseMovedEvents = true
    }

    /// Leaves pick mode, if it is on. Called by I, Esc, J, losing focus, and by a pick that has flown.
    func cancelPick() {
        guard model.pickMode else { return }
        model.pickMode = false
        model.pickLine = ""
        pickAvailable = []
        pickAvailableCentre = nil
        pickHoverIndex = nil
        pickHoverSegments = []
        pickedLabel = nil
        pickedSegments = []
        if !input.mouseOn { window?.acceptsMouseMovedEvents = false }
    }

    /// The pointer moved in pick mode: the pick line names the street under it, and that street is highlighted.
    func pickHover(ndc: SIMD2<Double>, aspect: Double) {
        guard model.pickMode, !pickBuilding, let graph = loadStreetGraph() else { return }
        guard let pick = StreetPicker.pick(camera: lastCamera, ndc: ndc, aspect: aspect,
                                           aircraftHeading: simulation.current.heading, graph: graph, obstacles: city,
                                           index: streetIndex) else {
            pickHoverIndex = nil
            pickHoverSegments = []
            model.pickLine = pickedLabel == nil ? "PICK: NO STREET HERE / CLICK ONE / I OR ESC TO CANCEL" : pickIdleLine
            return
        }
        let stretch = graph.stretches[pick.stretchIndex]
        if pick.stretchIndex != pickHoverIndex {
            pickHoverIndex = pick.stretchIndex
            pickHoverSegments = StreetOverlay.segments(for: stretch, height: 5)
        }
        let kind = stretch.streetClass.isEmpty ? "" : " (\(stretch.streetClass.uppercased()))"
        model.pickLine = "PICK: \(StreetPicker.label(for: stretch))\(kind) / CLICK TO FLY IT"
    }

    /// The pick overlays for this frame, set on the renderer: the nearby streets (one layer, 2.5 px, dim), the street under the
    /// pointer (6 px), and the flown street (10 px). Empty when pick mode is off. The nearby list is rebuilt only when pick
    /// mode starts or the aircraft has moved more than 500 m since the last build.
    private func updatePickOverlays(aircraft: SIMD2<Double>) {
        guard model.pickMode, let graph = loadStreetGraph() else {
            renderer.overlays = []
            return
        }
        if pickAvailableCentre == nil || simd_distance(pickAvailableCentre ?? aircraft, aircraft) > 500 {
            pickAvailableCentre = aircraft
            let indices: [Int]
            if let index = streetIndex {
                indices = StreetOverlay.available(in: graph, near: aircraft, radius: 4000, maxSegments: 30_000, index: index)
            } else {
                indices = StreetOverlay.available(in: graph, near: aircraft, radius: 4000, maxSegments: 30_000)
            }
            var segments: [Float] = []
            for index in indices { segments += StreetOverlay.segments(for: graph.stretches[index], height: 4) }
            pickAvailable = segments
        }
        var layers = [LineOverlay(segments: pickAvailable, widthPx: 4, brightness: 0.35)]
        if !pickHoverSegments.isEmpty {
            layers.append(LineOverlay(segments: pickHoverSegments, widthPx: 7, brightness: 0.5))
        }
        if !pickedSegments.isEmpty {
            layers.append(LineOverlay(segments: pickedSegments, widthPx: 12, brightness: 0.5))
        }
        renderer.overlays = layers
    }

    /// A click in pick mode: the first loop from the street under the pointer is built off the main thread, then flown.
    /// Nothing under the pointer leaves pick mode on, with the line saying so.
    func pickClick(ndc: SIMD2<Double>, aspect: Double) {
        guard model.pickMode, !pickBuilding, let graph = loadStreetGraph() else { return }
        // The clicked street first, then the nearest others: a street that cannot start a loop falls through to the next.
        let picks = StreetPicker.candidates(camera: lastCamera, ndc: ndc, aspect: aspect,
                                            aircraftHeading: simulation.current.heading, graph: graph, obstacles: city,
                                            maxSnap: 1500, limit: 4, index: streetIndex)
        guard !picks.isEmpty else {
            model.pickLine = "PICK: NO STREET HERE / CLICK ONE / I OR ESC TO CANCEL"
            return
        }
        let streets = picks.map { graph.stretches[$0.stretchIndex] }
        // The flight to build from: the running endless flight, or a new one with a fresh seed.
        guard let base = endless ?? EndlessFlight(city: city, seed: Self.newEndlessSeed(), graph: loadStreetGraph()) else {
            showNotice("PICK: NO STREET GRAPH IN THIS PACKAGE")
            cancelPick()
            return
        }
        let firstLabel = StreetPicker.label(for: streets[0])
        let choices = picks.map { (id: graph.stretches[$0.stretchIndex].id, reversed: $0.reversed) }
        let generation = endlessGeneration
        pickBuilding = true
        model.pickLine = "PICK: BUILDING A LOOP FROM \(firstLabel) / I OR ESC TO CANCEL"
        Task { [weak self] in
            let made = await Task.detached(priority: .userInitiated) { () -> (flight: EndlessFlight, route: Route?, plan: RoutePlan?, usedIndex: Int?) in
                var next = base
                let loop = next.firstLoop(trying: choices)
                return (next, loop?.route, loop?.plan, loop?.usedIndex)
            }.value
            self?.pickBuilt(made, generation: generation, streets: streets, firstLabel: firstLabel)
        }
    }

    /// The first loop of a pick is ready. It is flown if pick mode is still on and no U, C or Esc has changed the endless
    /// state since the click. It starts endless mode as the first loop does, but it is armed to join the picked street.
    /// Pick mode stays on after a pick that flies, so another street can be picked (I or Esc leaves it).
    private func pickBuilt(_ made: (flight: EndlessFlight, route: Route?, plan: RoutePlan?, usedIndex: Int?), generation: Int,
                           streets: [StreetStretch], firstLabel: String) {
        pickBuilding = false
        guard model.pickMode else { return }
        guard generation == endlessGeneration else {
            // The endless state changed during the build: the pick is void, and pick mode stays for another click.
            model.pickLine = pickIdleLine
            return
        }
        guard let route = made.route, let plan = made.plan, let usedIndex = made.usedIndex, usedIndex < streets.count else {
            model.pickLine = pickIdleLine
            showNotice("PICK: NO SAFE ROUTE FROM THAT STREET")
            return
        }
        // The stretch actually flown: the clicked one, or the first of the others that could start a loop.
        let stretch = streets[usedIndex]
        let label = StreetPicker.label(for: stretch)
        pickedLabel = label
        pickedSegments = StreetOverlay.segments(for: stretch, height: 6)
        model.pickLine = "PICK: FLYING \(label) / CLICK ANOTHER / I OR ESC TO LEAVE"
        if usedIndex > 0 {
            showNotice("PICK: NO LOOP FROM \(firstLabel); FLYING \(label)")
        }
        // Endless starts from cruise, as U does, so the hand-back can climb out of a street first.
        if pilot.mode == .manual { toggleCruise() }
        endlessGeneration += 1
        buildingNext = false
        endless = made.flight
        #if DEBUG
        watchLog(String(format: "endless started at %.2f s", watchTime()))
        #endif
        endlessRoute = route
        endlessPlan = plan
        endlessPending = nil
        endlessLabel = EndlessFlight.label(for: plan)
        endlessCount += 1
        swapTrigger = SwapTrigger(swapIndex: EndlessFlight.swapIndex(route: route, plan: plan), count: route.count)
        // The hint at the last sample: the nearest-point search then covers the closing join into the picked street.
        autopilotHint = route.count - 1
        // A forced hand-back (see the first loop), aimed at the closing join into the picked street, not the nearest point.
        handBack = pilot.mode == .auto ? HandBack(heading: simulation.current.heading, startIndex: max(0, route.count - 260)) : nil
        entryPending = handBack != nil
        entryClock = nil
        pickTarget = (stretch: stretch, label: label)
        buildNextLoop()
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

    private func showNotice(_ text: String, seconds: Double = 4) {
        model.notice = text
        model.noticeUntil = CACurrentMediaTime() + seconds
        let target: Any = window.map { $0 as Any } ?? NSApp as Any
        NSAccessibility.post(element: target, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// C: switch between Scenic and River. The autopilot searches the whole route once. C also leaves endless flight.
    func cycleRoute() {
        guard routes.count > 1 else { return }
        if endless != nil { endlessOff() }
        routeIndex = (routeIndex + 1) % routes.count
        autopilotHint = nil
        heightOffset = 0
        prefetchNearRoofs()
        showRouteList()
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
        var list = model.routeList ?? RouteList(items: routes.map { RouteList.Item(name: $0.name, lengthKm: $0.length / 1000) })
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
        guard launchHintPending, !routes.isEmpty, let firstFrameAt else { return }
        guard RouteList.launchHintDue(fullScreenSettled: fullScreenSettled, goesFullScreen: Self.launchGoesFullScreen,
                                      secondsSinceFirstFrame: now - firstFrameAt) else { return }
        launchHintPending = false
        var list = model.routeList ?? RouteList(items: routes.map { RouteList.Item(name: $0.name, lengthKm: $0.length / 1000) })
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
            let name = endless != nil ? "ENDLESS" : (routes.isEmpty ? "" : routes[routeIndex].name.uppercased())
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
    // GULLFIRE_SCRIPT="u@10,pick@60,space@120,quit@200" calls the same functions the keys call, at those seconds after the
    // first frame (u, i, pick, space, c, t, v, m, mouseon, quit), and GULLFIRE_SCRIPT_LOG=<file> gets a status line every 2 s. "pick"
    // clicks the nearest street ahead by projecting it into the view and calling pickClick, so the real picker runs. It
    // synthesises no keyboard or mouse events.
    private var scriptItems: [(at: Double, cmd: String)]?
    private var scriptStart: Double?
    private var scriptNext = 0
    private var scriptLastLog = -10.0

    private func debugScriptTick(now: Double) {
        let env = ProcessInfo.processInfo.environment
        if scriptItems == nil {
            scriptItems = (env["GULLFIRE_SCRIPT"] ?? "").split(separator: ",").compactMap { part in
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
            case "p": model.showPerformance.toggle()   // what P does
            case "i": togglePick()
            case "pick": debugScriptPick()
            case "space": toggleCruise()
            case "c": cycleRoute()
            case "t": stepHeight(10)
            case "v": stepHeight(-10)
            case "mouseon":   // what J does, without the pointer: leave endless, hand fly, mouse flight on
                handFly(); input.mouseOn = true; model.mouseFlight = true
            case "handfly": handFly()   // what J does before it takes the pointer (the pointer itself is not touched)
            case "m": model.toggleMusic(reason: "script")   // what the M key does
            case "quit": NSApplication.shared.terminate(nil)
            default: debugScriptLog(t, "unknown command \(cmd)")
            }
        }
        if t - scriptLastLog >= 2 {
            scriptLastLog = t
            let s = simulation.current
            let h = model.hud
            debugScriptLog(t, String(format: "mode=[%@] endless=[%@] pick=[%@] notice=[%@] pilot=%@ e=%.0f n=%.0f alt=%.0f m heading=%.0f nudges=%d proximity=%@ height=%+.0f target=%@ mouse=%@",
                                     h.mode, h.endless, model.pickLine, model.notice ?? "", pilot.mode == .auto ? "auto" : "manual",
                                     s.east, s.north, s.altitude, s.heading * 180 / .pi, simulation.nudges,
                                     simulation.proximityWarning ? "yes" : "no", heightOffset,
                                     manualAltTarget.map { String(format: "%.0f", $0) } ?? "-",
                                     input.mouseOn ? "on" : "off"))
        }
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

    /// Clicks the nearest stretch within 1500 m: its middle point goes through the camera's view-projection to a view
    /// position, and pickClick runs the real picker on it. Turns pick mode on first when it is off.
    private func debugScriptPick() {
        if !model.pickMode { togglePick() }
        guard let graph = loadStreetGraph() else { return }
        let a = simulation.current
        var best: (d: Double, p: SIMD2<Double>)?
        for st in graph.stretches {
            let line = st.polyline
            guard line.count > 2 else { continue }
            let m = line[line.count / 2]
            let d = hypot(m.x - a.east, m.y - a.north)
            let bearing = atan2(m.x - a.east, m.y - a.north)
            let ahead = abs(atan2(sin(bearing - a.heading), cos(bearing - a.heading))) < 1.0
            if d > 150, d < 1500, ahead, d < (best?.d ?? .infinity) { best = (d, m) }
        }
        guard let target = best else { debugScriptLog(scriptStart.map { CACurrentMediaTime() - $0 } ?? 0, "pick: no stretch ahead within 1500 m"); return }
        let aspect = Double(renderer.width) / Double(renderer.height)
        let vp = lastCamera.viewProjection(aspect: Float(aspect))
        let clip = vp * SIMD4<Float>(Float(target.p.x), 0, Float(-target.p.y), 1)
        guard clip.w != 0 else { return }
        let ndc = SIMD2<Double>(Double(clip.x / clip.w), Double(clip.y / clip.w))
        debugScriptLog(scriptStart.map { CACurrentMediaTime() - $0 } ?? 0, String(format: "pick: ndc %.2f %.2f for a stretch %.0f m away", ndc.x, ndc.y, best?.d ?? 0))
        pickHover(ndc: ndc, aspect: aspect)
        debugScriptLog(scriptStart.map { CACurrentMediaTime() - $0 } ?? 0, "hover: " + model.pickLine)
        pickClick(ndc: ndc, aspect: aspect)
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
        if model.notice != nil, now >= model.noticeUntil { model.notice = nil }
        #if DEBUG
        debugScriptTick(now: now)
        debugMapToggles()
        #endif

        // Fixed-step simulation, fed by the pilot's input for this frame.
        let dt = lastSimTime.map { min(0.1, now - $0) } ?? 0
        lastSimTime = now
        let manual = input.control(dt: dt)
        simulation.advance(by: dt, obstacles: city, extent: city.manifest.extentM) { s, stepDt in
            // Each fixed step: the autopilot sees the state it is flying from, and the pilot blends.
            pilot.advance(dt: stepDt)
            guard let route = flownRoute else { return manual }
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
                    pickTarget = nil
                    autopilotHint = 0
                    handBack = nil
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
        let camera = chase.update(state, dt: dt, reduceMotion: reduceMotion)
        lastCamera = camera
        renderer.aircraft = showsAircraft ? AircraftPose(state) : nil
        if renderer.mapMode.isOn {
            renderer.mapRoute = flownRoute
            renderer.mapAircraft = AircraftPose(state)
        }
        updatePickOverlays(aircraft: SIMD2(state.east, state.north))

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
                                            routeSize: routeSize, mapOn: renderer.mapMode.isOn)
        renderer.hudRects = hudFrame.rects
        renderer.hudRuns = hudFrame.runs
        if model.overlayLayout != hudFrame.layout { model.overlayLayout = hudFrame.layout }
        updateLabels(camera: camera, layout: hudFrame.layout, ink: model.palette.line, now: now)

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
                                   altitudeFt: state.altitude * 3.280_84,
                                   speedKt: state.speed / FlightTuning.knotsToMetresPerSecond,
                                   headingDeg: wrapTau(state.heading) * 180 / Double.pi,
                                   latitude: geo.lat, longitude: geo.lon,
                                   proximityWarning: simulation.proximityWarning,
                                   boundaryWarning: simulation.boundaryWarning,
                                   cruising: pilot.mode == .auto && pilot.blend >= 1,
                                   heightOffsetM: heightOffset,
                                   heightTargetFt: pilot.mode == .manual ? manualAltTarget.map { $0 * 3.28084 } : nil,
                                   endless: endlessLine(aircraft: SIMD2(state.east, state.north)))
            if now - lastSpeech >= 0.25 {
                // VoiceOver: the top-left lines and the strip, as one label, at most 4 times a second.
                lastSpeech = now
                let level = model.hudLevel
                var speech = HUDText.topLines(model.hudState, level: level).map(\.text)
                if level != .off { speech += HUDText.stripFields(model.hudState) + [HUDText.positionField(model.hudState)] }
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
                case "tab": model.flight?.stepMap()
                case "l": model.flight?.stepLabels()
                case "n": model.nextTrack()
                case "m": model.toggleMusic()
                case ",": model.togglePause()
                case "i": model.flight?.togglePick()
                case "j":
                    model.flight?.cancelPick()
                    if view?.input?.mouseOn == false { model.flight?.handFly() }
                    view?.toggleMouse()
                default: break
                }
            }
        }
        view.onPick = { [weak model] ndc, aspect, click in
            MainActor.assumeIsolated {
                guard let flight = model?.flight else { return }
                if click { flight.pickClick(ndc: ndc, aspect: aspect) } else { flight.pickHover(ndc: ndc, aspect: aspect) }
            }
        }
        if let city = model.city, view.device != nil {
            do {
                let flight = try FlightRenderer(model: model, city: city, view: view, input: input,
                                                width: 1280, height: 720)
                context.coordinator.flight = flight
                model.flight = flight
                flight.mouseView = view
                view.delegate = flight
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
