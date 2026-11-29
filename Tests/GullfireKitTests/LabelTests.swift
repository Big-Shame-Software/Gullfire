import CoreGraphics
import Foundation
import Testing
import simd
@testable import GullfireKit

// 1.4 step 4: the 3D view's labels. Levels and the key, the styles, the names (exclusion, grid), placement and its
// invariants on random frames (fixed seed), and the frame the renderer draws. No GPU: the metrics are a fixed table.

/// A monospace table: a character is 0.6 em wide, a line is one em, the baseline is 0.8 em down.
private func fixedMetrics(_ px: Int) -> TextMetrics {
    TextMetrics(advance: (0.6 * Double(px)).rounded(), lineHeight: Double(px), ascent: (0.8 * Double(px)).rounded())
}

/// A deterministic generator (SplitMix64), so the random frames are the same on every run.
private struct Random: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// A camera at (e, height, n) looking at a point on the same height, in package metres (render space: z = -north).
private func camera(east: Double, north: Double, height: Double = 10, lookEast: Double? = nil, lookNorth: Double = 0) -> Camera {
    Camera(eye: SIMD3(Float(east), Float(height), Float(-north)),
           target: SIMD3(Float(lookEast ?? east), Float(height), Float(-lookNorth)))
}

private func street(_ name: String, _ e: Double, _ n: Double) -> Labels.Street {
    Labels.Street(name: name, full: name.capitalized, tier: 1, e: e, n: n)
}

@Suite("Label levels and key")
struct LabelLevelTests {
    @Test func lCyclesOffLandmarksStreetsAreasAndBack() {
        var level = LabelLevel.off
        var seen: [LabelLevel] = []
        for _ in 0..<5 {
            level = level.next
            seen.append(level)
        }
        #expect(seen == [.landmarks, .landmarksStreets, .all, .off, .landmarks])
    }

    @Test func eachLevelShowsWhatItSays() {
        #expect(!LabelLevel.off.showsLandmarks)
        #expect(LabelLevel.landmarks.showsLandmarks && !LabelLevel.landmarks.showsStreets && !LabelLevel.landmarks.showsAreas)
        #expect(LabelLevel.landmarksStreets.showsStreets && !LabelLevel.landmarksStreets.showsAreas)
        #expect(LabelLevel.all.showsStreets && LabelLevel.all.showsAreas && LabelLevel.all.showsLandmarks)
    }

    @Test func noticeNamesTheLevel() {
        #expect(LabelLevel.landmarksStreets.notice == "LABELS: LANDMARKS + STREETS")
        #expect(LabelLevel.off.notice == "LABELS: OFF")
        #expect(LabelLevel.all.notice == "LABELS: LANDMARKS + STREETS + AREAS")
    }

    @Test func lWithoutModifiersStepsTheLabelsAndCommandControlOptionDoNot() {
        #expect(LabelKey.key == "l")
        #expect(LabelKey.stepsLabels(key: "l", command: false, control: false, option: false))
        #expect(LabelKey.stepsLabels(key: "L", command: false, control: false, option: false))
        // ⌘L, ⌃L and ⌥L do nothing to the labels.
        #expect(!LabelKey.stepsLabels(key: "l", command: true, control: false, option: false))
        #expect(!LabelKey.stepsLabels(key: "l", command: false, control: true, option: false))
        #expect(!LabelKey.stepsLabels(key: "l", command: false, control: false, option: true))
        #expect(!LabelKey.stepsLabels(key: "m", command: false, control: false, option: false))
        #expect(LabelKey.isLabelKey("l"))
    }

    @Test func legendListsLUnderViewAndTheHandlerAnswersToIt() {
        let view = KeyLegend.groups.first { $0.title == "VIEW" }
        #expect(view?.entries.contains { $0.key == "L" && $0.label == "LABELS" && !$0.manualOnly } == true)
        #expect(KeyLegend.actionKeys.contains("l"))
        #expect(KeyLegend.namedKeys.contains("l"))
    }
}

@Suite("Label styles")
struct LabelStyleTests {
    @Test func theThreeKindsDifferByBoxingSpacingOrSize() {
        let styles = LabelKind.allCases.map(\.style)
        #expect(LabelStyle.distinctnessProblems(styles).isEmpty)
    }

