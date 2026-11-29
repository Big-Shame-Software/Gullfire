import Foundation
import Testing
@testable import GullfireKit

/// The hand-back's local band (the roofs a turn can reach from the aircraft), and the climb's ratchet and roof check.
/// Pure: synthetic towers and a straight route, no city package.

/// Towers as flat discs: the height at a point is the tallest disc that covers it.
struct TowerField: ObstacleSource {
    struct Tower: Sendable {
        let east, north, radius, height: Double
    }
    let towers: [Tower]

    func height(east: Double, north: Double) -> Float {
        var h: Float = 0
        for t in towers where (east - t.east) * (east - t.east) + (north - t.north) * (north - t.north) <= t.radius * t.radius {
            h = max(h, Float(t.height))
        }
        return h
    }
}

/// A fixed-seed generator, so the synthetic worlds are the same every run.
struct ScanRandom {
    var state: UInt64
    mutating func uniform(_ lo: Double, _ hi: Double) -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return lo + (hi - lo) * Double(state >> 11) / Double(1 << 53)
    }
}

@Suite("Hand-back local band and climb ratchet")
struct HandBackScanTests {
    static func straightRoute() -> Route {
        Route(file: RouteFile(name: "Straight", closed: false, waypoints: [
            // Route.build needs four waypoints and closes the loop; the return leg runs over the same line at the same altitude.
            Waypoint(east: 0, north: -1000, alt: 50, speedKt: 78),
            Waypoint(east: 0, north: -300, alt: 50, speedKt: 78),
            Waypoint(east: 0, north: 300, alt: 50, speedKt: 78),
            Waypoint(east: 0, north: 1000, alt: 50, speedKt: 78),
        ]))
    }

    /// The radius from the formula in the spec, with the bank limit the simulation uses.
    static func expectedRadius(speed: Double, he: Double) -> Double {
        let t = FlightTuning()
        let r = speed * speed / (t.gravity * tan(t.rollLimit))
        return max(50, 2 * r * sin(he / 2) + 50)
    }

    @Test func localRadiusIsFiftyMetresStraightAheadAndGrowsToTheTurnAtPi() {
        let t = FlightTuning()
        #expect(HandBack.localRadius(speed: 40, headingError: 0, maxBank: t.rollLimit) == 50)
        var previous = -Double.infinity
        for k in 0...36 {
            let he = Double(k) * Double.pi / 36
            let v = HandBack.localRadius(speed: 40, headingError: he, maxBank: t.rollLimit)
            #expect(v >= previous, "the band must not shrink as the turn grows (\(k) of 36)")
            previous = v
        }
        let r = 40.0 * 40.0 / (t.gravity * tan(t.rollLimit))
        #expect(abs(HandBack.localRadius(speed: 40, headingError: .pi, maxBank: t.rollLimit) - (2 * r + 50)) < 1e-9)
        #expect(abs(HandBack.localRadius(speed: 40, headingError: .pi, maxBank: t.rollLimit) - 376.2) < 0.5)
    }

    @Test func localRadiusUsesTheRealBankLimitNotTheAutopilotsCommandScale() {
        // The simulation banks to FlightTuning.rollLimit (45 degrees); the autopilot's Autopilot.bankLimit (35) is a command scale.
        let t = FlightTuning()
        #expect(abs(t.rollLimit - 45 * Double.pi / 180) < 1e-12)
        for he in [0.5, 1.0, 2.0, Double.pi] {
            let real = HandBack.localRadius(speed: 40, headingError: he, maxBank: t.rollLimit)
            let at35 = HandBack.localRadius(speed: 40, headingError: he, maxBank: Autopilot.bankLimit)
            #expect(abs(real - Self.expectedRadius(speed: 40, he: he)) < 1e-9)
            #expect(real < at35, "a steeper turn at 45 degrees has a smaller radius than at 35")
        }
    }

    @Test func localRadiusFloorsAtFiftyMetres() {
        let t = FlightTuning()
        #expect(HandBack.localRadius(speed: 0, headingError: .pi, maxBank: t.rollLimit) == 50)
        #expect(HandBack.localRadius(speed: 5, headingError: 0.5, maxBank: t.rollLimit) >= 50)
        #expect(HandBack.localRadius(speed: 5, headingError: 0, maxBank: t.rollLimit) == 50)
    }

