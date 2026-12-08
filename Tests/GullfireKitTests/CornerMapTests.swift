import CoreGraphics
import Foundation
import Testing
import simd
@testable import GullfireKit

/// The corner map's pure parts: mode steps, placement in the drawable, projection, detail choice, the near window's
/// re-centring, the Tab key decision and the road and water styles. No Metal here.
@Suite("corner map: layout, projection, detail, keys")
struct CornerMapTests {
    static let sizes: [(name: String, size: CGSize)] = [
        ("1280x720", CGSize(width: 1280, height: 720)),
        ("2560x1440", CGSize(width: 2560, height: 1440)),
        ("5760x3240", CGSize(width: 5760, height: 3240)),
        ("480x320 small window", CGSize(width: 480, height: 320)),
    ]

    @Test("Tab steps off, whole, near, off")
    func modeCycle() {
        #expect(CornerMapMode.off.next == .whole)
        // L1 (D-0079): the "whole with borders" step went; borders and names follow the label switches.
        #expect(CornerMapMode.whole.next == .near)
        #expect(CornerMapMode.allCases == [.off, .whole, .near])
        #expect(CornerMapMode(hookName: "whole-borders") == .whole)   // an old capture hook name still opens the map
        #expect(CornerMapMode.near.next == .off)
        #expect(CornerMapMode.off.isOn == false)
        #expect(CornerMapMode(hookName: "whole") == .whole)
        #expect(CornerMapMode(hookName: "near") == .near)
        #expect(CornerMapMode(hookName: "landmarks") == nil)
    }

    @Test("the corner is a square inside the drawable, clear of the bottom band and the right margin")
    func layoutInside() {
        for (name, size) in Self.sizes {
            let scale = CornerMapLayout.scale(drawableHeight: Double(size.height))
            let r = CornerMapLayout.rect(drawable: size, scale: scale)
            #expect(r.width == r.height, "\(name) is square")
            #expect(r.minX >= 0 && r.minY >= 0, "\(name) starts inside")
            #expect(r.maxX <= size.width - 24 * scale + 1, "\(name) keeps the right margin")
            #expect(r.maxY <= size.height - 64 * scale + 1, "\(name) does not reach the bottom 64 pt band")
            #expect(abs(r.width - (0.38 * min(size.width, size.height)).rounded(.down)) < 1, "\(name) is 38 per cent of the short side")
        }
    }

    @Test("the layout at 1280 by 720 and 2560 by 1440 is as specified")
    func layoutNumbers() {
        let a = CornerMapLayout.rect(drawable: CGSize(width: 1280, height: 720), scale: 0.5)
        let aMaxX = Double(a.maxX), aMaxY = Double(a.maxY), aWidth = Double(a.width)
        #expect(abs(aWidth - 273) < 0.5)          // 0.38 * 720 = 273.6, rounded down
        #expect(abs(aMaxY - 688) < 0.5)           // 720 less 64 pt at scale 0.5
        #expect(abs(aMaxX - 1268) < 0.5)          // 1280 less 24 pt at scale 0.5
        let b = CornerMapLayout.rect(drawable: CGSize(width: 2560, height: 1440), scale: 1)
        let bWidth = Double(b.width), bMaxY = Double(b.maxY)
        #expect(abs(bWidth - 547) < 0.5)          // 0.38 * 1440 = 547.2
        #expect(abs(bMaxY - 1376) < 0.5)          // 1440 less 64
    }

    @Test("the map is fitted inside its rectangle, aspect kept and centred")
    func projectionFits() {
        let rect = CGRect(x: 100, y: 50, width: 400, height: 400)
        let wide = CornerMapProjection(box: MapBox(minEast: 0, maxEast: 8000, minNorth: 0, maxNorth: 4000), in: rect)
        #expect(abs(wide.fitted.width / wide.fitted.height - 2) < 1e-9)
        #expect(wide.fitted.width == 400)
        #expect(abs(wide.fitted.minY - (50 + (400 - 200) / 2)) < 1e-9)
        // North is up: the north edge is at the top of the fitted box, the west edge at its left.
        let nw = wide.point(east: 0, north: 4000)
        #expect(abs(nw.x - wide.fitted.minX) < 1e-9 && abs(nw.y - wide.fitted.minY) < 1e-9)
        let se = wide.point(east: 8000, north: 0)
        #expect(abs(se.x - wide.fitted.maxX) < 1e-9 && abs(se.y - wide.fitted.maxY) < 1e-9)
        // The affine the shaders use gives the same points.
        let a = wide.affine
        let p = wide.point(east: 1234, north: 567)
        #expect(abs(Double(a.offset.x + a.slope.x * 1234) - p.x) < 1e-3)
        #expect(abs(Double(a.offset.y + a.slope.y * 567) - p.y) < 1e-3)
    }

    @Test("the whole view uses the 32 m level, tier 2 only under 60,000 segments")
    func wholeDetail() {
        func levels(_ counts: [Int]) -> [MapRoads.Level] {
            [2.0, 8.0, 32.0].enumerated().map { i, tol in
                MapRoads.Level(toleranceM: Float(tol), segmentCount: counts[i], tierFirst: [0, 0, 0],
                               tierCount: [0, 0, 0], blockOffset: 0)
            }
        }
        let small = CornerMapDetail.choose(for: .whole, levels: levels([900_000, 300_000, 59_999]))
        #expect(small == CornerMapDetail(level: 2, tiers: 0...2))
        let medium = CornerMapDetail.choose(for: .whole, levels: levels([900_000, 300_000, 60_000]))
        #expect(medium == CornerMapDetail(level: 2, tiers: 0...1))
    }

