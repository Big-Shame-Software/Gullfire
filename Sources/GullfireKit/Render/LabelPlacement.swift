import CoreGraphics
import Foundation
import simd

// Where the 3D view's labels go (1.4 step 4): projection, distance limits and fading, whole-label visibility (a ray from
// the camera to the anchor must clear the obstacle heights), greedy placement with no overlaps (4 px margin, clear of the
// HUD, strip, corner map and lists), caps, one label per street name, hysteresis, and a fade of 0.25 s when a label
// appears or goes. Pure given a camera, the overlays, a height function and a text metrics function, so it is tested
// without a GPU. Nothing here allocates once the buffers are warm.

/// One label placed on screen, in drawable pixels from the top left.
public struct PlacedLabel: Sendable, Equatable {
    public var kind: LabelKind
    /// Stable across frames for the same name (the hysteresis key).
    public var id: Int
    public var text: String
    public var pixelSize: Int
    /// Extra advance per character, in pixels (areas' letter spacing).
    public var tracking: Double
    /// The plate's box (the text with its padding), or for an area the text's box.
    public var box: CGRect
    /// The plate's padding in pixels (zero without a plate).
    public var padPx: Double
    /// The landmark's border: its outer rectangle, and the border's width in pixels. Nil without a border.
    public var border: CGRect?
    public var borderPx: Double
    /// The landmark's stem from its box down to its anchor. Nil without one.
    public var stem: CGRect?
    public var textOrigin: CGPoint
    /// The projected anchor (a landmark's building top, a street's point at 10 m, an area's point at 150 m).
    public var anchor: CGPoint
    /// The anchor's reverse-Z depth. Only the stem is depth tested; the text is not (it is hidden by visibility instead).
    public var depth: Float
    /// Ink opacity: the style's brightness step times the distance fade times the appear/disappear fade.
    public var opacity: Float
    /// Border, box and stem together: what placement keeps apart.
    public var occupied: CGRect
}

/// Greedy label placement with state for the hysteresis and the fades. One placer per map; call `place` once per frame.
public final class LabelPlacer {
    /// The gap kept between labels and from the overlays, at scale 1 (points). Drawn in pixels with the drawable's scale.
    public static let marginPt = 4.0
    /// The share of each distance limit over which the opacity fades to zero.
    public static let fadeFraction = 0.2
    /// Seconds for a label to fade in when it is shown, or out when it is hidden.
    public static let fadeSeconds = 0.25
    /// Step of the visibility march, in metres; the samples nearest the camera (15 m) and the anchor (30 m) are skipped.
    public static let occlusionStepM = 10.0
    public static let occlusionSkipNearM = 15.0
    public static let occlusionSkipFarM = 30.0
    /// Street search radius in metres (the distance limit for streets).
    public static let streetRadius = LabelKind.street.distanceRange.upperBound

    /// How many names of each kind reached each stage on the last call (landmark, area, street; see `LabelKind`).
    public struct Stages: Sendable, Equatable {
        /// Names of the kind in the set and in the level.
        public var offered = 0
        /// Within the distance band.
        public var inRange = 0
        /// Anchor in front of the camera and on screen.
        public var onScreen = 0
        /// The ray to the anchor clears the obstacles.
        public var visible = 0
        /// Placed (no overlap, under the cap).
        public var placed = 0
    }
    /// The stage counts of the last call, indexed by `LabelKind.rawValue`.
    public private(set) var stages = [Stages](repeating: Stages(), count: LabelKind.allCases.count)

    /// The ids placed on the last call (the hysteresis set), with their current fade.
    public private(set) var shownIDs = Set<Int>()
    private var alpha: [Int: Float] = [:]
    private var nextAlpha: [Int: Float] = [:]
    private var candidates: [Candidate] = []
    private var nearby: [Int] = []
    private var usedStreetNames = Set<String>()

    public init() {}

    /// A label that passed the distance, screen and visibility tests, before layout.
    private struct Candidate {
        var kind: LabelKind
        var index: Int
        var id: Int
        var distance: Double
        var fade: Float
        var depth: Float
        var anchor: CGPoint
        var visible: Bool
        var previous: Float
        var alpha: Float
    }

