import Foundation
import Testing
@testable import GullfireKit

/// The HUD's text model (1.4 step 3). The strings are today's HUD.swift formats; the strip uses the short labels of D4.
@Suite("HUD text: lines and strip")
struct HUDTextTests {
    /// The state of a level flight over Chicago: 295 ft, 90 kt, heading 270, on the route (height 0).
    static func cruise() -> HUDTextState {
        var s = HUDTextState()
        s.altitudeFt = 295
        s.speedKt = 90
        s.headingDeg = 270
        s.latitude = 41.8884
        s.longitude = -87.6136
        return s
    }

    @Test("the strip is the example line, short labels and the position last")
    func stripExample() {
        #expect(HUDText.strip(Self.cruise()) == "ALT 0295 FT   HGT 0 M   GS 0090 KTS   HDG 270°   41.8884 N 87.6136 W")
    }

    @Test("the height field: on route, offset, and the target while hand flying")
    func heightField() {
        var s = Self.cruise()
        s.heightOffsetM = 25
        #expect(HUDText.stripFields(s)[1] == "HGT +25 M")
        s.heightOffsetM = -12
        #expect(HUDText.stripFields(s)[1] == "HGT -12 M")
        s.heightTargetFt = 300
        #expect(HUDText.stripFields(s)[1] == "TGT 0300 FT")
    }

    @Test("the position is south and east when the values are negative or positive")
    func positionSigns() {
        var s = Self.cruise()
        s.latitude = -33.5
        s.longitude = 151.25
        #expect(HUDText.positionField(s) == "33.5000 S 151.2500 E")
    }

    @Test("a narrow window drops the position, then the spacing")
    func stripFallbacks() {
        let s = Self.cruise()
        let noPosition = "ALT 0295 FT   HGT 0 M   GS 0090 KTS   HDG 270°"
        #expect(HUDText.strip(s, fits: { $0.hasPrefix("ALT") && $0.count < 60 }) == noPosition)
        #expect(HUDText.strip(s, fits: { $0.count < 40 }) == "ALT 0295 FT HGT 0 M GS 0090 KTS HDG 270°")
    }

    @Test("flight level: the top lines are today's strings, the where line sits below the mode line")
    func topLinesFlight() {
        var s = Self.cruise()
        s.endless = "ENDLESS LOOP 3 / STATE ST"
        s.whereLine = "NEAR W WACKER DR / WILLIS TOWER"
        s.proximityWarning = true
        s.boundaryWarning = true
        s.notice = "ENDLESS NOT AVAILABLE"
        s.problem = "Could not open the city package"
        let lines = HUDText.topLines(s, level: .flight).map(\.text)
        #expect(lines == [
            "FLIGHT MODE MANUAL",
            "ENDLESS LOOP 3 / STATE ST",
            "NEAR W WACKER DR / WILLIS TOWER",
            "PROXIMITY WARNING / AUTOMATIC CORRECTION",
            "BOUNDARY / RETURNING",
            "ENDLESS NOT AVAILABLE",
            "Could not open the city package",
        ])
        #expect(HUDText.topLines(s, level: .flight).last?.dimmed == true)
        #expect(HUDText.topLines(s, level: .flight).first?.dimmed == false)
    }

    @Test("mouse and pick lines are today's strings")
    func mouseAndPick() {
        var s = Self.cruise()
        s.mouseFlight = true
        s.pickMode = true
        s.pickLine = "PICK: MILWAUKEE AVE"
        let lines = HUDText.topLines(s, level: .flight).map(\.text)
        #expect(lines == ["FLIGHT MODE MANUAL", "MOUSE ON / ESC TO RELEASE", "PICK: MILWAUKEE AVE"])
    }

    @Test("the performance block shows only at the full level, in today's formats")
    func performance() {
        var s = Self.cruise()
        s.perf = .init(resolution: "2560x1440", fps: 59.94, frameWorstMs: 16.7, gpuMs: 2.314, footprintMB: 312.4)
        #expect(HUDText.topLines(s, level: .flight).count == 1)
        let full = HUDText.topLines(s, level: .full).map(\.text)
        #expect(Array(full.suffix(5)) == ["RES    2560x1440", "FPS    59.9", "WORST  16.7 ms", "GPU    2.31 ms", "MEM    312 MB"])
    }

    @Test("HUD off shows the mode notice's lines only: endless, mouse, pick, notice")
    func offLevel() {
        var s = Self.cruise()
        s.endless = "ENDLESS LOOP 1 / STATE ST"
        s.mouseFlight = true
        s.pickMode = true
        s.pickLine = "PICK: X"
        s.notice = "SAVED"
        s.proximityWarning = true
        s.whereLine = "NEAR X"
        #expect(HUDText.topLines(s, level: .off).map(\.text) == ["ENDLESS LOOP 1 / STATE ST", "MOUSE ON / ESC TO RELEASE", "PICK: X", "SAVED"])
        #expect(HUDText.offLines(Self.cruise()).isEmpty)
    }

    @Test("the readout lines of today's HUD map to the strip one for one")
    func readoutEquivalence() {
        // Today's lines (HUD.swift): ALTITUDE, HEIGHT, GROUND SPEED, HEADING, POSITION. The strip keeps each value.
        var s = Self.cruise()
        s.altitudeFt = 1234.6
        s.heightOffsetM = 0
        s.speedKt = 7
        s.headingDeg = 5
        let fields = HUDText.stripFields(s)
        #expect(fields[0] == String(format: "ALTITUDE %04.0f FT", 1234.6).replacingOccurrences(of: "ALTITUDE", with: "ALT"))
        #expect(fields[2] == String(format: "GROUND SPEED %04.0f KTS", 7.0).replacingOccurrences(of: "GROUND SPEED", with: "GS"))
        #expect(fields[3] == String(format: "HEADING %03.0f°", 5.0).replacingOccurrences(of: "HEADING", with: "HDG"))
    }
}

@Suite("HUD text: wrapping")
struct HUDWrapTests {
    static let metrics = TextMetrics(advance: 10, lineHeight: 16, ascent: 12)

    @Test("a line that fits is one line")
    func fits() {
        #expect(HUDFrameBuilder.wrap("ALT 0295 FT", metrics: Self.metrics, maxWidth: 200) == ["ALT 0295 FT"])
    }

    @Test("a long line wraps at spaces, no line wider than the limit")
    func wraps() {
        let lines = HUDFrameBuilder.wrap("ENDLESS LOOP 1 / NORTH DUSABLE LAKE SHORE", metrics: Self.metrics, maxWidth: 200)
        #expect(lines == ["ENDLESS LOOP 1 /", "NORTH DUSABLE LAKE", "SHORE"])
        #expect(lines.allSatisfy { $0.count <= 20 })
    }

    @Test("a word longer than the line is cut, and nothing is lost")
    func cuts() {
        let lines = HUDFrameBuilder.wrap("SUPERCALIFRAGILISTIC", metrics: Self.metrics, maxWidth: 100)
        #expect(lines.joined() == "SUPERCALIFRAGILISTIC")
        #expect(lines.allSatisfy { $0.count <= 10 })
    }
}
