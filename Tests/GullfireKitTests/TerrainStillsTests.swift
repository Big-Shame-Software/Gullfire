import Foundation
import Metal
import Testing
import simd
@testable import GullfireKit

/// Stills of a real terrain package (E7 against E8 for the dots; the owner chose E7 for the 3D view, D-0094). Gated: needs `GULLFIRE_TERRAIN_STILLS_DIR`
/// (an existing or new folder) and `GULLFIRE_TERRAIN_PACKAGE` (a terrain package's folder).
@Suite("Terrain stills", .serialized, .enabled(if: StillsGate.on))
struct TerrainStillsTests {
    @Test("valley, range and map stills")
    func stills() throws {
        let env = ProcessInfo.processInfo.environment
        let out = URL(fileURLWithPath: env["GULLFIRE_TERRAIN_STILLS_DIR"]!, isDirectory: true)
        let package = try CityPackage.openTerrain(directory: URL(fileURLWithPath: env["GULLFIRE_TERRAIN_PACKAGE"]!, isDirectory: true))
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let (w, h) = (2560, 1440)
        let e = package.manifest.extentM
        func ground(_ east: Double, _ north: Double) -> Double { Double(package.obstacleHeight(east: east, north: north)) }
        var log: [String] = ["package \(package.manifest.name): east \(e.minEast)...\(e.maxEast), north \(e.minNorth)...\(e.maxNorth)"]

        // The valley: the lowest point (searched on a 100 m grid, 1500 m in from the edge) with ground at least 150 m higher
        // 500 m away on both sides across one of four axes. The aircraft flies along that axis, 100 m above the floor, in the
        // direction whose next kilometre is lower.
        var best: (e: Double, n: Double, h: Double, axis: Double)?
        let margin = min(1500, 0.25 * min(e.maxEast - e.minEast, e.maxNorth - e.minNorth))
        for east in stride(from: e.minEast + margin, through: e.maxEast - margin, by: 100) {
            for north in stride(from: e.minNorth + margin, through: e.maxNorth - margin, by: 100) {
                let here = ground(east, north)
                if let b = best, here >= b.h { continue }
                for k in 0..<4 {
                    let across = Double(k) * Double.pi / 4   // direction across the valley
                    let dx = sin(across) * 500, dn = cos(across) * 500
                    if ground(east + dx, north + dn) >= here + 150, ground(east - dx, north - dn) >= here + 150 {
                        best = (east, north, here, across + Double.pi / 2)
                        break
                    }
                }
            }
        }
        // GULLFIRE_TERRAIN_VALLEY=east,north,headingDeg places the aircraft by hand instead (the floor is read from the grid).
        let given = env["GULLFIRE_TERRAIN_VALLEY"]?.split(separator: ",").compactMap { Double($0) }
        if let g = given, g.count == 3 { best = (g[0], g[1], ground(g[0], g[1]), g[2] * Double.pi / 180) }
        let floor = best ?? (0.5 * (e.minEast + e.maxEast), 0.5 * (e.minNorth + e.maxNorth), 0, 0)
        func ahead(_ heading: Double) -> Double {
            stride(from: 200.0, through: 1000, by: 200).map { ground(floor.e + sin(heading) * $0, floor.n + cos(heading) * $0) }.reduce(0, +)
        }
        let byHand = given?.count == 3
        let heading = byHand || ahead(floor.axis) <= ahead(floor.axis + Double.pi) ? floor.axis : floor.axis + Double.pi
        let altitude = floor.h + 100
        let state = FlightState(east: floor.e, north: floor.n, altitude: altitude, heading: heading,
                                speed: 85 * FlightTuning.knotsToMetresPerSecond)
        var chase = ChaseCamera()
        let valley = chase.update(state, dt: 0, reduceMotion: false)
        log.append(String(format: "valley: aircraft east %.1f north %.1f altitude %.1f heading %.1f deg (floor %.0f m); eye %.1f, %.1f, %.1f (east, up, -north); target %.1f, %.1f, %.1f; FOV 55; found by search: %@",
                          floor.e, floor.n, altitude, heading * 180 / .pi, floor.h, valley.eye.x, valley.eye.y, valley.eye.z,
                          valley.target.x, valley.target.y, valley.target.z, best == nil ? "no (map centre used)" : "yes"))

        // The range: from the highest cell, 5000 m away to the south-east, looking 25 degrees down at it.
        var peak = (e: 0.0, n: 0.0, h: -1.0)
        for east in stride(from: e.minEast, through: e.maxEast, by: 100) {
            for north in stride(from: e.minNorth, through: e.maxNorth, by: 100) where ground(east, north) > peak.h {
                peak = (east, north, ground(east, north))
            }
        }
        let aim = SIMD3<Float>(Float(peak.e), Float(peak.h * 0.5), Float(-peak.n))
        let run = Float(5000), side = run * 0.70710678
        let range = Camera(eye: SIMD3(aim.x + side, aim.y + run * Float(tan(25.0 * Double.pi / 180)), aim.z + side), target: aim)
        log.append("range: eye \(range.eye); target \(range.target) (the highest cell, \(peak.h) m, at half its height); 25 degrees down, FOV 55")

        // The map: straight down over the whole package, narrow field of view, target slightly north so north is up.
        let fov: Float = 6
        let span = Float(max((e.maxNorth - e.minNorth) / 2, (e.maxEast - e.minEast) / 2 / (Double(w) / Double(h))))
        let cx = Float((e.minEast + e.maxEast) / 2), cn = Float((e.minNorth + e.maxNorth) / 2)
        let map = Camera(eye: SIMD3(cx, span * 1.03 / Float(tan(Double(fov) * Double.pi / 360)), -cn), target: SIMD3(cx, 0, -cn - 200), fovDegrees: fov)
        log.append("map: eye \(map.eye); target \(map.target); FOV \(fov)")

        let renderer = try Renderer(city: package, width: w, height: h)
        func still(_ name: String, _ camera: Camera, dots: Float) throws {
            renderer.terrainDotLightness = dots
            try renderer.render(camera: camera, palette: .standard)
            try renderer.writePNG(to: out.appendingPathComponent(name))
            log.append("wrote \(name) (dot lightness \(dots))")
        }
        try still("valley-E8.png", valley, dots: TerrainStyle.dotLightnessDim)
        try still("valley-E7.png", valley, dots: TerrainStyle.dotLightness)
        try still("range-E8.png", range, dots: TerrainStyle.dotLightnessDim)
        try still("range-E7.png", range, dots: TerrainStyle.dotLightness)
        try still("map-E7.png", map, dots: TerrainStyle.dotLightness)

        // The map (TM2b): the valley view with the whole map at full size and at the big corner size, the aircraft marked.
        renderer.terrainDotLightness = TerrainStyle.dotLightness
        renderer.mapAircraft = AircraftPose(state)
        renderer.mapMode = .whole
        for (name, size) in [("map-full.png", CornerMapSize.full), ("map-big.png", .big)] {
            renderer.mapSize = size
            let builds = renderer.mapStats.builds
            var frames = 0
            while renderer.mapStats.builds < builds + Renderer.framesInFlight, frames < 1000 {
                try renderer.render(camera: valley, palette: .standard)
                frames += 1
                Thread.sleep(forTimeInterval: 0.005)
            }
            #expect(renderer.mapStats.builds >= builds + Renderer.framesInFlight, "the map's texture was not built in \(frames) frames")
            try renderer.render(camera: valley, palette: .standard)
            try renderer.writePNG(to: out.appendingPathComponent(name))
            log.append("wrote \(name) (whole map, \(size))")
        }
        try log.joined(separator: "\n").write(to: out.appendingPathComponent("stills.txt"), atomically: true, encoding: .utf8)
    }
}

enum StillsGate {
    static var on: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["GULLFIRE_TERRAIN_STILLS_DIR"] != nil && env["GULLFIRE_TERRAIN_PACKAGE"] != nil && MTLCreateSystemDefaultDevice() != nil
    }
}
