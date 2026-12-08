import CoreGraphics
import Foundation
import Testing
import simd
@testable import GullfireKit

/// 1.5 spike 2: the big corner (size, keys, layout) and the click's ground point.

@Suite("big corner: size, keys, layout")
struct CornerMapBigSizeTests {
    static let drawables: [(name: String, size: CGSize)] = [
        ("2560x1440", CGSize(width: 2560, height: 1440)),
        ("1920x1080", CGSize(width: 1920, height: 1080)),
        ("1440x900", CGSize(width: 1440, height: 900)),
        ("5760x3240", CGSize(width: 5760, height: 3240)),
    ]

    @Test("the size toggles and the big corner is about 1.8 times the small one")
    func sizeToggle() {
        #expect(CornerMapSize.small.other == .big)
        #expect(CornerMapSize.big.other == .small)
        #expect(CornerMapLayout.sideFraction == 0.38)
        let d = CGSize(width: 2560, height: 1440)
        let small = CornerMapLayout.rect(drawable: d, scale: 1)
        let big = CornerMapLayout.rect(drawable: d, scale: 1, size: .big)
        #expect(small == CornerMapLayout.rect(drawable: d, scale: 1, size: .small))
        #expect(small.width == 547)
        #expect(abs(big.width - 1008) <= 1)   // 0.70 * 1440 rounds down from 1007.9999
        let ratio = Double(big.width / small.width)
        #expect(ratio > 1.75 && ratio < 1.9, "ratio \(ratio)")
        // Same margin, same bottom band: the corner grows up and to the left.
        #expect(big.maxX == small.maxX && big.maxY == small.maxY)
    }

    @Test("Shift-Tab switches the size; Tab with Shift does not step the mode; ⌘ ⌃ ⌥ do nothing")
    func keys() {
        for command in [false, true] {
            for control in [false, true] {
                for option in [false, true] {
                    let plain = !command && !control && !option
                    #expect(CornerMapKey.switchesSize(keyCode: 48, command: command, control: control, option: option, shift: true) == plain)
                    #expect(CornerMapKey.stepsMap(keyCode: 48, command: command, control: control, option: option, shift: false) == plain)
                    // Shift decides which of the two it is: never both, never Tab's step with Shift held.
                    #expect(!CornerMapKey.stepsMap(keyCode: 48, command: command, control: control, option: option, shift: true))
                    #expect(!CornerMapKey.switchesSize(keyCode: 48, command: command, control: control, option: option, shift: false))
                }
            }
        }
        #expect(!CornerMapKey.switchesSize(keyCode: 49, command: false, control: false, option: false, shift: true))
        // The old four-argument call still means "Tab with nothing held".
        #expect(CornerMapKey.stepsMap(keyCode: 48, command: false, control: false, option: false))
    }

    @Test("the key list has SHIFT TAB / MAP SIZE right after TAB / MAP")
    func legendRow() throws {
        let view = try #require(KeyLegend.groups.first { $0.title == "VIEW" })
        let tab = try #require(view.entries.firstIndex { $0.key == "TAB" })
        #expect(view.entries[tab + 1] == KeyLegend.Entry(key: "SHIFT TAB", label: "MAP SIZE", manualOnly: false))
    }

