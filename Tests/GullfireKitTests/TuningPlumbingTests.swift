import Foundation
import Testing
@testable import GullfireKit

/// TM3: a default `FlightTuning()` carries the city's 1,500 m ceiling, which a Country map must not fly under. This scan fails on
/// any new `FlightTuning()` in the app or the flight code that is neither a default parameter value nor in the list below, so a
/// terrain path cannot quietly pick up the default again.
@Suite("Tuning plumbing (TM3)")
struct TuningPlumbingTests {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Places where a default `FlightTuning()` is right: the file's name, a substring of the line, and why.
    static let allowed: [(file: String, line: String, reason: String)] = [
        ("Autopilot.swift", "FlightTuning().gravity", "a constant: gravity is the same on every map"),
        ("FlightState.swift", "var t = FlightTuning()", "FlightTuning.forMap: the default the map's ceiling is set on"),
    ]

    /// `text` with each line's `//` comment removed (a `//` inside a string literal is kept).
    static func strippingComments(_ text: String) -> String {
        text.components(separatedBy: "\n").map { line in
            var inString = false
            var previous: Character = " "
            var out = ""
            for ch in line {
                if ch == "\"" && previous != "\\" { inString.toggle() }
                if ch == "/" && previous == "/" && !inString { out.removeLast(); break }
                out.append(ch)
                previous = ch
            }
            return out
        }.joined(separator: "\n")
    }

    /// Every construction of a `FlightTuning` in `text` (`FlightTuning()`, `FlightTuning(floor: ...)`, `FlightTuning.init(`) that is
    /// not a comment, a default parameter value, or allowed: "file:line: text".
    static func offences(in text: String, file: String) -> [String] {
        var found: [String] = []
        for (i, line) in strippingComments(text).components(separatedBy: "\n").enumerated() {
            guard line.contains("FlightTuning(") || line.contains("FlightTuning.init(") else { continue }
            if line.contains(": FlightTuning = FlightTuning()") { continue }   // a default parameter value
            if allowed.contains(where: { $0.file == file && line.contains($0.line) }) { continue }
            found.append("\(file):\(i + 1): \(line.trimmingCharacters(in: .whitespaces))")
        }
        return found
    }

    /// The calls that take a tuning, as the text that opens each in the App. Each must pass `tuning:` inside its own parentheses.
    static let tuningCalls = [
        "StartSpot.check(", ".check(obstacles:", ".pick(east:", "FlightStart.altitude(", "FlightStart.plan(", ".plan(points:",
        ".toRoute(", ".toEndless(", "FlightStart.directLegs(", "PlannedFlight.plan(", "PlannedFlight.buildLeg(", "PlannedFlight.build(",
        "PlannedFlight.tightRadii(", "ProfileRepair.raise(", "DryRun.fly(", "Simulation(start:",
    ]

    /// The calls in `text` (comments stripped) whose balanced parentheses, across lines, have no `tuning:`: "file:line: call".
    static func callsWithoutTuning(in text: String, file: String) -> [String] {
        let code = Array(strippingComments(text))
        var found: [String] = []
        for call in tuningCalls {
            let pattern = Array(call)
            var i = 0
            while i + pattern.count <= code.count {
                guard Array(code[i..<(i + pattern.count)]) == pattern else { i += 1; continue }
                // The "(" is the last of `.check(`-style patterns, or the one inside `.check(obstacles:` / `Simulation(start:`.
                guard let open = (i..<(i + pattern.count)).first(where: { code[$0] == "(" }) else { i += 1; continue }
                var depth = 0, j = open
                var inString = false
                while j < code.count {
                    let ch = code[j]
                    if ch == "\"" && (j == 0 || code[j - 1] != "\\") { inString.toggle() }
                    if !inString {
                        if ch == "(" { depth += 1 } else if ch == ")" { depth -= 1; if depth == 0 { break } }
                    }
                    j += 1
                }
                let args = String(code[open..<min(j + 1, code.count)])
                if !args.contains("tuning:") {
                    let line = code[0..<i].filter { $0 == "\n" }.count + 1
                    found.append("\(file):\(line): \(call)")
                }
                i = open + 1
            }
        }
        return found
    }

