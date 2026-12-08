import Foundation
import Testing
@testable import GullfireKit

/// Key-step feel on the real simulator (chunk C3, phase 1). A measurement, not a gate: it flies scripted key holds
/// (W S A D) on Chicago with the real `step`, avoidance, boundary guard and chase camera, and prints one FEEL line per step.
/// Off unless the variable is set:
///
///     GULLFIRE_FEEL=1 swift test --filter ManualFeelTests
///
/// Optional: GULLFIRE_FEEL_LABEL (text on every line), GULLFIRE_FEEL_ALTS (comma list of start altitudes in metres, default
/// 800 = clear of every roof), GULLFIRE_FEEL_HOLDS (comma list of hold times in seconds, default 0.5,1,2,4), and for scratch
/// experiments the tuning overrides GULLFIRE_FEEL_BANKTC, GULLFIRE_FEEL_PITCHTC, GULLFIRE_FEEL_ROLLLIMIT_DEG,
/// GULLFIRE_FEEL_PITCHLIMIT_DEG and GULLFIRE_FEEL_NOCAMERA (camera roll equals 0.7 x bank with no filter).
@Suite("Manual feel")
struct ManualFeelTests {
    static var enabled: Bool {
        ProcessInfo.processInfo.environment["GULLFIRE_FEEL"] != nil && PackageTests.built
    }

    /// The key mapping of `InputState.control(dt:)` in App/FlightInput.swift, copied here because the kit tests cannot import the app:
    /// pitch = S minus W, roll = D minus A, yaw = E minus Q, each 0 or 1 (no ramp, no smoothing). Throttle is held at 0.5 here.
    static func control(held: Set<String>) -> ControlInput {
        var c = ControlInput()
        c.pitch = (held.contains("s") ? 1 : 0) - (held.contains("w") ? 1 : 0)
        c.roll = (held.contains("d") ? 1 : 0) - (held.contains("a") ? 1 : 0)
        c.yaw = (held.contains("e") ? 1 : 0) - (held.contains("q") ? 1 : 0)
        c.throttle = 0.5
        return hand(c)
    }

    struct Result {
        var peak = 0.0, overshoot = 0.0, signChanges = 0, settle = 0.0, t50 = 0.0
        var headingCoast = 0.0, altCoast = 0.0, camPeak = 0.0, camOvershoot = 0.0, camSettle = 0.0
        var avoidFrames = 0
    }


    /// Scratch tuning overrides, read from the environment; nothing changes unless a variable is set.
    static func tune(_ t: inout FlightTuning) {
        if let v = num("GULLFIRE_FEEL_BANKTC") { t.bankTimeConstant = v }
        if let v = num("GULLFIRE_FEEL_PITCHTC") { t.pitchTimeConstant = v }
        if let v = num("GULLFIRE_FEEL_ROLLLIMIT_DEG") { t.rollLimit = v * .pi / 180 }
        if let v = num("GULLFIRE_FEEL_PITCHLIMIT_DEG") { t.pitchLimit = v * .pi / 180 }
        if let v = num("GULLFIRE_FEEL_MBANKTC") { t.manualBankTimeConstant = v }
        if let v = num("GULLFIRE_FEEL_MPITCHTC") { t.manualPitchTimeConstant = v }
        if let v = num("GULLFIRE_FEEL_APRATE") { t.autopilotRollRate = v }
        if let v = num("GULLFIRE_FEEL_BLEND") { t.boundaryBlendTime = v }
        if let v = num("GULLFIRE_FEEL_RELEASE") { t.boundaryRelease = v }
        if let m = num("GULLFIRE_FEEL_MARGIN") { t.boundaryMargin = m }
    }

    /// What `Pilot.blended` does to a hand-flown control in manual mode (GULLFIRE_FEEL_MANUAL=0 skips the manual response, for "before" runs).
    static func hand(_ c: ControlInput) -> ControlInput {
        var c = c
        if env("GULLFIRE_FEEL_MANUAL") == "0" { return c }
        c = Pilot(mode: .manual).blended(manual: c, auto: ControlInput())
        return c
    }

    static func env(_ k: String) -> String? { ProcessInfo.processInfo.environment[k] }
    static func num(_ k: String) -> Double? { env(k).flatMap(Double.init) }

