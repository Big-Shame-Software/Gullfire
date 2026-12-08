import Foundation
import Testing
import simd
@testable import GullfireKit

/// Spike 3 (1.5 plan): how long the planner's roofline legs take to build, so the app can choose between building a plan as
/// its points are clicked (worst under 500 ms) and building it once the plan is finished. A measurement, not a gate:
/// GULLFIRE_SPIKE3=1 runs it, on the packages named by GULLFIRE_SPIKE3_DIRS (colon-separated; Cook alone by default).
/// It prints one SPIKE3 line per plan and a SPIKE3SUM line per map. Run it in release for the numbers that matter:
///     GULLFIRE_SPIKE3=1 swift test -c release -Xswiftc -enable-testing --filter PlannerSpikeTests
@Suite("Spike 3: planner leg build time", .enabled(if: ProcessInfo.processInfo.environment["GULLFIRE_SPIKE3"] == "1"))
struct PlannerSpikeTests {
    private struct Mix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    private static func ms(_ block: () -> Void) -> Double {
        let t0 = DispatchTime.now().uptimeNanoseconds
        block()
        return Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
    }

    private static func pct(_ v: [Double], _ p: Double) -> Double {
        let s = v.sorted()
        return s.isEmpty ? 0 : s[min(s.count - 1, Int((Double(s.count - 1) * p).rounded()))]
    }

    @Test func legBuildTimes() throws {
        let dirs = (ProcessInfo.processInfo.environment["GULLFIRE_SPIKE3_DIRS"]
                    ?? PackageTests.root.appendingPathComponent("Cities/CookCounty").path).split(separator: ":").map { URL(fileURLWithPath: String($0), isDirectory: true) }
        let plansPerSize = Int(ProcessInfo.processInfo.environment["GULLFIRE_SPIKE3_PLANS"] ?? "") ?? 5
        for dir in dirs {
            let city = try CityPackage.open(directory: dir)
            let e = city.manifest.extentM
            let map = dir.lastPathComponent
            let inset = 500.0
            var rng = Mix(state: 15)
            func point() -> SIMD2<Double> {
                SIMD2(Double.random(in: (e.minEast + inset)...(e.maxEast - inset), using: &rng),
                      Double.random(in: (e.minNorth + inset)...(e.maxNorth - inset), using: &rng))
            }
            let memStart = Self.footprintMB()
            var memPeak = memStart
            var legMs: [Double] = [], legKm: [Double] = [], wholeMs: [Double] = []
            var legFails: [String: Int] = [:]
            for size in 2...10 {
                for k in 0..<plansPerSize {
                    let start = point()
                    let pts = (0..<size).map { _ in point() }
                    let state = FlightState(east: start.x, north: start.y, altitude: 300, heading: 0, speed: 40)
                    // Each leg on its own, from the point before it (the cost of adding one point to a plan).
                    var from = start
                    var worstLeg = 0.0
                    for p in pts {
                        let s = FlightState(east: from.x, north: from.y, altitude: 300, heading: 0, speed: 40)
                        var made: Result<Route, PlannedFlight.PlanFailure> = .failure(.noLeg)
                        let t = Self.ms { made = PlannedFlight.plan(from: s, points: [p], obstacles: city, extent: e) }
                        legMs.append(t); legKm.append(simd_distance(from, p) / 1000); worstLeg = max(worstLeg, t)
                        if case .failure(let f) = made { legFails["\(f)", default: 0] += 1 }
                        from = p
                        memPeak = max(memPeak, Self.footprintMB())
                    }
                    // The whole plan from the aircraft (what a rebuild after an edit costs).
                    var whole: Result<Route, PlannedFlight.PlanFailure> = .failure(.noLeg)
                    let tw = Self.ms { whole = PlannedFlight.plan(from: state, points: pts, obstacles: city, extent: e) }
                    wholeMs.append(tw)
                    memPeak = max(memPeak, Self.footprintMB())
                    let length = (try? whole.get())?.length ?? 0
                    print(String(format: "SPIKE3 map=%@ points=%d plan=%d wholeMs=%.1f worstLegMs=%.1f lengthKm=%.1f result=%@",
                                 map, size, k, tw, worstLeg, length / 1000, { if case .failure(let f) = whole { return "\(f)" } else { return "ok" } }()))
                }
            }
            let perKm = zip(legMs, legKm).map { $0 / max($1, 0.01) }
            print(String(format: "SPIKE3SUM map=%@ legs=%d legMedianMs=%.1f legP95Ms=%.1f legWorstMs=%.1f legMedianKm=%.1f legWorstKm=%.1f msPerKmMedian=%.2f wholeMedianMs=%.1f wholeWorstMs=%.1f legFailures=%@ footprintStartMB=%.0f peakMB=%.0f",
                         map, legMs.count, Self.pct(legMs, 0.5), Self.pct(legMs, 0.95), legMs.max() ?? 0, Self.pct(legKm, 0.5), legKm.max() ?? 0,
                         Self.pct(perKm, 0.5), Self.pct(wholeMs, 0.5), wholeMs.max() ?? 0, legFails.description, memStart, memPeak))
        }
    }
}
