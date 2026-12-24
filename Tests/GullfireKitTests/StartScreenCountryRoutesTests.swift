import Foundation
import Testing
import simd
@testable import GullfireKit

/// TM4 (start screen): a Country map's valley routes and endless spiral are flyable, named by the manifest; a Country map with no
/// routes keeps TM3's greyed rows; a Town's list does not change; the route name lookup.
@Suite("start screen Country routes (TM4)")
struct StartScreenCountryRoutesTests {
    static let names = ["valley-1": "Valley loop", "valley-2": "Ridge run", "valley-3": "Lake walk"]
    static let keys = ["valley-1", "valley-2", "valley-3"]
    static let plan = SavedPlan(name: "Harbour circuit", url: URL(fileURLWithPath: "/tmp/harbour.json"),
                                points: [SIMD2(0, 0), SIMD2(1000, 0), SIMD2(500, 800)], loop: true,
                                altitudes: [200, 200, 200], pathLengthKm: 3.0)

    static func screen(_ mode: GameMode, routeKeys: [String], plans: [SavedPlan] = [plan]) -> StartScreen {
        var s = StartScreen(maps: ["Alps", "Cook County"], mode: mode, family: .country)
        s.load(routeKeys: routeKeys, plans: plans, routeNames: names)
        return s
    }

    @Test("Country Simple with routes: the first valley route is the Sample route, then Free pilot, Endless spiral and Point-and-loop")
    func countrySimpleWithRoutes() {
        let items = Self.screen(.simple, routeKeys: Self.keys).items
        #expect(items.map(\.title) == ["Sample route", "Free pilot", "Endless spiral", "Point-and-loop"])
        #expect(items.map(\.activity) == [.route(key: "valley-1"), .freePilot, .endless, .pointAndLoop])
        #expect(items.map(\.enabled) == [true, true, true, true])
        #expect(items.map(\.section) == [.activities, .activities, .activities, .activities])
        #expect(items[0].flyTitle == "Fly Valley loop")
        #expect(items[0].detail == "Follow the map's Valley loop.")
        #expect(items[2].flyTitle == "Fly endless")
    }

