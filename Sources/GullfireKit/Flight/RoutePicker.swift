import Foundation

/// The route picker (Shift-C): the map's routes in a list, filtered by what the pilot types, with one row selected to fly.
/// It is the model only, so the tests can check it without the app. The view draws `sections`; a later section (MY PLANS)
/// is added by giving items another `section` name, with no change to the view.
public struct RoutePicker: Sendable, Equatable {
    public struct Item: Sendable, Equatable {
        public let name: String
        public let lengthKm: Double
        /// The heading the item is listed under.
        public let section: String
        /// The item's index in the map's routes: the index C steps through, and `FlightRenderer.selectRoute` takes.
        public let index: Int

        public init(name: String, lengthKm: Double, section: String, index: Int) {
            self.name = name
            self.lengthKm = lengthKm
            self.section = section
            self.index = index
        }
    }

    /// One row of a section: its position in `visible` and the item.
    public struct Row: Sendable, Equatable {
        public let position: Int
        public let item: Item
    }

    /// A heading and the rows listed under it, in `visible` order.
    public struct Section: Sendable, Equatable {
        public let title: String
        public let rows: [Row]
    }

    /// The panel's header, and the section the routes are listed under.
    public static let header = "ROUTES"
    /// The section the map's saved plans are listed under. Their `Item.index` counts on from the routes' (the routes' count, then
    /// one per plan), so every item's index is its own: the selection is kept by it.
    public static let plansSection = "MY PLANS"
    /// Shown under the hint line while a saved plan is selected.
    public static let planHintLine = "⌘⌫ MOVE PLAN TO THE TRASH"
    /// The hint line under the rows.
    public static let hintLine = "TYPE TO FILTER   ↑↓ CHOOSE   RETURN FLY   ESC CLOSE"
    /// Most rows the panel shows at once; a longer list scrolls to keep the selection in view.
    public static let maxRows = 12

    /// Every item of the map, in the order C steps through them.
    public let items: [Item]
    /// Index of the route that flies.
    public let current: Int
    /// The text typed so far.
    public private(set) var filter = ""
    /// The route (its `Item.index`) that is selected, or nil when no route is listed.
    private var selectedRoute: Int?
    /// The saved plan the pilot has asked to move to the Trash (⌘⌫), waiting for Return or Esc. While set, typing, Backspace and the
    /// arrows do nothing.
    public private(set) var deleteAsking: Item?
    /// The position in `visible` of the first row shown. It moves only as far as needed to keep the selection in view.
    private var windowStart = 0

    public init(items: [Item], current: Int) {
        self.items = items
        self.current = current
        let listed = items.filter { Self.matches($0.name, filter: "") }
        selectedRoute = listed.contains { $0.index == current } ? current : listed.first?.index
        followSelection()
    }

    /// The positions in `visible` that the panel draws: at most `maxRows` in a row, with the selection among them.
    public var rowsShown: Range<Int> {
        let end = min(visible.count, windowStart + Self.maxRows)
        return windowStart..<max(windowStart, end)
    }

    /// The items the filter lists, in order.
    public var visible: [Item] {
        items.filter { Self.matches($0.name, filter: filter) }
    }

    /// The selection's position in `visible`; 0 when nothing is listed.
    public var selection: Int {
        visible.firstIndex { $0.index == selectedRoute } ?? 0
    }

    /// The selected item, or nil when no route is listed.
    public var selected: Item? {
        let list = visible
        guard list.indices.contains(selection) else { return nil }
        return list[selection]
    }

    /// The listed rows grouped by section, in order of first appearance.
    public var sections: [Section] {
        var result: [(title: String, rows: [Row])] = []
        for (position, item) in visible.enumerated() {
            let row = Row(position: position, item: item)
            if let last = result.indices.last, result[last].title == item.section {
                result[last].rows.append(row)
            } else {
                result.append((item.section, [row]))
            }
        }
        return result.map { Section(title: $0.title, rows: $0.rows) }
    }

    /// Adds typed text to the filter. The selection stays on its route when that route is still listed, and otherwise
    /// goes to the first match.
    public mutating func type(_ text: String) {
        guard deleteAsking == nil else { return }
        filter += text
        keepSelectionListed()
        followSelection()
    }

    /// Removes the last character of the filter. Does nothing when the filter is empty.
    public mutating func deleteBackward() {
        guard deleteAsking == nil, !filter.isEmpty else { return }
        filter.removeLast()
        keepSelectionListed()
        followSelection()
    }

