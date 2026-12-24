import Foundation
import simd

// F1a (D-0088): a chosen place to start a flight. The spot and heading become a starting `FlightState`, and the first leg of each
// kind of flight (a plan, a route, an endless loop) is made by the planner that flies everything else (`PlannedFlight.build`).
// Nothing here joins anything itself.

/// A chosen place to start a flight: a spot on the map, a heading, and the altitude the altitude rule gives there. Make one with
/// `check`, which refuses a spot the aircraft cannot start from.
public struct FlightStart: Sendable, Equatable {
    public let east: Double
    public let north: Double
    /// Radians, 0 north, clockwise (pi/2 is east), normalised to 0 ..< 2 pi. The same convention as `FlightState.heading`
    /// and the capture hook GULLFIRE_START (degrees * pi / 180).
    public let heading: Double
    /// The altitude the flight starts at (`altitude(at:)`).
    public let altitude: Double

    init(east: Double, north: Double, heading: Double, altitude: Double) {
        self.east = east
        self.north = north
        self.heading = heading
        self.altitude = altitude
    }

    public var position: SIMD2<Double> { SIMD2(east, north) }

    /// The speed a flight starts at: 85 knots, as the capture hook GULLFIRE_START uses.
    public static let speedKnots = 85.0

    /// The starting state: at the spot, `altitude`, `heading`, pitch and bank 0, `speedKnots`. This is the state for free flight.
    /// A flight with a first leg (a plan, a route, endless) must start from that leg's `FirstLeg.state` instead, which may be
    /// higher: the leg's own profile can start above the altitude rule.
    public var state: FlightState {
        FlightState(east: east, north: north, altitude: altitude, heading: heading,
                    speed: Self.speedKnots * FlightTuning.knotsToMetresPerSecond)
    }

    /// Why a spot cannot be a start.
    public enum Refusal: Error, Equatable, Sendable {
        case offMap      // outside the manifest extent
        case nearEdge    // inside, but within `tuning.boundaryMargin` of an edge (the boundary guard would act at once)
        case tooTall     // the altitude rule needs more than `tuning.ceiling`
        /// Plain words for the screen.
        public var reason: String {
            switch self {
            case .offMap: return "OFF THE MAP"
            case .nearEdge: return "TOO NEAR THE EDGE"
            case .tooTall: return "ROOFS ABOVE THE CEILING"
            }
        }
    }

    /// The radius the altitude rule looks at: one turn radius (`PlannedFlight.turnRadius`, 250 m).
    public static let roofRadius = PlannedFlight.turnRadius

    /// THE altitude rule (the owner's, D-0089; the one place to change it): the tallest roof within `roofRadius`
    /// of `p` (`PlannedFlight.tallestRoof`) plus `tuning.clearance`, never below `tuning.floor`. Nil when that is above
    /// `tuning.ceiling`.
    public static func altitude(at p: SIMD2<Double>, obstacles: ObstacleSource, tuning: FlightTuning = FlightTuning()) -> Double? {
        let roof = PlannedFlight.tallestRoof(near: p, radius: roofRadius, obstacles: obstacles)
        let wanted = max(tuning.floor, roof + tuning.clearance)
        return wanted > tuning.ceiling ? nil : wanted
    }

    /// The Country start's look-around radius (1 km), its height above the highest ground in it (100 m), and the margin kept below
    /// the ceiling (50 m).
    static let countryRadius = 1000.0
    static let countryHeadroom = 100.0
    static let countryCeilingMargin = 50.0

    /// THE Country altitude rule (TM4): the highest ground within `countryRadius` of `p` plus `countryHeadroom`, capped at the
    /// ceiling less `countryCeilingMargin`, and never below the city rule (`altitude(at:)`), so a start is never lower than it
    /// was. Nil when the city rule itself is above the ceiling. `obstacles` is the ground on a Country map.
    public static func countryAltitude(at p: SIMD2<Double>, obstacles: ObstacleSource, tuning: FlightTuning = FlightTuning()) -> Double? {
        guard let base = altitude(at: p, obstacles: obstacles, tuning: tuning) else { return nil }
        var highest = 0.0
        let step = 10.0
        var dx = -countryRadius
        while dx <= countryRadius {
            var dy = -countryRadius
            while dy <= countryRadius {
                if dx * dx + dy * dy <= countryRadius * countryRadius {
                    highest = max(highest, Double(obstacles.height(east: p.x + dx, north: p.y + dy)))
                }
                dy += step
            }
            dx += step
        }
        let wanted = min(highest + countryHeadroom, tuning.ceiling - countryCeilingMargin)
        return max(base, wanted)
    }