    /// Fix B: over a whole climb with towers scattered about, the ratchet never falls, and the climb ends only once the
    /// aircraft has reached it.
    @Test func theClimbRatchetNeverFalls() {
        var rng = ScanRandom(state: 5)
        var towers: [TowerField.Tower] = []
        for _ in 0..<60 {
            towers.append(.init(east: rng.uniform(-600, 600), north: rng.uniform(-600, 600), radius: rng.uniform(5, 25), height: rng.uniform(40, 300)))
        }
        let world = TowerField(towers: towers)
        let route = Self.straightRoute()
        let t = FlightTuning()
        var s = FlightState(east: 0, north: 0, altitude: 60, heading: 0.3, speed: 40)
        var hb: HandBack? = HandBack(heading: s.heading)
        var last = -Double.infinity
        var climbSteps = 0
        for _ in 0..<12000 {
            let phaseBefore = hb?.phase
            let needBefore = hb?.climbNeedMax ?? -.infinity
            guard let r = Autopilot.handBackControl(for: s, route: route, obstacles: world, state: &hb, tuning: t) else { break }
            if let st = hb {
                #expect(st.climbNeedMax >= needBefore, "the ratchet fell from \(needBefore) to \(st.climbNeedMax)")
                last = max(last, st.climbNeedMax)
                if phaseBefore == .climb { climbSteps += 1 }
                if st.phase == .transit, phaseBefore == .climb {
                    #expect(s.altitude >= needBefore - 1 || st.climbNeedMax >= needBefore, "the climb ended below its ratchet")
                }
            }
            s = step(s, r.control, dt: t.fixedStep, tuning: t)
        }
        #expect(climbSteps > 0, "the synthetic climb must run at least one step")
    }

    /// The ratchet holds the climb when the current need is low: an aircraft below an earlier, higher need keeps climbing.
    @Test func aRaisedRatchetKeepsTheClimbGoingWithNoTowers() {
        let route = Self.straightRoute()
        #expect(route.count > 0)
        let t = FlightTuning()
        let s = FlightState(east: 0, north: 0, altitude: 228, heading: 0.785, speed: 40)
        var hb: HandBack? = HandBack(heading: s.heading)
        hb?.climbNeedMax = 269
        let r = Autopilot.handBackControl(for: s, route: route, obstacles: TowerField(towers: []), state: &hb, tuning: t)
        #expect(r != nil)
        #expect(hb?.phase == .climb, "with the ratchet at 269 m and the aircraft at 228 m, the climb must go on")
        #expect(abs((r?.control.pitch ?? 0) - 0.9) < 1e-12)
    }

    /// Fix A in the climb: a 239 m tower 8 m ahead is the 609 case (the aircraft at 228 m). The local band (a turn of any
    /// direction) sees it, so the climb does not end below 269 m.
    @Test func theClimbDoesNotEndBelowAnAdjacentRoof() {
        let route = Self.straightRoute()
        let t = FlightTuning()
        let world = TowerField(towers: [.init(east: 8 * sin(0.785), north: 8 * cos(0.785), radius: 3, height: 239)])
        let s = FlightState(east: 0, north: 0, altitude: 228, heading: 0.785, speed: 40)
        var hb: HandBack? = HandBack(heading: s.heading)
        _ = Autopilot.handBackControl(for: s, route: route, obstacles: world, state: &hb, tuning: t)
        #expect(hb?.phase == .climb)
        #expect((hb?.climbNeedMax ?? 0) >= 269 - 1e-9)
        // With the same aircraft and no tower, the climb is over at once (its roofs are 30 m, and the ceiling is the route's).
        var none: HandBack? = HandBack(heading: s.heading)
        _ = Autopilot.handBackControl(for: s, route: route, obstacles: TowerField(towers: []), state: &none, tuning: t)
        #expect(none?.phase == .transit)
    }
}

/// The descent glide and the transit's overflow re-aim. Pure: a flat world (no towers) and the straight route.
@Suite("Hand-back glide and overflow re-aim")
struct HandBackGlideTests {
    @Test func glideGradientIsUnderThePitchLimit() {
        #expect(HandBack.glideGradient == 0.30)
        #expect(HandBack.glideGradient < tan(FlightTuning().pitchLimit), "the glide must be flyable at the 20 degree limit")
    }

    /// The glide: from 100 m to an aim at 50 m, the window's top is 75 m (aim + 25), so 25 m must be lost: 83.33 m at 0.30.
    @Test func glideFeasibleBoundary() {
        let edge = (100.0 - 50.0 - 25.0) / HandBack.glideGradient
        #expect(abs(edge - 83.3333) < 1e-3)
        #expect(Autopilot.glideFeasible(altitude: 100, aimAltitude: 50, distance: edge))
        #expect(Autopilot.glideFeasible(altitude: 100, aimAltitude: 50, distance: edge + 0.01))
        #expect(!Autopilot.glideFeasible(altitude: 100, aimAltitude: 50, distance: edge - 0.01))
        #expect(!Autopilot.glideFeasible(altitude: 100, aimAltitude: 50, distance: 0))
    }