    /// Flies one step: 1 s hands off, `hold` s with `key` down, then 15 s hands off. Frames of 1/60 s, as the app's display link.
    static func fly(key: String, hold: Double, altitude: Double, city: CityPackage) -> Result {
        var tuning = FlightTuning()
        tune(&tuning)
        let noCamera = env("GULLFIRE_FEEL_NOCAMERA") != nil
        let speed = tuning.speedMin + 0.5 * tuning.speedRange
        var sim = Simulation(start: FlightState(east: 0, north: 0, altitude: altitude, heading: 0, speed: speed), tuning: tuning)
        var camera = ChaseCamera()
        let extent = city.manifest.extentM
        let frame = 1.0 / 60
        let lead = 1.0, tail = key.hasPrefix("m") ? 30.0 : 15.0
        let frames = Int((lead + hold + tail) / frame)
        let pressFrame = Int((lead / frame).rounded()), releaseFrame = Int(((lead + hold) / frame).rounded())

        // Keys a d s w; or the mouse: "mr" / "ml" move the pointer right / left (roll), "mu" / "md" pull back / push forward (pitch up / down),
        // 2 points a frame (120 points a second) while "held", through MouseFlight exactly as InputState feeds it.
        let mouseKey = key.hasPrefix("m")
        let roll = key == "a" || key == "d" || key == "mr" || key == "ml"
        let sign: Double = (key == "d" || key == "s" || key == "mr" || key == "mu") ? 1 : -1
        var mouse = MouseFlight()
        var x: [Double] = [], cam: [Double] = [], heading: [Double] = [], alt: [Double] = []
        var avoid = 0
        for f in 0..<frames {
            let down = f >= pressFrame && f < releaseFrame
            let held: Set<String> = (down && !mouseKey) ? [key] : []
            var c = control(held: held)
            if mouseKey {
                let dx = down && roll ? 2.0 * sign : 0, dy = down && !roll ? 2.0 * sign : 0
                let m = mouse.update(deltaX: dx, deltaY: dy, wheel: 0, dt: frame)
                c.roll = min(max(c.roll + m.roll, -1), 1)
                c.pitch = min(max(c.pitch + m.pitch, -1), 1)
                c = hand(c)
            }
            sim.advance(by: frame, control: c, obstacles: city, extent: extent)
            if sim.proximityWarning || sim.boundaryWarning { avoid += 1 }
            let s = sim.current
            _ = camera.update(s, dt: frame, reduceMotion: false)
            x.append((roll ? s.bank : s.pitch) * 180 / .pi * sign)
            cam.append((noCamera ? s.bank * 0.7 : camera.roll) * 180 / .pi * sign)
            heading.append(s.heading)
            alt.append(s.altitude)
        }
        var r = Result()
        r.avoidFrames = avoid
        let end = x.count - 1
        let rest = x[end]
        r.peak = x.max() ?? 0
        r.overshoot = max(0, rest - (x[releaseFrame...].min() ?? rest))
        // Sign changes of the rate after release, ignoring rates under 0.2 deg/s.
        var last = 0.0
        for k in (releaseFrame + 1)...end {
            let rate = (x[k] - x[k - 1]) / frame
            guard abs(rate) >= 0.2 else { continue }
            if last != 0, rate.sign != last.sign { r.signChanges += 1 }
            last = rate
        }
        func settle(_ v: [Double], within: Double) -> Double {
            let f = v[end]
            var lastOut = releaseFrame - 1
            for k in releaseFrame...end where abs(v[k] - f) >= within { lastOut = k }
            return Double(lastOut - (releaseFrame - 1)) * frame
        }
        r.settle = settle(x, within: 2)
        // Time for the attitude to fall to half its release value (a measure of the lag the pilot feels).
        let atRelease = x[releaseFrame]
        r.t50 = Double((releaseFrame...end).first { abs(x[$0] - rest) <= abs(atRelease - rest) / 2 }.map { $0 - releaseFrame } ?? 0) * frame
        r.headingCoast = abs(wrapPi(heading[end] - heading[releaseFrame])) * 180 / .pi
        r.altCoast = alt[end] - alt[releaseFrame]
        r.camPeak = cam.max() ?? 0
        r.camOvershoot = max(0, cam[end] - (cam[releaseFrame...].min() ?? cam[end]))
        r.camSettle = settle(cam, within: 2)
        return r
    }


