import Foundation

// Pure text layout for the Metal text path (1.4 step 3): where each character of a run sits, and the run's size in
// pixels. No Core Text and no Metal here, so it is tested on any machine. The font's metrics come from the atlas
// (`GlyphAtlas`), which is the only place that asks Core Text.

/// The metrics of one font size, in pixels. The cell is `advance` wide and `lineHeight` tall; the baseline sits
/// `ascent` below the top of the cell.
public struct TextMetrics: Sendable, Equatable {
    public var advance: Double
    public var lineHeight: Double
    public var ascent: Double

    public init(advance: Double, lineHeight: Double, ascent: Double) {
        self.advance = advance
        self.lineHeight = lineHeight
        self.ascent = ascent
    }
}

public enum TextLayout {
    /// One drawn character: its pen position from the run's left edge, in pixels, and its scalar.
    public struct Glyph: Sendable, Equatable {
        public var scalar: UInt32
        public var x: Double
    }

    /// The characters of a run that have ink (spaces take room but are not drawn), with the run's size.
    public struct Geometry: Sendable, Equatable {
        public var glyphs: [Glyph]
        /// The run's width in pixels: one advance per character, spaces included.
        public var width: Double
        /// The run's height in pixels: one line.
        public var height: Double
    }

    /// The layout of a single-line run. Monospace: each character takes one advance, so the pen position is its index times
    /// the advance. Control characters take no room and draw nothing.
    public static func geometry(_ text: String, metrics: TextMetrics) -> Geometry {
        var glyphs: [Glyph] = []
        glyphs.reserveCapacity(text.unicodeScalars.count)
        var count = 0
        for scalar in text.unicodeScalars {
            if scalar.properties.generalCategory == .control { continue }
            if scalar != " " {
                glyphs.append(Glyph(scalar: scalar.value, x: Double(count) * metrics.advance))
            }
            count += 1
        }
        return Geometry(glyphs: glyphs, width: Double(count) * metrics.advance, height: metrics.lineHeight)
    }

    /// The width of a run in pixels (the same rule as `geometry`).
    public static func width(_ text: String, metrics: TextMetrics) -> Double {
        var count = 0
        for scalar in text.unicodeScalars where scalar.properties.generalCategory != .control { count += 1 }
        return Double(count) * metrics.advance
    }
}
