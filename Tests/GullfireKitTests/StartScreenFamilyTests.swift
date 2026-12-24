import Foundation
import Testing
@testable import GullfireKit

/// TM3 (start screen): the Town / Country map families, the greyed Country rows, and selection that skips them.
@Suite("start screen families (TM3)")
struct StartScreenFamilyTests {
    static let plan = SavedPlan(name: "Harbour circuit", url: URL(fileURLWithPath: "/tmp/harbour.json"),
                                points: [SIMD2(0, 0), SIMD2(1000, 0), SIMD2(500, 800)], loop: true,
                                altitudes: [200, 200, 200], pathLengthKm: 3.0)

    static func screen(_ mode: GameMode, family: MapFamily = .town, routeKeys: [String] = ["scenic", "river"],
                       plans: [SavedPlan] = [plan]) -> StartScreen {
        var s = StartScreen(maps: ["Chicago", "Cook County"], mode: mode, family: family)
        s.load(routeKeys: routeKeys, plans: plans)
        return s
    }

    @Test("T toggles the family and says so; a click on the family it already has changes nothing")
    func familyToggle() {
        var s = Self.screen(.simple)
        #expect(s.family == .town)
        #expect(s.handle(.character("t")) == .familyChanged(.country))
        #expect(s.family == .country)
        #expect(s.handle(.character("T")) == .familyChanged(.town))
        #expect(s.family == .town)
        #expect(s.setFamily(.town) == .none)
        #expect(s.setFamily(.country) == .familyChanged(.country))
        #expect(s.family == .country)
        #expect(s.setFamily(.country) == .none)
    }

    @Test("the old three-argument items are the Town items, with and without routes and plans, in both modes")
    func townItemsUnchanged() {
        for mode in [GameMode.simple, .advanced] {
            for routes in [[], ["scenic", "river"], ["scenic"]] {
                for plans in [[], [Self.plan]] {
                    let old = StartScreen.items(mode: mode, routeKeys: routes, plans: plans)
                    let town = StartScreen.items(mode: mode, routeKeys: routes, plans: plans, family: .town)
                    #expect(old == town)
                    #expect(old.allSatisfy { $0.enabled })
                }
            }
        }
        let simple = StartScreen.items(mode: .simple, routeKeys: ["scenic"], plans: [], family: .town)
        #expect(simple.map(\.title) == ["Sample route", "Free pilot", "Endless spiral", "Point-and-loop"])
        let advanced = StartScreen.items(mode: .advanced, routeKeys: ["scenic", "river"], plans: [Self.plan], family: .town)
        #expect(advanced.map(\.title) == ["Scenic", "River", "Harbour circuit", "Free pilot", "Endless spiral", "Point-and-loop"])
    }

    @Test("Country Simple: Free pilot, Point-and-loop, then greyed Sample route and Endless spiral")
    func countrySimple() {
        let items = Self.screen(.simple, family: .country, routeKeys: []).items
        #expect(items.map(\.title) == ["Free pilot", "Point-and-loop", "Sample route", "Endless spiral"])
        #expect(items.map(\.enabled) == [true, true, false, false])
        #expect(items.map(\.activity) == [.freePilot, .pointAndLoop, .route(key: "scenic"), .endless])
        #expect(items[2].detail == "ROUTES AND ENDLESS COME IN A LATER VERSION")
        #expect(items[3].flyTitle == "Not yet")
        #expect(items.map(\.section) == [.activities, .activities, .activities, .activities])
    }

