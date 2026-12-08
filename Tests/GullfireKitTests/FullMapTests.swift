import CoreGraphics
import Foundation
import Testing
import simd
@testable import GullfireKit

/// M2b: the third map size, full. Shift-Tab's steps, the map's place, the preview's place, and the overlay layout over it.
@Suite("full map: size, layout, preview")
struct FullMapTests {
    static let drawables: [CGSize] = [
        CGSize(width: 2560, height: 1440), CGSize(width: 1920, height: 1080), CGSize(width: 1440, height: 900),
        CGSize(width: 5760, height: 3240), CGSize(width: 1280, height: 1024),
    ]

    @Test("Shift-Tab steps small, big, full, small with the map on; small and big only with it off")
    func steps() {
        #expect(CornerMapSize.small.next(mapOn: true) == .big)
        #expect(CornerMapSize.big.next(mapOn: true) == .full)
        #expect(CornerMapSize.full.next(mapOn: true) == .small)
        #expect(CornerMapSize.small.next(mapOn: false) == .big)
        #expect(CornerMapSize.big.next(mapOn: false) == .small)
        #expect(CornerMapSize.full.next(mapOn: false) == .small)
    }

    @Test("only full pauses the flight")
    func onlyFullPauses() {
        #expect(CornerMapSize.allCases.filter(\.pausesFlight) == [.full])
    }

    @Test("the full map fills the window but its margins and the HUD's band, and is far bigger than the big corner")
    func fullRect() {
        for d in Self.drawables {
            let scale = CornerMapLayout.scale(drawableHeight: Double(d.height))
            let full = CornerMapLayout.rect(drawable: d, scale: scale, size: .full)
            let big = CornerMapLayout.rect(drawable: d, scale: scale, size: .big)
            let margin = (CornerMapLayout.marginPt * scale).rounded(.down)
            let band = (CornerMapLayout.bottomBandPt * scale).rounded(.down)
            #expect(abs(Double(full.minX) - margin) < 0.5 && abs(Double(full.minY) - margin) < 0.5, "\(d)")
            #expect(abs(Double(full.maxX) - (Double(d.width) - margin)) < 0.5, "\(d) \(full)")
            #expect(abs(Double(full.maxY) - (Double(d.height) - band)) < 0.5, "\(d): the map's bottom meets the HUD's band")
            #expect(full.width * full.height > 2 * big.width * big.height, "\(d)")
        }
    }

    @Test("the preview is in the map's bottom-right corner, at the window's aspect, a quarter of its width, title above image")
    func previewPlace() {
        for d in Self.drawables {
            let scale = CornerMapLayout.scale(drawableHeight: Double(d.height))
            let map = CornerMapLayout.rect(drawable: d, scale: scale, size: .full)
            let p = FullMapPreview.make(drawable: d, scale: scale)
            #expect(map.contains(p.panel), "\(d): the panel leaves the map")
            #expect(p.panel.contains(p.image) && p.panel.contains(p.title), "\(d)")
            #expect(!p.title.intersects(p.image), "\(d): the title covers the image")
            #expect(p.title.maxY <= p.image.minY, "\(d): the title is above the image")
            #expect(abs(p.image.width - (FullMapPreview.widthShare * d.width).rounded(.down)) < 1, "\(d)")
            let aspect = p.image.width / p.image.height, window = d.width / d.height
            #expect(abs(aspect - window) / window < 0.01, "\(d): aspect \(aspect) against \(window)")
            // Bottom right: nearer the right and bottom edges than the left and top ones.
            #expect(map.maxX - p.panel.maxX < p.panel.minX - map.minX, "\(d)")
            #expect(map.maxY - p.panel.maxY < p.panel.minY - map.minY, "\(d)")
        }
    }

    @Test("the preview's plate never covers its image, and its title fits on the title band")
    func previewPlate() {
        for d in Self.drawables {
            let scale = CornerMapLayout.scale(drawableHeight: Double(d.height))
            let p = FullMapPreview.make(drawable: d, scale: scale)
            let plate = Renderer.previewPlate(p, ink: SIMD3(0, 1, 0), scale: scale)
            for r in plate.rects {
                let rect = CGRect(x: r.x, y: r.y, width: r.width, height: r.height)
                #expect(!rect.intersects(p.image), "\(d): plate rect \(rect) over the image \(p.image)")
                #expect(p.panel.contains(rect), "\(d): plate rect \(rect) outside the panel")
            }
            let run = try! #require(plate.runs.first)
            let metrics = TextFont.metrics(pixelSize: run.pixelSize)
            let width = TextLayout.width(run.text, metrics: metrics)
            #expect(run.x + width <= p.panel.maxX, "\(d): the title is \(width) px wide in a \(p.panel.width) px panel")
            #expect(run.y >= p.title.minY && run.y + metrics.lineHeight <= p.title.maxY + 1, "\(d)")
        }
    }

    @Test("at full size the route list sits over the map and keeps its height; nothing reaches the strip")
    func layoutOverFull() {
        for d in Self.drawables {
            let scale = CornerMapLayout.scale(drawableHeight: Double(d.height))
            let layout = OverlayLayout.make(drawable: d, scale: scale, topLeft: CGSize(width: 420 * scale, height: 120 * scale),
                                            keys: CGSize(width: 292, height: 490), route: CGSize(width: 249, height: 232),
                                            mapOn: true, mapSize: .full)
            let map = try! #require(layout.map)
            #expect(map == CornerMapLayout.rect(drawable: d, scale: scale, size: .full))
            let route = try! #require(layout.route)
            #expect(route.height == 232, "\(d): the route list was squeezed to \(route.height)")
            for rect in [layout.map, layout.keys, layout.route].compactMap({ $0 }) {
                #expect(rect.maxY <= layout.strip.minY, "\(d): \(rect) reaches the strip")
            }
        }
    }
}