    /// The overlays' sizes in points, as the measured SwiftUI views (OverlayLayoutTests.measured), at 1 and 2 points per pixel.
    @Test("at four drawable sizes and the small and big corners nothing overlaps, everything is inside and above the strip")
    func layoutBothSizes() {
        let measured: [(keys: CGSize, route: CGSize)] = [
            (CGSize(width: 292, height: 490), CGSize(width: 249, height: 232)),
            (CGSize(width: 340, height: 600), CGSize(width: 300, height: 320)),
        ]
        for (name, size) in Self.drawables {
            let scale = CornerMapLayout.scale(drawableHeight: Double(size.height))
            let window = CGRect(origin: .zero, size: size)
            let top = CGSize(width: 420 * scale, height: 340 * scale)
            // The full map lies under the HUD, the key list and the route list by design: FullMapTests checks its layout.
            for cornerSize in [CornerMapSize.small, .big] {
                for ppp in [1.0, 2.0] {
                    for m in measured {
                        let keys = CGSize(width: m.keys.width * ppp, height: m.keys.height * ppp)
                        let route = CGSize(width: m.route.width * ppp, height: m.route.height * ppp)
                        for keysOn in [false, true] {
                            for routeOn in [false, true] {
                                let layout = OverlayLayout.make(drawable: size, scale: scale, topLeft: top,
                                                                keys: keysOn ? keys : nil, route: routeOn ? route : nil,
                                                                mapOn: true, mapSize: cornerSize)
                                let label = "\(name) \(cornerSize) ppp \(ppp) keys \(keysOn) route \(routeOn)"
                                #expect(OverlayLayout.overlaps(layout.all).isEmpty, "\(label): overlaps \(OverlayLayout.overlaps(layout.all))")
                                for rect in layout.all {
                                    #expect(rect.minX >= 0 && rect.minY >= 0 && rect.maxX <= window.maxX && rect.maxY <= window.maxY,
                                            "\(label): \(rect) outside the window")
                                }
                                for rect in [layout.map, layout.keys, layout.route].compactMap({ $0 }) {
                                    #expect(rect.maxY <= layout.strip.minY, "\(label): \(rect) reaches the strip")
                                }
                                let map = layout.map
                                #expect(map?.width == CornerMapLayout.rect(drawable: size, scale: scale, size: cornerSize).width)
                            }
                        }
                    }
                }
            }
        }
    }

    @Test("with the HUD's key list on and the big corner, the key list keeps its natural size at the four sizes (ppp 1)")
    func keyListKeepsRoomWithBigCorner() {
        for (name, size) in Self.drawables {
            let scale = CornerMapLayout.scale(drawableHeight: Double(size.height))
            let keys = CGSize(width: 292, height: 490)
            let layout = OverlayLayout.make(drawable: size, scale: scale, topLeft: CGSize(width: 420 * scale, height: 340 * scale),
                                            keys: keys, route: nil, mapOn: true, mapSize: .big)
            let rect = layout.keys
            // The key list is at most as tall as its view; at 1440 x 900 at 1 point per pixel it is clipped only by the top block.
            #expect(rect != nil, "\(name) key list placed")
            #expect((rect?.width ?? 0) >= keys.width, "\(name) key list width")
        }
    }
}

@Suite("corner click: ground point")
struct CornerMapPickTests {

    /// 400 x 400 m box centred on (100, 50) in a 400 px square: 1 px per metre; (0,0) maps to pixel (-100+..). Scale 1.
    static var projection: CornerMapProjection {
        CornerMapProjection(box: MapBox(minEast: -100, maxEast: 300, minNorth: -150, maxNorth: 250),
                            in: CGRect(x: 1000, y: 500, width: 400, height: 400))
    }

    @Test("ground is the inverse of point, and nil outside the fitted box")
    func inverse() throws {
        let proj = Self.projection
        for (e, n) in [(0.0, 0.0), (299.0, 249.0), (-99.0, -149.0), (123.4, 56.7)] {
            let g = try #require(proj.ground(at: proj.point(east: e, north: n)))
            #expect(abs(g.x - e) < 1e-9 && abs(g.y - n) < 1e-9)
        }
        #expect(proj.ground(at: CGPoint(x: 999, y: 600)) == nil)
        #expect(proj.ground(at: CGPoint(x: 1200, y: 901)) == nil)
        // A wide box in a square leaves bars above and below; a click in a bar has no ground.
        let wide = CornerMapProjection(box: MapBox(minEast: 0, maxEast: 1000, minNorth: 0, maxNorth: 500),
                                       in: CGRect(x: 0, y: 0, width: 100, height: 100))
        #expect(wide.fitted.height == 50)
        #expect(wide.ground(at: CGPoint(x: 50, y: 10)) == nil)
        #expect(wide.ground(at: CGPoint(x: 50, y: 50)) != nil)
    }

}

@Suite("corner click: only the big map takes clicks")
struct CornerMapClickSizeTests {
    @Test("the small map and an off map take no clicks; the big and full maps take them in every on mode")
    func onlyTheBigMapTakesClicks() {
        for mode in CornerMapMode.allCases {
            #expect(!CornerMapPick.takesClicks(mode: mode, size: .small), "\(mode) small took a click")
            #expect(CornerMapPick.takesClicks(mode: mode, size: .big) == mode.isOn, "\(mode) big")
            #expect(CornerMapPick.takesClicks(mode: mode, size: .full) == mode.isOn, "\(mode) full")
        }
    }
}
