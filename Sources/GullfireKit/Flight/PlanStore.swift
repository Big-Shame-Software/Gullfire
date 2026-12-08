import Foundation
import simd

/// Saved flight plans (1.5, C4b). A saved plan is an ordinary route file (`RouteFile`, unchanged): its waypoints are the plan's
/// clicked points, in order (east and north exactly as `FlightPlan` holds them), `closed` is Loop, and `name` is the plan's name.
/// Each waypoint's `alt` is the flown route's altitude there, rounded to 0.1 m, for information only: loading plans the flight
/// again from the points (`PlannedFlight`), so a saved plan flies as it did, and so does a hand-written file.

/// The Flight ▸ Save Plan… menu item.
public enum SavePlan {
    public static let menuTitle = "Save Plan…"
    /// Its shortcut is Command plus this key. It is a menu key equivalent, so plain S stays pitch.
    public static let shortcutKey: Character = "s"
}

/// A plan found in a map's folder.
public struct SavedPlan: Equatable, Sendable {
    public let name: String
    public let url: URL
    public let points: [SIMD2<Double>]
    public let loop: Bool
    /// The altitude stored with each point (informative; the planner recomputes it).
    public let altitudes: [Double]
    /// `PlannedFlight.pathLength` of the plan: geometry only.
    public let pathLengthKm: Double

    /// The plan as the app flies it: a fresh draft, with no point reached.
    public var flightPlan: FlightPlan { FlightPlan(points: points, loop: loop) }
}

/// The plans saved for one map: one file per plan in `<root>/<map id>/`. Only that folder is read, so a plan never shows on another
/// map.
public struct PlanStore: Sendable {
    public enum StoreError: Error, Equatable {
        /// A plan of that name is already saved and `replacing` was false.
        case exists
        /// The file is not a plan: not a route file, or not 1 to 10 finite waypoints.
        case invalid
        case emptyName
    }

    public static let maxNameLength = 60
    /// A file name is at most 255 bytes; this leaves room for ".json" and a margin.
    public static let maxFileNameBytes = 200

    public let folder: URL
    /// The folder plans were kept in before C5 (under the map's manifest name), read as a fallback and never written: its plans
    /// are listed with the map's own unless a plan of the same name is in `folder`. Nil when there is none (D-0080).
    public let legacyFolder: URL?

    public init(root: URL, mapID: String, legacyMapID: String? = nil) {
        folder = root.appendingPathComponent(Self.safeMapID(mapID), isDirectory: true)
        let legacy = legacyMapID.map { root.appendingPathComponent(Self.safeMapID($0), isDirectory: true) }
        legacyFolder = legacy == folder ? nil : legacy
    }

    /// The map's id as a folder name: `/` and `:` become `-` and the ends are trimmed. A name that would be empty, `.` or `..`
    /// is "Map".
    public static func safeMapID(_ id: String) -> String {
        let safe = String(id.map { $0 == "/" || $0 == ":" ? "-" : $0 }).trimmingCharacters(in: .whitespacesAndNewlines)
        return safe.isEmpty || safe == "." || safe == ".." ? "Map" : safe
    }