    /// The id of an item: landmarks, then areas, then streets, each offset so the ids never meet.
    public static func id(_ kind: LabelKind, index: Int) -> Int {
        switch kind {
        case .landmark: index
        case .area: 1_000_000 + index
        case .street: 2_000_000 + index
        }
    }

    /// Places the labels the switches show (`labels.kinds`: landmarks, neighbourhood areas, streets) as seen from `camera`, into `out` (cleared first). `obstacles` are the overlay
    /// rectangles in drawable pixels (empty rectangles are ignored). `heightAt` gives the tallest obstacle height in
    /// metres at a point in package metres (east, north); a label is hidden when its ray to the anchor passes under one.
    /// `elapsed` is the seconds since the last call, which drives the fades. `metrics` gives a font's metrics at a pixel size.
    public func place(set: LabelSet, labels: LabelSwitches, camera: Camera, drawableWidth: Double, drawableHeight: Double,
                      obstacles: [CGRect], elapsed: Double = 1, heightAt: (Double, Double) -> Float = { _, _ in 0 },
                      metrics: (Int) -> TextMetrics, out: inout [PlacedLabel]) {
        out.removeAll(keepingCapacity: true)
        guard !labels.noneIn3D, drawableWidth > 0, drawableHeight > 0 else {
            alpha.removeAll(keepingCapacity: true)
            shownIDs.removeAll(keepingCapacity: true)
            return
        }
        let W = drawableWidth, H = drawableHeight
        let scale = H / 1440
        let margin = Self.marginPt * scale
        let vp = camera.viewProjection(aspect: Float(W / H))
        let eye = camera.eye

        candidates.removeAll(keepingCapacity: true)
        for k in stages.indices { stages[k] = Stages() }
        stages[LabelKind.landmark.rawValue].offered = labels.landmarks ? set.landmarks.count : 0
        stages[LabelKind.area.rawValue].offered = labels.neighbourhoods ? set.areas.count : 0
        stages[LabelKind.street.rawValue].offered = labels.streets ? set.streets.count : 0
        if labels.landmarks {
            for (i, item) in set.landmarks.enumerated() {
                gather(.landmark, index: i, item: item, eye: eye, vp: vp, W: W, H: H, heightAt: heightAt)
            }
        }
        if labels.neighbourhoods {
            for (i, item) in set.areas.enumerated() {
                gather(.area, index: i, item: item, eye: eye, vp: vp, W: W, H: H, heightAt: heightAt)
            }
        }
        if labels.streets {
            set.streetIndices(nearE: Double(eye.x), n: Double(-eye.z), radius: Self.streetRadius, into: &nearby)
            for i in nearby {
                gather(.street, index: i, item: set.streets[i], eye: eye, vp: vp, W: W, H: H, heightAt: heightAt)
            }
        }

        // The fades: a visible label rises toward 1, a hidden one falls toward 0, over `fadeSeconds`.
        let step = Float(max(0, elapsed) / Self.fadeSeconds)
        for i in candidates.indices {
            let target: Float = candidates[i].visible ? 1 : 0
            var a = candidates[i].previous
            a = target > a ? min(target, a + step) : max(target, a - step)
            candidates[i].alpha = a
        }
        // Labels still fading (or shown) take part; a candidate with no fade left is off.
        candidates.removeAll { $0.alpha <= 0 }

        // Priority first (landmarks, areas, streets), then a label already on screen before a new one, then nearer first.
        candidates.sort { a, b in
            (a.kind.priority, a.previous > 0 ? 0 : 1, a.distance, a.id) < (b.kind.priority, b.previous > 0 ? 0 : 1, b.distance, b.id)
        }

        var counts = [0, 0, 0]
        usedStreetNames.removeAll(keepingCapacity: true)
        nextAlpha.removeAll(keepingCapacity: true)
        for c in candidates {
            let k = c.kind.rawValue
            guard counts[k] < c.kind.cap else { continue }
            let item = item(for: c, set: set)
            if c.kind == .street, usedStreetNames.contains(item.key) { continue }
            let label = layout(c, item: item, scale: scale, H: H, metrics: metrics)
            // Inside the drawable, and clear of the overlays and every label placed so far, by the margin.
            let box = label.occupied
            guard box.minX >= 0, box.minY >= 0, box.maxX <= W, box.maxY <= H else { continue }
            let grown = box.insetBy(dx: -margin, dy: -margin)
            guard !obstacles.contains(where: { !$0.isEmpty && grown.intersects($0) }) else { continue }
            guard !out.contains(where: { grown.intersects($0.occupied) }) else { continue }
            out.append(label)
            stages[k].placed += 1
            counts[k] += 1
            if c.kind == .street { usedStreetNames.insert(item.key) }
            nextAlpha[c.id] = c.alpha
        }
        // The hysteresis and the fades carry on only for what is drawn.
        swap(&alpha, &nextAlpha)
        shownIDs.removeAll(keepingCapacity: true)
        shownIDs.formUnion(alpha.keys)
    }

