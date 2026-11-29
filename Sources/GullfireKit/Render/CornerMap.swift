import CoreGraphics
import Foundation
import simd

// The corner map (1.4 step 2): the package from above, drawn in a square in the bottom-right corner while flying.
// Pure layout, projection, detail choice and key decisions. The Metal drawing is in CornerMapRenderer.swift.

/// What the corner map shows. Tab steps off, whole, whole with borders, near, off. The suburb borders are left out of
/// the plain whole view (too busy on Cook County, owner, deck suburbs-final-1-4-2026-11-28) and drawn in the next step.
public enum CornerMapMode: Int, Sendable, CaseIterable {
    case off, whole, wholeBorders, near

    /// The mode Tab moves to.
    public var next: CornerMapMode {
        switch self {
        case .off: .whole
        case .whole: .wholeBorders
        case .wholeBorders: .near
        case .near: .off
        }
    }

    public var isOn: Bool { self != .off }

    /// Whether the shared suburb borders are drawn: in the whole view with borders and in the near view.
    public var showsBorders: Bool { self == .wholeBorders || self == .near }

    /// The name the capture hook (GULLFIRE_MAP) reads: "whole", "whole-borders" or "near". Nil for off.
    public init?(hookName: String) {
        switch hookName {
        case "whole": self = .whole
        case "whole-borders": self = .wholeBorders
        case "near": self = .near
        default: return nil
        }
    }
}

/// The map's place in the drawable. Everything is in drawable pixels; `scale` is drawable height / 1440, the same
/// reference the line widths use, so the map reads the same at every window size.
public enum CornerMapLayout {
    /// Side of the square, as a share of the drawable's shorter side.
    public static let sideFraction = 0.38
    /// Gap from the right edge, in points at scale 1.
    public static let marginPt = 24.0
    /// Band kept clear along the bottom for the HUD strip (step 3), in points at scale 1.
    public static let bottomBandPt = 64.0

    public static func scale(drawableHeight: Double) -> Double {
        drawableHeight / 1440
    }

    public static func rect(drawable: CGSize, scale: Double) -> CGRect {
        let side = (sideFraction * min(drawable.width, drawable.height)).rounded(.down)
        let margin = marginPt * scale
        let bottom = bottomBandPt * scale
        let x = (drawable.width - margin - side).rounded(.down)
        let y = (drawable.height - bottom - side).rounded(.down)
        return CGRect(x: x, y: y, width: side, height: side)
    }
}

/// A rectangle of the map in metres from the package origin (east, north).
public struct MapBox: Equatable, Sendable {
    public var minEast: Double
    public var maxEast: Double
    public var minNorth: Double
    public var maxNorth: Double

    public init(minEast: Double, maxEast: Double, minNorth: Double, maxNorth: Double) {
        self.minEast = minEast
        self.maxEast = maxEast
        self.minNorth = minNorth
        self.maxNorth = maxNorth
    }

    public init(extent: Manifest.Extent) {
        self.init(minEast: extent.minEast, maxEast: extent.maxEast, minNorth: extent.minNorth, maxNorth: extent.maxNorth)
    }

    public var width: Double { maxEast - minEast }
    public var height: Double { maxNorth - minNorth }
}

/// The near view: a square of `span` metres centred where the map was last centred. It moves only when the aircraft
/// has gone more than an eighth of the span from that centre, so the cached texture is rebuilt rarely.
public struct NearWindow: Equatable, Sendable {
    public static let span = 5000.0

    public var centreEast: Double
    public var centreNorth: Double

    public init(centreEast: Double, centreNorth: Double) {
        self.centreEast = centreEast
        self.centreNorth = centreNorth
    }

    public var box: MapBox {
        let h = Self.span / 2
        return MapBox(minEast: centreEast - h, maxEast: centreEast + h, minNorth: centreNorth - h, maxNorth: centreNorth + h)
    }

    /// True when the aircraft is more than `span / 8` from the centre.
    public func needsRecentre(east: Double, north: Double) -> Bool {
        hypot(east - centreEast, north - centreNorth) > Self.span / 8
    }

    /// This window, moved to the aircraft when it has drifted too far; otherwise unchanged.
    public func updated(east: Double, north: Double) -> NearWindow {
        needsRecentre(east: east, north: north) ? NearWindow(centreEast: east, centreNorth: north) : self
    }
}