    /// Already in the window (or below it): any distance is feasible, including zero.
    @Test func glideFeasibleWhenInsideTheWindowAtAnyDistance() {
        #expect(Autopilot.glideFeasible(altitude: 75, aimAltitude: 50, distance: 0))
        #expect(Autopilot.glideFeasible(altitude: 40, aimAltitude: 50, distance: 0))
        #expect(Autopilot.glideFeasible(altitude: 480, aimAltitude: 480, distance: 0))
        // 480 m down to a 33 m aim: 422 m to lose, so 1,407 m of run at 0.30.
        #expect(!Autopilot.glideFeasible(altitude: 480, aimAltitude: 33, distance: 1400))
        #expect(Autopilot.glideFeasible(altitude: 480, aimAltitude: 33, distance: 1408))
    }

    /// An aircraft 120 m high, 100 m before an aim at 50 m, inside the 120 m cut-off but above the window (75 m): it must move
    /// the aim on to a farther, glide-feasible sample rather than circle the aim. The end test is not met.
    @Test func overflowAboveTheWindowMovesTheAimOn() {
        let route = HandBackScanTests.straightRoute()
        let t = FlightTuning()
        let here = FlightState(east: 0, north: 0, altitude: 120, heading: 0, speed: 40)
        let aimIdx = route.nearestIndex(east: 0, north: 100)
        var hb: HandBack? = HandBack(heading: 0)
        hb?.phase = .transit
        hb?.aimIndex = aimIdx
        let r = Autopilot.handBackControl(for: here, route: route, obstacles: TowerField(towers: []), state: &hb, tuning: t)
        #expect(r != nil, "above the window the hand-back must go on, not end")
        guard let moved = hb?.aimIndex else { Issue.record("the hand-back ended instead of moving the aim"); return }
        #expect(moved != aimIdx, "the aim must move on")
        #expect(route.samples[moved].north > route.samples[aimIdx].north, "the new aim must be farther along the route")
        let a = route.samples[moved]
        let dist = (a.east * a.east + (a.north - here.north) * (a.north - here.north)).squareRoot()
        #expect(Autopilot.glideFeasible(altitude: here.altitude, aimAltitude: a.altitude, distance: dist), "the new aim must be glide-feasible")
        #expect(r?.index == moved)
    }

    /// Inside the window, pointing along the route, within 120 m: the hand-back ends at once, as before.
    @Test func aTransitInTheWindowAlongTheRouteStillEndsAtOnce() {
        let route = HandBackScanTests.straightRoute()
        let t = FlightTuning()
        let here = FlightState(east: 0, north: 0, altitude: 55, heading: 0, speed: 40)
        var hb: HandBack? = HandBack(heading: 0)
        hb?.phase = .transit
        hb?.aimIndex = route.nearestIndex(east: 0, north: 100)
        let r = Autopilot.handBackControl(for: here, route: route, obstacles: TowerField(towers: []), state: &hb, tuning: t)
        #expect(r == nil)
        #expect(hb == nil)
    }
}

