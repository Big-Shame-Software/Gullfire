import Foundation
import Testing
@testable import GullfireKit

/// F1b (D-0090): the kept start spot, the heading step on the start screen, and saving per map. Synthetic maps only.
@Suite("Start spot (F1b)")
struct StartSpotTests {
    static let extent = Manifest.Extent(minEast: -5000, maxEast: 5000, minNorth: -5000, maxNorth: 5000)

    static func screen() -> StartScreen {
        var s = StartScreen(maps: ["A"], mode: .advanced)
        s.load(routeKeys: ["scenic", "river"], plans: [])
        return s
    }

    /// A screen with a heading step on, at a spot 1 km west of the centre (accepted on the open map).
    static func stepping(keeping spot: StartSpot? = nil) -> StartScreen {
        var s = screen()
        s.setSpot(spot, altitude: spot == nil ? nil : 15)
        #expect(s.pick(east: -1000, north: 0, obstacles: NoObstacles(), extent: extent) == nil)
        return s
    }

    // MARK: 1. Heading arithmetic

    @Test("the heading is normalised into 0 ..< 360 on creation")
    func initNormalises() {
        #expect(StartSpot(east: 0, north: 0, headingDeg: -15).headingDeg == 345)
        #expect(StartSpot(east: 0, north: 0, headingDeg: 360).headingDeg == 0)
        #expect(StartSpot(east: 0, north: 0, headingDeg: 735).headingDeg == 15)
    }

    @Test("← and → turn the spot by 15° and wrap round both ways")
    func turnedWraps() {
        let north = StartSpot(east: 1, north: 2, headingDeg: 0)
        #expect(north.turned(by: -1).headingDeg == 345)
        #expect(north.turned(by: 1).headingDeg == 15)
        #expect(north.turned(by: -24).headingDeg == 0)
        #expect(StartSpot(east: 1, north: 2, headingDeg: 345).turned(by: 1).headingDeg == 0)
        #expect(north.turned(by: -1).east == 1 && north.turned(by: -1).north == 2)
    }

    @Test("the heading in radians, for the check")
    func headingRadians() {
        #expect(StartSpot(east: 0, north: 0, headingDeg: 90).heading == Double(90) * .pi / 180)
        #expect(StartSpot(east: 0, north: 0, headingDeg: 0).heading == 0)
    }

    // MARK: 2. Facing the centre

    @Test("a new spot faces the middle of the map, rounded to 15°")
    func facingCentre() {
        // The spot west of the centre faces east; south faces north; north-east faces south-west.
        #expect(StartSpot.facingCentre(east: -1000, north: 0, extent: Self.extent).headingDeg == 90)
        #expect(StartSpot.facingCentre(east: 0, north: -1000, extent: Self.extent).headingDeg == 0)
        #expect(StartSpot.facingCentre(east: 1000, north: 1000, extent: Self.extent).headingDeg == 225)
    }

    @Test("at the centre the heading is north")
    func facingCentreAtCentre() {
        #expect(StartSpot.facingCentre(east: 0, north: 0, extent: Self.extent).headingDeg == 0)
        #expect(StartSpot.facingCentre(east: 0.5, north: -0.5, extent: Self.extent).headingDeg == 0)
    }

    @Test("bearings round to the nearest 15°, a tie going up")
    func facingCentreRounds() {
        // Spots south-west of the centre at these bearings from the spot to the centre.
        let r = 1000.0
        func spot(bearing: Double) -> (Double, Double) {
            let b = bearing * .pi / 180
            return (-r * sin(b), -r * cos(b))
        }
        let at52 = spot(bearing: 52)
        #expect(StartSpot.facingCentre(east: at52.0, north: at52.1, extent: Self.extent).headingDeg == 45)
        let at53 = spot(bearing: 53)
        #expect(StartSpot.facingCentre(east: at53.0, north: at53.1, extent: Self.extent).headingDeg == 60)
    }

    // MARK: 3. Saving per map

    @Test("a spot is saved under its map, not another, and clear removes only that map's")
    func savePerMap() {
        let suite = "gullfire-test-startspot-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let spot = StartSpot(east: 12.5, north: -40, headingDeg: 270)
        spot.save(mapName: "A", to: defaults)
        spot.save(mapName: "B", to: defaults)
        #expect(StartSpot.load(mapName: "A", from: defaults) == spot)
        StartSpot.clear(mapName: "A", from: defaults)
        #expect(StartSpot.load(mapName: "A", from: defaults) == nil)
        #expect(StartSpot.load(mapName: "B", from: defaults) == spot)
    }

    @Test("no spot kept under a map, and unreadable data, both load as nil")
    func loadNil() {
        let suite = "gullfire-test-startspot-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(StartSpot.load(mapName: "A", from: defaults) == nil)
        defaults.set(Data("not a spot".utf8), forKey: StartSpot.defaultsKey(mapName: "A"))
        #expect(StartSpot.load(mapName: "A", from: defaults) == nil)
    }

    // MARK: 4. The console line

