import CoreGraphics
import Testing
@testable import GullfireKit

/// The overlay layout (1.4 step 3, D4): nothing intersects at any size, with any mix of overlays on.
@Suite("overlay layout: strip, map, keys, route list, top-left block")
struct OverlayLayoutTests {
    /// The drawable sizes the brief names, and the app's minimum window (640 by 360 points) at 1x and 2x.
    static let sizes: [(name: String, size: CGSize)] = [
        ("1280x720", CGSize(width: 1280, height: 720)),
        ("2560x1440", CGSize(width: 2560, height: 1440)),
        ("5760x3240", CGSize(width: 5760, height: 3240)),
        ("640x360 minimum at 1x", CGSize(width: 640, height: 360)),
        ("1280x720 minimum at 2x", CGSize(width: 1280, height: 720)),
    ]

    /// Sizes of the overlays at scale 1, in pixels: the top-left block with the performance lines, the key list and
    /// the route list (the widest rows of its longest case).
    static func sizes(scale s: Double) -> (topLeft: CGSize, keys: CGSize, route: CGSize) {
        (CGSize(width: 420 * s, height: 340 * s), CGSize(width: 330 * s, height: 480 * s), CGSize(width: 560 * s, height: 220 * s))
    }

    @Test("no two overlays intersect, at every size with map, keys and route list on or off")
    func noOverlaps() {
        for (name, size) in Self.sizes {
            let scale = CornerMapLayout.scale(drawableHeight: Double(size.height))
            let s = Self.sizes(scale: scale)
            for mapOn in [false, true] {
                for keysOn in [false, true] {
                    for routeOn in [false, true] {
                        let layout = OverlayLayout.make(drawable: size, scale: scale, topLeft: s.topLeft,
                                                        keys: keysOn ? s.keys : nil, route: routeOn ? s.route : nil, mapOn: mapOn)
                        let bad = OverlayLayout.overlaps(layout.all)
                        #expect(bad.isEmpty, "\(name) map \(mapOn) keys \(keysOn) route \(routeOn): overlaps \(bad)")
                    }
                }
            }
        }
    }

    @Test("the strip is the bottom band; nothing else reaches into it")
    func stripBand() {
        for (name, size) in Self.sizes {
            let scale = CornerMapLayout.scale(drawableHeight: Double(size.height))
            let s = Self.sizes(scale: scale)
            let layout = OverlayLayout.make(drawable: size, scale: scale, topLeft: s.topLeft, keys: s.keys, route: s.route, mapOn: true)
            #expect(layout.strip.maxY == size.height, "\(name) strip reaches the bottom")
            #expect(layout.strip.width == size.width, "\(name) strip is full width")
            let band = (CornerMapLayout.bottomBandPt * scale).rounded(.down)
            #expect(Double(layout.strip.height) == band, "\(name) strip is the 64 pt band")
            for rect in [layout.map, layout.keys, layout.route].compactMap({ $0 }) {
                #expect(rect.maxY <= layout.strip.minY, "\(name) \(rect) stays above the strip")
            }
        }
    }

    @Test("the map is bottom right, the key list bottom left, the route list centred")
    func placement() {
        let size = CGSize(width: 2560, height: 1440)
        let s = Self.sizes(scale: 1)
        let layout = OverlayLayout.make(drawable: size, scale: 1, topLeft: s.topLeft, keys: s.keys, route: s.route, mapOn: true)
        #expect((layout.map?.maxX ?? 0) > 2500)
        #expect((layout.keys?.minX ?? -1) < 40)
        if let route = layout.route {
            #expect(abs(route.midX - size.width / 2) <= 1)
        }
    }

    @Test("a short window clips the key list rather than covering the strip")
    func shortWindow() {
        let size = CGSize(width: 1280, height: 300)
        let scale = CornerMapLayout.scale(drawableHeight: Double(size.height))
        let s = Self.sizes(scale: scale)
        // A key list taller than the window's free height: it is clipped, not run over the strip.
        let tall = CGSize(width: s.keys.width, height: 2000 * scale)
        let layout = OverlayLayout.make(drawable: size, scale: scale, topLeft: s.topLeft, keys: tall, route: s.route, mapOn: true)
        #expect((layout.keys?.height ?? 0) < tall.height)
        #expect(layout.keys.map { $0.maxY <= layout.strip.minY } ?? true)
        #expect(OverlayLayout.overlaps(layout.all).isEmpty)
    }