    /// A scripted pilot who wants a change and holds the key until he sees it. He sees the state `reaction` seconds late and lets the
    /// key go the moment the seen change reaches the wish. Returns the change that was finally made (degrees of heading for
    /// a roll key, metres of altitude for a pitch key) once the aircraft has settled, so the overshoot is that minus the wish.
    static func capture(key: String, wish: Double, reaction: Double, altitude: Double, city: CityPackage) -> (made: Double, released: Double) {
        var tuning = FlightTuning()
        tune(&tuning)
        let speed = tuning.speedMin + 0.5 * tuning.speedRange
        var sim = Simulation(start: FlightState(east: 0, north: 0, altitude: altitude, heading: 0, speed: speed), tuning: tuning)
        let extent = city.manifest.extentM
        let frame = 1.0 / 60
        let roll = key == "a" || key == "d"
        let sign: Double = (key == "d" || key == "s") ? 1 : -1
        let lag = Int((reaction / frame).rounded())
        var seen: [Double] = []   // the change so far, per frame
        var releasedAt: Int?
        let h0 = 0.0, a0 = altitude
        for f in 0..<Int(25 / frame) {
            let down = f >= 60 && releasedAt == nil
            sim.advance(by: frame, control: control(held: down ? [key] : []), obstacles: city, extent: extent)
            let s = sim.current
            let change = roll ? wrapPi(s.heading - h0) * 180 / .pi * sign : (s.altitude - a0) * sign
            seen.append(change)
            if down, f - lag >= 60, seen[f - lag] >= wish { releasedAt = f }
        }
        return (seen.last ?? 0, releasedAt.map { seen[$0] } ?? 0)
    }

    @Test(.enabled(if: ManualFeelTests.enabled)) func keyStepReport() throws {
        let city = try CityPackage.open(directory: PackageTests.chicago)
        let label = Self.env("GULLFIRE_FEEL_LABEL") ?? "tree"
        let alts = (Self.env("GULLFIRE_FEEL_ALTS") ?? "800").split(separator: ",").compactMap { Double($0) }
        let holds = (Self.env("GULLFIRE_FEEL_HOLDS") ?? "0.5,1,2,4").split(separator: ",").compactMap { Double($0) }
        func f(_ x: Double, _ d: Int = 2) -> String { String(format: "%.\(d)f", x) }
        for alt in alts {
            for key in (Self.env("GULLFIRE_FEEL_KEYS") ?? "d,a,s,w").split(separator: ",").map(String.init) {
                for hold in holds {
                    let r = Self.fly(key: key, hold: hold, altitude: alt, city: city)
                    let axis = (key == "a" || key == "d" || key == "mr" || key == "ml") ? "roll" : "pitch"
                    print("FEEL \(label) axis=\(axis) key=\(key) hold=\(f(hold, 1))s alt=\(f(alt, 0)) peak=\(f(r.peak, 1)) overshoot=\(f(r.overshoot)) signchanges=\(r.signChanges) settle2deg=\(f(r.settle)) t50=\(f(r.t50)) headingCoast=\(f(r.headingCoast, 1)) altCoast=\(f(r.altCoast, 1)) camPeak=\(f(r.camPeak, 1)) camOvershoot=\(f(r.camOvershoot)) camSettle=\(f(r.camSettle)) guardFrames=\(r.avoidFrames)")
                }
            }
        }

        // The scripted pilot: hold the key until the change he sees reaches the wish, seeing it `reaction` s late.
        for key in ["d", "s"] {
            let wishes: [Double] = key == "d" ? [10, 30, 90] : [15, 40]
            for wish in wishes {
                for reaction in [0.0, 0.2, 0.4] {
                    let r = Self.capture(key: key, wish: wish, reaction: reaction, altitude: alts[0], city: city)
                    let unit = key == "d" ? "deg heading" : "m altitude"
                    print("CAPTURE \(label) key=\(key) wish=\(f(wish, 0)) \(unit) reaction=\(f(reaction, 1))s releasedAt=\(f(r.released, 1)) made=\(f(r.made, 1)) overshoot=\(f(r.made - wish, 1))")
                }
            }
        }
    }

    // MARK: Turnaround roll (measurement only)