    @Test("the console line: heading in three digits, altitude in whole metres")
    func consoleLine() {
        #expect(StartSpot.line(heading: 90, altitudeM: 74.6) == "START: HEADING 090° · 75 M UP")
        #expect(StartSpot.line(heading: 0, altitudeM: 15) == "START: HEADING 000° · 15 M UP")
    }

    // MARK: 5. The heading step's keys

    @Test("a pick at an accepted spot begins the heading step; → → and ← turn it; Return keeps it")
    func headingStepKeeps() {
        var s = Self.screen()
        let pick = StartSpot.facingCentre(east: -1000, north: 0, extent: Self.extent)
        #expect(s.pick(east: -1000, north: 0, obstacles: NoObstacles(), extent: Self.extent) == nil)
        #expect(s.inHeadingStep)
        #expect(s.headingStep == pick)
        #expect(s.headingStepAltitude == 15)
        #expect(s.spotNote == nil)

        #expect(s.handle(.right) == .none)
        #expect(s.handle(.right) == .none)
        #expect(s.handle(.left) == .none)
        let turned = StartSpot(east: -1000, north: 0, headingDeg: 90 + 15)
        #expect(s.headingStep == turned)

        #expect(s.handle(.returnKey) == .spotKept(turned))
        #expect(!s.inHeadingStep)
        #expect(s.spot == turned)
        #expect(s.spotAltitude == 15)
    }

    @Test("a second pick and then Esc cancels it; the spot kept before stays")
    func headingStepCancelled() {
        var s = Self.stepping(keeping: StartSpot(east: 300, north: 300, headingDeg: 10))
        let kept = s.spot
        #expect(s.pick(east: 1000, north: -1000, obstacles: NoObstacles(), extent: Self.extent) == nil)
        #expect(s.inHeadingStep)
        #expect(s.handle(.escape) == .none)
        #expect(!s.inHeadingStep)
        #expect(s.headingStepAltitude == nil)
        #expect(s.spot == kept)
        #expect(s.spotAltitude == 15)
    }

    @Test("while the heading step is on, every other key does nothing at all")
    func headingStepSwallowsKeys() {
        var s = Self.stepping(keeping: StartSpot(east: 300, north: 300, headingDeg: 10))
        let before = s
        let keys: [StartScreen.Key] = [.up, .down, .tab, .backTab, .character("S"), .character("A"), .character("K"),
                                       .character("X"), .commandO]
        for key in keys {
            #expect(s.handle(key) == .none, "\(key)")
            #expect(s == before, "\(key) changed the screen")
        }
    }

    // MARK: 6. Refused clicks

    @Test("a click off the map is refused with its words, and nothing else changes")
    func refusedOffMap() {
        var s = Self.screen()
        let before = s
        #expect(s.pick(east: 6000, north: 0, obstacles: NoObstacles(), extent: Self.extent) == .offMap)
        #expect(s.spotNote == "OFF THE MAP")
        #expect(!s.inHeadingStep)
        #expect(s.spot == nil)
        var expected = before
        expected.spotNote = "OFF THE MAP"
        #expect(s == expected)
    }

    @Test("a click within 400 m of the edge is refused as too near the edge")
    func refusedNearEdge() {
        var s = Self.screen()
        #expect(s.pick(east: 4800, north: 0, obstacles: NoObstacles(), extent: Self.extent) == .nearEdge)
        #expect(s.spotNote == "TOO NEAR THE EDGE")
        #expect(!s.inHeadingStep)
    }

    @Test("a roof above a lowered ceiling refuses the click as too tall")
    func refusedTooTall() {
        var s = Self.screen()
        var tuning = FlightTuning()
        tuning.ceiling = 300
        let field = PlanBoxField(boxes: [(-100, 100, -100, 100, 290)])
        #expect(s.pick(east: 0, north: 0, obstacles: field, extent: Self.extent, tuning: tuning) == .tooTall)
        #expect(s.spotNote == "ROOFS ABOVE THE CEILING")
        #expect(!s.inHeadingStep)
    }

    // MARK: 7. X clears

    @Test("X with a kept spot clears it and says so")
    func xClears() {
        var s = Self.screen()
        s.setSpot(StartSpot(east: 1, north: 2, headingDeg: 3), altitude: 40)
        #expect(s.handle(.character("x")) == .spotCleared)
        #expect(s.spot == nil)
        #expect(s.spotAltitude == nil)
        #expect(s.spotNote == nil)
    }

    @Test("X with no kept spot does nothing")
    func xWithoutSpot() {
        var s = Self.screen()
        let before = s
        #expect(s.handle(.character("X")) == .none)
        #expect(s == before)
    }

    // MARK: 8. Other keys outside the step

    @Test("with a kept spot, the keys still do what they did: → switches mode, ↓ moves, Return flies")
    func keysOutsideStep() {
        var s = StartScreen(maps: ["A"], mode: .simple)
        s.load(routeKeys: ["scenic", "river"], plans: [])
        s.setSpot(StartSpot(east: 1, north: 2, headingDeg: 3), altitude: 40)
        #expect(s.handle(.right) == .none)
        #expect(s.mode == .advanced)
        #expect(s.handle(.down) == .none)
        #expect(s.selection == 1)
        s.select(0)
        if case .fly = s.handle(.returnKey) {} else { Issue.record("Return should fly") }
    }

