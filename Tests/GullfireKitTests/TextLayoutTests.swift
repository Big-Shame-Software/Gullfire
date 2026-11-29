import Testing
@testable import GullfireKit

/// The Metal text path's pure layout (1.4 step 3): pen positions, run sizes, and the rules for spaces and controls.
/// The metrics are fixed here, so no font or GPU is needed.
@Suite("text layout: pen positions and run sizes")
struct TextLayoutTests {
    static let metrics = TextMetrics(advance: 9, lineHeight: 16, ascent: 12)

    @Test("each character takes one advance; the run is as wide as its characters, spaces included")
    func widths() {
        let g = TextLayout.geometry("ALT 0295 FT", metrics: Self.metrics)
        #expect(g.width == 11 * 9)
        #expect(g.height == 16)
        #expect(TextLayout.width("ALT 0295 FT", metrics: Self.metrics) == 99)
    }

    @Test("spaces take room but draw nothing; the others sit at their index times the advance")
    func positions() {
        let g = TextLayout.geometry("A B", metrics: Self.metrics)
        #expect(g.glyphs.map(\.scalar) == [UInt32(UnicodeScalar("A").value), UInt32(UnicodeScalar("B").value)])
        #expect(g.glyphs.map(\.x) == [0, 18])
    }

    @Test("the empty run is zero wide and draws nothing")
    func empty() {
        let g = TextLayout.geometry("", metrics: Self.metrics)
        #expect(g.glyphs.isEmpty)
        #expect(g.width == 0)
    }

    @Test("control characters take no room")
    func controls() {
        #expect(TextLayout.width("A\u{7}B", metrics: Self.metrics) == 18)
    }

    @Test("degree signs and other non-ASCII scalars count as one character each")
    func degrees() {
        #expect(TextLayout.width("270°", metrics: Self.metrics) == 36)
    }
}