    /// Checks a spot and heading against the map, in this order: off the map, too near the edge, too tall. A spot or heading that
    /// is not a finite number is refused as off the map (the start screen only makes finite ones).
    ///
    /// `tooTall` compares the altitude rule with the ceiling. The planner refuses a leg whose roofs plus 30 m pass the ceiling less
    /// 5 m, so on a map with roofs within about 35 m of the ceiling a spot can be accepted whose legs then fail. With the usual
    /// 1,500 m ceiling no package has such roofs.
    ///
    /// The altitude is the Country rule (`countryAltitude`) when `terrain` says so; by default (nil) that is when `obstacles` is a
    /// `CityPackage` with `isTerrain`, so no caller needs to pass anything. Every other source gets the city rule.
    public static func check(east: Double, north: Double, heading: Double, obstacles: ObstacleSource,
                             extent: Manifest.Extent, tuning: FlightTuning = FlightTuning(), terrain: Bool? = nil) -> Result<FlightStart, Refusal> {
        guard east.isFinite, north.isFinite, heading.isFinite,
              east >= extent.minEast, east <= extent.maxEast, north >= extent.minNorth, north <= extent.maxNorth else {
            return .failure(.offMap)
        }
        let nearest = min(east - extent.minEast, extent.maxEast - east, north - extent.minNorth, extent.maxNorth - north)
        guard nearest >= tuning.boundaryMargin else { return .failure(.nearEdge) }
        let country = terrain ?? ((obstacles as? CityPackage)?.isTerrain ?? false)
        let wanted = country ? countryAltitude(at: SIMD2(east, north), obstacles: obstacles, tuning: tuning)
                             : altitude(at: SIMD2(east, north), obstacles: obstacles, tuning: tuning)
        guard let altitude = wanted else {
            return .failure(.tooTall)
        }
        var h = heading.truncatingRemainder(dividingBy: 2 * .pi)
        if h < 0 { h += 2 * .pi }
        if h >= 2 * .pi { h = 0 }   // a tiny negative heading rounds up to exactly 2 pi
        return .success(FlightStart(east: east, north: north, heading: h, altitude: altitude))
    }
}

extension FlightStart {
    /// How far from the map's centre the default start looks when the centre itself is refused: three rings, each of eight
    /// compass points, in metres.
    static let countryRings: [Double] = [500, 1000, 2000]

    /// The start of a Country map with no kept spot and no route (TM3): the map's centre, heading north, by the start-spot rule
    /// (`StartSpot.check`: on the map, clear of the edge, at the altitude rule's height above the ground within 250 m, under the
    /// ceiling). When the centre is refused, the first of a fixed ring of nearby spots that is accepted (the rings of
    /// `countryRings`, each from north clockwise), so the choice is the same every time. When all are refused (a ceiling too low for the
    /// ground everywhere near), the last resort is the centre at `max(roof + clearance, floor)` clamped to the ceiling, so the result
    /// is never nil and never the city's absolute 350 m start. That altitude may be inside high ground; it is the least bad.
    public static func countryDefault(package: CityPackage, tuning: FlightTuning) -> FlightState {
        let e = package.manifest.extentM
        let cx = (e.minEast + e.maxEast) / 2, cy = (e.minNorth + e.maxNorth) / 2
        var spots: [SIMD2<Double>] = [SIMD2(cx, cy)]
        for radius in countryRings {
            for k in 0..<8 {
                let a = Double(k) * Double.pi / 4
                spots.append(SIMD2(cx + radius * sin(a), cy + radius * cos(a)))
            }
        }
        for p in spots {
            if case .success(let start) = StartSpot(east: p.x, north: p.y, headingDeg: 0)
                .check(obstacles: package, extent: e, tuning: tuning) {
                return start.state
            }
        }
        let roof = PlannedFlight.tallestRoof(near: SIMD2(cx, cy), radius: roofRadius, obstacles: package)
        let altitude = min(max(tuning.floor, roof + tuning.clearance), tuning.ceiling)
        return FlightState(east: cx, north: cy, altitude: altitude, heading: 0,
                           speed: speedKnots * FlightTuning.knotsToMetresPerSecond)
    }

    /// A first leg and the state to begin it from.
    public struct FirstLeg: Sendable {
        /// What to fly (as for any plan: `route`, then `join` or `circling`, or `loop`).
        public var built: PlannedFlight.Built
        /// The starting state: `state`, raised to the altitude of `built.route`'s first sample when that is higher, so the
        /// aircraft starts on its planned leg's own profile (a leg that climbs toward a tall roof just beyond `roofRadius`
        /// starts higher than the altitude rule alone; seen in the lead's probe: Chicago, a 500 m climb in 600 m).
        public var state: FlightState
    }