    // MARK: 9. The request carries the spot

    @Test("Return after a kept spot flies with it; with no spot the request has none")
    func requestCarriesSpot() {
        var s = Self.stepping()
        _ = s.handle(.returnKey)
        let spot = s.spot
        #expect(s.request?.spot == spot)
        #expect(s.handle(.returnKey) == .fly(StartRequest(mapIndex: 0, mode: .advanced, activity: .route(key: "scenic"),
                                                           settings: s.settings, spot: spot)))

        let plain = Self.screen()
        #expect(plain.request?.spot == nil)
    }

    @Test("the heading step never goes into the request: the kept spot does")
    func requestIgnoresStep() {
        let kept = StartSpot(east: 1, north: 2, headingDeg: 3)
        var s = Self.screen()
        s.setSpot(kept, altitude: 40)
        #expect(s.pick(east: -1000, north: 0, obstacles: NoObstacles(), extent: Self.extent) == nil)
        #expect(s.inHeadingStep)
        #expect(s.request?.spot == kept)
    }

    // MARK: 10. Maps and setSpot

    @Test("choosing another map clears the spot, the step and the note")
    func chooseMapClears() {
        var s = StartScreen(maps: ["A", "B"], mode: .advanced)
        s.load(routeKeys: ["scenic"], plans: [])
        s.setSpot(StartSpot(east: 1, north: 2, headingDeg: 3), altitude: 40)
        _ = s.pick(east: 6000, north: 0, obstacles: NoObstacles(), extent: Self.extent)
        #expect(s.spotNote == "OFF THE MAP")
        _ = s.pick(east: -1000, north: 0, obstacles: NoObstacles(), extent: Self.extent)
        #expect(s.inHeadingStep)
        #expect(s.chooseMap(1) == .mapChanged(1))
        #expect(s.spot == nil)
        #expect(s.spotAltitude == nil)
        #expect(!s.inHeadingStep)
        #expect(s.headingStepAltitude == nil)
        #expect(s.spotNote == nil)
    }

    @Test("setSpot sets the spot and its altitude, and ends a heading step")
    func setSpotEndsStep() {
        var s = Self.stepping()
        #expect(s.inHeadingStep)
        let spot = StartSpot(east: 1, north: 2, headingDeg: 3)
        s.setSpot(spot, altitude: 40)
        #expect(s.spot == spot)
        #expect(s.spotAltitude == 40)
        #expect(!s.inHeadingStep)
        #expect(s.headingStepAltitude == nil)
    }
}

/// F1b review fixes: checking the kept spot against the map never ends a heading step, and a saved heading is normalised.
@Suite("Start spot, review fixes (F1b)")
struct StartSpotReviewTests {
    static let extent = Manifest.Extent(minEast: -5000, maxEast: 5000, minNorth: -5000, maxNorth: 5000)

    static func screenTurning() -> StartScreen {
        var screen = StartScreen(maps: ["A"], mode: .advanced)
        screen.load(routeKeys: ["scenic", "river"], plans: [])
        screen.setSpot(StartSpot(east: 100, north: 100, headingDeg: 90), altitude: nil)
        _ = screen.pick(east: -1000, north: -1000, obstacles: NoObstacles(), extent: extent)
        return screen
    }

    @Test func aKeptSpotFoundGoodKeepsTheHeadingStep() {
        var screen = Self.screenTurning()
        let step = screen.headingStep
        #expect(step != nil)
        screen.keptSpotChecked(altitude: 42)
        #expect(screen.headingStep == step)
        #expect(screen.spotAltitude == 42)
        #expect(screen.spot == StartSpot(east: 100, north: 100, headingDeg: 90))
    }

    @Test func aKeptSpotDroppedKeepsTheHeadingStepAndSaysSo() {
        var screen = Self.screenTurning()
        let step = screen.headingStep
        screen.dropKeptSpot(note: "START SPOT CLEARED: OFF THE MAP")
        #expect(screen.headingStep == step)
        #expect(screen.spot == nil && screen.spotAltitude == nil)
        #expect(screen.spotNote == "START SPOT CLEARED: OFF THE MAP")
    }

    @Test func aCheckWithNoKeptSpotSetsNoAltitude() {
        var screen = StartScreen(maps: ["A"], mode: .advanced)
        screen.keptSpotChecked(altitude: 42)
        #expect(screen.spotAltitude == nil)
    }

    @Test func aSavedHeadingOutsideTheCircleIsNormalisedWhenRead() throws {
        let data = Data(#"{"east":1,"north":2,"headingDeg":-15}"#.utf8)
        let spot = try JSONDecoder().decode(StartSpot.self, from: data)
        #expect(spot.headingDeg == 345)
        let round = try JSONDecoder().decode(StartSpot.self, from: JSONEncoder().encode(StartSpot(east: 1, north: 2, headingDeg: 735)))
        #expect(round.headingDeg == 15)
    }
}