/// Maps package metres to drawable pixels: the box fitted inside a rectangle, aspect kept, centred, north up.
public struct CornerMapProjection: Equatable, Sendable {
    public let box: MapBox
    /// The box's place inside the rectangle, in the same pixel space as the rectangle.
    public let fitted: CGRect
    /// Pixels per metre.
    public let pixelsPerMetre: Double

    public init(box: MapBox, in rect: CGRect) {
        self.box = box
        let k = min(rect.width / box.width, rect.height / box.height)
        pixelsPerMetre = k
        let w = box.width * k, h = box.height * k
        fitted = CGRect(x: rect.minX + (rect.width - w) / 2, y: rect.minY + (rect.height - h) / 2, width: w, height: h)
    }

    public func point(east: Double, north: Double) -> CGPoint {
        CGPoint(x: fitted.minX + (east - box.minEast) * pixelsPerMetre,
                y: fitted.minY + (box.maxNorth - north) * pixelsPerMetre)
    }

    /// The affine map the shaders use: x = a.x + b.x * east, y = a.y + b.y * north.
    public var affine: (offset: SIMD2<Float>, slope: SIMD2<Float>) {
        let k = pixelsPerMetre
        return (SIMD2(Float(fitted.minX - box.minEast * k), Float(fitted.minY + box.maxNorth * k)),
                SIMD2(Float(k), Float(-k)))
    }
}

/// Which levels and tiers of `map.bin` the map draws (D2 and the plan's detail rule).
public struct CornerMapDetail: Equatable, Sendable {
    /// Index into `MapRoads.levels` (0 is the finest).
    public let level: Int
    /// Road tiers drawn, in order from the widest.
    public let tiers: ClosedRange<Int>

    /// Whole view: the 32 m level, tiers 0 and 1, and tier 2 too when that level has under 60,000 segments.
    /// Near view: the 8 m level, all tiers.
    public static func choose(for mode: CornerMapMode, levels: [MapRoads.Level]) -> CornerMapDetail? {
        guard mode.isOn, !levels.isEmpty else { return nil }
        switch mode {
        case .off:
            return nil
        case .whole, .wholeBorders:
            let index = levels.firstIndex { $0.toleranceM == 32 } ?? levels.count - 1
            let total = levels[index].segmentCount
            return CornerMapDetail(level: index, tiers: 0...(total < 60_000 ? 2 : 1))
        case .near:
            let index = levels.firstIndex { $0.toleranceM == 8 } ?? min(1, levels.count - 1)
            return CornerMapDetail(level: index, tiers: 0...2)
        }
    }
}

/// How each part of the map is drawn: width in pixels and brightness as a share of the palette's ink (D2).
public enum CornerMapStyle {
    /// The widest-to-finest road tiers: width at scale 1 in pixels, and brightness.
    public static func roadWidth(tier: Int, scale: Double) -> Double {
        [2.0, 1.5, 1.0][min(max(tier, 0), 2)] * scale
    }

    public static func roadBrightness(tier: Int) -> Double {
        [1.0, 0.7, 0.32][min(max(tier, 0), 2)]
    }

    /// Water: dotted, at 55 per cent of the ink. The dots are the difference from roads, not the colour.
    public static let waterBrightness = 0.55
    /// A water feature (a connected run of shore or river lines) is drawn only when its larger side is at least this
    /// share of the map's span: 1.5 per cent in the whole view, 0.3 per cent in the near view.
    public static let waterWholeShare = 0.015
    public static let waterNearShare = 0.003
    public static let waterDashOnPx = 2.0
    public static let waterDashPeriodPx = 5.0

    /// Shared borders (1.4 suburb names): a black casing line, then dots in the ink at full brightness on top. Near view:
    /// casing 13, dots of radius 4, one every 12 (points at scale 1). Whole view: 7, 2 and 7. Dots and casing differ in
    /// size and spacing as well as in colour, so nothing is told by colour alone.
    public static func borderStyle(near: Bool, scale: Double) -> (casing: Double, radius: Double, spacing: Double) {
        near ? (13 * scale, 4 * scale, 12 * scale) : (7 * scale, 2 * scale, 7 * scale)
    }

    /// The flown route: a dashed line at full ink with a black casing of `routeCasingPt` on each side.
    public static let routeWidthPt = 5.0
    public static let routeCasingPt = 2.0
    public static let routeDashOnPt = 10.0
    public static let routeDashPeriodPt = 16.0