    /// GULLFIRE_FEEL_TURN=1: flies Scenic and River once round (one lap plus a little) on each package named by GULLFIRE_FEEL_DIRS
    /// (colon-separated folders, default Chicago) with `flyLap` (the same simulator and autopilot as `Smoothness.fly`, routes as shipped; with
/// no scratch switch set its numbers match SmoothnessTests' ROLL lines),
    /// and prints one TURN line for every roll-rate cluster over 25 deg/s: where, the peak rate (over 0.1 s samples, as SmoothnessTests
    /// measures it), the bank and the autopilot's commanded bank at the peak, seconds above 25 deg/s, and what the route is doing there.
    /// GULLFIRE_FEEL_TRACE=<map>:<route> also prints a TRACE line for every sample within 2.5 s of that route's worst peak.
    /// GULLFIRE_FEEL_SMOOTH=1: the SmoothnessTests report (same `Smoothness.fly`, same SMOOTH line) over every route of every package in
    /// GULLFIRE_FEEL_DIRS, for packages where SmoothnessTests cannot run (it stops at the first package with no street graph, because
    /// it requires an endless loop). Streets and engine seeds are flown where the package has them. Adds a CLEAR line per flight: the
    /// lowest height above the obstacle under the aircraft at the 0.1 s samples, and the number of samples with a nudge.
    /// GULLFIRE_SMOOTH_SECONDS sets the length (default 420), as in SmoothnessTests.
    static var smoothEnabled: Bool { ProcessInfo.processInfo.environment["GULLFIRE_FEEL_SMOOTH"] != nil }

    @Test(.enabled(if: ManualFeelTests.smoothEnabled)) func smoothAllReport() throws {
        let seconds = Self.num("GULLFIRE_SMOOTH_SECONDS") ?? 420
        let dirs = (Self.env("GULLFIRE_FEEL_DIRS") ?? PackageTests.chicago.path).split(separator: ":").map { URL(fileURLWithPath: String($0), isDirectory: true) }
        func f2(_ x: Double) -> String { String(format: "%.2f", x) }
        func f1(_ x: Double) -> String { String(format: "%.1f", x) }
        for dir in dirs {
            let city = try CityPackage.open(directory: dir)
            let routes = dir.appendingPathComponent("routes", isDirectory: true)
            let tag = dir.lastPathComponent + " "
            var flights: [(name: String, route: Route)] = []
            for kind in ["scenic", "river"] where FileManager.default.fileExists(atPath: routes.appendingPathComponent("\(kind).json").path) {
                flights.append((tag + kind, try Route.load(routes.appendingPathComponent("\(kind).json"))))
            }
            for n in 1...6 where FileManager.default.fileExists(atPath: routes.appendingPathComponent("street-\(n).json").path) {
                flights.append((tag + "street-\(n)", try Route.load(routes.appendingPathComponent("street-\(n).json")).preparedIfStreet(obstacles: city)))
            }
            for seed in 1...6 {
                guard var endless = EndlessFlight(city: city, seed: UInt64(seed)), let loop = endless.nextLoop() else { continue }
                flights.append((tag + "engine seed \(seed)", loop.route))
            }
            for fl in flights {
                var tu = FlightTuning()
                Self.tune(&tu)
                let r = Smoothness.fly(name: fl.name, route: fl.route, city: city, tuning: tu, seconds: seconds)
                func count(_ c: Smoothness.Cause) -> Int { r.spikes.filter { $0.cause == c }.count }
                print("SMOOTH \(fl.name) | az p50 \(f2(r.azP50)) p95 \(f2(r.azP95)) p99 \(f2(r.azP99)) max \(f2(r.azMax)) | pitch rate p95 \(f1(r.pitchRateP95)) max \(f1(r.pitchRateMax)) | roll rate p95 \(f1(r.rollRateP95)) p99 \(f1(r.rollRateP99)) max \(f1(r.rollRateMax)) | spikes \(r.spikes.count) (avoidance \(count(.avoidance)), boundary \(count(.boundary)), nudge \(count(.nudge)), clamp \(count(.clamp)), seam \(count(.seam)), none \(count(.none))) | start artefacts \(r.startSpikes.count)")
                let low = r.samples.map { $0.altitude - Double(city.height(east: $0.east, north: $0.north)) }.min() ?? 0
                print("CLEAR \(fl.name) minHeightAboveObstacle=\(f1(low)) nudgeSamples=\(r.samples.filter { $0.nudged }.count)")
            }
        }
    }