    @Test func landmarksAreBoxedFullInkAndStreetsPlatedAreasAreSpaced() {
        let landmark = LabelKind.landmark.style, street = LabelKind.street.style, area = LabelKind.area.style
        #expect(landmark.isBoxed && landmark.borderPt == 2 && landmark.inkOpacity == 1)
        #expect(street.plate && street.borderPt == 0 && street.inkOpacity == 0.75)
        #expect(!area.plate && area.trackingEm == 0.5 && area.inkOpacity == 0.45)
    }

    @Test func sizesScaleWithTheDrawableHeight() {
        #expect(LabelKind.landmark.style.pixelSize(drawableHeight: 1440) == 22)
        #expect(LabelKind.street.style.pixelSize(drawableHeight: 1440) == 16)
        #expect(LabelKind.landmark.style.pixelSize(drawableHeight: 2880) == 44)
    }

    @Test func anchorsAndDistanceBandsAreAsSpecified() {
        #expect(LabelKind.street.anchorHeightM == 10)
        #expect(LabelKind.area.anchorHeightM == 300)
        #expect(LabelKind.landmark.anchorHeightM == nil)
        #expect(LabelKind.landmark.distanceRange.upperBound == 6000)
        #expect(LabelKind.street.distanceRange.upperBound == 1200)
        #expect(LabelKind.area.distanceRange == 600...8000)
        #expect(LabelKind.landmark.cap == 24 && LabelKind.street.cap == 40 && LabelKind.area.cap == 12)
    }
}

@Suite("Label names")
struct LabelNameTests {
    @Test func exclusionDropsWholeWordsOnlyEvenWhenTheFileHasThem() {
        let labels = Labels(format: 1,
                            streets: [street("Trumpet Avenue", 100, 100), street("Trump Way", 200, 200)],
                            landmarks: [Labels.Landmark(name: "Trump International Hotel & Tower Chicago", e: 300, n: 300, heightM: 300),
                                        Labels.Landmark(name: "Willis Tower", e: 400, n: 400, heightM: 442)],
                            areas: [Labels.Area(name: "Trump Heights", kind: "neighborhood", e: 500, n: 500)],
                            areaCredits: nil)
        let set = LabelSet(labels: labels, landmarks: labels.landmarks, excluded: ["Trump"])
        #expect(set.streets.map(\.text) == ["TRUMPET AVENUE"])
        #expect(set.landmarks.map(\.text) == ["WILLIS TOWER"])
        #expect(set.areas.isEmpty)
    }

    @Test func streetsAreFoundInTheCellsNearTheCamera() {
        let labels = Labels(format: 1, streets: [street("A St", 100, 100), street("B St", 1900, 100), street("C St", 5000, 5000)],
                            landmarks: [], areas: [], areaCredits: nil)
        let set = LabelSet(labels: labels, landmarks: [], excluded: [])
        var out: [Int] = []
        set.streetIndices(nearE: 150, n: 150, radius: 1200, into: &out)
        #expect(out.contains(0))
        #expect(!out.contains(2))
        #expect(!set.hasNames(for: .area))
        #expect(set.hasLabelFile)
    }

    @Test func aPackageWithoutLabelsStillHasItsLandmarks() {
        let set = LabelSet(labels: nil, landmarks: [Labels.Landmark(name: "Aon Center", e: 1, n: 2, heightM: 346)], excluded: [])
        #expect(!set.hasLabelFile)
        #expect(set.hasNames(for: .landmark))
        #expect(!set.hasNames(for: .street))
    }

    @Test func aStreetNameKeepsItsFullNameAsTheDedupeKey() {
        let labels = Labels(format: 1, streets: [Labels.Street(name: "N CLARK ST", full: "North Clark Street", tier: 1, e: 0, n: 0)],
                            landmarks: [], areas: [], areaCredits: nil)
        let set = LabelSet(labels: labels, landmarks: [], excluded: [])
        #expect(set.streets.first?.key == "North Clark Street")
        #expect(set.streets.first?.text == "N CLARK ST")
    }
}

@Suite("Label projection and placement")
struct LabelPlacementTests {
    private let W = 2560.0, H = 1440.0

