import Foundation
import Testing
import simd
@testable import GullfireKit

/// Saved flight plans (C4b). Every test writes to a temporary folder it makes and removes; none touches the real Plans folder or
/// the Trash (the Trash is a fake closure).
@Suite("Saved plans")
struct PlanStoreTests {
    /// A fresh temporary root, removed when the test ends.
    private final class Scratch {
        let root: URL
        init() {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("gullfire-plan-tests-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: root) }
    }

    private let points: [SIMD2<Double>] = [SIMD2(1200.5, -300), SIMD2(2600, 450.25), SIMD2(2300, 2100), SIMD2(600, 1900), SIMD2(-400, 800)]
    private let altitudes: [Double] = [112.34, 150, 98.76, 101.04, 140]

    private func bytes(_ url: URL) throws -> Data { try Data(contentsOf: url) }

    // MARK: Round trip

    @Test func savedPlanLoadsAndSavesAgainToIdenticalBytes() throws {
        let a = Scratch(), b = Scratch()
        let store = PlanStore(root: a.root, mapID: "Chicago")
        let plan = FlightPlan(points: points, loop: true)
        try store.save(name: "Lake loop", plan: plan, altitudes: altitudes)
        let url = store.folder.appendingPathComponent("Lake loop.json")
        let first = try bytes(url)

        let loaded = try store.load(url)
        #expect(loaded.name == "Lake loop")
        #expect(loaded.points == points)
        #expect(loaded.loop)
        #expect(loaded.altitudes == [112.3, 150, 98.8, 101, 140])
        #expect(loaded.flightPlan == plan)

        let other = PlanStore(root: b.root, mapID: "Chicago")
        try other.save(name: loaded.name, plan: loaded.flightPlan, altitudes: loaded.altitudes)
        let second = try bytes(other.folder.appendingPathComponent("Lake loop.json"))
        if second != first { print("BYTES1:\n" + String(decoding: first, as: UTF8.self) + "\nBYTES2:\n" + String(decoding: second, as: UTF8.self)) }
        #expect(second == first)

        // The file is the ordinary route format: it decodes as a RouteFile of the points, 80 kt each.
        let file = try JSONDecoder().decode(RouteFile.self, from: first)
        #expect(file.closed && file.name == "Lake loop" && file.waypoints.count == 5)
        #expect(file.waypoints.allSatisfy { $0.speedKt == PlannedFlight.cruiseKnots })
        #expect(!String(decoding: first, as: UTF8.self).contains("\\/"))
    }

    @Test func aFreshStoreOnTheSameFolderListsAndLoadsIt() throws {
        let scratch = Scratch()
        try PlanStore(root: scratch.root, mapID: "Chicago").save(name: "Open run", plan: FlightPlan(points: Array(points.prefix(3)), loop: false), altitudes: [])
        let relaunched = PlanStore(root: scratch.root, mapID: "Chicago")
        let listed = relaunched.list()
        #expect(listed.map(\.name) == ["Open run"])
        #expect(listed[0].points == Array(points.prefix(3)))
        #expect(!listed[0].loop)
        #expect(listed[0].altitudes == [0, 0, 0])
        #expect(listed[0].pathLengthKm > 0)
    }

    @Test func aPlanSavedForOneMapIsNotListedForAnother() throws {
        let scratch = Scratch()
        let a = PlanStore(root: scratch.root, mapID: "Chicago")
        let b = PlanStore(root: scratch.root, mapID: "Cook County")
        try a.save(name: "Mine", plan: FlightPlan(points: points), altitudes: altitudes)
        #expect(a.list().map(\.name) == ["Mine"])
        #expect(b.list().isEmpty)
        #expect(!b.exists(name: "Mine"))
        #expect(b.defaultName() == "Plan 1")
    }

    @Test func theMapIDIsMadeSafeForAFolderName() {
        #expect(PlanStore.safeMapID("  Cook/County: IL ") == "Cook-County- IL")
        #expect(PlanStore.safeMapID("..") == "Map")
        #expect(PlanStore.safeMapID("  ") == "Map")
        let store = PlanStore(root: URL(fileURLWithPath: "/tmp/x"), mapID: "A/B")
        #expect(store.folder.lastPathComponent == "A-B")
    }

    // MARK: Hand-written and bad files

    private func write(_ text: String, _ name: String, in store: PlanStore) throws {
        try FileManager.default.createDirectory(at: store.folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: store.folder.appendingPathComponent(name))
    }

    @Test func aHandWrittenFileInTheDocumentedFormatLoads() throws {
        let scratch = Scratch()
        let store = PlanStore(root: scratch.root, mapID: "Chicago")
        try write("""
        {
          "name" : "By hand",
          "closed" : true,
          "waypoints" : [
            { "east": 1000, "north": 0, "alt": 120, "speedKt": 80 },
            { "east": 2000, "north": 1000, "alt": 150, "speedKt": 80 },
            { "east": 500, "north": 1500, "alt": 120, "speedKt": 80 }
          ]
        }
        """, "By hand.json", in: store)
        let plans = store.list()
        #expect(plans.count == 1)
        #expect(plans[0].name == "By hand")
        #expect(plans[0].points == [SIMD2(1000, 0), SIMD2(2000, 1000), SIMD2(500, 1500)])
        #expect(plans[0].loop)
        #expect(plans[0].flightPlan.loops)
        #expect(plans[0].pathLengthKm > 3)
    }

    @Test func badFilesAreLeftOutOfTheList() throws {
        let scratch = Scratch()
        let store = PlanStore(root: scratch.root, mapID: "Chicago")
        func wp(_ n: Int) -> String {
            (0..<n).map { "{\"east\": \($0 * 300), \"north\": 0, \"alt\": 100, \"speedKt\": 80}" }.joined(separator: ",")
        }
        try write("{ not json", "malformed.json", in: store)
        try write("{\"name\": \"None\", \"closed\": false, \"waypoints\": []}", "none.json", in: store)
        try write("{\"name\": \"Eleven\", \"closed\": false, \"waypoints\": [\(wp(11))]}", "eleven.json", in: store)
        try write("{\"name\": \"Nan\", \"closed\": false, \"waypoints\": [{\"east\": NaN, \"north\": 0, \"alt\": 1, \"speedKt\": 80}]}", "nan.json", in: store)
        try write("{\"name\": \"Big\", \"closed\": false, \"waypoints\": [{\"east\": 1e999, \"north\": 0, \"alt\": 1, \"speedKt\": 80}]}", "big.json", in: store)
        try write("{\"name\": \"Ten\", \"closed\": false, \"waypoints\": [\(wp(10))]}", "ten.json", in: store)
        try write("notes", "readme.txt", in: store)
        #expect(store.list().map(\.name) == ["Ten"])
    }

    @Test func validityNeedsOneToTenFiniteWaypoints() {
        func file(_ n: Int, east: Double = 0) -> RouteFile {
            RouteFile(name: "x", closed: false, waypoints: (0..<n).map { Waypoint(east: east, north: Double($0), alt: 1, speedKt: 80) })
        }
        #expect(PlanStore.isValid(file(1)))
        #expect(PlanStore.isValid(file(10)))
        #expect(!PlanStore.isValid(file(0)))
        #expect(!PlanStore.isValid(file(11)))
        #expect(!PlanStore.isValid(file(3, east: .nan)))
        #expect(!PlanStore.isValid(file(3, east: .infinity)))
        var badAlt = file(2)
        badAlt.waypoints[1].alt = .nan
        #expect(!PlanStore.isValid(badAlt))
    }

    @Test func aPointOutsideAnyMapStillLoads() throws {
        let scratch = Scratch()
        let store = PlanStore(root: scratch.root, mapID: "Chicago")
        try store.save(name: "Far", plan: FlightPlan(points: [SIMD2(9e6, 9e6), SIMD2(9e6 + 1000, 9e6)]), altitudes: [])
        #expect(store.list().count == 1)
    }

    // MARK: Names

    @Test func theDefaultNameIsTheLowestUnusedNumber() throws {
        let scratch = Scratch()
        let store = PlanStore(root: scratch.root, mapID: "M")
        #expect(store.defaultName() == "Plan 1")
        let plan = FlightPlan(points: points)
        try store.save(name: "Plan 1", plan: plan, altitudes: [])
        try store.save(name: "Plan 3", plan: plan, altitudes: [])
        #expect(store.defaultName() == "Plan 2")
        try store.save(name: "Plan 2", plan: plan, altitudes: [])
        #expect(store.defaultName() == "Plan 4")
    }

    @Test func fileNamesAreMadeSafe() {
        #expect(PlanStore.safeFileName("  North / South: run\\x ") == "North - South- run-x")
        #expect(PlanStore.safeFileName("a\u{7}b\nc") == "a-b-c")
        #expect(PlanStore.safeFileName(String(repeating: "x", count: 100))?.count == 60)
        #expect(PlanStore.safeFileName("   ") == nil)
        #expect(PlanStore.safeFileName("") == nil)
        #expect(PlanStore.safeFileName("..") == nil)
        #expect(PlanStore.safeFileName("Plan 1") == "Plan 1")
    }

    @Test func existsFindsAClashAndSaveRefusesItUnlessReplacing() throws {
        let scratch = Scratch()
        let store = PlanStore(root: scratch.root, mapID: "M")
        let plan = FlightPlan(points: points)
        try store.save(name: "Plan 1", plan: plan, altitudes: [])
        #expect(store.exists(name: "Plan 1"))
        #expect(store.exists(name: " Plan 1 "))
        #expect(!store.exists(name: "Plan 2"))
        #expect(!store.exists(name: ""))
        #expect(throws: PlanStore.StoreError.exists) { try store.save(name: "Plan 1", plan: plan, altitudes: []) }
        try store.save(name: "Plan 1", plan: FlightPlan(points: Array(points.prefix(2)), loop: true), altitudes: [], replacing: true)
        let listed = store.list()
        #expect(listed.count == 1 && listed[0].points.count == 2 && listed[0].loop)
        #expect(throws: PlanStore.StoreError.emptyName) { try store.save(name: "  ", plan: plan, altitudes: []) }
    }

    @Test func twoNamesOnOneFileAskAboutThePlanThatIsReallyThere() throws {
        let a = Scratch()
        let store = PlanStore(root: a.root, mapID: "Chicago")
        try store.save(name: "a-b", plan: FlightPlan(points: points, loop: false), altitudes: altitudes)
        // "a/b" is the file a-b.json too: the clash names the plan stored there, and a replace writes that same file.
        let clash = try #require(store.clash(name: "a/b"))
        #expect(clash.name == "a-b")
        #expect(clash.url.lastPathComponent == "a-b.json")
        #expect(throws: PlanStore.StoreError.self) { try store.save(name: "a/b", plan: FlightPlan(points: points, loop: true), altitudes: altitudes) }
        try store.save(name: "a/b", plan: FlightPlan(points: points, loop: true), altitudes: altitudes, replacing: true)
        let listed = store.list()
        #expect(listed.count == 1)
        #expect(listed.first?.name == "a/b")
        #expect(listed.first?.loop == true)
    }

    @Test func aReplaceOverwritesThePlanOfThatNameWhateverItsFileIsCalled() throws {
        let a = Scratch()
        let store = PlanStore(root: a.root, mapID: "Chicago")
        try FileManager.default.createDirectory(at: store.folder, withIntermediateDirectories: true)
        // Written by hand: the file Foo.json holds the plan named "Bar".
        let hand = """
        {"name": "Bar", "closed": false, "waypoints": [{"east": 100, "north": 200, "alt": 50, "speedKt": 80}, {"east": 900, "north": 200, "alt": 50, "speedKt": 80}]}
        """
        try Data(hand.utf8).write(to: store.folder.appendingPathComponent("Foo.json"))
        // Saving "bar" (any case) asks about "Bar", and replacing writes Foo.json: no second "Bar" is left behind.
        let byName = try #require(store.clash(name: "bar"))
        #expect(byName.name == "Bar")
        #expect(byName.url.lastPathComponent == "Foo.json")
        try store.save(name: "bar", plan: FlightPlan(points: points, loop: true), altitudes: altitudes, replacing: true)
        #expect(store.list().map(\.name) == ["bar"])
        #expect(!FileManager.default.fileExists(atPath: store.folder.appendingPathComponent("bar.json").path))
        // Saving "Foo" meets the file Foo.json, and the question names the plan in it.
        #expect(store.clash(name: "Foo")?.name == "bar")
    }

    @Test func aLongNameFitsAFileNameInBytes() {
        let name = String(repeating: "🛩️", count: 60)
        let safe = try? #require(PlanStore.safeFileName(name))
        #expect((safe?.utf8.count ?? 999) <= PlanStore.maxFileNameBytes)
    }

    @Test func theReplaceQuestionNamesThePlanThatWouldBeReplaced() {
        var prompt = SavePlanPrompt(defaultName: "a/b")
        let out = prompt.returnKey(clash: { _ in "a-b" })
        #expect(out == .none)
        #expect(prompt.replaceLine == "REPLACE \"A-B\"?")
        _ = prompt.escape()
        #expect(prompt.replacingName == nil)
        #expect(prompt.name == "a/b")
    }

    @Test func theListIsSortedByNameIgnoringCase() throws {
        let scratch = Scratch()
        let store = PlanStore(root: scratch.root, mapID: "M")
        let plan = FlightPlan(points: points)
        for name in ["delta", "Alpha", "charlie", "Bravo"] { try store.save(name: name, plan: plan, altitudes: []) }
        #expect(store.list().map(\.name) == ["Alpha", "Bravo", "charlie", "delta"])
    }

    // MARK: Refusals

    @Test func aFailedLegIsNamedByItsOwnNumbers() {
        typealias S = PlannedFlight.LegStatus
        #expect(PlanStore.saveRefusal(stop: nil, statuses: [S(from: -1, to: 0, failure: nil), S(from: 0, to: 1, failure: nil)]) == nil)
        #expect(PlanStore.saveRefusal(stop: .init(leg: 1, failure: .tooTall), statuses: [S(from: 0, to: 1, failure: nil), S(from: 1, to: 2, failure: .tooTall)])
                == "CAN'T SAVE: LEG 2–3 TOO TALL")
        #expect(PlanStore.saveRefusal(stop: .init(leg: 3, failure: .offMap), statuses: [S(from: 3, to: 0, failure: .offMap)])
                == "CAN'T SAVE: LEG 4–1 OFF THE MAP")
        #expect(PlanStore.saveRefusal(stop: .init(leg: -1, failure: .tooTall), statuses: [S(from: -1, to: 0, failure: .tooTall)])
                == "CAN'T SAVE: LEG TO 1 TOO TALL")
        #expect(PlanStore.saveRefusal(stop: .init(leg: -2, failure: .noLeg), statuses: []) == "CAN'T SAVE: LOOP CAN'T BE BUILT")
        // A stop with no failed status of its own still refuses.
        #expect(PlanStore.saveRefusal(stop: .init(leg: 0, failure: .tooTall), statuses: []) == "CAN'T SAVE: LEG 1–2 TOO TALL")
    }

    // MARK: The save panel

    @Test func theNameStartsAsTheDefaultAndIsEditable() {
        var prompt = SavePlanPrompt(defaultName: "Plan 1")
        #expect(prompt.name == "Plan 1")
        #expect(prompt.nameLine == "NAME  Plan 1_")
        prompt.deleteBackward()
        prompt.type("7")
        prompt.type("b")
        #expect(prompt.name == "Plan 7b")
        for _ in 0..<20 { prompt.deleteBackward() }
        #expect(prompt.name == "")
        prompt.deleteBackward()
        #expect(prompt.name == "")
        prompt.type(String(repeating: "x", count: 80))
        #expect(prompt.name.count == 60)
    }

    @Test func returnOnAnEmptyNameDoesNothing() {
        var prompt = SavePlanPrompt(defaultName: "")
        let out1 = prompt.returnKey(exists: { _ in false }); #expect(out1 == .none)
        prompt.type("   ")
        let out2 = prompt.returnKey(exists: { _ in false }); #expect(out2 == .none)
        #expect(prompt.stage == .naming)
    }

    @Test func returnSavesAFreeNameAndEscClosesTheNamePanel() {
        var prompt = SavePlanPrompt(defaultName: "Plan 1")
        prompt.type(" ")
        let out3 = prompt.returnKey(exists: { _ in false }); #expect(out3 == .save(name: "Plan 1", replacing: false))
        let out4 = prompt.escape(); #expect(out4 == .close)
    }

    @Test func aTakenNameAsksBeforeReplacing() {
        var prompt = SavePlanPrompt(defaultName: "Lake")
        let out5 = prompt.returnKey(exists: { $0 == "Lake" }); #expect(out5 == .none)
        #expect(prompt.stage == .replacing)
        #expect(prompt.lines == ["REPLACE \"LAKE\"?", "RETURN REPLACES · ESC GOES BACK"])
        // Typing does nothing while the question is up.
        prompt.type("x")
        prompt.deleteBackward()
        #expect(prompt.name == "Lake")
        // Esc goes back to the name, kept.
        let out6 = prompt.escape(); #expect(out6 == .none)
        #expect(prompt.stage == .naming && prompt.name == "Lake")
        // Again, then Return replaces.
        let out7 = prompt.returnKey(exists: { _ in true }); #expect(out7 == .none)
        let out8 = prompt.returnKey(exists: { _ in true }); #expect(out8 == .save(name: "Lake", replacing: true))
    }

    @Test func theMenuItemIsAvailableInFlightWithNoPanelOpen() {
        #expect(SavePlanAvailability.isAvailable(inFlight: true, planOnMap: true, panelOpen: false))
        #expect(!SavePlanAvailability.isAvailable(inFlight: false, planOnMap: true, panelOpen: false))
        // With no plan the command stays on, so it can say NO PLAN TO SAVE.
        #expect(SavePlanAvailability.isAvailable(inFlight: true, planOnMap: false, panelOpen: false))
        #expect(!SavePlanAvailability.isAvailable(inFlight: true, planOnMap: true, panelOpen: true))
        #expect(SavePlan.menuTitle == "Save Plan…" && SavePlan.shortcutKey == "s")
    }

    // MARK: Delete

    /// The picker over `store`'s plans after three routes, as the app builds it (plan items count on from the routes).
    private func picker(_ store: PlanStore) -> (RoutePicker, [SavedPlan]) {
        let saved = store.list()
        let routes = (0..<3).map { RoutePicker.Item(name: "Route \($0)", lengthKm: 5, section: RoutePicker.header, index: $0) }
        let plans = saved.enumerated().map { RoutePicker.Item(name: $1.name, lengthKm: $1.pathLengthKm, section: RoutePicker.plansSection, index: 3 + $0) }
        return (RoutePicker(items: routes + plans, current: 0), saved)
    }

    @Test func plansAreListedUnderMyPlansWithTheirLengths() throws {
        let scratch = Scratch()
        let store = PlanStore(root: scratch.root, mapID: "M")
        try store.save(name: "Straight", plan: FlightPlan(points: [SIMD2(0, 0), SIMD2(3000, 0)]), altitudes: [])
        let (p, saved) = picker(store)
        #expect(p.sections.map(\.title) == ["ROUTES", "MY PLANS"])
        #expect(p.row(for: p.sections[1].rows[0].item) == "  STRAIGHT  3.0 KM")
        #expect(saved[0].pathLengthKm == 3)
        var filtered = p
        filtered.type("straight")
        #expect(filtered.sections.map(\.title) == ["MY PLANS"])
    }

    @Test func commandBackspaceAsksAndNothingIsTrashedWithoutReturn() throws {
        let scratch = Scratch()
        let store = PlanStore(root: scratch.root, mapID: "M")
        try store.save(name: "One", plan: FlightPlan(points: points), altitudes: [])
        try store.save(name: "Two", plan: FlightPlan(points: points), altitudes: [])
        var (p, saved) = picker(store)
        var trashed: [URL] = []
        let trash: (URL) throws -> Void = { trashed.append($0) }

        // On a route row, ⌘⌫ does nothing.
        #expect(p.selected?.section == RoutePicker.header)
        let notAsked = p.askDelete(); #expect(!notAsked)
        #expect(p.deleteAsking == nil)

        // On a plan row it asks, and still nothing is trashed.
        p.moveSelection(by: 4)   // Route 0 -> ... Two
        #expect(p.selected?.name == "Two")
        let asked = p.askDelete(); #expect(asked)
        #expect(p.deleteAskLines == ["MOVE \"TWO\" TO THE TRASH?", "RETURN MOVES IT · ESC KEEPS IT"])
        #expect(trashed.isEmpty)

        // While the question is up, typing and the arrows do nothing.
        p.type("zz"); p.deleteBackward(); p.moveSelection(by: 1)
        #expect(p.filter == "" && p.selected?.name == "Two")

        // Esc keeps it.
        p.cancelDelete()
        #expect(p.deleteAsking == nil && trashed.isEmpty)

        // Ask again; Return moves exactly that file, once.
        let askedAgain = p.askDelete(); #expect(askedAgain)
        let confirmedItem = p.confirmDelete(); let item = try #require(confirmedItem)
        try store.delete(saved[item.index - 3], trash: trash)
        #expect(trashed == [saved[1].url])
        #expect(trashed[0].lastPathComponent == "Two.json")
        let again = p.confirmDelete(); #expect(again == nil)
        #expect(p.deleteAsking == nil)

        // The list is made again (with the fake, the file is still there; with the real Trash it would be gone).
        saved = store.list()
        p = p.replacingItems(p.items)
        #expect(p.selected != nil)
    }

    @Test func replacingItemsKeepsTheFilter() throws {
        let scratch = Scratch()
        let store = PlanStore(root: scratch.root, mapID: "M")
        try store.save(name: "Keep", plan: FlightPlan(points: points), altitudes: [])
        var (p, _) = picker(store)
        p.type("kee")
        let again = p.replacingItems(p.items)
        #expect(again.filter == "kee" && again.selected?.name == "Keep")
    }

    // MARK: Path length

    @Test func aStraightTwoPointPlanIsTheDistance() {
        let km = PlannedFlight.pathLength(points: [SIMD2(0, 0), SIMD2(3000, 4000)], loop: false)
        #expect(abs(km - 5) < 1e-9)
        #expect(PlannedFlight.pathLength(points: [SIMD2(0, 0)], loop: true) == 0)
        #expect(PlannedFlight.pathLength(points: [], loop: false) == 0)
    }

    @Test func aLoopAddsTheClosingLeg() {
        let pts = [SIMD2(0.0, 0.0), SIMD2(4000, 0), SIMD2(4000, 4000)]
        let open = PlannedFlight.pathLength(points: pts, loop: false)
        let closed = PlannedFlight.pathLength(points: pts, loop: true)
        #expect(closed > open + 4.0)   // the closing leg is 5.66 km straight
        #expect(closed > open)
        // A two-point loop is there and back.
        let there = PlannedFlight.pathLength(points: [SIMD2(0, 0), SIMD2(3000, 0)], loop: true)
        #expect(there > 6.0)
    }

    @Test func aNinetyDegreeCornerIsLongerThanTheStraightLines() {
        let pts = [SIMD2(0.0, 0.0), SIMD2(3000, 0), SIMD2(3000, 3000)]
        let km = PlannedFlight.pathLength(points: pts, loop: false)
        #expect(km > 6.0)
        // The arc at the corner (radius 250 m, a quarter turn) adds a little over the straight sum; it stays close.
        #expect(km < 6.3)
    }
}

