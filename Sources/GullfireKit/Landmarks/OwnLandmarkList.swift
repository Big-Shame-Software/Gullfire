import Foundation

/// P1b (D-0111): the start screen's LANDMARKS list for the selected map. L opens it; while it is open, a click on the map adds a
/// landmark there and asks for its name, A adds one from typed or pasted coordinates or a map link (with a preview line), R
/// renames the selected one, Delete removes it after a one-line question, and L or Esc closes the list. The app draws it, feeds
/// it keys and clicks, and carries out the outcomes on `OwnLandmarkStore`; the keys' effects are here, so they can be tested.
public struct OwnLandmarkList: Equatable, Sendable {
    public enum Stage: Equatable, Sendable {
        /// The list, with a selection to rename or delete.
        case browsing
        /// A clicked point waits for its name. A click elsewhere on the map moves it.
        case naming(east: Double, north: Double)
        /// Coordinates or a link are being typed or pasted.
        case coordinates
        /// The typed point waits for its name.
        case namingTyped(CoordinateInput.Point)
        /// The selected landmark's new name is being typed.
        case renaming(UUID)
        /// Return deletes the landmark, Esc keeps it.
        case confirmingDelete(UUID)
    }

    /// One key, as the app reads it.
    public enum Key: Equatable, Sendable {
        case up, down, returnKey, escape
        /// The Delete key (backspace).
        case deleteBackward
        /// Printable text: one typed character, or a paste (the app turns line breaks into spaces).
        case text(String)
    }

    /// What the app does after a key or a click.
    public enum Outcome: Equatable, Sendable {
        case none
        /// L or Esc in the list: the list closes.
        case close
        case addClicked(name: String, east: Double, north: Double)
        case addTyped(name: String, point: CoordinateInput.Point)
        case rename(id: UUID, name: String)
        case delete(id: UUID)
    }

    public static let header = "LANDMARKS"
    /// The longest coordinate text or link kept.
    public static let maxCoordinateLength = 500

    public let map: LandmarkMap
    public private(set) var items: [OwnLandmark]
    /// The selected row, or nil when the list is empty.
    public private(set) var selected: Int?
    public private(set) var stage: Stage = .browsing
    /// The name or coordinates being typed.
    public private(set) var text = ""
    /// A refusal or a short notice for the line under the list, or nil.
    public private(set) var note: String?

    public init(items: [OwnLandmark], map: LandmarkMap) {
        self.map = map
        self.items = items
        selected = items.isEmpty ? nil : 0
    }

    /// The selected landmark, if any.
    public var selectedLandmark: OwnLandmark? { selected.map { items[$0] } }

    /// Whether the list is waiting for typed text (a name or coordinates), so every printable key is text.
    public var isTyping: Bool {
        switch stage {
        case .naming, .coordinates, .namingTyped, .renaming: return true
        case .browsing, .confirmingDelete: return false
        }
    }

    /// "Landmark N" for the lowest N of 1 or more that no landmark on this map is called (case ignored).
    public func defaultName() -> String {
        let names = Set(items.map { $0.name.lowercased() })
        var n = 1
        while names.contains("landmark \(n)") { n += 1 }
        return "Landmark \(n)"
    }

    // MARK: Clicks and keys

    /// A click on the map at (east, north) metres. In the list, or while a clicked point is being named, it (re)places the point
    /// and asks for its name; true when the point was taken. Off the map it is refused with P1a's message. Ignored in the other
    /// stages.
    @discardableResult
    public mutating func click(east: Double, north: Double) -> Bool {
        switch stage {
        case .browsing, .naming:
            guard map.contains(east: east, north: north) else {
                note = CoordinateInput.Refusal.outsideMap.message
                return false
            }
            if case .naming = stage {} else { text = defaultName() }
            stage = .naming(east: east, north: north)
            note = nil
            return true
        case .coordinates, .namingTyped, .renaming, .confirmingDelete:
            return false
        }
    }