    static var turnEnabled: Bool {
        ProcessInfo.processInfo.environment["GULLFIRE_FEEL_TURN"] != nil
    }


    /// `Smoothness.fly` with scratch switches that change nothing unless set: GULLFIRE_FEEL_MARGIN (boundary guard margin, metres; 0 turns
    /// the guard off) and GULLFIRE_FEEL_SLEW (the most the autopilot's roll command may change per second, in units of full roll, applied
    /// here in the test only, to show what a limit in the autopilot would do). With neither set it is the same flight as `Smoothness.fly`.
    static func flyLap(name: String, route: Route, city: CityPackage, seconds: Double) -> Smoothness.Report {
        var t = FlightTuning()
        tune(&t)
        let a = route.samples[0], b = route.samples[1]
        let start = FlightState(east: a.east, north: a.north, altitude: a.altitude,
                                heading: atan2(b.east - a.east, b.north - a.north), speed: a.speed)
        var sim = Simulation(start: start, tuning: t)
        var hint: Int? = 0
        var lastIdx = 0
        var nudgesSeen = sim.nudges
        var lastCmd = ControlInput()
        var samples: [Smoothness.Sample] = []
        let every = Int((Smoothness.sampleInterval / t.fixedStep).rounded())
        let extent = city.manifest.extentM
        let total = Int((seconds / t.fixedStep).rounded())
        for step in 1...max(1, total) {
            sim.advance(by: t.fixedStep, obstacles: city, extent: extent) { s, _ in
                let r = Autopilot.control(for: s, route: route, hint: hint, tuning: t)
                hint = r.index
                lastIdx = r.index
                lastCmd = r.control
                return r.control
            }
            if step % every == 0 {
                let s = sim.current
                samples.append(Smoothness.Sample(t: Double(step) * t.fixedStep, altitude: s.altitude,
                                                 pitchDeg: s.pitch * 180 / .pi, bankDeg: s.bank * 180 / .pi,
                                                 routeIndex: lastIdx, avoidance: sim.proximityWarning, boundary: sim.boundaryWarning,
                                                 nudged: sim.nudges > nudgesSeen,
                                                 clamped: abs(s.altitude - t.floor) < 0.5 || abs(s.altitude - t.ceiling) < 0.5,
                                                 east: s.east, north: s.north, speed: s.speed,
                                                 commandedPitchDeg: lastCmd.pitch * t.pitchLimit * 180 / .pi,
                                                 commandedBankDeg: lastCmd.roll * t.rollLimit * 180 / .pi,
                                                 speedLimit: nil))
                nudgesSeen = sim.nudges
            }
        }
        return Smoothness.analyze(name: name, samples: samples, dt: Smoothness.sampleInterval, routeCount: route.count)
    }