    @Test("a route list that would meet the map moves up above it")
    func routeMovesUpForMap() {
        let size = CGSize(width: 800, height: 450)
        let scale = CornerMapLayout.scale(drawableHeight: Double(size.height))
        let layout = OverlayLayout.make(drawable: size, scale: scale, topLeft: CGSize(width: 100, height: 60),
                                        keys: nil, route: CGSize(width: 700, height: 100), mapOn: true)
        guard let map = layout.map, let route = layout.route else {
            Issue.record("expected both the map and the route list")
            return
        }
        #expect(route.maxY <= map.minY)
        #expect(OverlayLayout.overlaps(layout.all).isEmpty)
    }

    /// The SwiftUI views' measured natural sizes in points (LOOK.md, 1.4 layout check): the key list 292x490 and the Chicago
    /// route list 249x232, and larger ones.
    static let measured: [(name: String, keys: CGSize, route: CGSize)] = [
        ("measured 292x490 and 249x232", CGSize(width: 292, height: 490), CGSize(width: 249, height: 232)),
        ("larger 340x600 and 300x320", CGSize(width: 340, height: 600), CGSize(width: 300, height: 320)),
    ]

    /// Drawable sizes in pixels with their backing scale (points per pixel): 1280x720 at 1x, 2560x1440 and 5760x3240 at 2x,
    /// and the minimum window, 640x360 points at 2x.
    static let windows: [(name: String, size: CGSize, ppp: Double)] = [
        ("1280x720 at 1x", CGSize(width: 1280, height: 720), 1),
        ("2560x1440 at 2x", CGSize(width: 2560, height: 1440), 2),
        ("5760x3240 at 2x", CGSize(width: 5760, height: 3240), 2),
        ("minimum 640x360 at 2x", CGSize(width: 1280, height: 720), 2),
    ]

    @Test("with the measured SwiftUI sizes: no overlaps, every rect inside the window and above the strip, the key list not narrower than its view")
    func measuredSizes() {
        for (name, size, ppp) in Self.windows {
            let scale = CornerMapLayout.scale(drawableHeight: Double(size.height))
            let top = CGSize(width: 420 * scale, height: 340 * scale)
            let window = CGRect(origin: .zero, size: size)
            for m in Self.measured {
                let keys = CGSize(width: m.keys.width * ppp, height: m.keys.height * ppp)
                let route = CGSize(width: m.route.width * ppp, height: m.route.height * ppp)
                for mapOn in [false, true] {
                    let layout = OverlayLayout.make(drawable: size, scale: scale, topLeft: top, keys: keys, route: route, mapOn: mapOn)
                    let label = "\(name), \(m.name), map \(mapOn)"
                    let bad = OverlayLayout.overlaps(layout.all)
                    #expect(bad.isEmpty, "\(label): overlaps \(bad)")
                    for rect in layout.all {
                        #expect(rect.minX >= 0 && rect.minY >= 0 && rect.maxX <= window.maxX && rect.maxY <= window.maxY,
                                "\(label): \(rect) is outside the window")
                    }
                    for rect in [layout.map, layout.keys, layout.route].compactMap({ $0 }) {
                        #expect(rect.maxY <= layout.strip.minY, "\(label): \(rect) reaches the strip")
                    }
                    // The key list keeps its natural width (its rows never run past it); its height is the natural height or,
                    // in a short window, less, and then the view scrolls inside the rect.
                    if let rect = layout.keys {
                        #expect(rect.width >= keys.width, "\(label): key list narrower than its view")
                        #expect(rect.height <= keys.height, "\(label): key list taller than its view")
                    }
                    // The route list always gets room: in a window too short for both, the key list is hidden instead.
                    let routeHeight = layout.route?.height ?? 0
                    #expect(routeHeight > 0, "\(label): the route list got no room")
                    if layout.keys != nil, routeHeight < route.height {
                        let alone = OverlayLayout.make(drawable: size, scale: scale, topLeft: top, keys: nil, route: route, mapOn: mapOn)
                        #expect((alone.route?.height ?? 0) <= routeHeight, "\(label): the key list kept the route list short")
                    }
                }
            }
        }
    }
}