    public mutating func handle(_ key: Key) -> Outcome {
        switch stage {
        case .browsing: return browse(key)
        case .naming(let east, let north):
            return typed(key, limit: OwnLandmarkStore.maxNameLength) { name in .addClicked(name: name, east: east, north: north) }
        case .namingTyped(let point):
            return typed(key, limit: OwnLandmarkStore.maxNameLength) { name in .addTyped(name: name, point: point) }
        case .renaming(let id):
            return typed(key, limit: OwnLandmarkStore.maxNameLength) { name in .rename(id: id, name: name) }
        case .coordinates: return coordinates(key)
        case .confirmingDelete(let id):
            switch key {
            case .returnKey: return .delete(id: id)
            case .escape: back(); return .none
            default: return .none
            }
        }
    }

    private mutating func browse(_ key: Key) -> Outcome {
        switch key {
        case .escape: return .close
        case .up:
            if let s = selected { selected = max(0, s - 1) }
            note = nil
        case .down:
            if let s = selected { selected = min(items.count - 1, s + 1) }
            note = nil
        case .deleteBackward:
            guard let landmark = selectedLandmark else { return .none }
            stage = .confirmingDelete(landmark.id)
            note = nil
        case .text(let t):
            switch t.lowercased() {
            case "l": return .close
            case "a":
                guard map.hasRealPosition else { note = CoordinateInput.Refusal.noPosition.message; return .none }
                stage = .coordinates
                text = ""
                note = nil
            case "r":
                guard let landmark = selectedLandmark else { return .none }
                stage = .renaming(landmark.id)
                text = landmark.name
                note = nil
            default: break
            }
        case .returnKey: break
        }
        return .none
    }

    /// A name being typed: Return gives `done` with the cleaned name (an empty one is refused), Esc goes back to the list.
    private mutating func typed(_ key: Key, limit: Int, done: (String) -> Outcome) -> Outcome {
        switch key {
        case .returnKey:
            guard let name = OwnLandmarkStore.cleanName(text) else { note = "Type a name."; return .none }
            return done(name)
        case .escape: back()
        case .deleteBackward: if !text.isEmpty { text.removeLast() }
        case .text(let t): text = String((text + t).prefix(limit)); note = nil
        case .up, .down: break
        }
        return .none
    }

    /// Coordinates being typed: Return reads them for this map; a point goes on to its name, a refusal shows its message.
    private mutating func coordinates(_ key: Key) -> Outcome {
        switch key {
        case .returnKey:
            switch CoordinateInput.read(text, on: map) {
            case .success(let point):
                stage = .namingTyped(point)
                text = defaultName()
                note = nil
            case .failure(let refusal):
                note = refusal.message
            }
        case .escape: back()
        case .deleteBackward: if !text.isEmpty { text.removeLast() }; note = nil
        case .text(let t): text = String((text + t).prefix(Self.maxCoordinateLength)); note = nil
        case .up, .down: break
        }
        return .none
    }

    private mutating func back() {
        stage = .browsing
        text = ""
        note = nil
    }

    // MARK: After the app's store call

    /// The store did it: the list is the store's again, back to browsing, with `select` (a new or renamed landmark) selected, or
    /// after a delete the row that took its place.
    public mutating func saved(items newItems: [OwnLandmark], select id: UUID? = nil) {
        let old = selected
        items = newItems
        stage = .browsing
        text = ""
        note = nil
        if let id, let index = newItems.firstIndex(where: { $0.id == id }) {
            selected = index
        } else if newItems.isEmpty {
            selected = nil
        } else {
            selected = min(old ?? 0, newItems.count - 1)
        }
    }

    /// The store refused: the stage stays, with the reason on the note line.
    public mutating func failed(_ error: Error) {
        note = Self.message(for: error)
    }

    /// Plain words for a store error.
    public static func message(for error: Error) -> String {
        switch error as? OwnLandmarkStore.StoreError {
        case .emptyName: return "Type a name."
        case .outsideMap: return CoordinateInput.Refusal.outsideMap.message
        case .noPosition: return CoordinateInput.Refusal.noPosition.message
        case .notFound: return "That landmark is no longer there."
        case .unreadable: return "This map's landmarks file can't be read, so it is left as it is."
        case nil: return "The landmark could not be saved."
        }
    }