    private func item(for c: Candidate, set: LabelSet) -> LabelSet.Item {
        switch c.kind {
        case .landmark: set.landmarks[c.index]
        case .area: set.areas[c.index]
        case .street: set.streets[c.index]
        }
    }

    /// Adds a candidate if its anchor is in front of the camera, on screen, and inside its distance band. Its visibility
    /// (the ray test) is worked out only for these.
    private func gather(_ kind: LabelKind, index: Int, item: LabelSet.Item, eye: SIMD3<Float>, vp: simd_float4x4,
                        W: Double, H: Double, heightAt: (Double, Double) -> Float) {
        let anchor3 = SIMD3<Float>(Float(item.e), Float(item.heightM), Float(-item.n))
        let distance = Double(simd_distance(eye, anchor3))
        let range = kind.distanceRange
        guard distance >= range.lowerBound, distance <= range.upperBound else { return }
        stages[kind.rawValue].inRange += 1
        let fadeStart = range.upperBound * (1 - Self.fadeFraction)
        let fade = distance <= fadeStart ? 1 : Float((range.upperBound - distance) / (range.upperBound * Self.fadeFraction))
        guard fade > 0, let p = Self.project(anchor3, vp: vp, width: W, height: H) else { return }
        guard p.x >= 0, p.x <= W, p.y >= 0, p.y <= H else { return }
        stages[kind.rawValue].onScreen += 1
        let id = Self.id(kind, index: index)
        let visible = Self.isVisible(from: eye, to: anchor3, heightAt: heightAt)
        if visible { stages[kind.rawValue].visible += 1 }
        candidates.append(Candidate(kind: kind, index: index, id: id, distance: distance, fade: fade, depth: p.depth,
                                    anchor: CGPoint(x: p.x, y: p.y), visible: visible, previous: alpha[id] ?? 0, alpha: 0))
    }

    /// Whether the ray from the eye to the anchor clears the obstacles: sampled every `occlusionStepM` metres, skipping the
    /// first 15 m (the camera's own surroundings) and the last 30 m (the label's own building). Heights are metres
    /// above the ground at package metres (east, north); the eye and anchor are render space (x east, y up, z = -north).
    public static func isVisible(from eye: SIMD3<Float>, to anchor: SIMD3<Float>, heightAt: (Double, Double) -> Float) -> Bool {
        let e0 = Double(eye.x), n0 = Double(-eye.z), y0 = Double(eye.y)
        let dx = Double(anchor.x) - e0, dn = Double(-anchor.z) - n0, dy = Double(anchor.y) - y0
        let length = (dx * dx + dn * dn + dy * dy).squareRoot()
        guard length > occlusionSkipNearM + occlusionSkipFarM else { return true }
        var t = occlusionSkipNearM
        let end = length - occlusionSkipFarM
        while t < end {
            let f = t / length
            let rayHeight = y0 + dy * f
            if Double(heightAt(e0 + dx * f, n0 + dn * f)) > rayHeight { return false }
            t += occlusionStepM
        }
        return true
    }