    @Test(.enabled(if: ManualFeelTests.turnEnabled)) func turnaroundReport() throws {
        let dirs = (Self.env("GULLFIRE_FEEL_DIRS") ?? PackageTests.chicago.path).split(separator: ":").map { URL(fileURLWithPath: String($0), isDirectory: true) }
        func f(_ x: Double, _ d: Int = 1) -> String { String(format: "%.\(d)f", x) }
        for dir in dirs {
            let map = dir.lastPathComponent
            let city = try CityPackage.open(directory: dir)
            for kind in ["scenic", "river"] {
                let url = dir.appendingPathComponent("routes/\(kind).json")
                guard FileManager.default.fileExists(atPath: url.path) else { print("TURN map=\(map) route=\(kind) MISSING"); continue }
                let route = try Route.load(url)
                var lap = 0.0
                for sm in route.samples { lap += route.spacing / max(sm.speed, 5) }
                let seconds = lap * 1.05 + 20
                let rep = Self.flyLap(name: "\(map) \(kind)", route: route, city: city, seconds: seconds)
                let dt = Smoothness.sampleInterval
                let sa = rep.samples
                var rate: [Double] = [0]
                for i in 1..<sa.count { rate.append(abs(sa[i].bankDeg - sa[i - 1].bankDeg) / dt) }
                var cmdRate: [Double] = [0]
                for i in 1..<sa.count { cmdRate.append(abs(sa[i].commandedBankDeg - sa[i - 1].commandedBankDeg) / dt) }
                // Clusters of samples over 25 deg/s, merged when less than 1 s apart. The first 5 s are the start-up artefact.
                var clusters: [[Int]] = []
                for i in 0..<sa.count where rate[i] > 25 && sa[i].t > 5 {
                    if let last = clusters.last?.last, Double(i - last) * dt < 1.0 { clusters[clusters.count - 1].append(i) } else { clusters.append([i]) }
                }
                let worstAll = rate.enumerated().filter { sa[$0.offset].t > 5 }.max { $0.element < $1.element }
                let ex = city.manifest.extentM
                let edgeDist = sa.map { min(min($0.east - ex.minEast, ex.maxEast - $0.east), min($0.north - ex.minNorth, ex.maxNorth - $0.north)) }
                print("EDGE map=\(map) route=\(kind) closestApproachM=\(f(edgeDist.min() ?? 0)) secondsWithin2mOfEdge=\(f(Double(edgeDist.filter { $0 < 2 }.count) * dt)) secondsOutside=\(f(Double(edgeDist.filter { $0 < 0 }.count) * dt))")
                print("TURNSUM map=\(map) route=\(kind) lapSeconds=\(f(lap, 0)) flown=\(f(seconds, 0)) waypoints=\(route.waypoints.count) samples=\(route.count) maxRollRate=\(f(worstAll?.element ?? 0)) secondsOver25=\(f(Double(clusters.reduce(0) { $0 + $1.count }) * dt)) clusters=\(clusters.count) nudges=\(sa.filter { $0.nudged }.count) avoidSamples=\(sa.filter { $0.avoidance }.count) boundarySamples=\(sa.filter { $0.boundary }.count)")
                for c in clusters.sorted(by: { (rate[$0.max { rate[$0] < rate[$1] }!]) > (rate[$1.max { rate[$0] < rate[$1] }!]) }).prefix(6) {
                    let k = c.max { rate[$0] < rate[$1] }!
                    let sm = sa[k]
                    let idx = sm.routeIndex
                    let r = route.samples[idx]
                    // Heading change of the route over the 100 m either side of this sample, and the tightest radius within 100 m.
                    func hd(_ i: Int) -> Double { atan2(route.samples[route.wrap(i)].tangentEast, route.samples[route.wrap(i)].tangentNorth) }
                    let turn = abs(wrapPi(hd(idx + 10) - hd(idx - 10))) * 180 / .pi
                    var tight = Double.infinity
                    for j in -10...10 { tight = min(tight, route.samples[route.wrap(idx + j)].radius) }
                    print("TURN map=\(map) route=\(kind) E=\(f(sm.east, 0)) N=\(f(sm.north, 0)) t=\(f(sm.t)) peak=\(f(rate[k])) bank=\(f(sm.bankDeg)) cmdBank=\(f(sm.commandedBankDeg)) cmdBankRatePeak=\(f(c.map { cmdRate[$0] }.max() ?? 0)) over25=\(f(Double(c.count) * dt)) idx=\(idx)/\(route.count) routeTurn200m=\(f(turn, 0))deg minRadius200m=\(f(tight, 0)) speed=\(f(sm.speed)) targetSpeed=\(f(r.speed)) avoid=\(c.contains { sa[$0].avoidance }) boundary=\(c.contains { sa[$0].boundary }) nudge=\(c.contains { sa[$0].nudged })")
                }
                if let want = Self.env("GULLFIRE_FEEL_TRACE"), want.split(separator: ",").contains(where: { $0 == "\(map):\(kind)" }), let w = worstAll {
                    for i in max(0, w.offset - 25)...min(sa.count - 1, w.offset + 25) {
                        let sm = sa[i]
                        print("TRACE map=\(map) route=\(kind) t=\(f(sm.t)) E=\(f(sm.east, 0)) N=\(f(sm.north, 0)) bank=\(f(sm.bankDeg)) cmdBank=\(f(sm.commandedBankDeg)) rate=\(f(rate[i])) guard=\(sm.boundary) avoid=\(sm.avoidance) idx=\(sm.routeIndex) speed=\(f(sm.speed))")
                    }
                }
            }
        }
    }
}