    // MARK: What the screen shows

    /// The line being typed, with a cursor, or nil while browsing or confirming.
    public var entryLine: String? {
        switch stage {
        case .naming, .namingTyped, .renaming: return "NAME  " + text + "_"
        case .coordinates: return "WHERE  " + text + "_"
        case .browsing, .confirmingDelete: return nil
        }
    }

    /// While coordinates are typed: how they read for this map, as the preview before Return ("40.75270, -73.97720 · Map centre"),
    /// or the refusal. Nil before anything is typed and in the other stages. After Return, the typed point while it is named.
    public var previewLine: String? {
        switch stage {
        case .coordinates:
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            switch CoordinateInput.read(text, on: map) {
            case .success(let point): return Self.describe(point)
            case .failure(let refusal): return refusal.message
            }
        case .namingTyped(let point): return Self.describe(point)
        default: return nil
        }
    }

    /// "40.75270, -73.97720", then " · " and the reading's note when it has one.
    public static func describe(_ point: CoordinateInput.Point) -> String {
        let pair = String(format: "%.5f, %.5f", point.lat, point.lon)
        return point.reading.note.map { "\(pair) · \($0)" } ?? pair
    }

    /// The question while a delete waits.
    public var confirmLine: String? {
        guard case .confirmingDelete(let id) = stage, let landmark = items.first(where: { $0.id == id }) else { return nil }
        return "DELETE \"\(landmark.name.uppercased())\"?"
    }

    /// How the step works, shown the whole time the list is open (as the heading step's help is).
    public var helpLines: [String] {
        switch stage {
        case .browsing:
            return ["CLICK THE MAP TO ADD · A TYPE OR PASTE · ↑ ↓ CHOOSE",
                    "R RENAME · DELETE REMOVES · L OR ESC CLOSES"]
        case .naming:
            return ["TYPE A NAME · RETURN SAVES · ESC CANCELS", "CLICK THE MAP AGAIN TO MOVE IT"]
        case .namingTyped, .renaming:
            return ["TYPE A NAME · RETURN SAVES · ESC CANCELS"]
        case .coordinates:
            return ["TYPE OR ⌘V PASTE COORDINATES OR A MAP LINK", "RETURN READS · ESC CANCELS"]
        case .confirmingDelete:
            return ["RETURN DELETES · ESC KEEPS IT"]
        }
    }

    /// Where a clicked point waits for its name, for the preview's marker.
    public var pendingPoint: (east: Double, north: Double)? {
        switch stage {
        case .naming(let east, let north): return (east, north)
        case .namingTyped(let point):
            guard map.hasRealPosition else { return nil }
            let p = map.local(lat: point.lat, lon: point.lon)
            return (p.x, p.y)
        default: return nil
        }
    }
}

// MARK: - Labels (P1b, D-0111)

extension OwnLandmarkLabel {
    /// The label's anchor height in render metres (up): `heightAboveGroundM` over the local ground. On a Town map the ground is
    /// 0 (`terrain` nil); on a Country map it is the terrain there (`terrain.height`, the package's height grid).
    public static func anchorHeightM(east: Double, north: Double, terrain: ObstacleSource?) -> Double {
        let ground = terrain.map { Double($0.height(east: east, north: north)) } ?? 0
        return (ground.isFinite ? ground : 0) + heightAboveGroundM
    }
}

extension LabelSet {
    /// The set with own landmarks after the package's own (whose indices, and so whose label ids, are unchanged), drawn in the
    /// built-in landmark style, at `OwnLandmarkLabel.anchorHeightM`. Own names are not filtered by the exclusion list.
    public func addingOwn(_ own: [OwnLandmark], terrain: ObstacleSource?) -> LabelSet {
        var copy = self
        copy.renew()
        copy.appendLandmarks(own.map { mark in
            Item(text: mark.name.uppercased(), key: mark.name, e: mark.east, n: mark.north,
                 heightM: OwnLandmarkLabel.anchorHeightM(east: mark.east, north: mark.north, terrain: terrain))
        })
        return copy
    }
}