/// C4b headless check on Cook County, gated like `PlannerFlightTests`: a 5-point looping plan is saved to a temporary store, loaded
/// back, built exactly as the app builds it, and flown for 3 laps.
///     GULLFIRE_PLANNER=1 GULLFIRE_PLANNER_DIRS=$PWD/Cities/CookCounty swift test -c release -Xswiftc -enable-testing --filter PlanStoreTests
extension PlanStoreTests {
    // (gated per test)
    private struct Mix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GULLFIRE_PLANNER"] == "1")) func aSavedLoopFliesAsItWasPlanned() throws {
        let dirs = (ProcessInfo.processInfo.environment["GULLFIRE_PLANNER_DIRS"]
                    ?? PackageTests.chicago.path).split(separator: ":").map { URL(fileURLWithPath: String($0), isDirectory: true) }
        for dir in dirs {
            let city = try CityPackage.open(directory: dir)
            let e = city.manifest.extentM
            let map = dir.lastPathComponent
            let inset = 500.0
            var rng = Mix(state: 41)
            func inside(_ p: SIMD2<Double>) -> Bool {
                p.x >= e.minEast + inset && p.x <= e.maxEast - inset && p.y >= e.minNorth + inset && p.y <= e.maxNorth - inset
            }
            func hop(from p: SIMD2<Double>, _ range: ClosedRange<Double>) -> SIMD2<Double> {
                for _ in 0..<1000 {
                    let a = Double.random(in: 0..<(2 * .pi), using: &rng), d = Double.random(in: range, using: &rng)
                    let q = p + SIMD2(sin(a), cos(a)) * d
                    if inside(q) { return q }
                }
                return SIMD2((e.minEast + e.maxEast) / 2, (e.minNorth + e.maxNorth) / 2)
            }
            let small = map == "Chicago"
            let start = SIMD2(Double.random(in: (e.minEast + inset)...(e.maxEast - inset), using: &rng),
                              Double.random(in: (e.minNorth + inset)...(e.maxNorth - inset), using: &rng))
            var pts: [SIMD2<Double>] = []
            var from = start
            for k in 0..<5 { let q = hop(from: from, k == 0 ? (small ? 500...2000 : 1000...3000) : (small ? 500...2000 : 1000...4000)); pts.append(q); from = q }

            // Saved to a temporary store, then loaded back: the points are bit-identical, and so is the plan.
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("gullfire-plan-flight-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let store = PlanStore(root: root, mapID: city.manifest.name)
            try store.save(name: "Five", plan: FlightPlan(points: pts, loop: true), altitudes: [100, 110, 120, 130, 140])
            let saved = try #require(store.list().first)
            #expect(saved.points == pts && saved.loop)
            let plan = saved.flightPlan

            let begin = FlightState(east: start.x, north: start.y, altitude: 300, heading: atan2(plan.points[0].x - start.x, plan.points[0].y - start.y), speed: 41)
            let f = PlannerFlightTests.fly(dir: dir, city: city, begin: begin, points: plan.points, loop: plan.loops, laps: 3)
            print(String(format: "SAVEDPLAN map=%@ points=%d loop=%@ lengthKm=%.1f reached=%d/%d failedLegs=%d stopped=%@ nudges=%d minClearanceM=%.1f outsideS=%.1f laps=%d seconds=%.0f",
                         map, f.points, plan.loops ? "on" : "off", saved.pathLengthKm, f.reached, f.points, f.failedLegs, f.stopped ? "yes" : "no",
                         f.nudges, f.clearance, f.outsideSeconds, f.laps, f.seconds))
            #expect(!f.stopped, "\(map): the saved loop stopped")
            #expect(f.nudges == 0, "\(map): \(f.nudges) nudges")
            #expect(f.laps >= 3, "\(map): \(f.laps) laps")
            #expect(f.clearance >= 15, "\(map): clearance \(f.clearance) m")
            #expect(f.outsideSeconds == 0, "\(map): \(f.outsideSeconds) s outside")
        }
    }
}
