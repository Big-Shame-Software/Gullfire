import Foundation

// F1b (D-0090): the start spot kept for one map, its heading step, and the console's line for it. The spot is checked by
// `FlightStart.check` (F1a); this file only turns, names and keeps it.

/// F1b (D-0090): the start spot kept for one map — where, and which way. Saved per map, as the label switches are.
public struct StartSpot: Codable, Equatable, Hashable, Sendable {
    public var east: Double
    public var north: Double
    /// Whole degrees, 0 north, clockwise, always 0 ..< 360.
    public var headingDeg: Int

    /// Normalises the heading into 0 ..< 360 (-15 becomes 345, 360 becomes 0).
    public init(east: Double, north: Double, headingDeg: Int) {
        self.east = east
        self.north = north
        self.headingDeg = StartSpot.normalised(headingDeg)
    }

    private enum CodingKeys: String, CodingKey { case east, north, headingDeg }

    /// A saved spot is read through `init`, so its heading is normalised however it was stored.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(east: try c.decode(Double.self, forKey: .east), north: try c.decode(Double.self, forKey: .north),
                  headingDeg: try c.decode(Int.self, forKey: .headingDeg))
    }

    /// Radians, for `FlightStart.check`.
    public var heading: Double { Double(headingDeg) * .pi / 180 }

    /// One press of ← or → in the heading step.
    public static let stepDegrees = 15

    /// The spot turned by `steps` presses (negative is ←, anticlockwise), wrapping round.
    public func turned(by steps: Int) -> StartSpot {
        StartSpot(east: east, north: north, headingDeg: headingDeg + steps * Self.stepDegrees)
    }

    /// A newly picked spot's first heading: facing the middle of `extent`, rounded to the nearest 15° (a tie rounds up);
    /// 0 (north) when the spot is the middle (within 1 m).
    public static func facingCentre(east: Double, north: Double, extent: Manifest.Extent) -> StartSpot {
        let cx = (extent.minEast + extent.maxEast) / 2
        let cy = (extent.minNorth + extent.maxNorth) / 2
        guard east.isFinite, north.isFinite, hypot(cx - east, cy - north) >= 1 else {
            return StartSpot(east: east, north: north, headingDeg: 0)
        }
        let degrees = atan2(cx - east, cy - north) * 180 / .pi
        let rounded = Int((normalisedDegrees(degrees) / Double(stepDegrees)).rounded()) * stepDegrees
        return StartSpot(east: east, north: north, headingDeg: rounded)
    }

    /// The F1a start for this spot on a map, or why the map refuses it.
    public func check(obstacles: ObstacleSource, extent: Manifest.Extent, tuning: FlightTuning = FlightTuning(),
                       terrain: Bool? = nil) -> Result<FlightStart, FlightStart.Refusal> {
        FlightStart.check(east: east, north: north, heading: heading, obstacles: obstacles, extent: extent, tuning: tuning, terrain: terrain)
    }

    /// The console's line for a kept spot: "START: HEADING 090° · 75 M UP" (heading 3 digits, altitude rounded to whole metres).
    public static func line(heading: Int, altitudeM: Double) -> String {
        let digits = String(normalised(heading))
        let padded = String(repeating: "0", count: max(0, 3 - digits.count)) + digits
        return "START: HEADING \(padded)° · \(Int(altitudeM.rounded())) M UP"
    }

    /// The heading step's help line, shown the whole time the step is on (required by the brief).
    public static let stepHelp = "HEADING: ← → TURN 15° · RETURN KEEP · ESC CANCEL"

    // Saving, one entry per map under the map's key (`CityEntry.key`), as `LabelSwitches` are. There is no legacy name: no
    // spot was ever kept before the map keys of C5, so there is nothing to fall back to.
    public static func defaultsKey(mapName: String) -> String { "startSpot.\(mapName)" }

    /// The spot kept for a map, or nil when there is none (or it can't be read).
    public static func load(mapName: String, from defaults: UserDefaults) -> StartSpot? {
        guard let data = defaults.data(forKey: defaultsKey(mapName: mapName)) else { return nil }
        return try? JSONDecoder().decode(StartSpot.self, from: data)
    }

    /// Keeps the spot for a map.
    public func save(mapName: String, to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey(mapName: mapName)) }
    }

    /// Removes the spot kept for a map.
    public static func clear(mapName: String, from defaults: UserDefaults) {
        defaults.removeObject(forKey: defaultsKey(mapName: mapName))
    }

    private static func normalised(_ degrees: Int) -> Int {
        ((degrees % 360) + 360) % 360
    }

    private static func normalisedDegrees(_ degrees: Double) -> Double {
        let d = degrees.truncatingRemainder(dividingBy: 360)
        return d < 0 ? d + 360 : (d >= 360 ? 0 : d)
    }
}