    /// The aircraft marker, in points at scale 1: a ring of 28 pt across, a chevron 18 pt long, ink lines 2.5 pt wide with a
    /// 2 pt black outline on each side.
    public static let ringRadiusPt = 14.0
    public static let chevronLengthPt = 18.0
    public static let chevronWidthPt = 14.0
    public static let aircraftLinePt = 2.5
    public static let aircraftOutlinePt = 2.0
    public static let borderPt = 2.0
    public static let ringSegments = 24
}

/// The key decision for the map. Tab steps the map; the window's key-view loop must not see it, so the flight view
/// consumes it when this returns true. ⌘, ⌃ and ⌥ with Tab are not the map's key.
public enum CornerMapKey {
    public static let tabKeyCode: UInt16 = 48

    public static func stepsMap(keyCode: UInt16, command: Bool, control: Bool, option: Bool) -> Bool {
        keyCode == tabKeyCode && !command && !control && !option
    }
}

/// The flown route as line segments in package metres (east, north, east, north), one per sample step. A loop is closed
/// with a segment from the last sample back to the first when they are within ten sample spacings.
public enum CornerMapRoute {
    public static func segments(east: [Double], north: [Double], spacing: Double) -> [SIMD4<Float>] {
        let n = min(east.count, north.count)
        guard n >= 2 else { return [] }
        var out: [SIMD4<Float>] = []
        out.reserveCapacity(n)
        for i in 0..<(n - 1) {
            out.append(SIMD4(Float(east[i]), Float(north[i]), Float(east[i + 1]), Float(north[i + 1])))
        }
        let gap = hypot(east[n - 1] - east[0], north[n - 1] - north[0])
        if gap > 0, gap <= 10 * spacing {
            out.append(SIMD4(Float(east[n - 1]), Float(north[n - 1]), Float(east[0]), Float(north[0])))
        }
        return out
    }
}

/// Water features for the map: the water lines are joined into connected features (segments whose ends meet), and a
/// feature is kept when its larger side is at least `minDimension` metres. Ponds and puddles go; shores and rivers stay.
public enum CornerMapWater {
    /// For each segment, the larger side (metres) of the connected feature it belongs to, where two segments are in the
    /// same feature only when they share an end point (to 0.5 m).
    public static func featureSizes(_ segments: [SIMD4<Float>]) -> [Double] {
        guard !segments.isEmpty else { return [] }
        struct Key: Hashable { let x: Int64; let y: Int64 }
        var index: [Key: Int] = [:]
        var parent: [Int] = []
        func node(_ x: Float, _ y: Float) -> Int {
            let k = Key(x: Int64((Double(x) * 2).rounded()), y: Int64((Double(y) * 2).rounded()))
            if let i = index[k] { return i }
            let i = parent.count
            parent.append(i)
            index[k] = i
            return i
        }
        func find(_ i: Int) -> Int {
            var i = i
            while parent[i] != i {
                parent[i] = parent[parent[i]]
                i = parent[i]
            }
            return i
        }
        var ends: [(Int, Int)] = []
        ends.reserveCapacity(segments.count)
        for s in segments {
            let a = node(s.x, s.y), b = node(s.z, s.w)
            ends.append((a, b))
            let ra = find(a), rb = find(b)
            if ra != rb { parent[ra] = rb }
        }
        var lo = [SIMD2<Double>](repeating: SIMD2(.infinity, .infinity), count: parent.count)
        var hi = [SIMD2<Double>](repeating: SIMD2(-.infinity, -.infinity), count: parent.count)
        for (i, s) in segments.enumerated() {
            let r = find(ends[i].0)
            for p in [SIMD2<Double>(Double(s.x), Double(s.y)), SIMD2(Double(s.z), Double(s.w))] {
                lo[r] = pointwiseMin(lo[r], p)
                hi[r] = pointwiseMax(hi[r], p)
            }
        }
        return (0..<segments.count).map { i in
            let r = find(ends[i].0)
            return max(hi[r].x - lo[r].x, hi[r].y - lo[r].y)
        }
    }

    /// The segments whose feature's larger side is at least `minDimension` metres. Ponds and puddles go; shores and rivers stay.
    public static func keepLarge(_ segments: [SIMD4<Float>], minDimension: Double) -> [SIMD4<Float>] {
        let sizes = featureSizes(segments)
        return zip(segments, sizes).filter { $0.1 >= minDimension }.map(\.0)
    }
}