    /// Moves the selection by `step` rows through the listed routes, wrapping at both ends.
    public mutating func moveSelection(by step: Int) {
        let list = visible
        guard deleteAsking == nil, !list.isEmpty else { return }
        let n = list.count
        let next = ((selection + step) % n + n) % n
        selectedRoute = list[next].index
        followSelection()
    }

    // MARK: Moving a saved plan to the Trash

    /// ⌘⌫: asks whether to move the selected saved plan to the Trash. Does nothing on a route (or with nothing selected). True when
    /// the question is up.
    @discardableResult
    public mutating func askDelete() -> Bool {
        guard deleteAsking == nil, let item = selected, item.section == Self.plansSection else { return false }
        deleteAsking = item
        return true
    }

    /// Esc on the question: back to the list.
    public mutating func cancelDelete() { deleteAsking = nil }

    /// Return on the question: ends it and gives back the plan to move, for the app to do (nothing without a question).
    public mutating func confirmDelete() -> Item? {
        defer { deleteAsking = nil }
        return deleteAsking
    }

    /// The question's lines, or nil when none is up.
    public var deleteAskLines: [String]? {
        deleteAsking.map { ["MOVE \"\($0.name.uppercased())\" TO THE TRASH?", "RETURN MOVES IT · ESC KEEPS IT"] }
    }

    /// The same picker over a new list of items (a plan was moved away), keeping the filter.
    public func replacingItems(_ items: [Item]) -> RoutePicker {
        var next = RoutePicker(items: items, current: current)
        next.type(filter)
        return next
    }

    /// The row's text, in the RouteList style: `▶` for the selection, NOW for the route that flies.
    public func row(for item: Item) -> String {
        let marker = item.index == selectedRoute ? "▶" : " "
        let km = String(format: "%.1f KM", item.lengthKm)
        let now = item.index == current ? "   NOW" : ""
        return "\(marker) \(item.name.uppercased())  \(km)\(now)"
    }

    /// The filter line: what is typed, then a cursor.
    public var filterLine: String {
        "FILTER  " + filter + "_"
    }

    /// What VoiceOver says for the selection: its name, and its place among the listed routes.
    public var announcement: String {
        if let ask = deleteAsking { return "Move \(ask.name) to the Trash? Return moves it, Escape keeps it" }
        guard let item = selected else { return "No routes match" }
        return "\(item.name), \(selection + 1) of \(visible.count)"
    }

    /// Whether a route name passes the filter: word prefixes, in order. Both are split into words, a word being a run of
    /// letters or a run of digits (case ignored; spaces, hyphens and other marks only separate), and each filter word must
    /// begin a name word after the one the previous filter word began. So "st3", "st 3" and "street3" find "Street 3", and
    /// "riv" finds "River". An empty filter passes every name.
    public static func matches(_ name: String, filter: String) -> Bool {
        let wanted = words(filter)
        guard !wanted.isEmpty else { return true }
        var have = words(name)[...]
        for w in wanted {
            guard let i = have.firstIndex(where: { $0.hasPrefix(w) }) else { return false }
            have = have[(i + 1)...]
        }
        return true
    }

    /// Runs of letters and runs of digits, lowercased.
    static func words(_ text: String) -> [String] {
        var out: [String] = [], word = "", wordIsDigits = false
        for ch in text.lowercased() {
            if ch.isLetter || ch.isNumber {
                if !word.isEmpty && ch.isNumber != wordIsDigits { out.append(word); word = "" }
                wordIsDigits = ch.isNumber
                word.append(ch)
            } else if !word.isEmpty {
                out.append(word); word = ""
            }
        }
        if !word.isEmpty { out.append(word) }
        return out
    }

    private mutating func keepSelectionListed() {
        let list = visible
        if let selectedRoute, list.contains(where: { $0.index == selectedRoute }) { return }
        selectedRoute = list.first?.index
    }

    /// Moves the window the least it must so the selection is among the rows shown, and never past the last row.
    private mutating func followSelection() {
        let sel = selection
        if sel < windowStart {
            windowStart = sel
        } else if sel >= windowStart + Self.maxRows {
            windowStart = sel - Self.maxRows + 1
        }
        windowStart = min(windowStart, max(0, visible.count - Self.maxRows))
    }
}