/// F1b (D-0091): the wait at the start spot while the first leg is planned (or, for endless, while the streets are read). The
/// notice counts the seconds, and the wait ends at `limit` at the latest: the leg is then abandoned (a result that comes in
/// later is dropped) and the flight leaves the spot under cruise, as `fallback` says. The renderer owns the clock and the
/// flight; this only decides, so the decision can be tested without a window.
public struct StartWait: Equatable, Sendable {
    /// The longest wait at the spot, in seconds: one limit for the street read and the planning together.
    public static let limitSeconds: Double = 10

    /// What the aircraft waits for.
    public enum Target: Equatable, Sendable {
        case route(name: String)
        case plan(name: String)
        case endless
        /// The street graph is still being read, before an endless start's leg can be planned.
        case streets
    }

    /// How the flight leaves the spot when the limit is reached.
    public enum Fallback: Equatable, Sendable {
        /// A route: cruise joins the chosen route the older way, as a plan with no way back does.
        case joinChosenRoute
        /// A saved plan: cruise joins the nearest route the older way.
        case joinNearestRoute
        /// Endless: the first loop starts as U starts it.
        case startEndless
    }

    /// One frame's word on the wait.
    public enum Tick: Equatable, Sendable {
        /// Still waiting: the notice to show, with the seconds so far.
        case waiting(notice: String)
        /// The limit is reached: leave the spot by `fallback`.
        case limitReached(Fallback)
        /// The pilot chose something else meanwhile (a route, a plan, U): the wait ends with no fallback.
        case tookOver
        /// The wait was already over; nothing to do.
        case over
    }

    public private(set) var target: Target
    /// When the wait began, on the renderer's frame clock (seconds). Nil for a wait made before the first frame: its first tick
    /// starts the clock. A street read that turns into planning keeps it.
    public private(set) var began: Double?
    public let limit: Double
    /// The start-leg build this wait is for; a result from any other build is not taken.
    public private(set) var generation: Int
    /// The wait has ended (the limit, a takeover, or the leg came in).
    public private(set) var isOver = false

    public init(target: Target, began: Double?, generation: Int, limit: Double = StartWait.limitSeconds) {
        self.target = target
        self.began = began
        self.generation = generation
        self.limit = limit
    }

    /// The same wait, now for `target` and build `generation`, on the same clock (the streets were read; planning begins).
    public func continued(as target: Target, generation: Int) -> StartWait {
        var next = self
        next.target = target
        next.generation = generation
        return next
    }

    /// Whole seconds waited at `now`, never negative.
    public func seconds(at now: Double) -> Int { max(0, Int((now - (began ?? now)).rounded(.down))) }

    /// The notice's text before the counter.
    public var noticeBase: String {
        switch target {
        case .route(let name), .plan(let name): return "START: PLANNING THE WAY TO \(name.uppercased())"
        case .endless: return "START: PLANNING THE WAY TO AN ENDLESS LOOP"
        case .streets: return "START: READING THE STREETS"
        }
    }

    /// The notice at `now`, for example "START: PLANNING THE WAY TO SCENIC · 7 S".
    public func notice(at now: Double) -> String { "\(noticeBase) · \(seconds(at: now)) S" }

    /// How the flight leaves the spot when the limit is reached.
    public var fallback: Fallback {
        switch target {
        case .route: return .joinChosenRoute
        case .plan: return .joinNearestRoute
        case .endless, .streets: return .startEndless
        }
    }

    /// The notice that says what happened at the limit, in plain words. `joining` is the route cruise joins (routes and plans).
    public func limitNotice(joining: String) -> String {
        let route = joining.uppercased()
        switch target {
        case .route: return "START: NOT PLANNED IN TIME — JOINING \(route)"
        case .plan: return "START: PLAN NOT READY IN TIME — JOINING \(route)"
        case .endless: return "START: LOOP NOT READY IN TIME — STARTING ENDLESS"
        case .streets: return "START: STREETS NOT READ IN TIME — ENDLESS STARTS ONCE THEY ARE"
        }
    }

    /// One frame at `now`. `tookOver` is true when the pilot chose something else meanwhile. Reaching the limit (or a takeover)
    /// ends the wait, so a leg that comes in later is not taken (`takes`).
    public mutating func tick(now: Double, tookOver: Bool = false) -> Tick {
        guard !isOver else { return .over }
        if began == nil { began = now }
        if tookOver { isOver = true; return .tookOver }
        if now - (began ?? now) >= limit { isOver = true; return .limitReached(fallback) }
        return .waiting(notice: notice(at: now))
    }

    /// A built leg from build `generation` has come in: true when it is taken (this wait's build, before the limit), which ends
    /// the wait; false when it is dropped (too late, or another build's).
    public mutating func takes(generation: Int) -> Bool {
        guard !isOver, generation == self.generation else { return false }
        isOver = true
        return true
    }
}
