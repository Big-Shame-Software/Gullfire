import CoreGraphics
import Foundation
import simd

// The corner map (1.4 step 2): the package from above, drawn in a square in the bottom-right corner while flying.
// Pure layout, projection, detail choice and key decisions. The Metal drawing is in CornerMapRenderer.swift.

/// What the corner map shows. Tab steps off, whole, near, off (L1, D-0079: borders and names follow the label switches, so the
/// old "whole with borders" step went).
public enum CornerMapMode: Int, Sendable, CaseIterable {
    case off, whole, near

    /// The mode Tab moves to.
    public var next: CornerMapMode {
        switch self {
        case .off: .whole
        case .whole: .near
        case .near: .off
        }
    }

    public var isOn: Bool { self != .off }

    /// The name the capture hook (GULLFIRE_MAP) reads: "whole" or "near" ("whole-borders", from before L1, is "whole"). Nil for off.
    public init?(hookName: String) {
        switch hookName {
        case "whole", "whole-borders": self = .whole
        case "near": self = .near
        default: return nil
        }
    }
}

/// The map's size. Shift-Tab steps small → big → full → small (D-0016, D-0076): small is 1.4's corner, big is the 1.5
/// corner you click on while the flight goes on (D-0015), and full fills the window over the dimmed, paused flight, with
/// the flight's preview in its corner (D-0070, M2b).
public enum CornerMapSize: Int, Sendable, CaseIterable {
    case small, big, full

    /// Small and big swap; full goes back to small.
    public var other: CornerMapSize { self == .small ? .big : .small }

    /// The size Shift-Tab moves to. With the map off it steps between small and big only, so the map never opens at full
    /// (and pauses the flight) from a key pressed while it was hidden.
    public func next(mapOn: Bool) -> CornerMapSize {
        switch self {
        case .small: .big
        case .big: mapOn ? .full : .small
        case .full: .small
        }
    }

    /// Only the full size pauses the flight and shows the preview (PM, 2026-12-06).
    public var pausesFlight: Bool { self == .full }

    /// Side of the square, as a share of the drawable's shorter side. Small is 1.4's 0.38. Big is 0.70: 1,008 px at
    /// 2560 x 1440, 1.84 times the small side (D-0015 says about 1.8 times, about 1010 px). Full is not a square
    /// (`CornerMapLayout.rect`); 1 here only says it takes the whole height.
    public var sideFraction: Double {
        switch self {
        case .small: 0.38
        case .big: 0.70
        case .full: 1
        }
    }
}

/// The map's place in the drawable. Everything is in drawable pixels; `scale` is drawable height / 1440, the same
/// reference the line widths use, so the map reads the same at every window size.
public enum CornerMapLayout {
    /// Side of the small square, as a share of the drawable's shorter side (`CornerMapSize.small.sideFraction`).
    public static let sideFraction = CornerMapSize.small.sideFraction
    /// Gap from the right edge, in points at scale 1.
    public static let marginPt = 24.0
    /// Band kept clear along the bottom for the HUD strip (step 3), in points at scale 1.
    public static let bottomBandPt = 64.0

    public static func scale(drawableHeight: Double) -> Double {
        drawableHeight / 1440
    }

    public static func rect(drawable: CGSize, scale: Double, size: CornerMapSize = .small) -> CGRect {
        if size == .full {
            // The whole window but the margin on three sides and the HUD's band at the bottom.
            let margin = (marginPt * scale).rounded(.down)
            let bottom = (bottomBandPt * scale).rounded(.down)
            return CGRect(x: margin, y: margin, width: max(1, drawable.width - 2 * margin),
                          height: max(1, drawable.height - bottom - margin))
        }
        let side = (size.sideFraction * min(drawable.width, drawable.height)).rounded(.down)
        let margin = marginPt * scale
        let bottom = bottomBandPt * scale
        let x = (drawable.width - margin - side).rounded(.down)
        let y = (drawable.height - bottom - side).rounded(.down)
        return CGRect(x: x, y: y, width: side, height: side)
    }
}

/// The flight's preview on the full map (M2b): a panel in the map's bottom-right corner with a title band on top and the
/// paused flight's frame below it, at the window's own aspect. A click anywhere on the panel returns to the flight.
public struct FullMapPreview: Equatable, Sendable {
    /// The whole panel: the click target, and what the map's names keep clear of.
    public var panel: CGRect
    /// The title band, above the image.
    public var title: CGRect
    /// The frame of the paused flight.
    public var image: CGRect
    /// The border's width in pixels.
    public var border: Double

    /// The image's width, as a share of the drawable's width.
    public static let widthShare = 0.25
    public static let titlePt = 30.0
    public static let paddingPt = 8.0
    public static let borderPt = 2.0
    /// The title's text size, in points at scale 1.
    public static let textPt = 13.0
    /// The title: what the panel is, and both ways back.
    public static let titleText = "FLIGHT PAUSED — CLICK OR ESC TO RETURN"

