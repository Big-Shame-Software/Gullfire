import Foundation
import Testing
import simd
@testable import GullfireKit

/// B1: the boundary globe's geometry, size rule and fade (D-0071, D-0083, D-0085).
@Suite("Boundary globe")
struct BoundaryGlobeTests {
    static func extent(_ minE: Double, _ maxE: Double, _ minN: Double, _ maxN: Double) -> Manifest.Extent {
        Manifest.Extent(minEast: minE, maxEast: maxE, minNorth: minN, maxNorth: maxN)
    }

    /// The sketch's lattice, upper half: rings 0°, 2°, ... 84°, a point every 2° of longitude, no pole point.
    @Test func latticeIsTheSketchsTwoDegreeUpperHalf() {
        let dirs = BoundaryGlobe.directions()
        #expect(dirs.count == 43 * 180)
        for d in dirs {
            #expect(abs(simd_length(d) - 1) < 1e-5)
            #expect(d.y >= 0)
        }
        let highest = dirs.map(\.y).max() ?? 0
        #expect(abs(highest - sin(84 * Float.pi / 180)) < 1e-5)
        // Neighbours on the equator are 2° apart.
        let step = acos(simd_dot(dirs[0], dirs[1])) * 180 / .pi
        #expect(abs(step - 2) < 1e-3)
    }

    /// The thinned-top option (the pole question): rings from 60° up keep every k-th meridian, so their points stay about 2° of
    /// arc apart, each still on a 2° meridian; the rings below are the full lattice.
    @Test func thinnedTopKeepsTheArcSpacingOnTheMeridians() {
        let full = BoundaryGlobe.directions(), thin = BoundaryGlobe.directions(thinsTop: true)
        #expect(thin.count < full.count)
        #expect(thin.filter { $0.y < sin(59 * Float.pi / 180) }.count == full.filter { $0.y < sin(59 * Float.pi / 180) }.count)
        for lat in stride(from: 60, through: 84, by: 2) {
            let k = BoundaryGlobe.ringStride(latitudeDegrees: lat, meridians: 180)
            #expect(180 % k == 0)
            let arc = Double(2 * k) * cos(Double(lat) * .pi / 180)
            #expect(arc <= 2 + 1e-6 && arc > 1, "ring \(lat)°: \(arc)° of arc")
        }
        // Every thinned point is a point of the full lattice.
        for d in thin.prefix(9000) where d.y > 0.85 {
            #expect(full.contains { simd_distance($0, d) < 1e-5 })
        }
    }

    /// Centred on the rectangle at ground level, with the half-diagonal as radius: every corner is on or inside the shell.
    @Test func radiusIsTheHalfDiagonalCentredOnTheMap() {
        // The small Chicago map's extent (5.8 × 7.7 km about its origin).
        let e = Self.extent(-2900.668, 2900.668, -3870.09, 3870.09)
        let globe = BoundaryGlobe(extent: e, ceiling: 1500)
        #expect(abs(globe.radius - 4836.3) < 1)
        #expect(globe.centre == SIMD3(0, 0, 0))
        // An off-centre map (Cook County's extent): the centre is the rectangle's, north becomes minus z.
        let cook = BoundaryGlobe(extent: Self.extent(-52626.4, 9530.8, -46441.1, 30407.8), ceiling: 1500)
        #expect(abs(cook.centre.x - (-21547.8)) < 1)
        #expect(abs(cook.centre.z - 8016.6) < 1)
        #expect(cook.centre.y == 0)
        #expect(abs(cook.radius - 49420) < 5)
        for (east, north) in [(-52626.4, -46441.1), (9530.8, 30407.8), (-52626.4, 30407.8), (9530.8, -46441.1)] {
            let corner = SIMD3<Float>(Float(east), 0, Float(-north))
            #expect(simd_distance(corner, cook.centre) <= cook.radius + 0.5)
        }
    }

