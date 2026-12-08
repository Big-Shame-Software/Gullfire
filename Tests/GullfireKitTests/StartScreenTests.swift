import Foundation
import Testing
@testable import GullfireKit

/// S1a: the start screen's lists, keys, settings and preview (D-0070, D-0077).
@Suite("start screen")
struct StartScreenTests {
    static let plan = SavedPlan(name: "Harbour circuit", url: URL(fileURLWithPath: "/tmp/harbour.json"),
                                points: [SIMD2(0, 0), SIMD2(1000, 0), SIMD2(500, 800)], loop: true,
                                altitudes: [200, 200, 200], pathLengthKm: 3.0)

    static func screen(_ mode: GameMode, maps: [String] = ["Chicago", "Cook County"], plans: [SavedPlan] = [plan]) -> StartScreen {
        var s = StartScreen(maps: maps, mode: mode)
        s.load(routeKeys: ["scenic", "river"], plans: plans)
        return s
    }

    @Test("Simple lists the four activities of mockup 03, Sample route first")
    func simpleList() {
        let items = Self.screen(.simple).items
        #expect(items.map(\.title) == ["Sample route", "Free pilot", "Endless spiral", "Point-and-loop"])
        #expect(items[0].activity == .route(key: "scenic"))
        #expect(items.map(\.flyTitle) == ["Fly Scenic", "Fly by hand", "Fly endless", "Plan a flight"])
        #expect(!items.contains { $0.section != .activities })
    }

    @Test("Advanced lists the routes, then the saved plans, then the Simple activities but Sample route")
    func advancedList() {
        let items = Self.screen(.advanced).items
        #expect(items.map(\.title) == ["Scenic", "River", "Harbour circuit", "Free pilot", "Endless spiral", "Point-and-loop"])
        #expect(items.map(\.section) == [.routes, .routes, .plans, .activities, .activities, .activities])
        #expect(items[2].detail == "3 points · loop")
        #expect(items[1].flyTitle == "Fly River")
    }

    @Test("a map without routes offers hand flying and endless only: no route, no point-and-loop")
    func noRoutes() {
        var s = StartScreen(maps: ["Town"], mode: .simple)
        s.load(routeKeys: [], plans: [])
        #expect(s.items.map(\.activity) == [.freePilot, .endless])
        s.setMode(.advanced)
        #expect(s.items.map(\.activity) == [.freePilot, .endless])
    }

    @Test("switching mode keeps the activity when the other mode has it, else goes to the first row")
    func modeKeepsActivity() {
        var s = Self.screen(.advanced)
        #expect(s.selected?.activity == .route(key: "scenic"))
        s.setMode(.simple)
        #expect(s.selected?.title == "Sample route")       // Scenic is Simple's Sample route
        s.select(2)                                           // Endless spiral
        s.setMode(.advanced)
        #expect(s.selected?.activity == .endless)
        s.select(1)                                           // River: not in Simple
        s.setMode(.simple)
        #expect(s.selection == 0)
    }