    static func swiftFiles(under folder: String) -> [URL] {
        let url = root.appendingPathComponent(folder, isDirectory: true)
        let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return items.filter { $0.pathExtension == "swift" }.sorted { $0.path < $1.path }
    }

    @Test func noDefaultTuningIsBuiltInTheAppOrTheFlightCode() throws {
        let files = Self.swiftFiles(under: "App") + Self.swiftFiles(under: "Sources/GullfireKit/Flight")
        #expect(files.count > 20, "the scan found only \(files.count) files: has the source tree moved?")
        var found: [String] = []
        for file in files {
            found += Self.offences(in: try String(contentsOf: file, encoding: .utf8), file: file.lastPathComponent)
        }
        #expect(found.isEmpty, """
            A default FlightTuning() was built. A Country map's ceiling comes from FlightTuning.forMap(manifest): pass the map's \
            tuning, or, if the default is right, add it to TuningPlumbingTests.allowed with the reason:
            \(found.joined(separator: "\n"))
            """)
    }

    @Test func everyTuningCallInTheAppPassesATuning() throws {
        let files = Self.swiftFiles(under: "App")
        #expect(files.count > 10)
        var found: [String] = []
        for file in files {
            found += Self.callsWithoutTuning(in: try String(contentsOf: file, encoding: .utf8), file: file.lastPathComponent)
        }
        #expect(found.isEmpty, """
            An App call that takes a FlightTuning does not pass one, so it would use the default 1,500 m ceiling on a Country map:
            \(found.joined(separator: "\n"))
            """)
    }

    @Test func theCallScanSeesAcrossLinesAndIgnoresComments() {
        let bad = "let a = spot.check(obstacles: city,\n    extent: e)\n"
        #expect(Self.callsWithoutTuning(in: bad, file: "X.swift") == ["X.swift:1: .check(obstacles:"])
        let good = "let a = spot.check(obstacles: city,\n    extent: e,\n    tuning: t)\nlet b = Simulation(start: s, tuning: f(1))"
        #expect(Self.callsWithoutTuning(in: good, file: "X.swift").isEmpty)
        #expect(Self.callsWithoutTuning(in: "// spot.check(obstacles: c, extent: e)\nx()", file: "X.swift").isEmpty)
        #expect(Self.callsWithoutTuning(in: "x\nSimulation(start: s)", file: "X.swift") == ["X.swift:2: Simulation(start:"])
        // A tuning mentioned after the call's parenthesis closes does not count.
        #expect(Self.callsWithoutTuning(in: "PlannedFlight.plan(from: s)\nlet tuning: Int", file: "X.swift").count == 1)
    }

    @Test func theConstructionScanFlagsArgumentsToo() {
        #expect(Self.offences(in: "var t = FlightTuning(floor: 5)", file: "X.swift").count == 1)
        #expect(Self.offences(in: "var t = FlightTuning() // x", file: "X.swift").count == 1)
        #expect(Self.offences(in: "var t = x // FlightTuning()", file: "X.swift").isEmpty)
    }

    @Test func theScanFlagsABuiltDefaultAndPassesTheAllowedForms() {
        #expect(Self.offences(in: "let t = FlightTuning()", file: "X.swift") == ["X.swift:1: let t = FlightTuning()"])
        #expect(Self.offences(in: "a\n  var t = FlightTuning.init()", file: "X.swift").count == 1)
        #expect(Self.offences(in: "func f(tuning: FlightTuning = FlightTuning()) {}", file: "X.swift").isEmpty)
        #expect(Self.offences(in: "/// uses FlightTuning() here", file: "X.swift").isEmpty)
        #expect(Self.offences(in: "let g = FlightTuning().gravity", file: "Autopilot.swift").isEmpty)
        #expect(Self.offences(in: "let g = FlightTuning().gravity", file: "Other.swift").count == 1)
        #expect(Self.offences(in: "let g = FlightTuning().speedMin", file: "Autopilot.swift").count == 1)
    }
}