    @Test("the near view uses the 8 m level and all tiers; off draws nothing")
    func nearDetail() {
        let levels = [2.0, 8.0, 32.0].map {
            MapRoads.Level(toleranceM: Float($0), segmentCount: 10, tierFirst: [0, 0, 0], tierCount: [0, 0, 0], blockOffset: 0)
        }
        #expect(CornerMapDetail.choose(for: .near, levels: levels) == CornerMapDetail(level: 1, tiers: 0...2))
        #expect(CornerMapDetail.choose(for: .off, levels: levels) == nil)
        #expect(CornerMapDetail.choose(for: .whole, levels: []) == nil)
    }

    @Test("the near window re-centres only past an eighth of its span")
    func nearRecentre() {
        let window = NearWindow(centreEast: 1000, centreNorth: -2000)
        #expect(NearWindow.span == 5000)
        #expect(!window.needsRecentre(east: 1000 + 600, north: -2000))
        #expect(window.needsRecentre(east: 1000 + 650, north: -2000))
        #expect(window.updated(east: 1500, north: -2000) == window)
        let moved = window.updated(east: 3000, north: -2000)
        #expect(moved == NearWindow(centreEast: 3000, centreNorth: -2000))
        let box = moved.box
        #expect(box.minEast == 3000 - 2500 && box.maxNorth == -2000 + 2500)
    }

    @Test("road tiers step in width and brightness; water is 55 per cent")
    func styles() {
        #expect(CornerMapStyle.roadWidth(tier: 0, scale: 1) == 2)
        #expect(CornerMapStyle.roadWidth(tier: 1, scale: 2) == 3)
        #expect(CornerMapStyle.roadWidth(tier: 2, scale: 0.5) == 0.5)
        #expect(CornerMapStyle.roadBrightness(tier: 0) == 1)
        #expect(CornerMapStyle.roadBrightness(tier: 1) == 0.7)
        #expect(CornerMapStyle.roadBrightness(tier: 2) == 0.32)
        #expect(CornerMapStyle.waterBrightness == 0.55)
    }

    @Test("a route is closed back to its first sample when it returns to it")
    func routeLoop() {
        let east = [0.0, 10, 20, 20, 10, 0.5]
        let north = [0.0, 0, 0, 10, 10, 0.2]
        let segs = CornerMapRoute.segments(east: east, north: north, spacing: 10)
        #expect(segs.count == 6)                 // five steps plus the closing step
        let last = segs[segs.count - 1]
        #expect(last.x == 0.5 && last.y == 0.2 && last.z == 0 && last.w == 0)
        // A route that does not come back is not closed.
        let open = CornerMapRoute.segments(east: [0, 10, 500], north: [0, 0, 0], spacing: 10)
        #expect(open.count == 2)
    }

    @Test("water features under the size threshold are dropped; a connected shore is kept")
    func waterFilter() {
        // A 100 m shore made of two joined pieces, and a 5 m pond, far away.
        let shore: [SIMD4<Float>] = [SIMD4(0, 0, 50, 0), SIMD4(50, 0, 100, 0), SIMD4(100, 0, 100, 0.5)]
        let pond: [SIMD4<Float>] = [SIMD4(1000, 1000, 1005, 1000), SIMD4(1005, 1000, 1005, 1005), SIMD4(1005, 1005, 1000, 1000)]
        let kept = CornerMapWater.keepLarge(shore + pond, minDimension: 50)
        #expect(kept.count == 3)
        #expect(kept.allSatisfy { $0.x < 500 })
        #expect(CornerMapWater.keepLarge(pond, minDimension: 50).isEmpty)
        #expect(CornerMapStyle.waterWholeShare == 0.015 && CornerMapStyle.waterNearShare == 0.003)
    }

    @Test("Tab with no modifier steps the map; other keys and modified Tab do not")
    func tabKey() {
        #expect(CornerMapKey.tabKeyCode == 48)
        #expect(CornerMapKey.stepsMap(keyCode: 48, command: false, control: false, option: false))
        #expect(!CornerMapKey.stepsMap(keyCode: 48, command: true, control: false, option: false))
        #expect(!CornerMapKey.stepsMap(keyCode: 48, command: false, control: true, option: false))
        #expect(!CornerMapKey.stepsMap(keyCode: 48, command: false, control: false, option: true))
        // Command-O (keyCode 31) never steps the map.
        #expect(!CornerMapKey.stepsMap(keyCode: 31, command: true, control: false, option: false))
        #expect(!CornerMapKey.stepsMap(keyCode: 31, command: false, control: false, option: false))
    }

    @Test("the key list names Tab as MAP under VIEW, and the handler answers to it")
    func tabInLegend() {
        let view = KeyLegend.groups.first { $0.title == "VIEW" }
        #expect(view?.entries.contains(KeyLegend.Entry(key: "TAB", label: "MAP", manualOnly: false)) == true)
        #expect(KeyLegend.actionKeys.contains("tab"))
        #expect(KeyLegend.namedKeys.contains("tab"))
    }
}