    /// How many times a first leg may be built while its start altitude is raised to match the route.
    static let raisePasses = 3

    /// Builds with `make` from `state`; while the built route's first sample is more than 0.5 m above the state's altitude,
    /// raises the state to it and builds again (at most `raisePasses` builds in all; the legs are cached by the caller's
    /// legFor, so a rebuild is cheap). The returned state's altitude is then set to the final route's first sample when that
    /// is still higher. No route: `state` unchanged.
    private func raised(_ make: (FlightState) -> PlannedFlight.Built) -> FirstLeg {
        var s = state
        var built = make(s)
        var passes = 1
        while passes < Self.raisePasses, let first = built.route?.samples.first, first.altitude > s.altitude + 0.5 {
            s.altitude = first.altitude
            built = make(s)
            passes += 1
        }
        if let first = built.route?.samples.first, first.altitude > s.altitude {
            s.altitude = first.altitude
        }
        return FirstLeg(built: built, state: s)
    }

    /// A plan flown from the start: `PlannedFlight.build` from the (raised) state, from the first point (`next` 0); an open plan
    /// ends with its usual way back to `joinRoutes`.
    ///
    /// Unlike a click in flight, the lead-in is not straight: it leaves the spot along `heading`, on the planner's turn arc
    /// (`PlannedFlight.buildLeg` with a heading), so the aircraft does not have to chase round onto a line behind it. Each later
    /// leg of the open run then leaves its point along the heading the leg before it really ended with (`finalHeading`), as the
    /// way back's legs already do (D-0075), so there is no kink where the arc's end differs from the straight line's. The loop's
    /// own legs (`loopLeg`) and the way back are not changed. The swap happens in the `legFor` handed to `build`; the requests
    /// passed on to the caller's `legFor` carry the heading actually used, so its cache keys stay true.
    ///
    /// When the arc of the lead-in leaves the map on both sides (a spot near the edge, heading outward, with point 1 behind it),
    /// the lead-in falls back to the straight one a click uses, so an accepted spot still starts its plan.
    /// No points: an empty `Built` (no route), as `PlannedFlight.build` gives.
    public func plan(points: [SIMD2<Double>], loop: Bool, obstacles: ObstacleSource, joinRoutes: [Route], extent: Manifest.Extent,
                     tuning: FlightTuning = FlightTuning(), name: String = "Plan",
                     legFor: (PlannedFlight.LegRequest) -> Result<PlannedFlight.Leg, PlannedFlight.PlanFailure>) -> FirstLeg {
        let n = points.count
        return raised { s in
            // The heading each built open-run leg really ends with, by the plan point it ends at.
            var ended: [Int: Double] = [:]
            return PlannedFlight.build(from: s, points: points, next: 0, loop: loop, obstacles: obstacles, joinRoutes: joinRoutes,
                                       extent: extent, tuning: tuning, name: name) { r in
                guard !r.loopLeg, r.toPoint >= 0, r.toPoint < n else { return legFor(r) }
                let heading: Double? = r.fromPoint == -1 ? PlannedFlight.roundedHeading(s.heading) : (ended[r.fromPoint] ?? r.heading)
                var request = PlannedFlight.LegRequest(from: r.from, to: r.to, heading: heading, fromPoint: r.fromPoint,
                                                       toPoint: r.toPoint, loopLeg: r.loopLeg)
                request.radius = r.radius
                var made = legFor(request)
                if r.fromPoint == -1, case .failure(.offMap) = made { made = legFor(r) }   // the straight lead-in a click uses
                if case .success(let leg) = made { ended[r.toPoint] = PlannedFlight.roundedHeading(PlannedFlight.finalHeading(leg)) }
                return made
            }
        }
    }

    /// The distance the placeholder point of `toRoute` lies ahead of the spot, in the heading's direction. Its only job is to give
    /// the planner a lead-in along `heading`; that lead-in is refused, so the placeholder is never flown.
    static let placeholderDistance = 1000.0

