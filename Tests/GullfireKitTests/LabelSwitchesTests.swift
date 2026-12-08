import CoreGraphics
import Foundation
import Testing
import simd
@testable import GullfireKit

/// L1 (D-0079): the five label switches. Each of the 32 combinations draws exactly its layers, in the 3D view (through the real
/// placer) and on the corner map (in every view and size); they are kept per map; the L panel's keys and place.
@Suite("label switches")
struct LabelSwitchesTests {
    private static func camera(east: Double, north: Double, height: Double, lookNorth: Double) -> Camera {
        Camera(eye: SIMD3(Float(east), Float(height), Float(-north)), target: SIMD3(Float(east), Float(height), Float(-lookNorth)))
    }

    private static func metrics(_ size: Int) -> TextMetrics {
        TextMetrics(advance: Double(size) * 0.6, lineHeight: Double(size) * 1.2, ascent: Double(size) * 0.9)
    }

    /// One landmark, one area and one street, all in view and in range from the same camera, well apart on screen.
    private static let scene: LabelSet = {
        let labels = Labels(format: 1,
                            streets: [Labels.Street(name: "STATE ST", full: "State Street", tier: 1, e: 120, n: -700)],
                            landmarks: [],
                            areas: [Labels.Area(name: "LOOP", kind: "macrohood", e: -300, n: -1500)],
                            areaCredits: nil)
        return LabelSet(labels: labels, landmarks: [Labels.Landmark(name: "Willis Tower", e: -150, n: -1000, heightM: 300)],
                        excluded: [])
    }()

    @Test("there are 32 different combinations, all off first and all on last")
    func thirtyTwo() {
        #expect(LabelSwitches.all32.count == 32)
        #expect(Set(LabelSwitches.all32).count == 32)
        #expect(LabelSwitches.all32.first == LabelSwitches())
        #expect(LabelSwitches.all32.last == LabelSwitches(streets: true, landmarks: true, towns: true, neighbourhoods: true, borders: true))
    }

    @Test("in the 3D view each combination places exactly its kinds: landmarks, neighbourhood areas, streets",
          arguments: LabelSwitches.all32)
    func threeD(switches: LabelSwitches) {
        // The scene with everything on places all three kinds, so a missing kind below is the switches' doing.
        let placer = LabelPlacer()
        var out: [PlacedLabel] = []
        let cam = Self.camera(east: 0, north: 0, height: 150, lookNorth: -1000)
        placer.place(set: Self.scene, labels: switches, camera: cam, drawableWidth: 2560, drawableHeight: 1440, obstacles: [],
                     metrics: Self.metrics, out: &out)
        let placed = Set(out.map(\.kind))
        var expected = Set<LabelKind>()
        if switches.landmarks { expected.insert(.landmark) }
        if switches.neighbourhoods { expected.insert(.area) }
        if switches.streets { expected.insert(.street) }
        #expect(placed == expected, "\(switches): placed \(placed)")
        #expect(switches.kinds == expected)
    }

    @Test("on the map each combination draws exactly its layers, in every view and size",
          arguments: LabelSwitches.all32)
    func map(switches: LabelSwitches) {
        for mode in CornerMapMode.allCases {
            for size in CornerMapSize.allCases {
                let layers = switches.mapLayers(mode: mode, size: size)
                let on = mode != .off
                // Names: the near view at every size, the whole view at big and full only (the small whole map has none).
                let namesHere = mode == .near || (mode == .whole && size != .small)
                #expect(layers.towns == (on && namesHere && switches.towns), "\(switches) \(mode) \(size) towns")
                #expect(layers.districts == (mode == .whole && size != .small && switches.neighbourhoods), "\(switches) \(mode) \(size) districts")
                #expect(layers.borders == (on && switches.borders), "\(switches) \(mode) \(size) borders")
                // The streets and landmarks switches never change the map.
                var other = switches
                other.streets.toggle()
                other.landmarks.toggle()
                #expect(other.mapLayers(mode: mode, size: size) == layers)
            }
        }
    }