    /// A tiny map's globe is never lower than 1.25 × the ceiling, so it can't be climbed out of.
    @Test func tinyMapGlobeClearsTheCeiling() {
        let globe = BoundaryGlobe(extent: Self.extent(-300, 300, -400, 400), ceiling: 1500)
        #expect(globe.radius == 1875)
    }

    /// Points sit on the shell.
    @Test func pointsAreOnTheShell() {
        let globe = BoundaryGlobe(centre: SIMD3(100, 0, -50), radius: 2000)
        let p = globe.points()
        #expect(p.count == BoundaryGlobe.directions().count * 3)
        for i in stride(from: 0, to: p.count, by: 3 * 97) {
            let point = SIMD3(p[i], p[i + 1], p[i + 2])
            #expect(abs(simd_distance(point, globe.centre) - 2000) < 0.05)
        }
    }

    /// The fade, in metres from the eye: nothing at 1.02 R and beyond, full at 0.54 R and nearer, the smoothstep between,
    /// rising steadily as the distance falls (so an approach and a retreat follow the same curve, with no step).
    @Test func fadeRunsFromOnePointZeroTwoToZeroPointFiveFourRadii() {
        let globe = BoundaryGlobe(centre: .zero, radius: 1000)
        #expect(globe.fadeStart == 1020)
        #expect(globe.fadeFull == 540)
        #expect(globe.strength(distance: 5000) == 0)
        #expect(globe.strength(distance: 1020) == 0)
        #expect(globe.strength(distance: 540) == 1)
        #expect(globe.strength(distance: 10) == 1)
        #expect(abs(globe.strength(distance: 780) - 0.5) < 1e-5)
        var last: Float = 0
        for d in stride(from: Float(1100), through: 500, by: -10) {
            let s = globe.strength(distance: d)
            #expect(s >= last)
            #expect(s - last < 0.05, "no jump at \(d) m")
            last = s
        }
    }
}

/// B1's pixel checks, in the pixel suite ("Renders"), on the same offscreen render path as the rest of it.
extension GPURenderTests {
    static func globeRenderer(width: Int = 640, height: Int = 360) throws -> (Renderer, CityPackage) {
        let city = try CityPackage.open(directory: Self.chicago)
        return (try Renderer(city: city, width: width, height: height), city)
    }

    /// Toggle off is today's look: a renderer with the globe loaded but not shown draws the same bytes as one that never had
    /// a globe, before and after a frame with it on.
    @Test func globeOffIsByteIdenticalToNoGlobe() throws {
        let (plainRenderer, city) = try Self.globeRenderer()
        let frame = LocalFrame(lon0: city.manifest.origin.lon, lat0: city.manifest.origin.lat)
        let camera = StillView.skyline.camera(in: frame)
        try plainRenderer.render(camera: camera, palette: .standard)
        let plain = plainRenderer.pixels()

        let (renderer, _) = try Self.globeRenderer()
        try renderer.loadGlobe(BoundaryGlobe(extent: city.manifest.extentM, ceiling: FlightTuning().ceiling))
        #expect(!renderer.showsGlobe, "off unless the app turns it on")
        try renderer.render(camera: camera, palette: .standard)
        #expect(renderer.pixels() == plain, "loaded, never shown")
        renderer.showsGlobe = true
        try renderer.render(camera: camera, palette: .standard)
        renderer.showsGlobe = false
        try renderer.render(camera: camera, palette: .standard)
        #expect(renderer.pixels() == plain, "shown once, then off")
    }