    @Test("Country Advanced: the saved plans, Free pilot, Point-and-loop, then greyed Packaged routes and Endless spiral")
    func countryAdvanced() {
        let items = Self.screen(.advanced, family: .country, routeKeys: []).items
        #expect(items.map(\.title) == ["Harbour circuit", "Free pilot", "Point-and-loop", "Packaged routes", "Endless spiral"])
        #expect(items.map(\.enabled) == [true, true, true, false, false])
        #expect(items.map(\.section) == [.plans, .activities, .activities, .activities, .activities])
        #expect(items[3].activity == .route(key: ""))
        #expect(items[3].flyTitle == "Not yet")
        // No plans: the same rows without the first.
        #expect(Self.screen(.advanced, family: .country, routeKeys: [], plans: []).items.map(\.title)
                == ["Free pilot", "Point-and-loop", "Packaged routes", "Endless spiral"])
    }

    @Test("Point-and-loop shows on a Country map with no routes, as it always shows on Town maps with routes")
    func countryLoopWithoutRoutes() {
        let simple = Self.screen(.simple, family: .country, routeKeys: [])
        #expect(simple.items.contains { $0.activity == .pointAndLoop && $0.enabled })
    }

    @Test("up and down move only to flyable rows: at the bottom of a Country list they stay on the last flyable row")
    func greyedRowsSkipped() {
        var s = Self.screen(.simple, family: .country, routeKeys: [])
        #expect(s.selected?.title == "Free pilot")
        _ = s.handle(.down)
        #expect(s.selected?.title == "Point-and-loop")
        // Down from Point-and-loop: the two rows below are greyed, so the selection stays.
        _ = s.handle(.down)
        #expect(s.selected?.title == "Point-and-loop")
        #expect(s.request?.activity == .pointAndLoop)
        _ = s.handle(.up)
        #expect(s.selected?.title == "Free pilot")
        // Clicking a greyed row: no flyable row below it, so the selection stays where it was.
        s.select(3)
        #expect(s.selected?.title == "Free pilot")
        var a = Self.screen(.advanced, family: .country, routeKeys: [])
        a.select(2)
        _ = a.handle(.down)
        #expect(a.selected?.title == "Point-and-loop")
        #expect(a.request?.activity == .pointAndLoop)
    }

    @Test("Return never flies a greyed row: down from Point-and-loop, past two greyed rows, flies Point-and-loop")
    func returnSkipsGreyedRows() {
        var s = Self.screen(.advanced, family: .country, routeKeys: [])
        s.select(2)                                            // Point-and-loop
        _ = s.handle(.down)                                    // Packaged routes and Endless spiral are greyed: no move
        #expect(s.selected?.title == "Point-and-loop")
        #expect(s.handle(.returnKey) == .fly(StartRequest(mapIndex: 0, mode: .advanced, activity: .pointAndLoop, settings: s.settings)))
    }

    @Test("setMaps swaps the list, clears the spot and clamps the index; an empty list gives no request")
    func setMapsClearsAndClamps() {
        var s = StartSpotTests.stepping()
        #expect(s.inHeadingStep)
        s.setMaps(["Alpha", "Beta", "Gamma"], mapIndex: 1)
        #expect(s.maps == ["Alpha", "Beta", "Gamma"])
        #expect(s.mapIndex == 1)
        #expect(!s.inHeadingStep)
        #expect(s.spot == nil)
        #expect(s.spotNote == nil)
        s.setMaps(["Alpha"], mapIndex: 7)
        #expect(s.mapIndex == 0)
        s.setMaps([], mapIndex: 3)
        #expect(s.mapIndex == 0)
        #expect(s.maps.isEmpty)
        #expect(s.request == nil)
        #expect(s.handle(.returnKey) == .none)
    }

    @Test("setMaps lands on the first flyable row; load does too")
    func setMapsSelection() {
        var s = Self.screen(.simple, family: .country, routeKeys: [])
        s.select(1)
        s.setMaps(["Alpha", "Beta"], mapIndex: 0)
        #expect(s.selection == 0)
        s.select(1)
        s.load(routeKeys: [], plans: [])
        #expect(s.selected?.title == "Free pilot")
    }

    @Test("T in the heading step does nothing: the step still swallows every key but its own")
    func headingStepSwallowsT() {
        var s = StartSpotTests.stepping()
        #expect(s.handle(.character("t")) == .none)
        #expect(s.family == .town)
        #expect(s.inHeadingStep)
        let step = s.headingStep!
        #expect(s.handle(.returnKey) == .spotKept(step))
        #expect(s.handle(.character("t")) == .familyChanged(.country))
        #expect(s.family == .country)
    }

    @Test("with Country parked, T does nothing, a click on Country changes nothing, and the family stays Town")
    func countryParked() {
        var s = StartScreen(maps: ["Chicago", "Cook County"], mode: .simple, countryEnabled: false)
        s.load(routeKeys: ["scenic"], plans: [])
        #expect(!s.countryEnabled)
        #expect(s.family == .town)
        #expect(s.handle(.character("t")) == .none)
        #expect(s.handle(.character("T")) == .none)
        #expect(s.family == .town)
        #expect(s.setFamily(.country) == .none)
        #expect(s.family == .town)
        #expect(s.setFamily(.town) == .none)
        #expect(s.maps == ["Chicago", "Cook County"])
    }

    @Test("with Country parked, an init for a Country family starts on Town")
    func countryParkedInitStartsTown() {
        var s = StartScreen(maps: ["Chicago"], mode: .simple, family: .country, countryEnabled: false)
        s.load(routeKeys: ["scenic"], plans: [])
        #expect(s.family == .town)
        #expect(s.items.map(\.title) == ["Sample route", "Free pilot", "Endless spiral", "Point-and-loop"])
        #expect(s.items.allSatisfy { $0.enabled })
    }

    @Test("countryEnabled defaults to on: T still switches, and an init for Country keeps Country")
    func countryDefaultsOn() {
        var s = StartScreen(maps: ["Chicago"], mode: .simple)
        #expect(s.countryEnabled)
        #expect(s.handle(.character("t")) == .familyChanged(.country))
        #expect(s.family == .country)
        #expect(StartScreen(maps: ["Chicago"], mode: .simple, family: .country).family == .country)
    }
}