    @Test("a map's first launch: towns and borders on, the 3D view without labels, neighbourhood names off (owner)")
    func firstLaunch() {
        let d = LabelSwitches.firstLaunch
        #expect(d.towns && d.borders && !d.streets && !d.landmarks && !d.neighbourhoods)
        #expect(d.noneIn3D)
    }

    @Test("the switches are kept per map, under its name; a map never seen starts as a first launch")
    func perMap() throws {
        let suite = "gullfire-test-labels-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(LabelSwitches.load(mapName: "Chicago", from: defaults) == .firstLaunch)
        let chicago = LabelSwitches(streets: true, neighbourhoods: true)
        chicago.save(mapName: "Chicago", to: defaults)
        LabelSwitches(landmarks: true).save(mapName: "Cook County", to: defaults)
        #expect(LabelSwitches.load(mapName: "Chicago", from: defaults) == chicago)
        #expect(LabelSwitches.load(mapName: "Cook County", from: defaults) == LabelSwitches(landmarks: true))
        #expect(LabelSwitches.load(mapName: "Vienna", from: defaults) == .firstLaunch)
        defaults.set(Data("not json".utf8), forKey: LabelSwitches.defaultsKey(mapName: "Vienna"))
        #expect(LabelSwitches.load(mapName: "Vienna", from: defaults) == .firstLaunch)
    }

    @Test("the panel: Tab and ↓ move down, Shift-Tab and ↑ up, wrapping round; the notice names the switch")
    func panel() {
        var p = LabelPanel()
        #expect(p.selected == .streets)
        p.move(by: 1); #expect(p.selected == .landmarks)
        p.move(by: -2); #expect(p.selected == .borders)
        p.move(by: 1); #expect(p.selected == .streets)
        #expect(LabelSwitches.notice(.towns, on: true) == "LABELS: TOWN NAMES ON")
        #expect(LabelSwitches.notice(.neighbourhoods, on: false) == "LABELS: NEIGHBOURHOOD NAMES OFF")
    }

    @Test("the panel sits top right: inside the big and full map, clear of the full map's preview; else at the window's corner")
    func panelPlace() {
        for d in [CGSize(width: 2560, height: 1440), CGSize(width: 1920, height: 1080), CGSize(width: 1440, height: 900),
                  CGSize(width: 1280, height: 1024)] {
            let scale = CornerMapLayout.scale(drawableHeight: Double(d.height))
            let window = CGRect(origin: .zero, size: d)
            for size in CornerMapSize.allCases {
                for mapOn in [false, true] {
                    // The HUD's points: 2 pixels per point for these drawables (a window of half their size), 1 for a non-Retina one.
                    for ppp in [1.0, 2.0] {
                    let frame = LabelPanelLayout.frame(drawable: d, scale: scale, pixelsPerPoint: ppp, mapOn: mapOn, mapSize: size)
                    #expect(window.contains(frame), "\(d) \(size) \(mapOn)")
                    #expect(frame.midX > d.width / 2 && frame.midY < d.height / 2, "\(d) \(size) \(mapOn): not top right")
                    if mapOn, size != .small {
                        #expect(CornerMapLayout.rect(drawable: d, scale: scale, size: size).contains(frame), "\(d) \(size): leaves the map")
                    }
                    if mapOn, size == .full {
                        #expect(!frame.intersects(FullMapPreview.make(drawable: d, scale: scale).panel), "\(d): over the preview")
                    }
                    if mapOn, size == .small {
                        #expect(!frame.intersects(CornerMapLayout.rect(drawable: d, scale: scale, size: .small)), "\(d): over the small map")
                    }
                    }
                }
            }
        }
    }