    /// The file name for a plan name (without `.json`): `/`, `:`, `\` and control characters become `-`, the ends are trimmed, at
    /// most `maxNameLength` characters, never empty (nil for a name that is nothing).
    public static func safeFileName(_ name: String) -> String? {
        let mapped = String(name.map { ch -> Character in
            if ch == "/" || ch == ":" || ch == "\\" { return "-" }
            if ch.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || (0x80...0x9F).contains($0.value) }) { return "-" }
            return ch
        })
        var safe = String(mapped.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNameLength))
        safe = safe.trimmingCharacters(in: .whitespacesAndNewlines)
        // File names are limited in bytes, not characters: cut whole characters until the name fits in `maxFileNameBytes`.
        while safe.utf8.count > maxFileNameBytes { safe.removeLast() }
        safe = safe.trimmingCharacters(in: .whitespacesAndNewlines)
        if safe.isEmpty || safe == "." || safe == ".." { return nil }
        return safe
    }

    /// Whether `file` is a plan: 1 to 10 waypoints and every value finite.
    public static func isValid(_ file: RouteFile) -> Bool {
        guard (1...FlightPlan.maxPoints).contains(file.waypoints.count) else { return false }
        return file.waypoints.allSatisfy { $0.east.isFinite && $0.north.isFinite && $0.alt.isFinite && $0.speedKt.isFinite }
    }

    private func url(forName name: String) -> URL? {
        Self.safeFileName(name).map { folder.appendingPathComponent($0 + ".json") }
    }

    /// The plan in the file, or `StoreError.invalid` (and whatever the decoder says for a file that is not JSON of the format).
    public func load(_ url: URL) throws -> SavedPlan {
        let file = try JSONDecoder().decode(RouteFile.self, from: Data(contentsOf: url))
        guard Self.isValid(file) else { throw StoreError.invalid }
        let points = file.waypoints.map { SIMD2($0.east, $0.north) }
        let stem = url.deletingPathExtension().lastPathComponent
        let name = file.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return SavedPlan(name: name.isEmpty ? stem : name, url: url, points: points, loop: file.closed,
                         altitudes: file.waypoints.map(\.alt), pathLengthKm: PlannedFlight.pathLength(points: points, loop: file.closed))
    }

    /// The map's saved plans, by name (case ignored). A file that is not a valid plan is left out. Plans in the old folder are
    /// listed too, unless the map's own folder has one of the same name (case ignored), which wins.
    public func list() -> [SavedPlan] {
        let own = plans(in: folder)
        guard let legacyFolder else { return sorted(own) }
        let names = Set(own.map { $0.name.lowercased() })
        return sorted(own + plans(in: legacyFolder).filter { !names.contains($0.name.lowercased()) })
    }

    /// Whether a plan's file is in the old folder (read only: a save never writes there).
    public func isLegacy(_ url: URL) -> Bool {
        guard let legacyFolder else { return false }
        return url.deletingLastPathComponent().standardizedFileURL == legacyFolder.standardizedFileURL
    }

    private func sorted(_ plans: [SavedPlan]) -> [SavedPlan] {
        plans.sorted {
            let order = $0.name.caseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.url.lastPathComponent < $1.url.lastPathComponent : order == .orderedAscending
        }
    }

    private func plans(in folder: URL) -> [SavedPlan] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var out: [SavedPlan] = []
        for url in files where url.pathExtension.lowercased() == "json" {
            do {
                out.append(try load(url))
            } catch {
                #if DEBUG
                print("gullfire-plans: left out \(url.lastPathComponent): \(error)")
                #endif
            }
        }
        return out
    }

    /// What saving under `name` would replace, as one file: a plan stored under that name (case ignored), else the file the name
    /// maps to (two names can map to one file: "a/b" and "a-b" are both `a-b.json`; on a case-insensitive volume "plan 1" is the
    /// file "Plan 1"). `name` is the plan there as the list shows it (the file's stem for a file that is not a valid plan), so the
    /// question names what will really be overwritten, and `url` is the file a replace writes. Nil when nothing is there.
    /// With an old folder (C5), the map's own folder is asked first, all three ways, so the question always names the own file a
    /// save would write over; an old plan of the same name comes last (a save then writes a new file in the own folder, which
    /// shadows it, and the old file is not touched). An old plan that only shares a file name is no clash: nothing is written over.
    public func clash(name: String) -> (name: String, url: URL)? {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let target = url(forName: wanted) else { return nil }
        let own = sorted(plans(in: folder))
        if let same = own.first(where: { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) { return (same.name, same.url) }
        let file = target.lastPathComponent
        if let onFile = own.first(where: { $0.url.lastPathComponent.caseInsensitiveCompare(file) == .orderedSame }) {
            return (onFile.name, onFile.url)
        }
        if FileManager.default.fileExists(atPath: target.path) { return (target.deletingPathExtension().lastPathComponent, target) }
        if let legacyFolder,
           let old = sorted(plans(in: legacyFolder)).first(where: { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) {
            return (old.name, old.url)
        }
        return nil
    }

    /// Whether saving under `name` would replace something (`clash`).
    public func exists(name: String) -> Bool { clash(name: name) != nil }

    /// "Plan N" for the lowest N of 1 or more that is not used.
    public func defaultName() -> String {
        var n = 1
        while exists(name: "Plan \(n)") { n += 1 }
        return "Plan \(n)"
    }

    /// Writes the plan as a route file. `altitudes` is the flown route's altitude at each point (missing ones are 0). Throws
    /// `.exists` when the name is taken and `replacing` is false. The write is atomic.
    public func save(name: String, plan: FlightPlan, altitudes: [Double], replacing: Bool = false) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let fresh = url(forName: trimmed) else { throw StoreError.emptyName }
        let existing = clash(name: trimmed)
        if !replacing, existing != nil { throw StoreError.exists }
        // A replace overwrites the one file the question named, in place, so no second plan of the same name is left behind. A plan
        // that lives in the old folder is not rewritten: the new one goes in the map's own folder, where it now wins (C5).
        let target = existing.map { isLegacy($0.url) ? fresh : $0.url } ?? fresh
        let waypoints = plan.points.enumerated().map { k, p in
            Waypoint(east: p.x, north: p.y, alt: ((altitudes.indices.contains(k) ? altitudes[k] : 0) * 10).rounded() / 10,
                     speedKt: PlannedFlight.cruiseKnots)
        }
        let file = RouteFile(name: trimmed, closed: plan.loop, waypoints: waypoints)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]   // sorted: JSONEncoder's own key order changes from run to run
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try encoder.encode(file).write(to: target, options: .atomic)
    }

    /// Moves a plan's file to the Trash. `trash` does it (the app passes `FileManager.trashItem`; a test passes a fake).
    public func delete(_ plan: SavedPlan, trash: (URL) throws -> Void) throws {
        try trash(plan.url)
    }

    /// The notice for a plan that cannot be saved because a leg cannot be flown (a stop, or a leg that failed), or nil when every
    /// leg is good. The numbers are the failed leg's own: "LEG 2–3" runs from point 2 to point 3 (the closing leg of a loop, from the
    /// last point to point 1).
    public static func saveRefusal(stop: PlannedFlight.Stop?, statuses: [PlannedFlight.LegStatus]) -> String? {
        func why(_ failure: PlannedFlight.PlanFailure) -> String {
            switch failure {
            case .tooTall: return "TOO TALL"
            case .offMap: return "OFF THE MAP"
            case .noLeg: return "TOO SHORT"
            }
        }
        func leg(from: Int, to: Int, _ failure: PlannedFlight.PlanFailure) -> String {
            from >= 0 ? "CAN'T SAVE: LEG \(from + 1)–\(to + 1) \(why(failure))" : "CAN'T SAVE: LEG TO \(to + 1) \(why(failure))"
        }
        if let bad = statuses.first(where: { $0.failure != nil }), let failure = bad.failure {
            return leg(from: bad.from, to: bad.to, failure)
        }
        guard let stop else { return nil }
        if stop.leg == -2 { return "CAN'T SAVE: LOOP CAN'T BE BUILT" }
        return leg(from: stop.leg, to: stop.leg + 1, stop.failure)
    }
}