    /// The box, border, stem and text origin of a candidate, in pixels.
    private func layout(_ c: Candidate, item: LabelSet.Item, scale s: Double, H: Double, metrics: (Int) -> TextMetrics) -> PlacedLabel {
        let style = c.kind.style
        let px = style.pixelSize(drawableHeight: H)
        let m = metrics(px)
        let tracking = style.trackingEm * Double(px)
        let tracked = TextMetrics(advance: m.advance + tracking, lineHeight: m.lineHeight, ascent: m.ascent)
        let textWidth = TextLayout.width(item.text, metrics: tracked)
        let pad = style.plate ? 4 * s : 0
        let boxW = textWidth + 2 * pad
        let boxH = m.lineHeight + 2 * pad
        let ax = Double(c.anchor.x), ay = Double(c.anchor.y)

        var box: CGRect
        var stem: CGRect?
        var border: CGRect?
        var borderPx = 0.0
        if c.kind == .landmark {
            let stemLength = style.stemPt * s
            box = CGRect(x: ax - boxW / 2, y: ay - stemLength - boxH, width: boxW, height: boxH)
            let stemWidth = max(1, (2 * s).rounded(.down))
            stem = CGRect(x: ax - stemWidth / 2, y: box.maxY, width: stemWidth, height: max(0, ay - box.maxY))
            borderPx = max(1, (style.borderPt * s).rounded(.down))
            border = box.insetBy(dx: -borderPx, dy: -borderPx)
        } else {
            box = CGRect(x: ax - boxW / 2, y: ay - boxH / 2, width: boxW, height: boxH)
        }
        var occupied = border ?? box
        if let stem { occupied = occupied.union(stem) }
        let opacity = c.fade * c.alpha * style.inkOpacity
        return PlacedLabel(kind: c.kind, id: c.id, text: item.text, pixelSize: px, tracking: tracking, box: box,
                           padPx: pad, border: border, borderPx: borderPx, stem: stem,
                           textOrigin: CGPoint(x: box.minX + pad, y: box.minY + pad), anchor: c.anchor,
                           depth: c.depth, opacity: opacity, occupied: occupied)
    }

    /// A point in render space projected to drawable pixels (y down) with its reverse-Z depth. Nil behind the near plane (1 m).
    public static func project(_ p: SIMD3<Float>, vp: simd_float4x4, width: Double, height: Double) -> (x: Double, y: Double, depth: Float)? {
        let c = vp * SIMD4<Float>(p, 1)
        guard c.w > 1 else { return nil }
        let nx = Double(c.x / c.w), ny = Double(c.y / c.w)
        return ((nx * 0.5 + 0.5) * width, (0.5 - ny * 0.5) * height, c.z / c.w)
    }
}

/// The rectangles and runs that draw the placed labels. The text is not depth tested (visibility decides whether a label
/// shows at all, so a shown label is never cut). The stem is a solid rectangle with the anchor's depth, so it is hidden
/// behind nearer geometry. Borders and plates are drawn with the text at the label's opacity.
public enum LabelFrame {
    public static func make(_ labels: [PlacedLabel], ink: SIMD3<Float>, rects: inout [TextRect], runs: inout [TextRun]) {
        rects.removeAll(keepingCapacity: true)
        runs.removeAll(keepingCapacity: true)
        for l in labels {
            if let border = l.border {
                let b = l.borderPx
                let w = border.width, h = border.height
                rects.append(TextRect(x: border.minX, y: border.minY, width: w, height: b, colour: ink, alpha: l.opacity))
                rects.append(TextRect(x: border.minX, y: border.maxY - b, width: w, height: b, colour: ink, alpha: l.opacity))
                rects.append(TextRect(x: border.minX, y: border.minY, width: b, height: h, colour: ink, alpha: l.opacity))
                rects.append(TextRect(x: border.maxX - b, y: border.minY, width: b, height: h, colour: ink, alpha: l.opacity))
            }
            if let stem = l.stem, stem.height > 0 {
                rects.append(TextRect(x: stem.minX, y: stem.minY, width: stem.width, height: stem.height, colour: ink,
                                      alpha: l.opacity, depth: l.depth))
            }
            let plate: TextPlate? = l.padPx > 0 ? TextPlate(colour: SIMD3(0, 0, 0), alpha: 1, padding: l.padPx) : nil
            runs.append(TextRun(text: l.text, x: l.textOrigin.x, y: l.textOrigin.y, pixelSize: l.pixelSize, ink: ink,
                                opacity: l.opacity, plate: plate, tracking: l.tracking))
        }
    }
}