    private func place(_ set: LabelSet, _ level: LabelLevel, _ cam: Camera, obstacles: [CGRect] = []) -> [PlacedLabel] {
        let placer = LabelPlacer()
        var out: [PlacedLabel] = []
        placer.place(set: set, level: level, camera: cam, drawableWidth: W, drawableHeight: H, obstacles: obstacles,
                     metrics: fixedMetrics, out: &out)
        return out
    }

    @Test func aPointStraightAheadProjectsToTheCentreWithReverseZDepth() throws {
        let cam = camera(east: 0, north: 0, height: 0, lookNorth: -1000)
        let vp = cam.viewProjection(aspect: Float(W / H))
        // The camera looks at render z = +1000 (north -1000 in package metres), so that point is straight ahead.
        let p = try #require(LabelPlacer.project(SIMD3(0, 0, 1000), vp: vp, width: W, height: H))
        #expect(abs(p.x - W / 2) < 0.5 && abs(p.y - H / 2) < 0.5)
        // Reverse-Z: a point at distance d has depth 1/d.
        #expect(abs(Double(p.depth) - 1.0 / 1000) < 1e-5)
    }

    @Test func aPointBehindTheCameraIsNotProjected() {
        let cam = camera(east: 0, north: 0, height: 0, lookNorth: -1000)
        let vp = cam.viewProjection(aspect: Float(W / H))
        #expect(LabelPlacer.project(SIMD3(0, 0, -1000), vp: vp, width: W, height: H) == nil)
    }

    @Test func aLandmarkAheadIsPlacedAboveItsBuildingTopWithAStem() throws {
        let set = LabelSet(labels: nil, landmarks: [Labels.Landmark(name: "Willis Tower", e: 0, n: -1000, heightM: 442)], excluded: [])
        let out = place(set, .landmarks, camera(east: 0, north: 0, height: 10, lookNorth: -1000))
        let label = try #require(out.first)
        #expect(label.kind == .landmark && label.text == "WILLIS TOWER")
        #expect(label.border != nil && label.stem != nil)
        // The stem runs from the box down to the building top's projected anchor.
        let stem = try #require(label.stem)
        #expect(abs(stem.maxY - label.anchor.y) < 0.5)
        #expect(label.box.maxY <= stem.minY + 0.5)
        #expect(label.opacity == 1)
    }

    @Test func distanceLimitsDropLabelsOutsideTheirBands() {
        let landmarks = LabelSet(labels: nil, landmarks: [Labels.Landmark(name: "FAR", e: 0, n: -7000, heightM: 100)], excluded: [])
        #expect(place(landmarks, .landmarks, camera(east: 0, north: 0, height: 10, lookNorth: -7000)).isEmpty)

        let labels = Labels(format: 1, streets: [street("NEAR MILE", 0, -1300)], landmarks: [], areas: [], areaCredits: nil)
        let streets = LabelSet(labels: labels, landmarks: [], excluded: [])
        #expect(place(streets, .landmarksStreets, camera(east: 0, north: 0, height: 10, lookNorth: -1300)).isEmpty)

        // Areas: not closer than 600 m (the overview only), and not beyond 8 km.
        let areas = Labels(format: 1, streets: [], landmarks: [], areas: [Labels.Area(name: "LOOP", kind: "macrohood", e: 0, n: -500)],
                           areaCredits: nil)
        let near = LabelSet(labels: areas, landmarks: [], excluded: [])
        #expect(place(near, .all, camera(east: 0, north: 0, height: 150, lookNorth: -500)).isEmpty)
    }

    @Test func aLabelFadesOverTheLastFifthOfItsLimit() throws {
        // The fade starts at 80% of the 6000 m limit (4800 m) and reaches zero at 6000 m. At 4000 m: full. At 5400 m: half.
        let full = LabelSet(labels: nil, landmarks: [Labels.Landmark(name: "L1", e: 0, n: -4000, heightM: 0)], excluded: [])
        let half = LabelSet(labels: nil, landmarks: [Labels.Landmark(name: "L2", e: 0, n: -5400, heightM: 0)], excluded: [])
        let a = try #require(place(full, .landmarks, camera(east: 0, north: 0, height: 0, lookNorth: -4000)).first)
        let b = try #require(place(half, .landmarks, camera(east: 0, north: 0, height: 0, lookNorth: -5400)).first)
        #expect(abs(a.opacity - 1) < 1e-6)
        #expect(abs(b.opacity - 0.5) < 0.01)
    }

