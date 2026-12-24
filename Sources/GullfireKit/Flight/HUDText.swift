import Foundation

// The HUD's text (1.4 step 3, D4). Pure: the state in, the lines out, so the strings are tested without a window.
// Top left: the mode, the endless line, the where-you-are line, the mouse and pick lines, the warnings, the notice,
// the performance block (full level only) and the problem line (dimmed). Bottom strip: the flight numbers on one line.
// Warnings and the problem line are words; the dimmed line is the one place that uses opacity, and it also has words.

/// The values the HUD text is made from. Filled in by the app from its model each time the HUD draws.
public struct HUDTextState: Sendable, Equatable {
    public struct Perf: Sendable, Equatable {
        public var resolution = ""
        public var fps = 0.0
        public var frameWorstMs = 0.0
        public var gpuMs = 0.0
        public var footprintMB = 0.0

        public init(resolution: String = "", fps: Double = 0, frameWorstMs: Double = 0, gpuMs: Double = 0, footprintMB: Double = 0) {
            self.resolution = resolution
            self.fps = fps
            self.frameWorstMs = frameWorstMs
            self.gpuMs = gpuMs
            self.footprintMB = footprintMB
        }
    }

    public var mode = "FLIGHT MODE MANUAL"
    public var endless = ""
    public var altitudeFt = 0.0
    public var heightTargetFt: Double?
    public var heightOffsetM = 0.0
    public var speedKt = 0.0
    public var headingDeg = 0.0
    public var latitude = 0.0
    public var longitude = 0.0
    public var mouseFlight = false
    public var proximityWarning = false
    public var boundaryWarning = false
    public var notice: String?
    public var perf = Perf()
    public var problem: String?
    /// "NEAR <STREET> / <LANDMARK>", from `WhereAreYou`; nil when nothing is in range.
    public var whereLine: String?

    public init() {}
}

/// One line of the top-left block. `dimmed` is the problem line's 70 per cent ink; the words carry the meaning too.
public struct HUDLine: Sendable, Equatable {
    public var text: String
    public var dimmed: Bool

    public init(_ text: String, dimmed: Bool = false) {
        self.text = text
        self.dimmed = dimmed
    }
}

public enum HUDText {
    /// The altitude the HUD's ALT shows, in metres: the flight altitude plus the map's datum offset, so a terrain map reads height
    /// above sea level (D-0095). `datumOffsetM` is nil for a city and 0 for a generated map: the altitude is then unchanged.
    public static func displayAltitude(altitude: Double, datumOffsetM: Double?) -> Double {
        altitude + (datumOffsetM ?? 0)
    }

    /// The top-left block at a HUD level. Off shows only what the mode notice showed (endless, mouse, pick, notice).
    public static func topLines(_ s: HUDTextState, level: HUDLevel) -> [HUDLine] {
        if level == .off {
            return offLines(s).map { HUDLine($0) }
        }
        var lines: [HUDLine] = [HUDLine(s.mode)]
        if !s.endless.isEmpty { lines.append(HUDLine(s.endless)) }
        if let whereLine = s.whereLine { lines.append(HUDLine(whereLine)) }
        lines.append(contentsOf: modeLines(s).map { HUDLine($0) })
        if s.proximityWarning { lines.append(HUDLine("PROXIMITY WARNING / AUTOMATIC CORRECTION")) }
        if s.boundaryWarning { lines.append(HUDLine("BOUNDARY / RETURNING")) }
        if let notice = s.notice { lines.append(HUDLine(notice)) }
        if level == .full {
            lines.append(HUDLine(String(format: "RES    %@", s.perf.resolution)))
            lines.append(HUDLine(String(format: "FPS    %.1f", s.perf.fps)))
            lines.append(HUDLine(String(format: "WORST  %.1f ms", s.perf.frameWorstMs)))
            lines.append(HUDLine(String(format: "GPU    %.2f ms", s.perf.gpuMs)))
            lines.append(HUDLine(String(format: "MEM    %.0f MB", s.perf.footprintMB)))
        }
        if let problem = s.problem { lines.append(HUDLine(problem, dimmed: true)) }
        return lines
    }

    /// The lines the HUD-off notice shows (the same as the old ModeNoticeView): endless, mouse, pick, notice.
    public static func offLines(_ s: HUDTextState) -> [String] {
        var lines: [String] = []
        if !s.endless.isEmpty { lines.append(s.endless) }
        if s.mouseFlight { lines.append("MOUSE ON / ESC TO RELEASE") }
        if let notice = s.notice { lines.append(notice) }
        return lines
    }

    /// The mouse line.
    static func modeLines(_ s: HUDTextState) -> [String] {
        var lines: [String] = []
        if s.mouseFlight { lines.append("MOUSE ON / ESC TO RELEASE") }
        return lines
    }

    /// The bottom strip's fields, in order, each with its label: altitude, height (or the height target), speed,
    /// heading and position. The position is the last field, so it is the first one dropped on a narrow window.
    public static func stripFields(_ s: HUDTextState) -> [String] {
        var fields: [String] = []
        fields.append(String(format: "ALT %04.0f FT", s.altitudeFt))
        if let target = s.heightTargetFt {
            fields.append(String(format: "TGT %04.0f FT", target))
        } else {
            fields.append(s.heightOffsetM == 0 ? "HGT 0 M" : String(format: "HGT %+.0f M", s.heightOffsetM))
        }
        fields.append(String(format: "GS %04.0f KTS", s.speedKt))
        fields.append(String(format: "HDG %03.0f°", s.headingDeg))
        return fields
    }

    /// The position field, "41.8884 N 87.6136 W".
    public static func positionField(_ s: HUDTextState) -> String {
        String(format: "%.4f %@ %.4f %@", abs(s.latitude), s.latitude >= 0 ? "N" : "S",
               abs(s.longitude), s.longitude >= 0 ? "E" : "W")
    }

    /// The strip as one line. `fits` says whether a candidate line fits the window; the strip tries, in order: all fields
    /// with wide spacing, the position dropped with wide spacing, the position dropped with single spacing. The last
    /// is returned even when it does not fit (the renderer clips it).
    public static func strip(_ s: HUDTextState, fits: (String) -> Bool = { _ in true }) -> String {
        let fields = stripFields(s)
        let full = (fields + [positionField(s)]).joined(separator: "   ")
        if fits(full) { return full }
        let short = fields.joined(separator: "   ")
        if fits(short) { return short }
        return fields.joined(separator: " ")
    }
}