    @Test("the keys: ↑↓ select, ←→ and S A switch the mode, Return flies with the selection and the settings")
    func keys() {
        var s = Self.screen(.advanced)
        #expect(s.handle(.down) == .none)
        #expect(s.selected?.activity == .route(key: "river"))
        _ = s.handle(.up); _ = s.handle(.up)                  // clamped at the top
        #expect(s.selection == 0)
        for _ in 0..<20 { _ = s.handle(.down) }               // clamped at the bottom
        #expect(s.selected?.activity == .pointAndLoop)
        _ = s.handle(.left)
        #expect(s.mode == .simple)
        _ = s.handle(.character("A"))
        #expect(s.mode == .advanced)
        _ = s.handle(.character("s"))
        #expect(s.mode == .simple)
        s.select(0)
        s.settings.pilot = .manual
        #expect(s.handle(.returnKey) == .fly(StartRequest(mapIndex: 0, mode: .simple, activity: .route(key: "scenic"),
                                                          settings: s.settings)))
    }

    @Test("Tab and Shift-Tab go round the MAP field, the list and the settings; ⌘O goes to the MAP field")
    func focus() {
        var s = Self.screen(.simple)
        #expect(s.focus == .list)
        _ = s.handle(.tab); #expect(s.focus == .settings)
        _ = s.handle(.tab); #expect(s.focus == .map)
        _ = s.handle(.tab); #expect(s.focus == .list)
        _ = s.handle(.backTab); #expect(s.focus == .map)
        s.focus = .settings
        _ = s.handle(.commandO); #expect(s.focus == .map)
    }

    @Test("in the MAP field the arrows step the map and the app is told; at the ends nothing changes")
    func mapField() {
        var s = Self.screen(.simple)
        s.focus = .map
        #expect(s.handle(.up) == .none)
        #expect(s.handle(.down) == .mapChanged(1))
        #expect(s.mapIndex == 1)
        #expect(s.handle(.right) == .none)
        #expect(s.chooseMap(0) == .mapChanged(0))
        #expect(s.chooseMap(7) == .none)
    }

    @Test("in the settings ↑↓ choose the row and ←→ step its value, wrapping round")
    func settings() {
        var s = Self.screen(.simple)
        s.focus = .settings
        #expect(s.settingRow == .display)
        _ = s.handle(.right)
        #expect(s.settings.display == .window)
        _ = s.handle(.right)
        #expect(s.settings.display == .fullScreen)
        _ = s.handle(.down)
        _ = s.handle(.left)
        #expect(s.settings.pilot == .manual)
        _ = s.handle(.down)
        _ = s.handle(.right); #expect(s.settings.hud == .flight)
        _ = s.handle(.right); #expect(s.settings.hud == .full)
        _ = s.handle(.right); #expect(s.settings.hud == .off)
        _ = s.handle(.down)
        _ = s.handle(.right); #expect(!s.settings.keyList)
        // L1: the five label switches follow, each flipped by ← or →. They start as a first launch's (towns and borders on).
        #expect(s.settings.labels == .firstLaunch)
        for row in StartSettings.Row.labelRows {
            _ = s.handle(.down)
            #expect(s.settingRow == row)
            let before = s.settings.labels[row.labelSwitch!]
            _ = s.handle(.right)
            #expect(s.settings.labels[row.labelSwitch!] == !before)
            #expect(s.settings.value(row) == (before ? "Off" : "On"))
        }
        #expect(s.settings.labels == LabelSwitches(streets: true, landmarks: true, towns: false, neighbourhoods: true, borders: false))
        _ = s.handle(.down)
        #expect(s.settingRow == .borders)                     // clamped
    }

    @Test("K shows the keys and Esc hides them; no map or no row means Return does nothing")
    func keysPanelAndEmpty() {
        var s = Self.screen(.simple)
        _ = s.handle(.character("k")); #expect(s.showsKeys)
        _ = s.handle(.escape); #expect(!s.showsKeys)
        var empty = StartScreen(maps: [], mode: .simple)
        #expect(empty.handle(.returnKey) == .none)
    }

    @Test("S1b: Esc backs out one step, the keys first, then to the paused flight; with no flight behind it does nothing")
    func escapeToFlight() {
        var s = Self.screen(.advanced)
        s.flightBehind = true
        _ = s.handle(.character("k"))
        #expect(s.handle(.escape) == .none)
        #expect(!s.showsKeys)
        #expect(s.handle(.escape) == .back)
        s.flightBehind = false
        #expect(s.handle(.escape) == .none)
    }

    @Test("S1b: the paused flight's route is selected when the list has it; otherwise the selection stays")
    func selectsTheFlownActivity() {
        var s = Self.screen(.advanced)
        s.select(activity: .route(key: "river"))
        #expect(s.selected?.activity == .route(key: "river"))
        s.select(activity: .route(key: "nowhere"))
        #expect(s.selected?.activity == .route(key: "river"))
        var simple = Self.screen(.simple)
        simple.select(activity: .route(key: "river"))     // not in Simple: the first row stays
        #expect(simple.selection == 0)
    }

    @Test("the size line names the largest map around a piece, or the maps inside, or just the area",
          .enabled(if: PlaceNamesWholeTests.packages.count == 3))
    func sizeLine() throws {
        let root = LabelDataTests.root.appendingPathComponent("Cities", isDirectory: true)
        let catalog = CityCatalog.scan(roots: [root]).filter { ["Chicago", "ChicagoCity", "CookCounty"].contains($0.name) }
        try #require(catalog.count == 3)
        let names = ["Chicago": "Chicago (Loop)", "ChicagoCity": "Chicago", "CookCounty": "Cook County"]
        func line(_ n: String) -> String {
            StartScreen.sizeLine(catalog.first { $0.name == n }!, catalog: catalog) { names[$0.name] ?? $0.name }
        }
        #expect(line("Chicago").hasSuffix(", a piece of Cook County"), "\(line("Chicago"))")
        #expect(line("CookCounty").contains("includes Chicago"), "\(line("CookCounty"))")
        #expect(line("Chicago").hasPrefix("about "))
    }

    @Test("the preview reads the Chicago package's roads, water and landmarks, and a route's line",
          .enabled(if: PackageTests.built))
    func preview() throws {
        let p = try StartPreview.load(directory: PackageTests.chicago)
        #expect(!p.roads.isEmpty && p.roads.allSatisfy { !$0.isEmpty })
        #expect(!p.water.isEmpty)
        #expect(!p.landmarks.isEmpty && p.landmarks.count <= StartPreview.maxLandmarks)
        guard case .route(let line) = StartPreview.overlay(for: .route(key: "scenic"), directory: PackageTests.chicago) else {
            Issue.record("no route line"); return
        }
        #expect(line.count > 10)
        #expect(StartPreview.overlay(for: .freePilot, directory: PackageTests.chicago) == .none)
        #expect(StartPreview.overlay(for: .savedPlan(Self.plan), directory: PackageTests.chicago)
                == .plan(points: Self.plan.points, loop: true))
    }
}