    @Test func oneLabelPerStreetNameOnScreen() {
        // The same name in two cells, a short way apart: only one label.
        let labels = Labels(format: 1, streets: [Labels.Street(name: "MAIN ST", full: "Main Street", tier: 1, e: 0, n: -100),
                                                 Labels.Street(name: "MAIN ST", full: "Main Street", tier: 1, e: 0, n: -600)],
                            landmarks: [], areas: [], areaCredits: nil)
        let set = LabelSet(labels: labels, landmarks: [], excluded: [])
        let out = place(set, .landmarksStreets, camera(east: 0, north: 0, height: 10, lookNorth: -100))
        #expect(out.count == 1)
    }

    @Test func noLabelsAtLevelOff() {
        let set = LabelSet(labels: nil, landmarks: [Labels.Landmark(name: "X", e: 0, n: -500, heightM: 100)], excluded: [])
        #expect(place(set, .off, camera(east: 0, north: 0, height: 10, lookNorth: -500)).isEmpty)
    }

    @Test func overlayRectanglesAreObstacles() throws {
        let set = LabelSet(labels: nil, landmarks: [Labels.Landmark(name: "Willis Tower", e: 0, n: -1000, heightM: 442)], excluded: [])
        let cam = camera(east: 0, north: 0, height: 10, lookNorth: -1000)
        let free = try #require(place(set, .landmarks, cam).first)
        // A strip over the whole label blocks it.
        let blocked = place(set, .landmarks, cam, obstacles: [free.occupied.insetBy(dx: -10, dy: -10)])
        #expect(blocked.isEmpty)
    }

    @Test func aLabelOnTheHUDStripIsNotPlaced() throws {
        let set = LabelSet(labels: nil, landmarks: [Labels.Landmark(name: "Willis Tower", e: 0, n: -1000, heightM: 442)], excluded: [])
        let cam = camera(east: 0, north: 0, height: 10, lookNorth: -1000)
        let strip = CGRect(x: 0, y: 0, width: W, height: H)   // the whole window
        #expect(place(set, .landmarks, cam, obstacles: [strip]).isEmpty)
    }

    /// Hysteresis: a label on screen keeps its place over a new one of the same priority, even when the new one is nearer.
    @Test func aLabelOnScreenKeepsItsPlaceOverANearerNewcomer() {
        let labels = Labels(format: 1, streets: [street("ALPHA ST", 100, 0), street("BETA ST", 105, 0)],
                            landmarks: [], areas: [], areaCredits: nil)
        let set = LabelSet(labels: labels, landmarks: [], excluded: [])
        let placer = LabelPlacer()
        var out: [PlacedLabel] = []
        // Frame 1: ALPHA is the nearer, so it is placed and BETA (on top of it) is not.
        placer.place(set: set, level: .landmarksStreets, camera: camera(east: 100, north: -500, height: 10, lookNorth: 0),
                     drawableWidth: W, drawableHeight: H, obstacles: [], metrics: fixedMetrics, out: &out)
        #expect(out.map(\.text) == ["ALPHA ST"])
        // Frame 2: BETA is now nearer; ALPHA is on screen, so it keeps its place.
        placer.place(set: set, level: .landmarksStreets, camera: camera(east: 110, north: -500, height: 10, lookNorth: 0),
                     drawableWidth: W, drawableHeight: H, obstacles: [], metrics: fixedMetrics, out: &out)
        #expect(out.map(\.text) == ["ALPHA ST"])
        #expect(placer.shownIDs == [LabelPlacer.id(.street, index: 0)])
    }

    /// The overlays of a frame, as the layout gives them: a top-left block, a strip along the bottom, a corner map.
    static func overlays(W: Double, H: Double) -> [CGRect] {
        [CGRect(x: 16, y: 16, width: 520, height: 180), CGRect(x: 0, y: H - 64 * H / 1440, width: W, height: 64 * H / 1440),
         CGRect(x: W - 900, y: H - 900 - 64, width: 900, height: 900)]
    }