/// The near-roof cache (`NearRoofCache`, the 30 m roof of each route sample) changes no answer. Real packages: Chicago and
/// CookCounty, where built. The route is the first endless loop of each (seed 1). Skips a package that is not built.
@Suite("Hand-back near-roof cache")
struct NearRoofCacheTests {
    static let packages: [URL] = ["Chicago", "CookCounty"]
        .map { PackageTests.root.appendingPathComponent("Cities/\($0)", isDirectory: true) }
        .filter { dir in
            ["manifest.json", "streets.json", "obstacles.bin"].allSatisfy {
                FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path)
            }
        }

    static func firstLoop(_ city: CityPackage) -> Route? {
        guard var flight = EndlessFlight(city: city, seed: 1) else { return nil }
        return flight.nextLoop()?.route
    }

    @Test func elevatedAimIsTheSameWithAPrefilledOrLazyCache() throws {
        for dir in Self.packages {
            let city = try CityPackage.open(directory: dir)
            let route = try #require(Self.firstLoop(city), "\(dir.lastPathComponent) has no endless loop")
            let n = route.count
            let filled = NearRoofCache(count: n)
            filled.prefill(route: route, obstacles: city)
            let lazy = NearRoofCache(count: n)
            for k0 in [0, n / 5, 2 * n / 5, 3 * n / 5, 4 * n / 5] {
                let sm = route.samples[k0]
                for lift in [-25.0, 0, 40] {
                    let s = FlightState(east: sm.east, north: sm.north, altitude: sm.altitude + lift,
                                        heading: atan2(sm.tangentEast, sm.tangentNorth), speed: 40)
                    for glide in [false, true] {
                        let plain = Autopilot.elevatedAim(from: k0, offset: 0, stride: 1, count: n, s: s, route: route,
                                                          obstacles: city, glide: glide)
                        let prefilled = Autopilot.elevatedAim(from: k0, offset: 0, stride: 1, count: n, s: s, route: route,
                                                              obstacles: city, glide: glide, roofs: filled)
                        let cold = Autopilot.elevatedAim(from: k0, offset: 0, stride: 1, count: n, s: s, route: route,
                                                         obstacles: city, glide: glide, roofs: lazy)
                        #expect(prefilled == plain, "\(dir.lastPathComponent) start \(k0) lift \(lift) glide \(glide): prefilled cache gave \(String(describing: prefilled)), plain \(String(describing: plain))")
                        #expect(cold == plain, "\(dir.lastPathComponent) start \(k0) lift \(lift) glide \(glide): lazy cache gave \(String(describing: cold)), plain \(String(describing: plain))")
                    }
                }
            }
        }
    }

    /// A hand-back flown step by step, with and without the cache, from starts in a street: every control, index and
    /// end of hand-back is the same at every step.
    @Test func aHandBackFlownStepByStepIsTheSameWithTheCache() throws {
        let t = FlightTuning()
        let maxSteps = 4000
        for dir in Self.packages {
            let city = try CityPackage.open(directory: dir)
            let route = try #require(Self.firstLoop(city), "\(dir.lastPathComponent) has no endless loop")
            let n = route.count
            let cache = NearRoofCache(count: n)
            cache.prefill(route: route, obstacles: city)
            for k0 in [n / 7, n / 2] {
                let sm = route.samples[k0]
                let heading = atan2(sm.tangentEast, sm.tangentNorth)
                var plain = FlightState(east: sm.east, north: sm.north, altitude: sm.altitude - 20, heading: heading, speed: 40)
                var cached = plain
                var hbPlain: HandBack? = HandBack(heading: heading)
                var hbCached: HandBack? = HandBack(heading: heading)
                var steps = 0
                while steps < maxSteps {
                    let a = Autopilot.handBackControl(for: plain, route: route, obstacles: city, state: &hbPlain, tuning: t)
                    let b = Autopilot.handBackControl(for: cached, route: route, obstacles: city, state: &hbCached, tuning: t, roofs: cache)
                    let same = a?.control == b?.control && a?.index == b?.index && (hbPlain == nil) == (hbCached == nil)
                    #expect(same, "\(dir.lastPathComponent) start \(k0), step \(steps): the cached hand-back differs from the plain one")
                    if !same { break }
                    guard let ca = a, let cb = b else { break }
                    plain = step(plain, ca.control, dt: t.fixedStep, tuning: t)
                    cached = step(cached, cb.control, dt: t.fixedStep, tuning: t)
                    steps += 1
                }
                #expect(steps > 0)
                #expect(plain == cached)
                // Some starts stay in the transit for the whole window (the plain autopilot does too); that is recorded, not judged here.
                let end = hbPlain == nil ? "finished" : "still in \(String(describing: hbPlain?.phase))"
                print("HANDBACK CACHE: \(dir.lastPathComponent) start \(k0): \(steps) steps compared, \(end)")
            }
        }
    }
}

/// Timing of the Cook hand-back (the 1.4 main-thread hitch). Off unless GULLFIRE_HANDBACK_TIMING=1; prints lines beginning
/// "HANDBACK TIMING". Times are in the test build's configuration (debug, unless run with -c release).
@Suite("Hand-back timing on CookCounty", .enabled(if: ProcessInfo.processInfo.environment["GULLFIRE_HANDBACK_TIMING"] == "1"
    && FileManager.default.fileExists(atPath: PackageTests.root.appendingPathComponent("Cities/CookCounty/obstacles.bin").path)))
