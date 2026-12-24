import CoreGraphics
import Foundation
import Metal
import Testing
import simd
@testable import GullfireKit

/// A terrain package on the corner map and the full map (TM2b; D-0094): contours and index lines top-down in the map's ink,
/// the sparser E0 dots, and none of the city's layers. Headless pixel tests on the 4 x 4 km map `TerrainRenderTests` builds.
/// The reference images live beside those of the 3D views and are made the same way (`GULLFIRE_TERRAIN_REFS_WRITE=1`).
@Suite("Terrain map", .serialized, .enabled(if: MTLCreateSystemDefaultDevice() != nil))
struct TerrainMapTests {
    static let width = 640, height = 360

    /// Renders until every frame slot has built the map's texture (it is prepared off the main thread and encoded inside a
    /// frame), then once more. Bounded: it fails the test when the map is not ready.
    @discardableResult
    static func renderReady(_ r: Renderer, _ camera: Camera, sourceLocation: SourceLocation = #_sourceLocation) throws -> [UInt8] {
        // The map's arrays are prepared on a utility-priority background queue, which a busy machine (the full test run) can
        // starve for many seconds: wait by the clock, up to two minutes, not by a frame count.
        var frames = 0
        let start = Date()
        while r.mapStats.builds < Renderer.framesInFlight, Date().timeIntervalSince(start) < 120 {
            try r.render(camera: camera, palette: .standard)
            frames += 1
            if r.mapStats.builds < Renderer.framesInFlight { Thread.sleep(forTimeInterval: 0.02) }
        }
        #expect(r.mapStats.builds >= Renderer.framesInFlight,
                "the map's texture was not built in \(frames) frames, \(Int(Date().timeIntervalSince(start))) s", sourceLocation: sourceLocation)
        for _ in 0..<Renderer.framesInFlight { try r.render(camera: camera, palette: .standard) }
        return r.pixels()
    }

    static func rect(_ size: CornerMapSize, width: Int = width, height: Int = height) -> CGRect {
        CornerMapLayout.rect(drawable: CGSize(width: width, height: height), scale: Double(height) / 1440, size: size)
    }

    /// Lit pixels (green above a small floor), green sum and green maximum inside a rectangle.
    static func stats(_ p: [UInt8], in rect: CGRect, width: Int = width) -> (lit: Int, sum: Int, max: Int) {
        var lit = 0, sum = 0, top = 0
        for y in Int(rect.minY)..<Int(rect.maxY) {
            for x in Int(rect.minX)..<Int(rect.maxX) {
                let g = Int(p[(y * width + x) * 4 + 1])
                if g > 16 { lit += 1 }
                sum += g
                top = max(top, g)
            }
        }
        return (lit, sum, top)
    }

    /// The test map with its `mappoints.bin` replaced by an empty file (and the manifest's count set to 0): the same lines, no dots.
    static func withoutMapDots() throws -> URL {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("TerrainMapTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let terrain = TerrainRenderTests.map.directory
        for file in ["solids.bin", "lines.bin", "obstacles.bin", "points.bin"] {
            try FileManager.default.createSymbolicLink(at: scratch.appendingPathComponent(file),
                                                       withDestinationURL: terrain.appendingPathComponent(file))
        }
        try Data().write(to: scratch.appendingPathComponent("mappoints.bin"))
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: terrain.appendingPathComponent("manifest.json"))) as? [String: Any])
        var files = try #require(json["files"] as? [[String: Any]])
        for i in files.indices where files[i]["name"] as? String == "mappoints.bin" { files[i]["count"] = 0 }
        json["files"] = files
        try JSONSerialization.data(withJSONObject: json).write(to: scratch.appendingPathComponent("manifest.json"))
        return scratch
    }

    @Test("the whole map draws lit pixels inside its rectangle at the small, big and full sizes")
    func wholeMapAtEverySize() throws {
        let renderer = try TerrainRenderTests.make(TerrainRenderTests.map.directory)
        let camera = TerrainRenderTests.valleyCamera
        renderer.mapMode = .whole
        var previous = 0
        for size in CornerMapSize.allCases {
            renderer.mapSize = size
            let pixels = try Self.renderReady(renderer, camera)
            let rect = Self.rect(size)
            let s = Self.stats(pixels, in: rect)
            // The map's texture covers its rectangle: lines and dots show, and so does a good share of dark ground between them.
            #expect(s.lit > Int(rect.width * rect.height) / 50, "\(size): only \(s.lit) lit pixels in \(rect)")
            #expect(s.lit < Int(rect.width * rect.height) * 9 / 10, "\(size): \(s.lit) lit pixels, the map is a blot")
            #expect(s.lit > previous || size == .small, "\(size): a bigger map should light more pixels")
            previous = s.lit
        }
    }

    @Test("an index line is brighter than a contour line on the map")
    func indexIsBrighterOnTheMap() throws {
        let index = try TerrainRenderTests.ramp(base: 230), contour = try TerrainRenderTests.ramp(base: 330)
        defer {
            try? FileManager.default.removeItem(at: index.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: contour.deletingLastPathComponent())
        }
        let camera = Camera(eye: SIMD3(60, 120, 250), target: SIMD3(0, 0, -100))
        var results: [(max: Int, sum: Int)] = []
        for url in [index, contour] {
            let r = try TerrainRenderTests.make(url, width: 1280, height: 720)
            r.mapMode = .whole
            r.mapSize = .big
            // Inside the map's border, which is drawn at full ink.
            let rect = Self.rect(.big, width: 1280, height: 720).insetBy(dx: 6, dy: 6)
            let s = Self.stats(try Self.renderReady(r, camera), in: rect, width: 1280)
            results.append((s.max, s.sum))
        }
        #expect(results[0].max > results[1].max, "max green: index \(results[0].max), contour \(results[1].max)")
        #expect(results[0].sum > results[1].sum, "green sum: index \(results[0].sum), contour \(results[1].sum)")
    }

    @Test("the dots are drawn on the map")
    func dotsAreDrawn() throws {
        let bare = try Self.withoutMapDots()
        defer { try? FileManager.default.removeItem(at: bare) }
        #expect(try CityPackage.openTerrain(directory: bare).mapPoints?.count == 0)
        let camera = TerrainRenderTests.valleyCamera
        var lit: [Int] = []
        for url in [TerrainRenderTests.map.directory, bare] {
            let r = try TerrainRenderTests.make(url, width: 1280, height: 720)
            r.mapMode = .whole
            r.mapSize = .big
            lit.append(Self.stats(try Self.renderReady(r, camera), in: Self.rect(.big, width: 1280, height: 720), width: 1280).lit)
        }
        // 27 x 27 dots on the 150 m grid, a few pixels each: well over a hundred pixels more.
        #expect(lit[0] > lit[1] + 150, "lit pixels with the dots \(lit[0]), without \(lit[1])")
    }

    @Test("the full map shows the preview and dims the flight; leaving it gives the plain frame back")
    func fullMap() throws {
        let renderer = try TerrainRenderTests.make(TerrainRenderTests.map.directory)
        let camera = TerrainRenderTests.valleyCamera
        try renderer.render(camera: camera, palette: .standard)
        let plain = renderer.pixels()
        renderer.mapMode = .whole
        renderer.mapSize = .full
        #expect(renderer.drawsFullMap)
        let full = try Self.renderReady(renderer, camera)
        let preview = try #require(renderer.mapPreview)
        func green(_ p: [UInt8], _ x: Int, _ y: Int) -> Int { Int(p[(y * Self.width + x) * 4 + 1]) }
        var lit = 0
        for y in Int(preview.image.minY)..<Int(preview.image.maxY) {
            for x in Int(preview.image.minX)..<Int(preview.image.maxX) where green(full, x, y) > 60 { lit += 1 }
        }
        #expect(lit > 100, "preview lit pixels \(lit)")
        let margin = Int(Self.rect(.full).minX)
        var brightestPlain = 0, brightestFull = 0
        for y in 0..<(Self.height - 20) {
            for x in 0..<margin {
                brightestPlain = max(brightestPlain, green(plain, x, y))
                brightestFull = max(brightestFull, green(full, x, y))
            }
        }
        #expect(brightestPlain > 60, "the plain frame has lines in the margin (\(brightestPlain))")
        #expect(Double(brightestFull) < 0.5 * Double(brightestPlain), "dimmed \(brightestFull) against \(brightestPlain)")
        // The map is clickable at full size, as for a city, and its picking geometry is the map's rectangle.
        #expect(renderer.mapPickGeometry != nil)
        renderer.mapSize = .small
        renderer.mapMode = .off
        try renderer.render(camera: camera, palette: .standard)
        #expect(renderer.pixels() == plain)
    }

    @Test("the aircraft and the plan's ring still draw on the terrain map, and the near view does not crash")
    func overlayAndNearView() throws {
        let renderer = try TerrainRenderTests.make(TerrainRenderTests.map.directory)
        let camera = TerrainRenderTests.valleyCamera
        renderer.mapMode = .whole
        renderer.mapSize = .big
        let without = Self.stats(try Self.renderReady(renderer, camera), in: Self.rect(.big))
        renderer.mapAircraft = AircraftPose(east: 0, north: 0, altitude: 600, heading: 0, pitch: 0, bank: 0)
        renderer.mapPlan = CornerMapPlan.Draw(rings: [.init(point: SIMD2(500, 500), number: 1)], legs: [.init(from: nil, to: SIMD2(500, 500))])
        for _ in 0..<Renderer.framesInFlight { try renderer.render(camera: camera, palette: .standard) }
        let withMarker = Self.stats(renderer.pixels(), in: Self.rect(.big))
        #expect(withMarker.sum != without.sum, "the aircraft marker and the plan ring change the map")
        // The near view, small and full, with the aircraft at the middle and then moved off to the edge.
        for size in [CornerMapSize.small, .full] {
            renderer.mapSize = size
            renderer.mapMode = .near
            for east in [0.0, 1500.0] {
                renderer.mapAircraft = AircraftPose(east: east, north: 0, altitude: 600, heading: 0, pitch: 0, bank: 0)
                let pixels = try Self.renderReady(renderer, camera)
                #expect(Self.stats(pixels, in: Self.rect(size)).lit > 100, "near, \(size), east \(east)")
            }
            renderer.mapMode = .whole
        }
    }

    @Test("the whole map matches its reference images at the small corner size and at full size")
    func matchesReferences() throws {
        let renderer = try TerrainRenderTests.make(TerrainRenderTests.map.directory)
        let camera = TerrainRenderTests.valleyCamera
        let writing = ProcessInfo.processInfo.environment["GULLFIRE_TERRAIN_REFS_WRITE"] == "1"
        renderer.mapMode = .whole
        for (name, size) in [("topomap-small", CornerMapSize.small), ("topomap-full", .full)] {
            renderer.mapSize = size
            let pixels = try Self.renderReady(renderer, camera)
            let url = TerrainRenderTests.referenceDirectory.appendingPathComponent("\(name).png")
            if !FileManager.default.fileExists(atPath: url.path) {
                if writing {
                    try FileManager.default.createDirectory(at: TerrainRenderTests.referenceDirectory, withIntermediateDirectories: true)
                    try Image.writePNG(bgra: pixels, width: Self.width, height: Self.height, to: url)
                    continue
                }
                Issue.record("no reference image \(name).png; make it with GULLFIRE_TERRAIN_REFS_WRITE=1")
                continue
            }
            let reference = try Image.readBGRA(from: url)
            #expect(reference.width == Self.width && reference.height == Self.height, "\(name): reference size")
            let d = CullingTests.difference(pixels, reference.pixels)
            #expect(pixels.count == reference.pixels.count && d.large == 0 && d.byOne <= CullingTests.roundingAllowance,
                    "\(name): \(d.large) bytes differ by more than 1, \(d.byOne) by 1, of \(pixels.count)")
        }
    }
}