    /// The invariants of one frame: inside the drawable, clear of the overlays and of each other by the margin, within
    /// the caps, and only the kinds the level shows.
    static func checkFrame(_ out: [PlacedLabel], level: LabelLevel, obstacles: [CGRect], W: Double, H: Double, frame: Int) {
        let margin = LabelPlacer.marginPt * H / 1440
        var counts = [LabelKind: Int]()
        for (i, a) in out.enumerated() {
            counts[a.kind, default: 0] += 1
            let box = a.occupied
            #expect(box.minX >= 0 && box.minY >= 0 && box.maxX <= W && box.maxY <= H, "frame \(frame): label off the drawable")
            for o in obstacles {
                #expect(!box.insetBy(dx: -margin, dy: -margin).intersects(o), "frame \(frame): label on an overlay")
            }
            for b in out[(i + 1)...] {
                #expect(!box.insetBy(dx: -margin, dy: -margin).intersects(b.occupied), "frame \(frame): labels too close")
            }
        }
        for kind in LabelKind.allCases {
            #expect((counts[kind] ?? 0) <= kind.cap, "frame \(frame): cap for \(kind)")
        }
        if !level.showsAreas { #expect(counts[.area] == nil, "frame \(frame): areas at \(level)") }
        if !level.showsStreets { #expect(counts[.street] == nil, "frame \(frame): streets at \(level)") }
        if !level.showsLandmarks { #expect(counts[.landmark] == nil, "frame \(frame): landmarks at off") }
    }

    /// The invariants on 1,000 random frames over a synthetic map of every kind, with a fixed seed.
    @Test func randomFramesKeepApartAndWithinCaps() {
        var rng = Random(state: 20_261_124)
        var streets: [Labels.Street] = []
        for i in 0..<400 {
            let e = Double.random(in: -3000...3000, using: &rng), n = Double.random(in: -3000...3000, using: &rng)
            streets.append(Labels.Street(name: "ST \(i % 150)", full: "Street \(i % 150)", tier: 1, e: e, n: n))
        }
        var landmarks: [Labels.Landmark] = []
        for i in 0..<60 {
            landmarks.append(Labels.Landmark(name: "TOWER \(i)", e: Double.random(in: -3000...3000, using: &rng),
                                             n: Double.random(in: -3000...3000, using: &rng), heightM: Double.random(in: 20...450, using: &rng)))
        }
        var areas: [Labels.Area] = []
        for i in 0..<40 {
            areas.append(Labels.Area(name: "AREA \(i)", kind: "neighborhood", e: Double.random(in: -3000...3000, using: &rng),
                                     n: Double.random(in: -3000...3000, using: &rng)))
        }
        let set = LabelSet(labels: Labels(format: 1, streets: streets, landmarks: [], areas: areas, areaCredits: nil),
                           landmarks: landmarks, excluded: [])
        let frames = Self.randomFrames(set: set, bounds: (-3000, 3000, -3000, 3000), count: 1000, seed: 7)
        #expect(frames.placed > 0)
    }

    /// Runs `count` random frames over `set` and checks each one; returns how many labels were placed in all (so a test
    /// can see the check had something to check). The camera is 2 to 400 m high, looking at the ground ahead.
    static func randomFrames(set: LabelSet, bounds: (Double, Double, Double, Double), count: Int, seed: UInt64,
                             heightAt: (Double, Double) -> Float = { _, _ in 0 }) -> (placed: Int, frames: Int) {
        var rng = Random(state: seed)
        let placer = LabelPlacer()
        var out: [PlacedLabel] = []
        let W = 2560.0, H = 1440.0
        var placedTotal = 0
        for frame in 0..<count {
            let e = Double.random(in: bounds.0...bounds.1, using: &rng), n = Double.random(in: bounds.2...bounds.3, using: &rng)
            let cam = camera(east: e, north: n, height: Double.random(in: 2...400, using: &rng),
                             lookEast: e + Double.random(in: -300...300, using: &rng),
                             lookNorth: n - 400 + Double.random(in: -300...300, using: &rng))
            let obstacles = overlays(W: W, H: H)
            let level = LabelLevel.allCases[frame % 4]
            placer.place(set: set, level: level, camera: cam, drawableWidth: W, drawableHeight: H, obstacles: obstacles,
                         elapsed: 1.0 / 60, heightAt: heightAt, metrics: fixedMetrics, out: &out)
            placedTotal += out.count
            checkFrame(out, level: level, obstacles: obstacles, W: W, H: H, frame: frame)
        }
        return (placedTotal, count)
    }

    /// The same 1,000 random frames on the real Chicago and Cook packages (skipped when they are not built).
    @Test func randomFramesOnChicagoAndCookKeepApartAndWithinCaps() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for name in ["Chicago", "CookCounty"] {
            let dir = root.appendingPathComponent("Cities/\(name)", isDirectory: true)
            guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("labels.json").path) else { continue }
            let set = try LabelSet.load(directory: dir, excluded: ["Trump"])
            let package = try CityPackage.open(directory: dir)
            let all = set.landmarks + set.areas + set.streets
            let e0 = all.map(\.e), n0 = all.map(\.n)
            let bounds = (e0.min() ?? 0, e0.max() ?? 0, n0.min() ?? 0, n0.max() ?? 0)
            let result = LabelPlacementTests.randomFrames(set: set, bounds: bounds, count: 1000, seed: 11,
                                           heightAt: { Float(package.obstacleHeight(east: $0, north: $1)) })
            #expect(result.placed > 0, "\(name): no labels in 1,000 frames")
        }
    }
}

@Suite("Label frame")
struct LabelFrameTests {
    @Test func aLandmarkDrawsABorderStemAndPlateAllAtItsDepth() throws {
        let set = LabelSet(labels: nil, landmarks: [Labels.Landmark(name: "Willis Tower", e: 0, n: -1000, heightM: 442)], excluded: [])
        let placer = LabelPlacer()
        var out: [PlacedLabel] = []
        placer.place(set: set, level: .landmarks, camera: camera(east: 0, north: 0, height: 10, lookNorth: -1000),
                     drawableWidth: 2560, drawableHeight: 1440, obstacles: [], metrics: fixedMetrics, out: &out)
        var rects: [TextRect] = [], runs: [TextRun] = []
        LabelFrame.make(out, ink: SIMD3(1, 1, 1), rects: &rects, runs: &runs)
        // Four border sides and the stem; one run with a black plate. Only the stem is depth tested.
        #expect(rects.count == 5)
        #expect(rects.filter { $0.depth != nil }.count == 1)
        #expect(runs.count == 1)
        #expect(runs[0].plate != nil && runs[0].depth == nil)
        #expect(runs[0].plate?.colour == SIMD3(0, 0, 0))
    }

