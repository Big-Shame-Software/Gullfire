import CoreGraphics

// Where the flight overlays sit (1.4 step 3, D4): all in drawable pixels, from the drawable size and its scale
// (drawable height / 1440, the reference the map and line widths use). The bottom strip is the bottom band; the corner
// map sits above it, bottom right; the key list sits above it, bottom left; the route list is centred above it and
// moves up when it would meet the key list or the map. The top-left block is the HUD's text.
// Nothing here draws: the SwiftUI views are given their rects in points (pixels divided by the backing scale).

public struct OverlayLayout: Sendable, Equatable {
    /// The strip along the bottom, the full width.
    public var strip: CGRect
    /// The corner map, or nil when it is off.
    public var map: CGRect?
    /// The key list, bottom left, clipped in height when the window is short (never over the strip).
    public var keys: CGRect?
    /// The route list, centred above the strip; nil when it is not shown.
    public var route: CGRect?
    /// The HUD's top-left block.
    public var topLeft: CGRect

    /// Gap between overlays, at scale 1, in pixels (before scaling).
    public static let gapPt = 24.0
    /// The top-left block's inset from the window's corner, at scale 1.
    public static let insetPt = 16.0

    /// The layout. `topLeft`, `keys` and `route` are sizes in pixels; `keys` and `route` are nil when they are not shown.
    public static func make(drawable: CGSize, scale: Double, topLeft: CGSize, keys: CGSize?, route: CGSize?,
                            mapOn: Bool, mapSize: CornerMapSize = .small) -> OverlayLayout {
        let W = drawable.width, H = drawable.height
        let gap = (gapPt * scale).rounded(.down)
        let inset = (insetPt * scale).rounded(.down)
        let band = (CornerMapLayout.bottomBandPt * scale).rounded(.down)
        let stripRect = CGRect(x: 0, y: H - band, width: W, height: band)
        let stripTop = H - band

        let topRect = CGRect(x: inset, y: inset, width: topLeft.width, height: topLeft.height)

        let mapRect: CGRect? = mapOn ? CornerMapLayout.rect(drawable: drawable, scale: scale, size: mapSize) : nil

        // Key list: bottom left, its bottom gap above the strip, its top below the top-left block where they share columns.
        var keysRect: CGRect?
        if let keys {
            let bottom = stripTop - gap
            var top = inset
            if topRect.minX < inset + keys.width, topRect.maxX > inset {
                top = topRect.maxY + gap
            }
            let height = max(0, min(keys.height, bottom - top))
            keysRect = CGRect(x: inset, y: bottom - height, width: keys.width, height: height)
        }

        // Route list: centred, above the strip, moved up over the key list or the map when they share its columns.
        var routeRect: CGRect?
        if let route {
            let x = ((W - route.width) / 2).rounded(.down)
            func place(_ obstacles: [CGRect]) -> CGRect {
                var bottom = stripTop - gap
                for obstacle in obstacles where obstacle.height > 0 {
                    if obstacle.minX < x + route.width, obstacle.maxX > x {
                        bottom = min(bottom, obstacle.minY - gap)
                    }
                }
                // Moved up as far as the window's top edge allows; a list still taller than that is clipped to its rect.
                var top = max(inset, bottom - route.height)
                if topRect.minX < x + route.width, topRect.maxX > x {
                    top = max(top, topRect.maxY + gap)
                }
                let height = max(0, bottom - top)
                return CGRect(x: x, y: bottom - height, width: route.width, height: height)
            }
            // The full map lies under everything (M2b): the route list sits over it, as the HUD's text does.
            let mapObstacle = mapSize == .full ? nil : mapRect
            var rect = place([keysRect, mapObstacle].compactMap { $0 })
            // In a window too short for both, the route list (shown for a few seconds after C) wins: the key list is
            // hidden while it shows, rather than the route list getting no room.
            if rect.height < route.height, keysRect != nil {
                let without = place([mapObstacle].compactMap { $0 })
                if without.height > rect.height {
                    rect = without
                    keysRect = nil
                }
            }
            routeRect = rect
        }

        return OverlayLayout(strip: stripRect, map: mapRect, keys: keysRect, route: routeRect, topLeft: topRect)
    }

    /// The pairs of rectangles that intersect (by index into `rects`). Empty means nothing overlaps. Zero-area rectangles
    /// never intersect anything.
    public static func overlaps(_ rects: [CGRect]) -> [(Int, Int)] {
        var pairs: [(Int, Int)] = []
        for i in rects.indices {
            for j in rects.indices where j > i {
                let a = rects[i], b = rects[j]
                guard !a.isEmpty, !b.isEmpty else { continue }
                if a.intersects(b) { pairs.append((i, j)) }
            }
        }
        return pairs
    }

    /// The overlay rectangles in a fixed order (strip, top left, map, keys, route), nil ones left out.
    public var all: [CGRect] {
        [strip, topLeft, map, keys, route].compactMap { $0 }
    }
}