/// The SAVE PLAN panel's model: a name being typed, and the question that follows when the name is taken. The app draws it and
/// feeds it keys; the keys' effects are here, so they can be tested.
public struct SavePlanPrompt: Equatable, Sendable {
    public enum Stage: Equatable, Sendable {
        case naming
        /// The name is taken: Return replaces that plan, Esc goes back to the name.
        case replacing
    }

    /// What the app does after a key.
    public enum Outcome: Equatable, Sendable {
        case none
        case save(name: String, replacing: Bool)
        case close
    }

    public static let header = "SAVE PLAN"
    public static let hintLine = "TYPE A NAME   RETURN SAVES   ESC CLOSES"
    public static let replaceHintLine = "RETURN REPLACES · ESC GOES BACK"

    public private(set) var name: String
    public private(set) var stage: Stage = .naming
    /// The plan the replace question is about (its own name, which may differ from the typed one).
    public private(set) var replacingName: String?

    public init(defaultName: String) {
        name = String(defaultName.prefix(PlanStore.maxNameLength))
    }

    /// The name as it will be saved: the ends trimmed.
    public var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Typed text (printable only; the caller filters). Ignored while the replace question is up. The name stops at 60 characters.
    public mutating func type(_ text: String) {
        guard stage == .naming else { return }
        name = String((name + text).prefix(PlanStore.maxNameLength))
    }