    @Test func anAreaHasSpacingAndNoPlate() throws {
        let labels = Labels(format: 1, streets: [], landmarks: [], areas: [Labels.Area(name: "LOOP", kind: "macrohood", e: 0, n: -1000)],
                            areaCredits: nil)
        let set = LabelSet(labels: labels, landmarks: [], excluded: [])
        let placer = LabelPlacer()
        var out: [PlacedLabel] = []
        placer.place(set: set, level: .all, camera: camera(east: 0, north: 0, height: 150, lookNorth: -1000),
                     drawableWidth: 2560, drawableHeight: 1440, obstacles: [], metrics: fixedMetrics, out: &out)
        var rects: [TextRect] = [], runs: [TextRun] = []
        LabelFrame.make(out, ink: SIMD3(1, 1, 1), rects: &rects, runs: &runs)
        let run = try #require(runs.first)
        #expect(run.plate == nil)
        #expect(run.tracking == 0.5 * 26)
        #expect(abs(run.opacity - 0.45) < 0.01)
        #expect(rects.isEmpty)
    }

    @Test func theChicagoLabelFileHasNoExcludedNameLeft() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dir = root.appendingPathComponent("Cities/Chicago", isDirectory: true)
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("labels.json").path) else { return }
        let set = try LabelSet.load(directory: dir, excluded: ["Trump"])
        let all = set.landmarks.map(\.text) + set.areas.map(\.text) + set.streets.map(\.text)
        #expect(!all.contains { RecipeList.isExcluded($0, words: ["Trump"]) })
        #expect(set.landmarks.count > 0)
    }
}