    public static func make(drawable: CGSize, scale: Double) -> FullMapPreview {
        let map = CornerMapLayout.rect(drawable: drawable, scale: scale, size: .full)
        let gap = (CornerMapLayout.marginPt * scale).rounded(.down)
        let pad = (paddingPt * scale).rounded(.down)
        let titleH = (titlePt * scale).rounded(.down)
        let border = max(1, (borderPt * scale).rounded(.down))
        let imageW = (widthShare * drawable.width).rounded(.down)
        let imageH = (imageW * drawable.height / max(1, drawable.width)).rounded(.down)
        let panelW = imageW + 2 * pad
        let panelH = titleH + imageH + pad
        let x = map.maxX - gap - panelW
        let y = map.maxY - gap - panelH
        let panel = CGRect(x: x, y: y, width: panelW, height: panelH)
        return FullMapPreview(panel: panel, title: CGRect(x: x, y: y, width: panelW, height: titleH),
                              image: CGRect(x: x + pad, y: y + titleH, width: imageW, height: imageH), border: border)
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
        case .whole:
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
    /// The way back a plan ends with (join path, or the circling loop): the same dashes, thinner, with a thinner casing.
    public static let joinWidthPt = 2.5
    public static let joinCasingPt = 1.0
    public static let joinDashOnPt = 6.0
    public static let joinDashPeriodPt = 10.0
    /// The tick across the join path at J1, where the route is taken up: half its length, in points at scale 1.
    public static let joinTickHalfPt = 7.0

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

/// The key decision for the map. Tab steps the mode and Shift-Tab switches the size; the window's key-view loop must not
/// see either, so the flight view consumes Tab when `isMapKey` and acts on the two answers below. ⌘, ⌃ and ⌥ with Tab
/// do nothing.
public enum CornerMapKey {
    public static let tabKeyCode: UInt16 = 48

    /// Tab with Shift (or any modifier) is not the mode step; `shift` defaults to false for callers that predate Shift-Tab.
    public static func stepsMap(keyCode: UInt16, command: Bool, control: Bool, option: Bool, shift: Bool = false) -> Bool {
        keyCode == tabKeyCode && !command && !control && !option && !shift
    }

    /// Shift-Tab with no ⌘, ⌃ or ⌥ switches the corner's size.
    public static func switchesSize(keyCode: UInt16, command: Bool, control: Bool, option: Bool, shift: Bool) -> Bool {
        keyCode == tabKeyCode && shift && !command && !control && !option
    }
}

/// A click-to-fly plan on the corner map (1.5): a numbered ring at each point, and straight dashed legs from the aircraft
/// through them. Direct legs are dashed, as the D-0015 deck chose; the ring, the number and the dashes carry the meaning,
/// never the colour.
public enum CornerMapPlan {
    /// Radius of a plan point's ring, and the size of its number, in points at scale 1. The ring is a little bigger than
    /// the aircraft's (14), so the two are told apart by size and by the number inside, not by colour.
    public static let ringRadiusPt = 17.0
    public static let numberPt = 14.0

    /// The legs as segments in package metres (east, north, east, north), from `aircraft` through `points` in order, each
    /// cut into pieces of `step` metres (the last piece of a leg may be shorter). The map's dash pattern runs by distance
    /// along the segment list at one `step` per segment, as the route's does, so the pieces must be that long. `trim` metres
    /// are left off each leg's ends at a plan point, so a leg stops at the edge of the ring and does not run into the
    /// number inside it (a leg shorter than twice the trim is left out).
    public static func legSegments(from aircraft: SIMD2<Double>, through points: [SIMD2<Double>], step: Double,
                                   trim: Double = 0, limit: Int = 50_000) -> [SIMD4<Float>] {
        guard step > 0 else { return [] }
        var out: [SIMD4<Float>] = []
        var from = aircraft
        for (k, point) in points.enumerated() {
            let full = simd_distance(from, point)
            let direction = full > 1e-9 ? (point - from) / full : SIMD2(0, 0)
            let start = k > 0 ? from + direction * trim : from
            let end = point - direction * trim
            let length = simd_distance(start, end)
            if full > 2 * trim, length > 0 {
                let pieces = max(1, Int((length / step).rounded(.up)))
                for i in 0..<pieces {
                    guard out.count < limit else { return out }
                    let a = start + (end - start) * (Double(i) * step / length)
                    let b = i == pieces - 1 ? end : start + (end - start) * (Double(i + 1) * step / length)
                    out.append(SIMD4(Float(a.x), Float(a.y), Float(b.x), Float(b.y)))
                }
            }
            from = point
        }
        return out
    }

    /// What the map draws of a plan (1.5, flight plans): a ring with its own number at each point shown, and a leg between them.
    /// A leg that cannot be flown (`failed`) is drawn with X marks instead of dashes, and an X through the ring at its end.
    public struct Draw: Equatable, Sendable {
        public struct Ring: Equatable, Sendable {
            public var point: SIMD2<Double>
            /// The point's own number in the plan (1 is the first point clicked), kept as the points before it are reached.
            public var number: Int
            /// The ring is the end of a failed leg: an X goes through it.
            public var crossed: Bool
            public init(point: SIMD2<Double>, number: Int, crossed: Bool = false) {
                self.point = point; self.number = number; self.crossed = crossed
            }
        }
        public struct Leg: Equatable, Sendable {
            /// Where it starts: a plan point's place, or nil for the aircraft (drawn from where the aircraft is, with no ring to stop at).
            public var from: SIMD2<Double>?
            public var to: SIMD2<Double>
            public var failed: Bool
            public init(from: SIMD2<Double>?, to: SIMD2<Double>, failed: Bool = false) {
                self.from = from; self.to = to; self.failed = failed
            }
        }
        /// A circle, dashed: the circling loop a plan ends with when it can reach no route.
        public struct Circle: Equatable, Sendable {
            public var centre: SIMD2<Double>
            public var radius: Double
            public init(centre: SIMD2<Double>, radius: Double) { self.centre = centre; self.radius = radius }
        }
        public var rings: [Ring]
        public var legs: [Leg]
        /// The way back to a route (E, J0, J1), a thinner dashed line with no rings; the tick is at its last point.
        public var joinPath: [SIMD2<Double>]
        public var circle: Circle?
        public init(rings: [Ring] = [], legs: [Leg] = [], joinPath: [SIMD2<Double>] = [], circle: Circle? = nil) {
            self.rings = rings; self.legs = legs; self.joinPath = joinPath; self.circle = circle
        }
        public static let empty = Draw()
        public var isEmpty: Bool { rings.isEmpty && legs.isEmpty && joinPath.isEmpty && circle == nil }
    }

    /// An X mark's size and the gap between marks along a failed leg, in points at scale 1.
    public static let crossSizePt = 8.0
    public static let crossEveryPt = 40.0

    /// One leg as dashed-line segments in package metres, cut into pieces of `step` metres as `legSegments` does. `trimStart`
    /// and `trimEnd` metres are left off its ends (a ring's edge). A leg shorter than the two trims is left out.
    public static func legSegments(from a: SIMD2<Double>, to b: SIMD2<Double>, step: Double, trimStart: Double = 0, trimEnd: Double = 0,
                                   limit: Int = 50_000) -> [SIMD4<Float>] {
        guard step > 0 else { return [] }
        let full = simd_distance(a, b)
        guard full > trimStart + trimEnd, full > 1e-9 else { return [] }
        let direction = (b - a) / full
        let start = a + direction * trimStart
        let end = b - direction * trimEnd
        let length = simd_distance(start, end)
        guard length > 0 else { return [] }
        var out: [SIMD4<Float>] = []
        let pieces = max(1, Int((length / step).rounded(.up)))
        for i in 0..<pieces {
            guard out.count < limit else { return out }
            let p = start + (end - start) * (Double(i) * step / length)
            let q = i == pieces - 1 ? end : start + (end - start) * (Double(i + 1) * step / length)
            out.append(SIMD4(Float(p.x), Float(p.y), Float(q.x), Float(q.y)))
        }
        return out
    }

    /// The X marks along a failed leg, in pixels: from `a` to `b` (already trimmed to the rings' edges), one X about every
    /// `every` pixels (the first half a gap in, so the marks sit evenly), each `size` pixels across. Two segments each.
    public static func crossSegments(from a: SIMD2<Double>, to b: SIMD2<Double>, every: Double, size: Double,
                                     limit: Int = 4_000) -> [SIMD4<Float>] {
        let length = simd_distance(a, b)
        guard every > 0, length > 0 else { return [] }
        let count = max(1, Int((length / every).rounded()))
        var out: [SIMD4<Float>] = []
        for k in 0..<count {
            guard out.count + 2 <= limit else { break }
            let c = a + (b - a) * ((Double(k) + 0.5) / Double(count))
            out += cross(at: c, half: size / 2)
        }
        return out
    }

    /// An X centred at `c` (pixels), `half` from the centre to each tip along both axes.
    public static func cross(at c: SIMD2<Double>, half: Double) -> [SIMD4<Float>] {
        [SIMD4(Float(c.x - half), Float(c.y - half), Float(c.x + half), Float(c.y + half)),
         SIMD4(Float(c.x - half), Float(c.y + half), Float(c.x + half), Float(c.y - half))]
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