    @Test("Country Advanced with routes: the valley routes by manifest name, the saved plans, then Free pilot, Endless spiral and Point-and-loop")
    func countryAdvancedWithRoutes() {
        let items = Self.screen(.advanced, routeKeys: Self.keys).items
        #expect(items.map(\.title) == ["Valley loop", "Ridge run", "Lake walk", "Harbour circuit", "Free pilot", "Endless spiral",
                                       "Point-and-loop"])
        #expect(items.map(\.activity) == [.route(key: "valley-1"), .route(key: "valley-2"), .route(key: "valley-3"),
                                          .savedPlan(Self.plan), .freePilot, .endless, .pointAndLoop])
        #expect(items.map(\.section) == [.routes, .routes, .routes, .plans, .activities, .activities, .activities])
        let allFlyable = items.allSatisfy { $0.enabled }
        #expect(allFlyable)
        #expect(items[1].flyTitle == "Fly Ridge run")
        // No plans: the same rows without the plan.
        #expect(Self.screen(.advanced, routeKeys: Self.keys, plans: []).items.map(\.title)
                == ["Valley loop", "Ridge run", "Lake walk", "Free pilot", "Endless spiral", "Point-and-loop"])
    }

    @Test("a Country map with routes selects and flies its first valley route from the start")
    func countryFlyFirstRoute() {
        var s = Self.screen(.simple, routeKeys: Self.keys)
        #expect(s.selected?.title == "Sample route")
        #expect(s.handle(.returnKey) == .fly(StartRequest(mapIndex: 0, mode: .simple, activity: .route(key: "valley-1"),
                                                         settings: s.settings)))
    }

    @Test("a Country map with routes: Endless spiral can be chosen and flown")
    func countryEndlessFlies() {
        var s = Self.screen(.advanced, routeKeys: Self.keys)
        s.select(activity: .endless)
        #expect(s.selected?.activity == .endless)
        #expect(s.request?.activity == .endless)
    }

    @Test("a Country map with no routes keeps TM3's greyed rows, whatever names it is given")
    func countryWithoutRoutesGreyed() {
        let simple = StartScreen.items(mode: .simple, routeKeys: [], plans: [], family: .country, routeNames: Self.names)
        #expect(simple.map(\.title) == ["Free pilot", "Point-and-loop", "Sample route", "Endless spiral"])
        #expect(simple.map(\.enabled) == [true, true, false, false])
        #expect(simple[2].detail == "ROUTES AND ENDLESS COME IN A LATER VERSION")
        #expect(simple[2].flyTitle == "Not yet")
        let advanced = StartScreen.items(mode: .advanced, routeKeys: [], plans: [Self.plan], family: .country, routeNames: Self.names)
        #expect(advanced.map(\.title) == ["Harbour circuit", "Free pilot", "Point-and-loop", "Packaged routes", "Endless spiral"])
        #expect(advanced.map(\.enabled) == [true, true, true, false, false])
        #expect(advanced[3].activity == .route(key: ""))
    }

    @Test("Town items are unchanged by route names, with and without routes and plans, in both modes")
    func townItemsIgnoreNames() {
        let townNames = ["scenic": "Other", "river": "Elsewhere"]
        for mode in [GameMode.simple, .advanced] {
            for routes in [[], ["scenic", "river"], ["scenic"]] {
                for plans in [[], [Self.plan]] {
                    let plain = StartScreen.items(mode: mode, routeKeys: routes, plans: plans, family: .town)
                    let named = StartScreen.items(mode: mode, routeKeys: routes, plans: plans, family: .town, routeNames: townNames)
                    #expect(plain == named)
                }
            }
        }
        let advanced = StartScreen.items(mode: .advanced, routeKeys: ["scenic", "river"], plans: [], family: .town)
        #expect(advanced.map(\.title) == ["Scenic", "River", "Free pilot", "Endless spiral", "Point-and-loop"])
    }

    @Test("the route name: a manifest name for a Country key, else the key with a capital (Scenic, River)")
    func routeNameLookup() {
        #expect(StartScreen.routeName("scenic") == "Scenic")
        #expect(StartScreen.routeName("river", names: [:]) == "River")
        #expect(StartScreen.routeName("scenic", names: Self.names) == "Scenic")
        #expect(StartScreen.routeName("valley-1", names: Self.names) == "Valley loop")
        #expect(StartScreen.routeName("valley-9", names: Self.names) == "Valley-9")
    }

    @Test("load with names keeps them; the two-argument load clears them")
    func loadKeepsAndClearsNames() {
        var s = Self.screen(.simple, routeKeys: Self.keys)
        #expect(s.routeNames == Self.names)
        s.load(routeKeys: [], plans: [])
        #expect(s.routeNames.isEmpty)
        #expect(s.routeKeys.isEmpty)
    }

    @Test("the start preview reads a Country route's line from routes/<key>.json, and draws nothing for a missing one")
    func previewReadsValleyRoute() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tm4-preview-\(UUID().uuidString)")
        let routes = dir.appendingPathComponent("routes", isDirectory: true)
        try FileManager.default.createDirectory(at: routes, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let wp: [Waypoint] = [Waypoint(east: 0, north: 0, alt: 300, speedKt: 85), Waypoint(east: 1000, north: 0, alt: 300, speedKt: 85),
                              Waypoint(east: 1000, north: 1000, alt: 300, speedKt: 85), Waypoint(east: 0, north: 1000, alt: 300, speedKt: 85)]
        let file = RouteFile(name: "Valley loop", closed: true, waypoints: wp)
        try JSONEncoder().encode(file).write(to: routes.appendingPathComponent("valley-1.json"))
        guard case .route(let line) = StartPreview.overlay(for: .route(key: "valley-1"), directory: dir) else {
            Issue.record("no route line for valley-1"); return
        }
        #expect(line.count > 10)
        #expect(StartPreview.overlay(for: .route(key: "valley-2"), directory: dir) == .none)
    }
}