    /// Near the edge, looking out past the last buildings, the globe lights pixels the plain frame leaves dark.
    @Test func globeShowsNearTheEdge() throws {
        let (renderer, city) = try Self.globeRenderer()
        let e = city.manifest.extentM
        // 400 m inside the east edge, 300 m up, looking east and a little up.
        let eye = SIMD3<Float>(Float(e.maxEast - 400), 300, Float(-(e.minNorth + e.maxNorth) / 2))
        let camera = Camera(eye: eye, target: eye + SIMD3(1000, 250, 0))
        try renderer.render(camera: camera, palette: .standard)
        let plain = renderer.pixels()
        try renderer.loadGlobe(BoundaryGlobe(extent: e, ceiling: FlightTuning().ceiling))
        renderer.showsGlobe = true
        try renderer.render(camera: camera, palette: .standard)
        let lit = Self.newlyLit(renderer.pixels(), over: plain)
        print("B1GLOBE edge: \(lit) globe pixels")
        #expect(lit > 400, "globe pixels \(lit)")
    }

    /// Over the middle of the map at cruise height, the globe of the small map is too far to show anywhere near the horizon.
    @Test func globeIsFaintFromTheMiddle() throws {
        let (renderer, city) = try Self.globeRenderer()
        let globe = BoundaryGlobe(extent: city.manifest.extentM, ceiling: FlightTuning().ceiling)
        let eye = globe.centre + SIMD3(0, 150, 0)
        let camera = Camera(eye: eye, target: eye + SIMD3(1000, 0, 0))
        try renderer.render(camera: camera, palette: .standard)
        let plain = renderer.pixels()
        try renderer.loadGlobe(globe)
        renderer.showsGlobe = true
        try renderer.render(camera: camera, palette: .standard)
        // Every point is about one radius away (the nearest, on the equator, about 0.97 R): strength about 3% of the peak at
        // most, a few levels of green, far below the full dot's.
        #expect(Self.newlyLit(renderer.pixels(), over: plain, threshold: 16) == 0)
    }

    /// Depth-tested against the city: points behind buildings are hidden. The same globe is drawn with and without the
    /// solids (which only fill depth); with them, fewer globe pixels show.
    @Test func buildingsHideGlobePoints() throws {
        let (renderer, city) = try Self.globeRenderer()
        let frame = LocalFrame(lon0: city.manifest.origin.lon, lat0: city.manifest.origin.lat)
        let camera = StillView.skyline.camera(in: frame)
        // A test globe whose near side lies about 2.5 km ahead of the eye, beyond the skyline, and low enough to be behind it.
        let forward = simd_normalize(SIMD3(camera.target.x - camera.eye.x, 0, camera.target.z - camera.eye.z))
        let radius: Float = 6500
        var centre = camera.eye - (radius - 2500) * forward
        centre.y = -1500
        try renderer.render(camera: camera, palette: .standard, drawHidden: true)
        let plainHidden = renderer.pixels()
        try renderer.render(camera: camera, palette: .standard, drawHidden: false)
        let plainSeeThrough = renderer.pixels()
        try renderer.loadGlobe(BoundaryGlobe(centre: centre, radius: radius))
        renderer.showsGlobe = true
        try renderer.render(camera: camera, palette: .standard, drawHidden: true)
        let hidden = Self.newlyLit(renderer.pixels(), over: plainHidden)
        try renderer.render(camera: camera, palette: .standard, drawHidden: false)
        let seeThrough = Self.newlyLit(renderer.pixels(), over: plainSeeThrough)
        print("B1GLOBE occlusion: \(hidden) globe pixels with buildings, \(seeThrough) without")
        #expect(seeThrough > 200, "points drawn \(seeThrough)")
        #expect(Double(hidden) < 0.8 * Double(seeThrough), "behind buildings: \(hidden) of \(seeThrough)")
    }

    /// Pixels brighter than the plain frame by more than `threshold` in any channel (BGRA).
    static func newlyLit(_ pixels: [UInt8], over plain: [UInt8], threshold: Int = 24) -> Int {
        var count = 0
        for i in stride(from: 0, to: min(pixels.count, plain.count), by: 4) {
            if Int(pixels[i]) - Int(plain[i]) > threshold || Int(pixels[i + 1]) - Int(plain[i + 1]) > threshold
                || Int(pixels[i + 2]) - Int(plain[i + 2]) > threshold { count += 1 }
        }
        return count
    }
}