    /// The leg from the start to a route (Scenic or River: pass just that one; endless flight: its loop): the J1 way back
    /// (D-0075) flown from the spot, leaving along `heading`. The planner is given a placeholder point ahead, and its lead-in to
    /// that point is refused, so the way back is built from the spot alone and the placeholder is never flown or asked for.
    public func toRoute(_ routes: [Route], obstacles: ObstacleSource, extent: Manifest.Extent, tuning: FlightTuning = FlightTuning(),
                        name: String = "Start",
                        legFor: (PlannedFlight.LegRequest) -> Result<PlannedFlight.Leg, PlannedFlight.PlanFailure>) -> FirstLeg {
        raised { s in
            let placeholder = SIMD2(s.east, s.north) + SIMD2(sin(s.heading), cos(s.heading)) * Self.placeholderDistance
            var built = PlannedFlight.build(from: s, points: [placeholder], next: 0, loop: false, obstacles: obstacles, joinRoutes: routes,
                                            extent: extent, tuning: tuning, name: name) { r in
                if r.fromPoint == -1 && r.toPoint == 0 && !r.loopLeg { return .failure(.noLeg) }
                return legFor(r)
            }
            // Only the way back is the leg: the plan's own fields are cleared. A way back that could not be built is a stop.
            built.reached = []
            built.leadSteps = []
            built.legStatuses = []
            built.hasPlanLegs = false
            built.stop = built.noWayBack ? PlannedFlight.Stop(leg: -3, failure: .noLeg) : nil
            return built
        }
    }

    /// Endless flight from the start: up to `tries` (3) loops from `flight.nextLoop()`, in order; the first whose `toRoute([loop])`
    /// joins it (`built.join != nil`) is taken. When none joins, the FIRST loop tried is used with its own result (circling, or
    /// no way back). Nil only when `nextLoop()` gives no loop at all. `flight` is advanced past every loop tried, as the app's
    /// own `nextLoop()` calls advance it.
    public func toEndless(_ flight: inout EndlessFlight, tries: Int = 3, obstacles: ObstacleSource, extent: Manifest.Extent,
                          tuning: FlightTuning = FlightTuning(),
                          legFor: (PlannedFlight.LegRequest) -> Result<PlannedFlight.Leg, PlannedFlight.PlanFailure>)
        -> (leg: FirstLeg, route: Route, plan: RoutePlan)? {
        var firstTried: (leg: FirstLeg, route: Route, plan: RoutePlan)?
        for _ in 0..<tries {
            guard let loop = flight.nextLoop() else { break }
            let leg = toRoute([loop.route], obstacles: obstacles, extent: extent, tuning: tuning, legFor: legFor)
            if leg.built.join != nil { return (leg, loop.route, loop.plan) }
            if firstTried == nil { firstTried = (leg, loop.route, loop.plan) }
        }
        return firstTried
    }

    /// Builds each leg directly (no cache), as the planner check does: `PlannedFlight.buildLeg`, the start checked against the
    /// map for plan points only (`checkStart: r.fromPoint >= 0`).
    public static func directLegs(obstacles: ObstacleSource, extent: Manifest.Extent, tuning: FlightTuning = FlightTuning())
        -> (PlannedFlight.LegRequest) -> Result<PlannedFlight.Leg, PlannedFlight.PlanFailure> {
        { r in
            PlannedFlight.buildLeg(from: r.from, to: r.to, heading: r.heading, radius: r.radius, obstacles: obstacles, extent: extent,
                                   tuning: tuning, checkStart: r.fromPoint >= 0)
        }
    }
}

/// Which flight controls a map accepts when it has no packaged routes (a Country map, until TM4). Pure, so the App's guards are
/// tested without a window. A map with routes behaves as it always did: these only widen what a terrain map without routes may do.
public enum PlanPolicy {
    /// Space and the plan's takeover: cruise needs a route to fly. A terrain map without routes may cruise while a plan is flying
    /// or being built (its own route, ending by circling), and may leave cruise whenever it is in it.
    public static func canCruise(isTerrain: Bool, hasRoutes: Bool, planActive: Bool, inCruise: Bool = false) -> Bool {
        hasRoutes || (isTerrain && (planActive || inCruise))
    }

    /// A click or Shift-click on the corner map: it plans a flight to the point. Needs routes to join, unless the map is terrain
    /// (the plan then ends by circling).
    public static func acceptsMapClicks(isTerrain: Bool, hasRoutes: Bool) -> Bool {
        hasRoutes || isTerrain
    }

    /// The route after `current` when cycling, or nil when there are none to cycle (never a modulo by zero).
    public static func nextRoute(after current: Int, count: Int) -> Int? {
        count > 0 ? (current + 1) % count : nil
    }

    /// U, and the start wait's endless fallback: endless needs streets, so a terrain map gives the notice instead.
    public static let endlessOnTerrainNotice = "ENDLESS COMES IN A LATER VERSION"
}
