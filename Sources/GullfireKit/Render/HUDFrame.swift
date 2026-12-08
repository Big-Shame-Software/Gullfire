import CoreGraphics
import Foundation

// One frame of the HUD (1.4 step 3): the runs and rects to draw, the overlay layout the SwiftUI views are placed by,
// and the text the VoiceOver element reads. Pure given the metrics, so the layout can be tested without a window.

public struct HUDFrame: Sendable, Equatable {
    /// The strip and the top-left block's rules and plates, drawn first.
    public var rects: [TextRect]
    /// The text, drawn after the rects, in order.
    public var runs: [TextRun]
    /// Where the overlays sit (drawable pixels). The SwiftUI key list and route list are placed by it.
    public var layout: OverlayLayout
    /// The font size in drawable pixels.
    public var pixelSize: Int
    /// The text the VoiceOver element reads: the top-left lines and the strip's fields, joined with commas.
    public var speech: String
}

public enum HUDFrameBuilder {
    /// The HUD's type size in points, the size the SwiftUI HUD used.
    public static let pointSize = 13.0
    /// Padding inside the top-left block and the strip, in points.
    static let padPt = 8.0

    /// The text cut into lines no wider than `maxWidth` pixels, at spaces. A word longer than the width is cut where it must be.
    static func wrap(_ text: String, metrics: TextMetrics, maxWidth: Double) -> [String] {
        let fits = Int(maxWidth / metrics.advance)
        guard fits > 0, TextLayout.width(text, metrics: metrics) > maxWidth else { return [text] }
        var lines: [String] = []
        var current = ""
        for word in text.split(separator: " ", omittingEmptySubsequences: false) {
            let piece = String(word)
            if current.isEmpty {
                current = piece
            } else if current.count + 1 + piece.count <= fits {
                current += " " + piece
            } else {
                lines.append(current)
                current = piece
            }
            while current.count > fits {
                lines.append(String(current.prefix(fits)))
                current = String(current.dropFirst(fits))
            }
        }
        if !current.isEmpty { lines.append(current) }
        return lines
    }

    /// The font size in drawable pixels for a backing scale.
    public static func pixelSize(pixelsPerPoint: Double) -> Int {
        max(8, Int((pointSize * pixelsPerPoint).rounded()))
    }

    /// Builds the frame. `keySize` and `routeSize` are the SwiftUI key list's and route list's real sizes in drawable pixels
    /// (measured from the views, see OverlaySizer), nil when the view is not shown.
    public static func make(state: HUDTextState, level: HUDLevel, drawable: CGSize, pixelsPerPoint: Double,
                            ink: SIMD3<Float>, keySize: CGSize?, routeSize: CGSize?, mapOn: Bool,
                            mapSize: CornerMapSize = .small) -> HUDFrame {
        let px = pixelSize(pixelsPerPoint: pixelsPerPoint)
        let metrics = TextFont.metrics(pixelSize: px)
        let lineHeight = metrics.lineHeight
        let scale = CornerMapLayout.scale(drawableHeight: Double(drawable.height))
        let pad = (padPt * pixelsPerPoint).rounded()

        // Lines wider than the window's text area wrap at word boundaries (the SwiftUI HUD wrapped them too).
        let inset = (OverlayLayout.insetPt * scale).rounded(.down)
        let textWidth = max(1, drawable.width - 2 * (inset + pad))
        let top = HUDText.topLines(state, level: level).flatMap { line in
            wrap(line.text, metrics: metrics, maxWidth: textWidth).map { HUDLine($0, dimmed: line.dimmed) }
        }
        var topWidth = 0.0
        for line in top { topWidth = max(topWidth, TextLayout.width(line.text, metrics: metrics)) }
        let topSize = top.isEmpty ? CGSize.zero
            : CGSize(width: topWidth + 2 * pad, height: Double(top.count) * lineHeight + 2 * pad)

        let layout = OverlayLayout.make(drawable: drawable, scale: scale, topLeft: topSize, keys: keySize, route: routeSize,
                                        mapOn: mapOn, mapSize: mapSize)

        var rects: [TextRect] = []
        var runs: [TextRun] = []
        if level != .off {
            // The strip: a black band across the bottom with a rule of two points of ink on its top edge.
            let band = layout.strip
            rects.append(TextRect(x: band.minX, y: band.minY, width: band.width, height: band.height, colour: .zero))
            rects.append(TextRect(x: band.minX, y: band.minY, width: band.width, height: max(1, 2 * pixelsPerPoint), colour: ink))
            let fields = HUDText.strip(state, fits: { line in
                TextLayout.width(line, metrics: metrics) <= band.width - 4 * pad
            })
            runs.append(TextRun(text: fields, x: band.minX + 2 * pad,
                                y: band.minY + ((band.height - lineHeight) / 2).rounded(.down), pixelSize: px, ink: ink))
        }
        // The top-left block, in its place. Off draws the notice lines only, in the same place.
        for (index, line) in top.enumerated() {
            runs.append(TextRun(text: line.text, x: layout.topLeft.minX + pad,
                                y: layout.topLeft.minY + pad + Double(index) * lineHeight, pixelSize: px, ink: ink,
                                opacity: line.dimmed ? 0.7 : 1))
        }

        var speech = top.map(\.text)
        if level != .off { speech += HUDText.stripFields(state) + [HUDText.positionField(state)] }
        return HUDFrame(rects: rects, runs: runs, layout: layout, pixelSize: px, speech: speech.joined(separator: ", "))
    }
}