@Suite("Label visibility and fades")
struct LabelVisibilityTests {
    private let W = 2560.0, H = 1440.0

    private func metrics(_ px: Int) -> TextMetrics {
        TextMetrics(advance: (0.6 * Double(px)).rounded(), lineHeight: Double(px), ascent: (0.8 * Double(px)).rounded())
    }

    /// A landmark 100 m ahead of a camera 10 m up, with a wall of `wallHeight` metres between them (none when zero).
    @Test func aWallBetweenCameraAndLandmarkHidesTheLabel() {
        let set = LabelSet(labels: nil, landmarks: [Labels.Landmark(name: "BEHIND WALL", e: 100, n: 0, heightM: 20)], excluded: [])
        let cam = Camera(eye: SIMD3(0, 10, 0), target: SIMD3(100, 10, 0))
        let wall: (Double, Double) -> Float = { e, _ in (e >= 40 && e <= 60) ? 300 : 0 }
        let placer = LabelPlacer()
        var out: [PlacedLabel] = []
        placer.place(set: set, level: .landmarks, camera: cam, drawableWidth: W, drawableHeight: H, obstacles: [],
                     elapsed: 1, heightAt: wall, metrics: metrics, out: &out)
        #expect(out.isEmpty)
        placer.place(set: set, level: .landmarks, camera: cam, drawableWidth: W, drawableHeight: H, obstacles: [],
                     elapsed: 1, heightAt: { _, _ in 0 }, metrics: metrics, out: &out)
        #expect(out.count == 1)
    }

    /// A label that appears rises over 0.25 s: half way at 0.125 s.
    @Test func aNewLabelFadesInOverTheFadeTime() throws {
        let set = LabelSet(labels: nil, landmarks: [Labels.Landmark(name: "NEW", e: 0, n: -100, heightM: 20)], excluded: [])
        let cam = Camera(eye: SIMD3(0, 10, 0), target: SIMD3(0, 10, 100))
        let placer = LabelPlacer()
        var out: [PlacedLabel] = []
        placer.place(set: set, level: .landmarks, camera: cam, drawableWidth: W, drawableHeight: H, obstacles: [],
                     elapsed: 0.125, metrics: metrics, out: &out)
        let label = try #require(out.first)
        #expect(abs(label.opacity - 0.5) < 0.01)
        placer.place(set: set, level: .landmarks, camera: cam, drawableWidth: W, drawableHeight: H, obstacles: [],
                     elapsed: 0.25, metrics: metrics, out: &out)
        #expect(abs((out.first?.opacity ?? 0) - 1) < 0.01)
    }

    /// A label that becomes hidden fades out and is then gone.
    @Test func aHiddenLabelFadesOut() throws {
        let set = LabelSet(labels: nil, landmarks: [Labels.Landmark(name: "GOES", e: 100, n: 0, heightM: 20)], excluded: [])
        let cam = Camera(eye: SIMD3(0, 10, 0), target: SIMD3(100, 10, 0))
        let wall: (Double, Double) -> Float = { e, _ in (e >= 40 && e <= 60) ? 300 : 0 }
        let placer = LabelPlacer()
        var out: [PlacedLabel] = []
        placer.place(set: set, level: .landmarks, camera: cam, drawableWidth: W, drawableHeight: H, obstacles: [],
                     elapsed: 1, metrics: metrics, out: &out)
        #expect(out.count == 1)
        placer.place(set: set, level: .landmarks, camera: cam, drawableWidth: W, drawableHeight: H, obstacles: [],
                     elapsed: 0.125, heightAt: wall, metrics: metrics, out: &out)
        #expect(abs((out.first?.opacity ?? 0) - 0.5) < 0.01)
        placer.place(set: set, level: .landmarks, camera: cam, drawableWidth: W, drawableHeight: H, obstacles: [],
                     elapsed: 0.25, heightAt: wall, metrics: metrics, out: &out)
        #expect(out.isEmpty)
    }

