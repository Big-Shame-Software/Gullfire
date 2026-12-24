import Foundation
import simd

/// What the start screen's middle column draws (S1a): the chosen map from above, north up, with the chosen route or saved plan on it.
/// Built off the main thread from the package's small parts only: `map.bin` (roads), the water group of `lines.bin` (mapped, only
/// those pages are read), the landmarks and the route file. No renderer, no GPU.
public struct StartPreview: Sendable {
    /// The map's extent in metres (east, north).
    public let box: MapBox
    /// Roads by tier, widest first (the corner map's whole-view detail, `CornerMapDetail`), as (east₀, north₀, east₁, north₁).
    public let roads: [[SIMD4<Float>]]
    /// Water outlines, thinned as the whole corner map thins them.
    public let water: [SIMD4<Float>]
    /// The landmark names with their places, tallest first, at most `maxLandmarks`.
    public let landmarks: [(name: String, point: SIMD2<Double>)]

    /// A Country (terrain) map's contour and index lines and its dots, in metres; nil for a Town. Such a map has no roads, water or
    /// landmarks. Contours are thinned to `maxTerrainSegments` and dots to `maxTerrainDots` (every n-th), so the preview stays
    /// quick to draw; index lines are kept whole.
    public let terrain: TerrainMapData?

    public static let maxLandmarks = 8
    public static let maxTerrainSegments = 60_000
    public static let maxTerrainDots = 8_000

    /// Reads the package at `directory`. Throws when it can't be opened; a package without `map.bin` has no roads. Stops with
    /// `CancellationError` between its steps when the task running it is cancelled (another map chosen, or Fly).
    public static func load(directory: URL) throws -> StartPreview {
        let city = try CityPackage.openMap(directory: directory)
        try Task.checkCancellation()
        let box = MapBox(extent: city.manifest.extentM)
        if city.isTerrain {
            var data = TerrainMapData.read(city)
            data.contour = thinned(data.contour, to: maxTerrainSegments)
            data.dots = thinned(data.dots, to: maxTerrainDots)
            return StartPreview(box: box, roads: [], water: [], landmarks: [], terrain: data)
        }
        var roads: [[SIMD4<Float>]] = []
        if let map = try city.mapRoads(), let detail = CornerMapDetail.choose(for: .whole, levels: map.levels) {
            roads = detail.tiers.map { map.segments(level: detail.level, tier: $0) }
        }
        try Task.checkCancellation()
        let group = city.manifest.lineGroups[LineGroup.water.rawValue]
        var segments: [SIMD4<Float>] = []
        segments.reserveCapacity(group.count)
        city.lines.withUnsafeBytes { raw in
            for i in group.first..<(group.first + group.count) {
                let o = i * 24
                let ax = raw.loadUnaligned(fromByteOffset: o, as: Float.self)
                let az = raw.loadUnaligned(fromByteOffset: o + 8, as: Float.self)
                let bx = raw.loadUnaligned(fromByteOffset: o + 12, as: Float.self)
                let bz = raw.loadUnaligned(fromByteOffset: o + 20, as: Float.self)
                segments.append(SIMD4(ax, -az, bx, -bz))
            }
        }
        try Task.checkCancellation()
        let water = CornerMapWater.keepLarge(segments, minDimension: CornerMapStyle.waterWholeShare * max(box.width, box.height))
        let landmarks = ((try? city.landmarks()) ?? [])
            .sorted { $0.heightM > $1.heightM }
            .prefix(maxLandmarks)
            .map { (name: $0.name, point: SIMD2($0.east, $0.north)) }
        return StartPreview(box: box, roads: roads, water: water, landmarks: Array(landmarks), terrain: nil)
    }

    /// Every n-th element, n the smallest step that brings the count to `limit` or under; all of them when it already is.
    static func thinned<T>(_ items: [T], to limit: Int) -> [T] {
        guard items.count > limit, limit > 0 else { return items }
        let step = (items.count + limit - 1) / limit
        return stride(from: 0, to: items.count, by: step).map { items[$0] }
    }

    /// What the preview draws on the map for an activity: a route's line, a plan's points (closed when it loops), or nothing.
    public enum Overlay: Equatable, Sendable {
        case none
        case route([SIMD2<Double>])
        case plan(points: [SIMD2<Double>], loop: Bool)
    }

    /// The overlay for an activity on the map at `directory`. A route that can't be read draws nothing.
    public static func overlay(for activity: StartActivity?, directory: URL) -> Overlay {
        switch activity {
        case .route(let key)?:
            let url = directory.appendingPathComponent("routes", isDirectory: true).appendingPathComponent("\(key).json")
            guard let route = try? Route.load(url) else { return .none }
            return .route(route.samples.map { SIMD2($0.east, $0.north) })
        case .savedPlan(let plan)?:
            return .plan(points: plan.points, loop: plan.loop)
        default:
            return .none
        }
    }
}