    public mutating func deleteBackward() {
        guard stage == .naming, !name.isEmpty else { return }
        name.removeLast()
    }

    /// Return. `exists` says whether a name is taken (the store's `exists`).
    public mutating func returnKey(exists: (String) -> Bool) -> Outcome {
        returnKey(clash: { exists($0) ? $0 : nil })
    }

    /// Return. `clash` gives the name of the plan a save under this name would replace (the store's `clash`), or nil.
    public mutating func returnKey(clash: (String) -> String?) -> Outcome {
        switch stage {
        case .naming:
            let n = trimmedName
            guard !n.isEmpty, PlanStore.safeFileName(n) != nil else { return .none }
            if let other = clash(n) { replacingName = other; stage = .replacing; return .none }
            return .save(name: n, replacing: false)
        case .replacing:
            return .save(name: trimmedName, replacing: true)
        }
    }

    /// Esc: from the replace question back to the name (kept), from the name closes the panel.
    public mutating func escape() -> Outcome {
        switch stage {
        case .naming: return .close
        case .replacing: stage = .naming; replacingName = nil; return .none
        }
    }

    /// The name line: what is typed, then a cursor.
    public var nameLine: String { "NAME  " + name + "_" }

    /// The question while the name is taken.
    public var replaceLine: String { "REPLACE \"\((replacingName ?? trimmedName).uppercased())\"?" }

    /// The lines the panel shows, under the header.
    public var lines: [String] {
        switch stage {
        case .naming: return [nameLine, Self.hintLine]
        case .replacing: return [replaceLine, Self.replaceHintLine]
        }
    }

    public var announcement: String {
        switch stage {
        case .naming: return "Save plan. Name: \(name)"
        case .replacing: return "Replace \(trimmedName)? Return replaces, Escape goes back"
        }
    }
}

/// What the Flight ▸ Save Plan… menu item reads (the same arrangement as `ChooseMapAvailability`: a menu command that read the app
/// model directly never saw it change).
@MainActor
public final class SavePlanAvailability: ObservableObject {
    @Published public private(set) var isAvailable = false

    public init() {}

    /// The command is on in flight with no panel open over the flight. It stays on with no plan on the map (`planOnMap` is not
    /// needed), so ⌘S then says "NO PLAN TO SAVE" instead of doing nothing.
    public nonisolated static func isAvailable(inFlight: Bool, planOnMap: Bool, panelOpen: Bool) -> Bool {
        inFlight && !panelOpen
    }

    public func update(inFlight: Bool, planOnMap: Bool, panelOpen: Bool) {
        let now = Self.isAvailable(inFlight: inFlight, planOnMap: planOnMap, panelOpen: panelOpen)
        if now != isAvailable { isAvailable = now }
    }
}
