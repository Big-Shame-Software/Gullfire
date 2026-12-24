import Darwin
import Foundation
import QuartzCore
import Testing
import simd
@testable import GullfireKit

/// Headless cost of one terrain package (TM5): open times, memory and GPU frame time, through the same calls the app makes
/// (`StartPreview.load` and `CityPackage.openMap` for the start screen; `Renderer(city:)`, the draw-distance policy and the
/// corner map's `TerrainMapData.read` for a flight). No window is opened. Gated: `GULLFIRE_TERRAIN_MEASURE=<package folder>`.
/// Run one map per process, so the memory peak is that map's:
///     env GULLFIRE_TERRAIN_MEASURE=$PWD/Cities/GrandCanyon swift test --filter TerrainMeasureTests
/// It prints `MEASURE` lines; it fails only when a step throws.
@Suite("Terrain measure", .serialized, .enabled(if: ProcessInfo.processInfo.environment["GULLFIRE_TERRAIN_MEASURE"] != nil))
struct TerrainMeasureTests {
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    static func peakMB() -> Double {
        var usage = rusage_info_v4()
        let kr = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return kr == 0 ? Double(usage.ri_lifetime_max_phys_footprint) / 1_048_576 : -1
    }

    static func timed<T>(_ body: () throws -> T) rethrows -> (T, Double) {
        let t0 = CACurrentMediaTime()
        let v = try body()
        return (v, (CACurrentMediaTime() - t0) * 1000)
    }

    static func stats(_ ms: [Double]) -> String {
        let s = ms.sorted()
        func at(_ q: Double) -> Double { s[min(s.count - 1, Int(q * Double(s.count - 1)))] }
        return String(format: "n=%d median=%.2f p95=%.2f max=%.2f over16.7=%d", s.count, at(0.5), at(0.95), s.last ?? 0,
                      s.filter { $0 > 16.7 }.count)
    }

    @Test("open times, memory and GPU frame time")
    func measure() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["GULLFIRE_TERRAIN_MEASURE"]!, isDirectory: true)
        let name = dir.lastPathComponent
        var out: [String] = []
        func line(_ s: String) { out.append("MEASURE \(name) \(s)"); print("MEASURE \(name) \(s)") }
        line(String(format: "footprint at start %.0f MB", Self.footprintMB()))

        // The start screen: the preview, then the package (AppModel.startMapChanged does both off the main thread).
        let (_, previewMs) = try Self.timed { try StartPreview.load(directory: dir) }
        let (city, openMs) = try Self.timed { try CityPackage.openMap(directory: dir) }
        line(String(format: "start screen: StartPreview.load %.1f ms, openMap %.1f ms; footprint %.0f MB", previewMs, openMs, Self.footprintMB()))

        // A flight: the renderer at 2560 x 1440 (a 1280 x 720 window at 2x), the draw distance as the app sets it, the corner map's data.
        let (renderer, rendererMs) = try Self.timed { try Renderer(city: city, width: 2560, height: 1440) }
        let segments = city.manifest.segmentCount
        renderer.drawDistance = DrawDistancePolicy.terrainDistance(segments: segments)
        let (mapData, mapMs) = Self.timed { TerrainMapData.read(city) }
        line(String(format: "flight: Renderer.init %.1f ms, TerrainMapData.read %.1f ms (%d + %d segments, %d dots); footprint %.0f MB",
                    rendererMs, mapMs, mapData.contour.count, mapData.index.count, mapData.dots.count, Self.footprintMB()))
        line("draw distance: segments \(segments) (rule: over \(DrawDistancePolicy.segments)), drawDistance \(renderer.drawDistance.map { "\($0) m" } ?? "none (exempt)")")
        for m in renderer.startupTimes { line(String(format: "renderer milestone %@ at %.1f ms", m.name, m.t * 1000)) }

        let e = city.manifest.extentM
        func ground(_ east: Double, _ north: Double) -> Double { Double(city.obstacleHeight(east: east, north: north)) }
        var chase = ChaseCamera()
        func cameraAt(_ east: Double, _ north: Double, _ altitude: Double, _ heading: Double) -> Camera {
            chase = ChaseCamera()
            return chase.update(FlightState(east: east, north: north, altitude: altitude, heading: heading,
                                            speed: 85 * FlightTuning.knotsToMetresPerSecond), dt: 0, reduceMotion: false)
        }

        // The low path: the lowest ground across each north-south line (every 100 m east, 2 km in from the edges), smoothed,
        // flown 300 m above it heading east. On Grand Canyon that is the inner canyon and the river.
        var low: [(e: Double, n: Double, h: Double)] = []
        let margin = 2000.0
        for east in stride(from: e.minEast + margin, through: e.maxEast - margin, by: 100) {
            var best = (n: 0.0, h: Double.infinity)
            for north in stride(from: e.minNorth + margin, through: e.maxNorth - margin, by: 60) {
                let h = ground(east, north)
                if h < best.h { best = (north, h) }
            }
            low.append((east, best.n, best.h))
        }
        let k = 10
        let path: [(e: Double, n: Double, h: Double)] = low.indices.map { i in
            let a = max(0, i - k), b = min(low.count - 1, i + k)
            let ns = low[a...b].map(\.n).sorted()
            let n = ns[ns.count / 2]
            return (low[i].e, n, ground(low[i].e, n))
        }
        var views: [(String, [Camera])] = []
        views.append(("low path, 300 m over the lowest ground, heading east", path.indices.map { i in
            let j = min(path.count - 1, i + 5)
            let heading = atan2(path[j].e - path[i].e, path[j].n - path[i].n)
            return cameraAt(path[i].e, path[i].n, path[i].h + 300, heading.isFinite ? heading : Double.pi / 2)
        }))
        // High: 1000 m over the highest ground anywhere, circling the map's middle at half its size, looking along the heading.
        let top = Double(city.manifest.heightRange?.max ?? 0) + 1000
        let cx = 0.5 * (e.minEast + e.maxEast), cn = 0.5 * (e.minNorth + e.maxNorth), rad = 0.25 * (e.maxEast - e.minEast)
        views.append(("high circle, 1000 m over the highest ground", (0..<240).map { i in
            let a = Double(i) / 240 * 2 * Double.pi
            return cameraAt(cx + rad * sin(a), cn + rad * cos(a), top, a + Double.pi / 2)
        }))

        _ = try renderer.render(camera: views[0].1[0], palette: .standard)      // first frame: pipelines and buffers warm
        for (label, cams) in views {
            var gpu: [Double] = []
            var wall: [Double] = []
            for c in cams {
                let (s, ms) = try Self.timed { try renderer.render(camera: c, palette: .standard) }
                gpu.append(s * 1000)
                wall.append(ms)
            }
            line("\(label): GPU ms \(Self.stats(gpu)); wall ms (encode + wait) \(Self.stats(wall)); last segments drawn \(renderer.lastSegmentsDrawn)")
        }
        line(String(format: "footprint at end %.0f MB, lifetime peak %.0f MB", Self.footprintMB(), Self.peakMB()))
        if let outFile = ProcessInfo.processInfo.environment["GULLFIRE_TERRAIN_MEASURE_OUT"] {
            try (out.joined(separator: "\n") + "\n").write(toFile: outFile, atomically: true, encoding: .utf8)
        }
    }
}