    @Test("the panel draws a row per switch, the selected one inverted and marked, and each says ON or OFF in words")
    func panelDrawing() {
        let frame = LabelPanelLayout.frame(drawable: CGSize(width: 2560, height: 1440), scale: 1, pixelsPerPoint: 2, mapOn: false,
                                           mapSize: .small)
        let parts = LabelPanelLayout.make(frame: frame, pixelsPerPoint: 2, switches: LabelSwitches(towns: true), panel: LabelPanel(selected: .towns),
                                          ink: SIMD3(0, 1, 0))
        let texts = parts.runs.map(\.text)
        #expect(texts.contains("▶ TOWN NAMES"))
        #expect(texts.contains("  STREETS"))
        #expect(texts.filter { $0 == "ON" }.count == 1 && texts.filter { $0 == "OFF" }.count == 4)
        let selected = parts.runs.first { $0.text == "▶ TOWN NAMES" }
        #expect(selected?.plate?.colour == SIMD3(0, 1, 0) && selected?.ink == .zero)
        for r in parts.runs {
            // Every line fits: its start and its end, with the font's own metrics (the panel draws at the HUD's size).
            let width = TextLayout.width(r.text, metrics: TextFont.metrics(pixelSize: r.pixelSize))
            #expect(frame.contains(CGPoint(x: r.x, y: r.y)) && r.x + width <= frame.maxX - 4, "\(r.text) leaves the panel")
        }
        #expect(LabelPanelLayout.speech(switches: LabelSwitches(towns: true), panel: LabelPanel(selected: .towns))
                .hasSuffix("selected: town names"))
    }
}

/// L1 review: what the corner map's whole-view name layout is given, per switch, on the real Chicago package (towns and its
/// community-area districts): towns only gives no district, neighbourhoods only gives no town, neither gives no name.
@Suite("label switches: the map's names on a real package")
struct LabelSwitchesMapNamesTests {
    static let chicago = LabelDataTests.root.appendingPathComponent("Cities/Chicago", isDirectory: true)
    static var available: Bool { FileManager.default.fileExists(atPath: chicago.appendingPathComponent(Labels.fileName).path) }

    @Test("towns and districts follow their switches through the renderer's layout inputs", .enabled(if: available),
          arguments: LabelSwitches.all32)
    func names(switches: LabelSwitches) throws {
        let city = try CityPackage.open(directory: Self.chicago)
        let labels = try #require(try city.labels())
        let places = PlaceIndex(places: labels.places.map(PlaceShape.init))
        let districts = DistrictPoint.of(labels)
        try #require(!districts.isEmpty && !places.places.isEmpty)
        let drawable = CGSize(width: 2560, height: 1440)
        let scale = CornerMapLayout.scale(drawableHeight: Double(drawable.height))
        let rect = CornerMapLayout.rect(drawable: drawable, scale: scale, size: .big)
        let e = city.manifest.extentM
        let box = MapBox(minEast: e.minEast, maxEast: e.maxEast, minNorth: e.minNorth, maxNorth: e.maxNorth)
        let layers = switches.mapLayers(mode: .whole, size: .big)
        let inputs = CornerMapRenderer.wholeNameInputs(layers: layers, places: places, districts: districts)
        let named = PlaceNames.wholeLayout(index: inputs.places, window: box, projection: CornerMapProjection(box: box, in: rect),
                                           rect: rect, metrics: TextFont.metrics(pixelSize: CornerMapRenderer.nameSize(scale: scale)),
                                           padding: PlaceNames.platePt * scale, districts: inputs.districts, home: labels.home,
                                           districtMetrics: TextFont.metrics(pixelSize: CornerMapRenderer.districtSize(scale: scale)))
        let towns = named.filter { !$0.isDistrict }.count, districtNames = named.filter(\.isDistrict).count
        // C2 (D-0064): the home place's own name gives way to its districts. Chicago's only place is its home, so with both
        // switches on it shows districts and no town name; with towns alone, its name.
        let homeOnly = places.places.allSatisfy { $0.name == labels.home }
        let townsExpected = switches.towns && !(switches.neighbourhoods && homeOnly)
        #expect((towns > 0) == townsExpected, "\(switches): \(towns) town names")
        #expect((districtNames > 0) == switches.neighbourhoods, "\(switches): \(districtNames) district names")
    }
}