    /// The depth proof on the real Chicago package: a landmark whose anchor is behind Willis Tower (seen from a camera on
    /// the far side of Willis) is hidden, and the same camera shows it when nothing is in the way.
    @Test func aLandmarkBehindWillisTowerIsHidden() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dir = root.appendingPathComponent("Cities/Chicago", isDirectory: true)
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("manifest.json").path) else { return }
        let package = try CityPackage.open(directory: dir)
        let marks = try package.landmarks()
        let willis = try #require(marks.first { $0.name == "Willis Tower" })
        // The landmark behind it: 400 to 1500 m from Willis, at least 150 m tall.
        let behind = marks.first { m in
            let d = hypot(m.east - willis.east, m.north - willis.north)
            return m.name != willis.name && d >= 400 && d <= 1500 && m.heightM >= 150
        }
        let target = try #require(behind)
        // The camera 300 m beyond Willis on the line from the landmark, 100 m up.
        let d = hypot(willis.east - target.east, willis.north - target.north)
        let ux = (willis.east - target.east) / d, un = (willis.north - target.north) / d
        let camE = willis.east + ux * 300, camN = willis.north + un * 300
        let cam = Camera(eye: SIMD3(Float(camE), 100, Float(-camN)),
                         target: SIMD3(Float(target.east), Float(target.heightM), Float(-target.north)))
        let set = LabelSet(labels: nil, landmarks: [Labels.Landmark(name: target.name, e: target.east, n: target.north,
                                                                    heightM: target.heightM)], excluded: [])
        let placer = LabelPlacer()
        var out: [PlacedLabel] = []
        placer.place(set: set, level: .landmarks, camera: cam, drawableWidth: W, drawableHeight: H, obstacles: [],
                     elapsed: 1, heightAt: { Float(package.obstacleHeight(east: $0, north: $1)) }, metrics: metrics, out: &out)
        #expect(out.isEmpty, "the label behind Willis Tower should be hidden")
        placer.place(set: set, level: .landmarks, camera: cam, drawableWidth: W, drawableHeight: H, obstacles: [],
                     elapsed: 1, heightAt: { _, _ in 0 }, metrics: metrics, out: &out)
        #expect(out.count == 1, "the same camera with nothing in the way shows it")
    }

    /// Areas in an overview: on the real Cook package, a camera 1.5 km south of an area at 300 m, looking at it at 150 m,
    /// places at least three areas. Prints the stage counts of the first frame that does, so a drop shows where it is.
    @Test func areasShowInACookOverview() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dir = root.appendingPathComponent("Cities/CookCounty", isDirectory: true)
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("labels.json").path) else { return }
        let set = try LabelSet.load(directory: dir, excluded: ["Trump"])
        let package = try CityPackage.open(directory: dir)
        #expect(set.areas.count > 0, "stage: loaded from labels.json")
        #expect(!set.areas.contains { LabelBuilder.isBeatName($0.text) }, "stage: beat names are not areas")
        let placer = LabelPlacer()
        var out: [PlacedLabel] = []
        var found = false
        var best = 0
        for area in set.areas.prefix(80) {
            let cam = Camera(eye: SIMD3(Float(area.e), 300, Float(-(area.n - 1500))),
                             target: SIMD3(Float(area.e), 150, Float(-area.n)))
            placer.place(set: set, level: .all, camera: cam, drawableWidth: 2560, drawableHeight: 1440, obstacles: [],
                         elapsed: 1, heightAt: { Float(package.obstacleHeight(east: $0, north: $1)) },
                         metrics: metrics, out: &out)
            let stage = placer.stages[LabelKind.area.rawValue]
            best = max(best, stage.placed)
            if stage.placed >= 3 {
                print("areas overview: \(area.text) camera 1.5 km south at 300 m: offered \(stage.offered), in range \(stage.inRange), on screen \(stage.onScreen), visible \(stage.visible), placed \(stage.placed)")
                found = true
                break
            }
        }
        do { let st = placer.stages[LabelKind.area.rawValue]; print("areas last: offered \(st.offered) inRange \(st.inRange) onScreen \(st.onScreen) visible \(st.visible) placed \(st.placed)") }
        #expect(found, "no overview frame placed three areas (best \(best))")
    }

}