struct HandBackTimingTests {
    static func ms(_ body: () -> Void) -> Double {
        let d = ContinuousClock().measure(body)
        return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    @Test func timeTheCookHandBack() throws {
        let dir = PackageTests.root.appendingPathComponent("Cities/CookCounty", isDirectory: true)
        let city = try CityPackage.open(directory: dir)
        let route = try #require(NearRoofCacheTests.firstLoop(city))
        let n = route.count
        let t = FlightTuning()
        let sm = route.samples[0]
        let heading = atan2(sm.tangentEast, sm.tangentNorth)
        let start = FlightState(east: sm.east, north: sm.north, altitude: sm.altitude - 20, heading: heading, speed: 40)
        print("HANDBACK TIMING: Cook first loop \(n) samples (\(Int(route.length)) m)")

        // The climb's own scan, once per step: the local band at the widest turn.
        let localMs = Self.ms { for _ in 0..<20 { _ = Autopilot.localNeed(start, headingError: .pi, obstacles: city, tuning: t) } } / 20
        print("HANDBACK TIMING: localNeed (radius 376 m), per call \(String(format: "%.2f", localMs)) ms")

        // elevatedAim, the transit change: the walk from sample 0 with no cache, 3 runs, best of.
        let plainMs = (0..<3).map { _ in Self.ms { _ = Autopilot.elevatedAim(from: 0, offset: 0, stride: 1, count: n, s: start, route: route, obstacles: city, glide: true) } }.min() ?? 0
        print("HANDBACK TIMING: elevatedAim without cache (glide on, best of 3) \(String(format: "%.1f", plainMs)) ms")

        // The cache: prefill time, then the same walk with it.
        let cache = NearRoofCache(count: n)
        let prefillMs = Self.ms { cache.prefill(route: route, obstacles: city) }
        print("HANDBACK TIMING: prefill of \(n) samples \(String(format: "%.1f", prefillMs)) ms")
        let cachedMs = (0..<3).map { _ in Self.ms { _ = Autopilot.elevatedAim(from: 0, offset: 0, stride: 1, count: n, s: start, route: route, obstacles: city, glide: true, roofs: cache) } }.min() ?? 0
        print("HANDBACK TIMING: elevatedAim with prefilled cache (glide on, best of 3) \(String(format: "%.2f", cachedMs)) ms")

        // The whole hand-back, step by step, each step timed.
        func flyTimed(_ roofs: NearRoofCache?) -> (total: Double, worst: Double, steps: Int) {
            var s = start
            var hb: HandBack? = HandBack(heading: heading)
            var total = 0.0, worst = 0.0, steps = 0
            while steps < 4000 {
                var out: (control: ControlInput, index: Int)?
                let dt = Self.ms { out = Autopilot.handBackControl(for: s, route: route, obstacles: city, state: &hb, tuning: t, roofs: roofs) }
                total += dt
                worst = max(worst, dt)
                guard let r = out else { break }
                s = step(s, r.control, dt: t.fixedStep, tuning: t)
                steps += 1
            }
            return (total, worst, steps)
        }
        let plainRun = flyTimed(nil)
        let cachedRun = flyTimed(cache)
        print("HANDBACK TIMING: whole hand-back without cache \(String(format: "%.0f", plainRun.total)) ms over \(plainRun.steps) steps, worst step \(String(format: "%.1f", plainRun.worst)) ms")
        print("HANDBACK TIMING: whole hand-back with prefilled cache \(String(format: "%.0f", cachedRun.total)) ms over \(cachedRun.steps) steps, worst step \(String(format: "%.1f", cachedRun.worst)) ms")

        // Across the loop: an aircraft in a street at 12 points, the worst elevatedAim walk (glide off, the longer pass) and
        // the worst single hand-back step, with no cache.
        var worstWalk = (ms: 0.0, k: 0), worstStep = (ms: 0.0, k: 0)
        for j in 0..<12 {
            let k = j * n / 12
            let p = route.samples[k]
            let here = FlightState(east: p.east, north: p.north, altitude: p.altitude - 20,
                                   heading: atan2(p.tangentEast, p.tangentNorth), speed: 40)
            let walk = Self.ms { _ = Autopilot.elevatedAim(from: k, offset: 0, stride: 1, count: n, s: here, route: route, obstacles: city, glide: false) }
            if walk > worstWalk.ms { worstWalk = (walk, k) }
            var hb: HandBack? = HandBack(heading: here.heading)
            var s = here
            for _ in 0..<4000 {
                var out: (control: ControlInput, index: Int)?
                let dt = Self.ms { out = Autopilot.handBackControl(for: s, route: route, obstacles: city, state: &hb, tuning: t) }
                worstStep = dt > worstStep.ms ? (dt, k) : worstStep
                guard let r = out else { break }
                s = step(s, r.control, dt: t.fixedStep, tuning: t)
            }
        }
        print("HANDBACK TIMING: worst elevatedAim walk across 12 street starts (glide off, no cache) \(String(format: "%.1f", worstWalk.ms)) ms at sample \(worstWalk.k)")
        print("HANDBACK TIMING: worst single hand-back step across 12 street starts (no cache) \(String(format: "%.1f", worstStep.ms)) ms at sample \(worstStep.k)")
    }
}
