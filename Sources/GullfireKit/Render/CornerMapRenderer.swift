import CoreGraphics
import Dispatch
import Foundation
import Metal
import QuartzCore
import simd

/// Shaders for the corner map. Thick line segments (roads, water, route, aircraft, border) with dashes by distance along
/// the line, and a textured quad that shows the cached map texture. Struct `MU` matches `MapUniforms` field for field.
enum CornerMapShaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct MU { float2 viewport; float2 offset; float2 slope; float4 color; float widthPx; float dashOn; float dashPeriod; float along; float4 rect; };
    struct SegOut { float4 pos [[position]]; float across; float halfW; float along; };
    vertex SegOut segV(uint vid [[vertex_id]], uint iid [[instance_id]], const device float4 *s [[buffer(0)]], constant MU &u [[buffer(1)]]) {
        const float2 corner[6] = { {0,-1},{1,-1},{0,1},{0,1},{1,-1},{1,1} };
        float4 q = s[iid];
        float2 A = u.offset + u.slope * q.xy;
        float2 B = u.offset + u.slope * q.zw;
        float2 d = B - A;
        float len = length(d);
        float2 dir = len > 1e-5 ? d / len : float2(1, 0);
        float2 n = float2(-dir.y, dir.x);
        float halfW = 0.5 * u.widthPx + 0.5;
        float2 c = corner[vid];
        float2 P = c.x > 0.5 ? B : A;
        float2 pix = P + n * c.y * halfW + dir * (c.x > 0.5 ? halfW : -halfW);
        SegOut o;
        o.pos = float4(pix.x / u.viewport.x * 2.0 - 1.0, 1.0 - pix.y / u.viewport.y * 2.0, 0.0, 1.0);
        o.across = c.y * halfW;
        o.halfW = halfW;
        o.along = u.along * float(iid) + (c.x > 0.5 ? len + halfW : -halfW);
        return o;
    }
    fragment float4 segF(SegOut i [[stage_in]], constant MU &u [[buffer(1)]]) {
        if (abs(i.across) > i.halfW) discard_fragment();
        if (u.dashPeriod > 0.0) {
            float ph = fmod(fmod(i.along, u.dashPeriod) + u.dashPeriod, u.dashPeriod);
            if (ph > u.dashOn) discard_fragment();
        }
        return u.color;
    }
    struct QOut { float4 pos [[position]]; };
    vertex QOut quadV(uint vid [[vertex_id]], constant MU &u [[buffer(1)]]) {
        const float2 corner[6] = { {0,0},{1,0},{0,1},{0,1},{1,0},{1,1} };
        float2 pix = u.rect.xy + corner[vid] * u.rect.zw;
        QOut o;
        o.pos = float4(pix.x / u.viewport.x * 2.0 - 1.0, 1.0 - pix.y / u.viewport.y * 2.0, 0.0, 1.0);
        return o;
    }
    fragment float4 quadF(QOut i [[stage_in]], constant MU &u [[buffer(1)]], texture2d<float> tex [[texture(0)]]) {
        uint2 p = uint2(i.pos.xy) - uint2(u.rect.xy);
        return tex.read(p);
    }
    // The full map (M2b): the cached map texture over the dimmed flight. Its background lets a little of the flight through
    // (alpha u.widthPx); the roads and everything else are opaque. u.color is the palette's background.
    fragment float4 quadFadeF(QOut i [[stage_in]], constant MU &u [[buffer(1)]], texture2d<float> tex [[texture(0)]]) {
        uint2 p = uint2(i.pos.xy) - uint2(u.rect.xy);
        float4 c = tex.read(p);
        float3 d = abs(c.rgb - u.color.rgb);
        float a = max(max(d.r, d.g), d.b) < 0.02 ? u.widthPx : 1.0;
        return float4(c.rgb, a);
    }
    // The paused flight's frame, scaled into u.rect: each pixel takes an n x n box of the frame (n = frame width / rect width).
    // The box's mean is doubled and its brightest texel kept at three quarters, so one-pixel lines stay visible when shrunk.
    // u.widthPx is the brightness (the dimmed flight behind the full map is drawn the same way at n = 1).
    fragment float4 imageF(QOut i [[stage_in]], constant MU &u [[buffer(1)]], texture2d<float> tex [[texture(0)]]) {
        float2 size = float2(tex.get_width(), tex.get_height());
        float2 uv = (i.pos.xy - u.rect.xy) / u.rect.zw;
        int n = int(clamp(round(size.x / u.rect.z), 1.0, 8.0));
        int2 origin = int2(floor(uv * size)) - int2(n / 2);
        int2 top = int2(size) - 1;
        float3 sum = float3(0.0), brightest = float3(0.0);
        for (int y = 0; y < n; y++) {
            for (int x = 0; x < n; x++) {
                float3 c = tex.read(uint2(clamp(origin + int2(x, y), int2(0), top))).rgb;
                sum += c;
                brightest = max(brightest, c);
            }
        }
        float3 c = n > 1 ? max(min(sum / float(n * n) * 2.0, float3(1.0)), brightest * 0.75) : sum;
        return float4(c * u.widthPx, 1.0);
    }
    struct DotOut { float4 pos [[position]]; float2 local; float r; };
    vertex DotOut dotV(uint vid [[vertex_id]], uint iid [[instance_id]], const device float4 *d [[buffer(0)]], constant MU &u [[buffer(1)]]) {
        const float2 corner[6] = { {-1,-1},{1,-1},{-1,1},{-1,1},{1,-1},{1,1} };
        float4 q = d[iid];
        float2 local = corner[vid] * q.z;
        float2 pix = q.xy + local;
        DotOut o;
        o.pos = float4(pix.x / u.viewport.x * 2.0 - 1.0, 1.0 - pix.y / u.viewport.y * 2.0, 0.0, 1.0);
        o.local = local;
        o.r = q.z;
        return o;
    }
    fragment float4 dotF(DotOut i [[stage_in]], constant MU &u [[buffer(1)]]) {
        if (length(i.local) > i.r) discard_fragment();
        return u.color;
    }
    """
}

/// Uniforms for one map draw. Field order and types match `struct MU` in `CornerMapShaders.source`.
struct MapUniforms {
    var viewport: SIMD2<Float>
    var offset: SIMD2<Float>
    var slope: SIMD2<Float>
    var color: SIMD4<Float>
    var widthPx: Float
    var dashOn: Float
    var dashPeriod: Float
    var along: Float
    var rect: SIMD4<Float>
}

/// What the background pass reads from labels.json (format 2): the places for the near view's names, the shared borders
/// as polylines in metres, and the same borders as segments for the casing. Empty for format 1 packages.
struct MapExtras: Sendable {
    var places: PlaceIndex
    var borders: [[SIMD2<Double>]]
    var segments: [SIMD4<Float>]
    /// The home place's districts and the home place's name, for the big whole view's names (C2 round 2).
    var districts: [DistrictPoint] = []
    var home: String?
}

/// What a terrain package's map draws, prepared off the main thread: the contour and index lines as segments in metres
/// (east, north, east, north) and the E0 dots as (east, north, size). Built once from the memory-mapped files; the map
/// keeps these arrays (a few MB) and nothing else of the files.
public struct TerrainMapData: Sendable {
    public var contour: [SIMD4<Float>] = []
    public var index: [SIMD4<Float>] = []
    /// East, north, size (0...1, the height over the map's highest ground).
    public var dots: [SIMD3<Float>] = []

    public init() {}

    /// Reads the terrain lines (by the manifest's `terrainLines`: "contour", "index") from lines.bin and the dots from
    /// mappoints.bin. lines.bin is x = east, y = up, z = -north, 24 bytes a segment; mappoints.bin is x, y, z, size, 16 bytes a point.
    static func read(_ city: CityPackage) -> TerrainMapData {
        var data = TerrainMapData()
        func segments(_ group: Manifest.LineGroupRange) -> [SIMD4<Float>] {
            var out: [SIMD4<Float>] = []
            out.reserveCapacity(group.count)
            city.lines.withUnsafeBytes { raw in
                for i in group.first..<(group.first + group.count) {
                    let o = i * 24
                    guard o + 24 <= raw.count else { break }
                    let ax = raw.loadUnaligned(fromByteOffset: o, as: Float.self)
                    let az = raw.loadUnaligned(fromByteOffset: o + 8, as: Float.self)
                    let bx = raw.loadUnaligned(fromByteOffset: o + 12, as: Float.self)
                    let bz = raw.loadUnaligned(fromByteOffset: o + 20, as: Float.self)
                    out.append(SIMD4(ax, -az, bx, -bz))
                }
            }
            return out
        }
        let groups = city.manifest.terrainLines ?? []
        if let g = groups.first(where: { $0.name == "contour" }) { data.contour = segments(g) }
        if let g = groups.first(where: { $0.name == "index" }) { data.index = segments(g) }
        if let points = city.mapPoints {
            let n = points.count / 16
            data.dots.reserveCapacity(n)
            points.withUnsafeBytes { raw in
                for i in 0..<n {
                    let o = i * 16
                    data.dots.append(SIMD3(raw.loadUnaligned(fromByteOffset: o, as: Float.self),
                                           -raw.loadUnaligned(fromByteOffset: o + 8, as: Float.self),
                                           raw.loadUnaligned(fromByteOffset: o + 12, as: Float.self)))
                }
            }
        }
        return data
    }

    /// The dots drawn into a texture of `size` pixels through `projection`: (x, y, radius) in pixels for the dots inside it,
    /// thinned evenly when more than `capacity` are inside. `scale` is the map's point scale.
    static func dotInstances(_ dots: [SIMD3<Float>], projection: CornerMapProjection, size: CGSize, scale: Double, capacity: Int) -> [SIMD4<Float>] {
        let radii = [TerrainStyle.mapDotSmallDiameterPt, TerrainStyle.mapDotMediumDiameterPt, TerrainStyle.mapDotLargeDiameterPt]
            .map { Float(Double($0) * scale / 2) }
        var inside: [SIMD4<Float>] = []
        inside.reserveCapacity(min(dots.count, capacity))
        for d in dots {
            let p = projection.point(east: Double(d.x), north: Double(d.y))
            let step = d.z < TerrainStyle.dotSmallBelow ? 0 : (d.z < TerrainStyle.dotMediumBelow ? 1 : 2)
            let r = radii[step]
            guard p.x >= -Double(r), p.y >= -Double(r), p.x <= size.width + Double(r), p.y <= size.height + Double(r) else { continue }
            inside.append(SIMD4(Float(p.x), Float(p.y), r, 0))
        }
        guard inside.count > capacity else { return inside }
        let stride = Double(inside.count) / Double(capacity)
        return (0..<capacity).map { inside[Int(Double($0) * stride)] }
    }
}

/// The water prepared off the main thread: the features kept in the whole view and in the near view, the labels' extras,
/// and the prefault of the road file's pages (so the first texture build does not wait on the disk).
private final class MapPrep: @unchecked Sendable {
    private let lock = NSLock()
    private var whole: [SIMD4<Float>] = []
    private var near: [SIMD4<Float>] = []
    private var extras = MapExtras(places: PlaceIndex(places: []), borders: [], segments: [])
    private var finished = false
    private var sink: UInt8 = 0
    private var terrain: TerrainMapData?

    /// A terrain package's map data, stored just before `store` (which marks the work finished).
    func storeTerrain(_ data: TerrainMapData) {
        lock.lock()
        terrain = data
        lock.unlock()
    }

    /// The terrain map data once the background work is done, else nil (always nil for a city).
    func terrainResult() -> TerrainMapData? {
        lock.lock()
        defer { lock.unlock() }
        return finished ? terrain : nil
    }

    func store(whole: [SIMD4<Float>], near: [SIMD4<Float>], sink: UInt8, extras: MapExtras) {
        lock.lock()
        self.whole = whole
        self.near = near
        self.extras = extras
        self.sink = sink
        finished = true
        lock.unlock()
    }

    /// The prepared data once the background work is done, else nil.
    func result() -> (whole: [SIMD4<Float>], near: [SIMD4<Float>], extras: MapExtras)? {
        lock.lock()
        defer { lock.unlock() }
        return finished ? (whole, near, extras) : nil
    }
}

/// The corner map's Metal side. The map texture is built inside the frame's own command buffer, once its data is ready
/// (never a wait on the GPU on the main thread); until then only the border and the overlay show. Each frame draws the
/// texture, the border, the route with its casing, and the aircraft marker last.
final class CornerMapRenderer {
    /// Overlay draws per frame: texture, route casing, route dash, border, aircraft outline, aircraft ink, way-back casing,
    /// way-back dash, and at full size the dimmed flight behind the map and the preview's frame.
    private static let overlayDraws = 10
    /// The full map's background lets this share of the dimmed flight through (M2b).
    static let fullBackgroundOpacity: Float = 0.86
    /// How bright the flight behind the full map is drawn, before the map's background covers it.
    static let fullDimBrightness: Float = 0.35
    /// Draws in one texture pass: water, up to three road tiers, the border casing and the border dots.
    private static let passDraws = 6
    /// Dots a slot's buffer holds (Cook County's shared borders give about 1,700 in the whole view).
    static let dotCapacity = 32_768
    /// Segments the per-frame overlay buffer holds: route, aircraft, border.
    static let overlayCapacity = 60_000

    /// Map texture builds so far.
    private(set) var rebuilds = 0
    /// Main-thread CPU time of the last texture encode (the encode only, not the GPU).
    private(set) var lastEncodeMs = 0.0
    /// Milliseconds from the map being asked for to its texture first being encoded, for the latest request.
    private(set) var lastReadyMs: Double?

    var mode: CornerMapMode = .off {
        didSet {
            if mode.isOn, !oldValue.isOn { requestedAt = CACurrentMediaTime(); lastReadyMs = nil }
        }
    }
    /// The corner's size (Shift-Tab). A change gives the build key a new width, so the texture is rebuilt at the new size.
    var size: CornerMapSize = .small

    private var roads: MapRoads?
    private var roadBuffer: MTLBuffer?
    /// Road buffers replaced by `reloadRoads` (none in practice: the app reloads only a map that had no road file). Kept so
    /// that frames still in flight can read them.
    private var retiredRoadBuffers: [MTLBuffer] = []
    private let extent: MapBox
    private let prep: MapPrep
    /// A terrain package (TM2b): the map draws contours, index lines and the E0 dots, and no roads, water or names.
    private let isTerrain: Bool
    private var terrainBuffers: (contour: MTLBuffer?, index: MTLBuffer?) = (nil, nil)
    private var terrainCounts: (contour: Int, index: Int) = (0, 0)
    private var terrainDots: [SIMD3<Float>] = []
    private var terrainAttached = false
    private var waterBuffers: (whole: MTLBuffer?, near: MTLBuffer?) = (nil, nil)
    private var waterCounts: (whole: Int, near: Int) = (0, 0)
    private var waterAttached = false
    /// The shared borders' segments (the casing) and their count, attached with the water.
    private var borderBuffer: MTLBuffer?
    private var borderCount = 0
    /// The place names: the key they were laid out for, the names placed, and the text runs drawn this frame.
    private var namesKey: BuildKey?
    /// The layers the names were laid out for (L1): a flipped town or neighbourhood switch lays them out again.
    private var namesLayers = MapLayers()
    private var placedNames: [PlacedName] = []
    /// The owner's own landmarks (P1b) and what the names were last laid out with: the list, whether they show, and whether the
    /// places were ready. A change lays the names out again.
    private var ownLandmarks: [OwnLandmark] = []
    var ownLandmarkList: [OwnLandmark] { ownLandmarks }
    private var namesOwn = NamesOwn()
    private struct NamesOwn: Equatable {
        var landmarks: [OwnLandmark] = []
        var extrasReady = false
    }

    /// Sets the open map's own landmarks, shown as names when the Landmarks switch is on (the same views as place names).
    func setOwnLandmarks(_ landmarks: [OwnLandmark]) {
        if landmarks != ownLandmarks { ownLandmarks = landmarks }
    }
    /// The place name runs for this frame: the near view, and the whole view with borders at the big size (`showsNames`).
    /// The renderer draws them with the HUD's text.
    private(set) var nameRuns: [TextRun] = []
    /// The click-to-fly plan's points (east, north), set by the app each frame: a numbered ring at each, and dashed legs from
    /// the aircraft through them. Empty draws nothing. `planRuns` are the numbers, drawn with the HUD's text.
    var plan = CornerMapPlan.Draw.empty
    private(set) var planRuns: [TextRun] = []
    /// Where the map is drawn this frame, for a click: the projection, the corner's rectangle and the scale (nil when off).
    /// Set by `prepare`; the click reads what the last frame drew.
    private(set) var pickGeometry: (projection: CornerMapProjection, rect: CGRect, scale: Double)?
    /// The flight's preview at full size (set by `prepare`), else nil. Names and plan numbers under it are left out.
    private(set) var preview: FullMapPreview?

    private let device: MTLDevice
    private let residency: MTLResidencySet
    private let segTexturePipeline: MTLRenderPipelineState
    private let segPipeline: MTLRenderPipelineState
    private let quadPipeline: MTLRenderPipelineState
    private let quadFadePipeline: MTLRenderPipelineState
    private let imagePipeline: MTLRenderPipelineState
    private let dotPipeline: MTLRenderPipelineState
    private let depthNone: MTLDepthStencilState
    /// One map texture and built key per frame slot. A slot's texture is written only when that slot's previous frame
    /// has finished (the renderer's in-flight limit), so no frame reads a texture another frame is writing.
    private var textures: [MTLTexture?]
    private var builtKeys: [BuildKey?]
    private var pendingKey: BuildKey?
    private var requestedAt: Double?
    private var near: NearWindow?

    private struct Slot {
        let instances: MTLBuffer
        /// The border dots of this slot's texture, written when the texture is encoded.
        let dots: MTLBuffer
        let overlayUniforms: [MTLBuffer]
        let overlayTables: [MTL4ArgumentTable]
        let passUniforms: [MTLBuffer]
        let passTables: [MTL4ArgumentTable]
    }
    private let slots: [Slot]

    private var routeSegments: [SIMD4<Float>] = []
    private var routeSpacing = 10.0
    private var routeKey: (count: Int, first: SIMD2<Double>, last: SIMD2<Double>)?

    /// Allocations the renderer's residency set must hold at start.
    var allocations: [MTLAllocation] {
        var list: [MTLAllocation] = []
        if let roadBuffer { list.append(roadBuffer) }
        for slot in slots {
            list.append(slot.instances)
            list.append(slot.dots)
            list += slot.overlayUniforms
            list += slot.passUniforms
        }
        return list
    }

    private struct BuildKey: Equatable {
        var mode: CornerMapMode
        /// The borders switch (L1): the texture holds the borders, so flipping it rebuilds the texture.
        var borders: Bool
        var box: MapBox
        var width: Int
        var height: Int
        var scale: Double
        var line: SIMD3<Float>
        var background: SIMD3<Float>
    }

    init(device: MTLDevice, queue: MTL4CommandQueue, residency: MTLResidencySet, city: CityPackage,
         compiler: MTL4Compiler, framesInFlight: Int) throws {
        self.device = device
        self.residency = residency
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: CornerMapShaders.source, options: nil)
        } catch {
            throw RenderError.shaderCompile("corner map: \(error)")
        }
        let map = try city.mapRoads()
        roads = map
        roadBuffer = try map.map { try Renderer.sharedBuffer($0.data, device: device) }
        extent = MapBox(extent: city.manifest.extentM)
        isTerrain = city.isTerrain

        // The water and the road pages are prepared on a background queue. Nothing waits for it on the main thread.
        let prep = MapPrep()
        self.prep = prep
        let box = extent
        let roadData = map?.data
        if city.isTerrain {
            // A terrain package: its own arrays, built on a thread of their own and handed over like the water. No water, roads
            // or labels. A dedicated thread, not the shared utility queue, so a busy process (the full test run) whose GCD pool
            // is taken by blocked work cannot hold the map back for minutes.
            let thread = Thread {
                prep.storeTerrain(TerrainMapData.read(city))
                prep.store(whole: [], near: [], sink: 0, extras: MapExtras(places: PlaceIndex(places: []), borders: [], segments: []))
            }
            thread.qualityOfService = .utility
            thread.name = "gullfire-terrain-map"
            thread.start()
        }
        DispatchQueue.global(qos: .utility).async {
            if city.isTerrain { return }
            var sink: UInt8 = 0
            if let roadData {
                roadData.withUnsafeBytes { raw in
                    var i = 0
                    while i < raw.count { sink &+= raw[i]; i += 16_384 }
                }
            }
            let water = city.manifest.lineGroups[LineGroup.water.rawValue]
            var segments: [SIMD4<Float>] = []
            segments.reserveCapacity(water.count)
            city.lines.withUnsafeBytes { raw in
                for i in water.first..<(water.first + water.count) {
                    let o = i * 24
                    let ax = raw.loadUnaligned(fromByteOffset: o, as: Float.self)
                    let az = raw.loadUnaligned(fromByteOffset: o + 8, as: Float.self)
                    let bx = raw.loadUnaligned(fromByteOffset: o + 12, as: Float.self)
                    let bz = raw.loadUnaligned(fromByteOffset: o + 20, as: Float.self)
                    segments.append(SIMD4(ax, -az, bx, -bz))
                }
            }
            let wholeSpan = max(box.width, box.height)
            let whole = CornerMapWater.keepLarge(segments, minDimension: CornerMapStyle.waterWholeShare * wholeSpan)
            let near = CornerMapWater.keepLarge(segments, minDimension: CornerMapStyle.waterNearShare * NearWindow.span)
            if ProcessInfo.processInfo.environment["GULLFIRE_MAP_LOG"] == "1" {
                let sizes = CornerMapWater.featureSizes(segments)
                let biggest = sizes.max() ?? 0
                let features = Set(sizes.map { Int($0.rounded()) }).count
                print(String(format: "gullfire-map: water %d segments, %d sizes, kept whole %d near %d, biggest feature %.0f m, whole threshold %.0f m",
                             segments.count, features, whole.count, near.count, biggest, CornerMapStyle.waterWholeShare * wholeSpan))
            }
            // The labels' places and shared borders (format 2). A package without them gets empty extras.
            var extras = MapExtras(places: PlaceIndex(places: []), borders: [], segments: [])
            if let labels = try? city.labels() {
                extras.places = PlaceIndex(places: labels.places.map(PlaceShape.init))
                extras.districts = DistrictPoint.of(labels)
                extras.home = labels.home
                extras.borders = labels.borders.map { flat in
                    stride(from: 0, to: flat.count - 1, by: 2).map { SIMD2(flat[$0], flat[$0 + 1]) }
                }
                extras.segments = extras.borders.flatMap { line in
                    zip(line, line.dropFirst()).map { SIMD4(Float($0.x), Float($0.y), Float($1.x), Float($1.y)) }
                }
            }
            prep.store(whole: whole, near: near, sink: sink, extras: extras)
        }

        func function(_ name: String) -> MTL4LibraryFunctionDescriptor {
            let f = MTL4LibraryFunctionDescriptor()
            f.name = name
            f.library = library
            return f
        }
        func pipeline(_ vertex: String, _ fragment: String, samples: Int, blend: Bool = false) throws -> MTLRenderPipelineState {
            let d = MTL4RenderPipelineDescriptor()
            d.vertexFunctionDescriptor = function(vertex)
            d.fragmentFunctionDescriptor = function(fragment)
            d.rasterSampleCount = samples
            let colour = d.colorAttachments[0]!
            colour.pixelFormat = .bgra8Unorm
            if blend {
                colour.blendingState = .enabled
                colour.sourceRGBBlendFactor = .sourceAlpha
                colour.destinationRGBBlendFactor = .oneMinusSourceAlpha
                colour.sourceAlphaBlendFactor = .one
                colour.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            } else {
                colour.blendingState = .disabled
            }
            return try compiler.makeRenderPipelineState(descriptor: d)
        }
        segTexturePipeline = try pipeline("segV", "segF", samples: 1)
        segPipeline = try pipeline("segV", "segF", samples: OffscreenTarget.sampleCount)
        quadPipeline = try pipeline("quadV", "quadF", samples: OffscreenTarget.sampleCount)
        quadFadePipeline = try pipeline("quadV", "quadFadeF", samples: OffscreenTarget.sampleCount, blend: true)
        imagePipeline = try pipeline("quadV", "imageF", samples: OffscreenTarget.sampleCount)
        dotPipeline = try pipeline("dotV", "dotF", samples: 1)

        let depth = MTLDepthStencilDescriptor()
        depth.depthCompareFunction = .always
        depth.isDepthWriteEnabled = false
        guard let none = device.makeDepthStencilState(descriptor: depth) else {
            throw RenderError.gpu("could not create the map's depth state")
        }
        depthNone = none

        let tableDescriptor = MTL4ArgumentTableDescriptor()
        tableDescriptor.maxBufferBindCount = 2
        tableDescriptor.maxTextureBindCount = 1
        func uniformBuffer() throws -> MTLBuffer {
            guard let b = device.makeBuffer(length: MemoryLayout<MapUniforms>.stride, options: .storageModeShared) else {
                throw RenderError.gpu("could not create a map uniform buffer")
            }
            return b
        }
        var built: [Slot] = []
        for _ in 0..<framesInFlight {
            guard let instances = device.makeBuffer(length: Self.overlayCapacity * 16, options: .storageModeShared) else {
                throw RenderError.gpu("could not create the map's overlay buffer")
            }
            var oU: [MTLBuffer] = [], oT: [MTL4ArgumentTable] = []
            for _ in 0..<Self.overlayDraws { oU.append(try uniformBuffer()); oT.append(try device.makeArgumentTable(descriptor: tableDescriptor)) }
            var pU: [MTLBuffer] = [], pT: [MTL4ArgumentTable] = []
            for _ in 0..<Self.passDraws { pU.append(try uniformBuffer()); pT.append(try device.makeArgumentTable(descriptor: tableDescriptor)) }
            guard let dots = device.makeBuffer(length: Self.dotCapacity * 16, options: .storageModeShared) else {
                throw RenderError.gpu("could not create the map's border buffer")
            }
            built.append(Slot(instances: instances, dots: dots, overlayUniforms: oU, overlayTables: oT,
                              passUniforms: pU, passTables: pT))
        }
        slots = built
        textures = Array(repeating: nil, count: framesInFlight)
        builtKeys = Array(repeating: nil, count: framesInFlight)
    }

    /// Called every frame before the frame's commands: the mode's key, the near window, the route, and the aircraft's
    /// position. It never waits and never encodes; `encodeTexture` does that inside the frame.
    func prepare(drawableWidth: Int, drawableHeight: Int, palette: Palette, aircraft: AircraftPose?, route: Route?) {
        guard mode.isOn else { return }
        let scale = CornerMapLayout.scale(drawableHeight: Double(drawableHeight))
        let rect = CornerMapLayout.rect(drawable: CGSize(width: drawableWidth, height: drawableHeight), scale: scale, size: size)
        preview = size == .full ? FullMapPreview.make(drawable: CGSize(width: drawableWidth, height: drawableHeight), scale: scale) : nil
        if let aircraft {
            near = (near ?? NearWindow(centreEast: aircraft.east, centreNorth: aircraft.north))
                .updated(east: aircraft.east, north: aircraft.north)
        } else if near == nil {
            near = NearWindow(centreEast: extent.minEast + extent.width / 2, centreNorth: extent.minNorth + extent.height / 2)
        }
        let box = mode == .near ? (near?.box ?? extent) : extent
        updateRoute(route)
        let key = BuildKey(mode: mode, borders: labels.mapLayers(mode: mode, size: size).borders, box: box,
                           width: Int(rect.width), height: Int(rect.height), scale: scale,
                           line: palette.line, background: palette.background)
        pendingKey = key
        updateNames(key: key, aircraft: aircraft, rect: rect)
        let projection = CornerMapProjection(box: box, in: rect)
        pickGeometry = (projection, rect, scale)
        updatePlanRuns(projection: projection, rect: rect, scale: scale, ink: palette.line)
    }

    /// The numbers of the plan's rings, each centred in its ring, for the points inside the map.
    private func updatePlanRuns(projection: CornerMapProjection, rect: CGRect, scale: Double, ink: SIMD3<Float>) {
        guard !plan.rings.isEmpty else { planRuns = []; return }
        let size = max(1, Int((CornerMapPlan.numberPt * scale).rounded()))
        let metrics = TextFont.metrics(pixelSize: size)
        planRuns = plan.rings.compactMap { ring in
            let c = projection.point(east: ring.point.x, north: ring.point.y)
            guard rect.contains(c), !(preview?.panel.contains(c) ?? false), !(covered?.contains(c) ?? false) else { return nil }
            let text = String(ring.number)
            return TextRun(text: text, x: Double(c.x) - metrics.advance * Double(text.count) / 2, y: Double(c.y) - metrics.lineHeight / 2,
                           pixelSize: size, ink: ink, opacity: 1, plate: TextPlate(colour: .zero, alpha: 1, padding: 2 * scale))
        }
    }

    /// `GULLFIRE_MAP_NAMES=0`: no place names, for the frame-time comparison (C2's check). Debug builds only.
    static let namesOffForMeasurement: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.environment["GULLFIRE_MAP_NAMES"] == "0"
        #else
        false
        #endif
    }()

    /// The pixel size of a district's name at a scale.
    static func districtSize(scale: Double) -> Int { max(1, Int((PlaceNames.districtTextPt * scale).rounded())) }

    /// The pixel size of the place names at a scale.
    static func nameSize(scale: Double) -> Int { max(1, Int((PlaceNames.textPt * scale).rounded())) }

    /// A panel drawn over the map this frame (the L panel, L1), in drawable pixels: names and plan numbers under it are left out,
    /// as under the full map's preview. Set by the app; nil for none.
    var covered: CGRect?

    /// The label switches (L1), set by the app: which names and whether the borders are drawn (`LabelSwitches.mapLayers`).
    var labels = LabelSwitches.firstLaunch

    /// Whether a mode at a size can draw place names: the near view at every size (1.4), and the whole view at the big and full
    /// sizes (C2). The small map's whole view stays as 1.4 had it. The switches then decide which names (`mapLayers`).
    static func showsNames(mode: CornerMapMode, size: CornerMapSize) -> Bool {
        mode == .near || (mode == .whole && size != .small)
    }

    /// The own landmarks a view shows as names (P1b): all of them when the Landmarks switch is on and the view draws names at all
    /// (`showsNames`), else none.
    static func shownOwnLandmarks(_ list: [OwnLandmark], labels: LabelSwitches, mode: CornerMapMode, size: CornerMapSize) -> [OwnLandmark] {
        labels.landmarks && showsNames(mode: mode, size: size) ? list : []
    }

    /// What the whole view's name layout is given (L1): the town switch decides the places, the neighbourhood switch the
    /// districts. Without towns the districts are laid out alone, in all the room.
    static func wholeNameInputs(layers: MapLayers, places: PlaceIndex, districts: [DistrictPoint]) -> (places: PlaceIndex, districts: [DistrictPoint]) {
        (layers.towns ? places : PlaceIndex(places: []), layers.districts ? districts : [])
    }

    /// The place names of the near view and of the big whole view with borders. They are laid out again when the key changes
    /// (a recentre or a new size), from the places once they are prepared; the names under the aircraft's marker and the
    /// plan's rings are left out, every frame. Main thread. `GULLFIRE_MAP_NAMES=0` turns them off (measurement only).
    private func updateNames(key: BuildKey, aircraft: AircraftPose?, rect: CGRect) {
        let layers = labels.mapLayers(mode: key.mode, size: size)
        let own = Self.shownOwnLandmarks(ownLandmarks, labels: labels, mode: key.mode, size: size)
        let extras = prep.result()?.extras
        guard Self.showsNames(mode: key.mode, size: size), layers.names || !own.isEmpty, !Self.namesOffForMeasurement,
              !(extras?.places.places.isEmpty ?? true) || !own.isEmpty else {
            nameRuns = []
            namesKey = nil
            return
        }
        let places = layers.towns || layers.districts ? extras?.places ?? PlaceIndex(places: []) : PlaceIndex(places: [])
        let ownState = NamesOwn(landmarks: own, extrasReady: extras != nil)
        let scale = key.scale
        let proj = CornerMapProjection(box: key.box, in: rect)
        var square: CGRect?
        if let aircraft {
            let c = proj.point(east: aircraft.east, north: aircraft.north)
            let r = (CornerMapStyle.ringRadiusPt + CornerMapStyle.aircraftLinePt / 2 + CornerMapStyle.aircraftOutlinePt) * scale
            square = CGRect(x: Double(c.x) - r, y: Double(c.y) - r, width: 2 * r, height: 2 * r)
        }
        // The plan's rings, as squares: a name under one is hidden as under the aircraft.
        let planRing = (CornerMapPlan.ringRadiusPt + 2) * scale
        let marks = [square, preview?.panel, covered].compactMap { $0 } + plan.rings.map { ring in
            let c = proj.point(east: ring.point.x, north: ring.point.y)
            return CGRect(x: Double(c.x) - planRing, y: Double(c.y) - planRing, width: 2 * planRing, height: 2 * planRing)
        }
        if namesKey != key || namesLayers != layers || namesOwn != ownState, key.mode != .near {
            namesKey = key
            namesLayers = layers
            namesOwn = ownState
            let ownNames = PlaceNames.ownLayout(own, window: key.box, projection: proj, rect: rect,
                                                metrics: TextFont.metrics(pixelSize: Self.nameSize(scale: scale)),
                                                padding: PlaceNames.platePt * scale)
            let avoiding = ownNames.map(\.plate)
            let metrics = TextFont.metrics(pixelSize: Self.nameSize(scale: scale))
            let layoutStart = CACurrentMediaTime()
            let inputs = Self.wholeNameInputs(layers: layers, places: places, districts: extras?.districts ?? [])
            placedNames = ownNames + PlaceNames.wholeLayout(index: inputs.places, window: key.box,
                                                 projection: proj, rect: rect, metrics: metrics,
                                                 padding: PlaceNames.platePt * scale,
                                                 districts: inputs.districts, home: extras?.home,
                                                 districtMetrics: TextFont.metrics(pixelSize: Self.districtSize(scale: scale)),
                                                 avoiding: avoiding)
            #if DEBUG
            if ProcessInfo.processInfo.environment["GULLFIRE_MAP_LOG"] == "1" {
                let districts = placedNames.filter(\.isDistrict).count
                print(String(format: "gullfire-map: whole names layout %.3f ms, %d towns, %d districts",
                             (CACurrentMediaTime() - layoutStart) * 1000, placedNames.count - districts, districts))
            }
            #endif
        } else if namesKey != key || namesLayers != layers || namesOwn != ownState {
            namesKey = key
            namesLayers = layers
            namesOwn = ownState
            let ownNames = PlaceNames.ownLayout(own, window: key.box, projection: proj, rect: rect,
                                                metrics: TextFont.metrics(pixelSize: Self.nameSize(scale: scale)),
                                                padding: PlaceNames.platePt * scale)
            let reference = aircraft.map { SIMD2($0.east, $0.north) }
                ?? SIMD2(key.box.minEast + key.box.width / 2, key.box.minNorth + key.box.height / 2)
            let metrics = TextFont.metrics(pixelSize: Self.nameSize(scale: scale))
            let layoutStart = CACurrentMediaTime()
            placedNames = ownNames + PlaceNames.layout(index: layers.towns ? places : PlaceIndex(places: []), window: key.box,
                                                       reference: reference, projection: proj, rect: rect, metrics: metrics,
                                                       padding: PlaceNames.platePt * scale, aircraftSquare: square,
                                                       avoiding: ownNames.map(\.plate))
            if ProcessInfo.processInfo.environment["GULLFIRE_MAP_LOG"] == "1" {
                print(String(format: "gullfire-map: names layout %.3f ms, %d names", (CACurrentMediaTime() - layoutStart) * 1000,
                             placedNames.count))
            }
        }
        nameRuns = placedNames.compactMap { name in
            if PlaceNames.hidden(name, by: marks) { return nil }
            // A district's name is smaller and dimmer than a town's (size and brightness, never colour alone).
            return TextRun(text: name.text, x: Double(name.textOrigin.x), y: Double(name.textOrigin.y),
                           pixelSize: name.isDistrict ? Self.districtSize(scale: scale) : Self.nameSize(scale: scale),
                           ink: key.line * (name.isDistrict ? 0.65 : 0.9), opacity: 1,
                           plate: TextPlate(colour: .zero, alpha: 1, padding: PlaceNames.platePt * scale))
        }
    }

    /// Takes the roads of a package whose `map.bin` was written after the renderer started (automatic names, 1.4 D8).
    /// Replaces the road buffer in the residency set and rebuilds the texture on the next frame. Main thread only.
    func reloadRoads(_ map: MapRoads) throws {
        let buffer = try Renderer.sharedBuffer(map.data, device: device)
        if let old = roadBuffer {
            residency.removeAllocations([old])
            retiredRoadBuffers.append(old)
        }
        residency.addAllocations([buffer])
        residency.commit()
        roads = map
        roadBuffer = buffer
        builtKeys = Array(repeating: nil, count: builtKeys.count)
    }

    private func updateRoute(_ route: Route?) {
        guard let route, route.samples.count >= 2 else {
            routeSegments = []
            routeKey = nil
            return
        }
        let first = SIMD2(route.samples[0].east, route.samples[0].north)
        let last = SIMD2(route.samples[route.samples.count - 1].east, route.samples[route.samples.count - 1].north)
        let key = (count: route.samples.count, first: first, last: last)
        if let routeKey, routeKey == key, routeSpacing == route.spacing { return }
        routeKey = key
        routeSpacing = route.spacing
        let segments = CornerMapRoute.segments(east: route.samples.map(\.east), north: route.samples.map(\.north),
                                               spacing: route.spacing)
        routeSegments = Array(segments.prefix(Self.overlayCapacity - 64))
    }

    /// Encodes the texture pass into the frame's command buffer, when the pending key differs from the built one and the
    /// data is ready. Called inside the frame's commands, before its main pass. Returns true when it encoded a pass.
    @discardableResult
    func encodeTexture(commands: MTL4CommandBuffer, slot index: Int, palette: Palette) -> Bool {
        let si = index % slots.count
        if isTerrain { return encodeTerrainTexture(commands: commands, slot: index, palette: palette) }
        guard mode.isOn, let key = pendingKey, key != builtKeys[si], let roads, let roadBuffer else { return false }
        guard let prepared = prep.result() else { return false }
        let start = CACurrentMediaTime()
        if textures[si] == nil || textures[si]!.width != key.width || textures[si]!.height != key.height {
            // Every slot's texture is made here, in one residency commit, so the next slot's first build does no work.
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: key.width, height: key.height,
                                                             mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            var added: [MTLAllocation] = []
            var removed: [MTLAllocation] = []
            for j in textures.indices where textures[j]?.width != key.width || textures[j]?.height != key.height {
                guard let made = device.makeTexture(descriptor: d) else { return false }
                if let old = textures[j] { removed.append(old) }
                textures[j] = made
                added.append(made)
            }
            if !removed.isEmpty { residency.removeAllocations(removed) }
            residency.addAllocations(added)
            residency.commit()
        }
        guard let target = textures[si] else { return false }
        if !waterAttached {
            // The water buffers are made once, on the main thread, from the prepared arrays (a copy of a few MB).
            func make(_ a: [SIMD4<Float>]) -> MTLBuffer? {
                a.isEmpty ? nil : a.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
            }
            waterBuffers = (make(prepared.whole), make(prepared.near))
            waterCounts = (prepared.whole.count, prepared.near.count)
            borderBuffer = make(prepared.extras.segments)
            borderCount = prepared.extras.segments.count
            let list = [waterBuffers.whole, waterBuffers.near, borderBuffer].compactMap { $0 }
            if !list.isEmpty { residency.addAllocations(list); residency.commit() }
            waterAttached = true
        }
        let water = key.mode == .near ? (waterBuffers.near, waterCounts.near) : (waterBuffers.whole, waterCounts.whole)

        let local = CGRect(x: 0, y: 0, width: key.width, height: key.height)
        let proj = CornerMapProjection(box: key.box, in: local)
        let affine = proj.affine
        let scale = key.scale
        let detail = CornerMapDetail.choose(for: key.mode, levels: roads.levels)

        // The border dots: placed in this texture's pixels, at the screen spacing of the map's style, into the slot's buffer.
        let style = CornerMapStyle.borderStyle(near: key.mode == .near, scale: scale)
        let borderLines = key.borders ? prepared.extras.borders : []
        let dots = BorderDots.instances(lines: borderLines, projection: proj, rect: local,
                                        spacing: style.spacing, radius: style.radius, capacity: Self.dotCapacity)
        let dotCount = dots.count
        let dotBuffer = slots[index % slots.count].dots
        if dotCount > 0 {
            dots.withUnsafeBytes { raw in
                dotBuffer.contents().copyMemory(from: raw.baseAddress!, byteCount: raw.count)
            }
        }

        let pass = MTL4RenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let bg = palette.background
        pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(bg.x), green: Double(bg.y), blue: Double(bg.z), alpha: 1)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.setRenderPipelineState(segTexturePipeline)
        let slot = slots[index % slots.count]
        var draw = 0
        func drawSegments(buffer: MTLBuffer, offset: Int, count: Int, width: Double, color: SIMD3<Float>,
                          dashOn: Double, dashPeriod: Double) {
            guard count > 0, draw < Self.passDraws else { return }
            let u = MapUniforms(viewport: SIMD2(Float(key.width), Float(key.height)), offset: affine.offset,
                                slope: affine.slope, color: SIMD4(color, 1), widthPx: Float(width),
                                dashOn: Float(dashOn), dashPeriod: Float(dashPeriod), along: 0, rect: .zero)
            slot.passUniforms[draw].contents().storeBytes(of: u, as: MapUniforms.self)
            let table = slot.passTables[draw]
            table.setAddress(buffer.gpuAddress + UInt64(offset), index: 0)
            table.setAddress(slot.passUniforms[draw].gpuAddress, index: 1)
            encoder.setArgumentTable(table, stages: [.vertex, .fragment])
            encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: count)
            draw += 1
        }
        let ink = palette.line
        // Diagnosis switches (measurement only): GULLFIRE_MAP_NO_WATER=1 and GULLFIRE_MAP_NO_ROADS=1 leave a layer out.
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        let noWater = env["GULLFIRE_MAP_NO_WATER"] == "1", noRoads = env["GULLFIRE_MAP_NO_ROADS"] == "1"
        #else
        let noWater = false, noRoads = false
        #endif
        func drawWater() {
            if !noWater, let buffer = water.0, water.1 > 0 {
                drawSegments(buffer: buffer, offset: 0, count: water.1, width: 2 * scale,
                             color: ink * Float(CornerMapStyle.waterBrightness),
                             dashOn: CornerMapStyle.waterDashOnPx, dashPeriod: CornerMapStyle.waterDashPeriodPx)
            }
        }
        // Diagnosis: GULLFIRE_MAP_WATER_LAST=1 draws the water after the roads.
        #if DEBUG
        let waterLast = env["GULLFIRE_MAP_WATER_LAST"] == "1"
        #else
        let waterLast = false
        #endif
        if !waterLast { drawWater() }
        if let detail, !noRoads {
            for tier in detail.tiers.reversed() {
                guard let range = roads.byteRange(level: detail.level, tiers: tier...tier) else { continue }
                drawSegments(buffer: roadBuffer, offset: range.lowerBound, count: range.count / 16,
                             width: CornerMapStyle.roadWidth(tier: tier, scale: scale),
                             color: ink * Float(CornerMapStyle.roadBrightness(tier: tier)), dashOn: 0, dashPeriod: 0)
            }
        }
        if waterLast { drawWater() }
        // The shared borders: the black casing, then the dots in the ink at full brightness, over the roads and water.
        if key.borders, borderCount > 0, let borderBuffer {
            drawSegments(buffer: borderBuffer, offset: 0, count: borderCount, width: style.casing,
                         color: SIMD3(0, 0, 0), dashOn: 0, dashPeriod: 0)
        }
        if dotCount > 0, draw < Self.passDraws {
            let u = MapUniforms(viewport: SIMD2(Float(key.width), Float(key.height)), offset: affine.offset,
                                slope: affine.slope, color: SIMD4(ink, 1), widthPx: 0, dashOn: 0, dashPeriod: 0,
                                along: 0, rect: .zero)
            slot.passUniforms[draw].contents().storeBytes(of: u, as: MapUniforms.self)
            let table = slot.passTables[draw]
            table.setAddress(dotBuffer.gpuAddress, index: 0)
            table.setAddress(slot.passUniforms[draw].gpuAddress, index: 1)
            encoder.setRenderPipelineState(dotPipeline)
            encoder.setArgumentTable(table, stages: [.vertex, .fragment])
            encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: dotCount)
            draw += 1
        }
        encoder.endEncoding()

        builtKeys[si] = key
        rebuilds += 1
        lastEncodeMs = (CACurrentMediaTime() - start) * 1000
        if lastReadyMs == nil, let requestedAt {
            lastReadyMs = (CACurrentMediaTime() - requestedAt) * 1000
        }
        if ProcessInfo.processInfo.environment["GULLFIRE_MAP_LOG"] == "1" {
            print(String(format: "gullfire-map: texture encoded %d, main thread %.2f ms, mode %@, %dx%d, borders %d dots %d", rebuilds,
                         lastEncodeMs, "\(key.mode)", key.width, key.height, borderCount, dotCount))
            if let lastReadyMs {
                print(String(format: "gullfire-map: ready after %.0f ms", lastReadyMs))
            }
        }
        return true
    }

    /// The terrain map's texture pass (TM2b): the contour lines, then the index lines over them, then the E0 dots, in the ink. The
    /// near view draws the same arrays through its own projection (the texture's edge clips them). Built when the key changes and
    /// the prepared arrays are ready, like the city's texture; nothing here reads a road, a water feature or a name.
    private func encodeTerrainTexture(commands: MTL4CommandBuffer, slot index: Int, palette: Palette) -> Bool {
        let si = index % slots.count
        guard mode.isOn, let key = pendingKey, key != builtKeys[si], let terrain = prep.terrainResult() else { return false }
        let start = CACurrentMediaTime()
        if textures[si] == nil || textures[si]!.width != key.width || textures[si]!.height != key.height {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: key.width, height: key.height,
                                                             mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            var added: [MTLAllocation] = []
            var removed: [MTLAllocation] = []
            for j in textures.indices where textures[j]?.width != key.width || textures[j]?.height != key.height {
                guard let made = device.makeTexture(descriptor: d) else { return false }
                if let old = textures[j] { removed.append(old) }
                textures[j] = made
                added.append(made)
            }
            if !removed.isEmpty { residency.removeAllocations(removed) }
            residency.addAllocations(added)
            residency.commit()
        }
        guard let target = textures[si] else { return false }
        if !terrainAttached {
            // The line buffers are made once, on the main thread, from the prepared arrays (a copy of a few MB).
            func make(_ a: [SIMD4<Float>]) -> MTLBuffer? {
                a.isEmpty ? nil : a.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
            }
            terrainBuffers = (make(terrain.contour), make(terrain.index))
            terrainCounts = (terrain.contour.count, terrain.index.count)
            terrainDots = terrain.dots
            let list = [terrainBuffers.contour, terrainBuffers.index].compactMap { $0 }
            if !list.isEmpty { residency.addAllocations(list); residency.commit() }
            terrainAttached = true
        }

        let local = CGRect(x: 0, y: 0, width: key.width, height: key.height)
        let proj = CornerMapProjection(box: key.box, in: local)
        let affine = proj.affine
        let scale = key.scale
        let ink = palette.line

        let dots = TerrainMapData.dotInstances(terrainDots, projection: proj, size: local.size, scale: scale,
                                               capacity: Self.dotCapacity)
        let dotBuffer = slots[si].dots
        if !dots.isEmpty {
            dots.withUnsafeBytes { raw in dotBuffer.contents().copyMemory(from: raw.baseAddress!, byteCount: raw.count) }
        }

        let pass = MTL4RenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let bg = palette.background
        pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(bg.x), green: Double(bg.y), blue: Double(bg.z), alpha: 1)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return false }
        let slot = slots[si]
        var draw = 0
        func drawMap(_ pipeline: MTLRenderPipelineState, buffer: MTLBuffer, count: Int, width: Float, color: SIMD3<Float>) {
            guard count > 0, draw < Self.passDraws else { return }
            let u = MapUniforms(viewport: SIMD2(Float(key.width), Float(key.height)), offset: affine.offset,
                                slope: affine.slope, color: SIMD4(color, 1), widthPx: width,
                                dashOn: 0, dashPeriod: 0, along: 0, rect: .zero)
            slot.passUniforms[draw].contents().storeBytes(of: u, as: MapUniforms.self)
            let table = slot.passTables[draw]
            table.setAddress(buffer.gpuAddress, index: 0)
            table.setAddress(slot.passUniforms[draw].gpuAddress, index: 1)
            encoder.setRenderPipelineState(pipeline)
            encoder.setArgumentTable(table, stages: [.vertex, .fragment])
            encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: count)
            draw += 1
        }
        // Dots first, so no line is hidden by one; then the contours, then the index lines over them.
        drawMap(dotPipeline, buffer: dotBuffer, count: dots.count, width: 0, color: ink * TerrainStyle.mapDotLightness)
        if let b = terrainBuffers.contour {
            drawMap(segTexturePipeline, buffer: b, count: terrainCounts.contour, width: TerrainStyle.mapContourWidthPt * Float(scale),
                    color: ink * TerrainStyle.mapContourLightness)
        }
        if let b = terrainBuffers.index {
            drawMap(segTexturePipeline, buffer: b, count: terrainCounts.index, width: TerrainStyle.mapIndexWidthPt * Float(scale),
                    color: ink * TerrainStyle.mapIndexLightness)
        }
        encoder.endEncoding()

        builtKeys[si] = key
        rebuilds += 1
        lastEncodeMs = (CACurrentMediaTime() - start) * 1000
        if lastReadyMs == nil, let requestedAt {
            lastReadyMs = (CACurrentMediaTime() - requestedAt) * 1000
        }
        return true
    }

    /// Encodes this frame's overlay into the frame's main pass: the texture (when current), the route with its casing, the
    /// border, and the aircraft marker last.
    func encodeOverlay(encoder: MTL4RenderCommandEncoder, slot index: Int, drawableWidth: Int, drawableHeight: Int,
                       palette: Palette, aircraft: AircraftPose?) {
        guard mode.isOn else { return }
        let scale = CornerMapLayout.scale(drawableHeight: Double(drawableHeight))
        let rect = CornerMapLayout.rect(drawable: CGSize(width: drawableWidth, height: drawableHeight), scale: scale, size: size)
        let box = pendingKey?.box ?? extent
        let proj = CornerMapProjection(box: box, in: rect)
        let frame = slots[index % slots.count]
        let viewport = SIMD2(Float(drawableWidth), Float(drawableHeight))
        let ink = palette.line
        let ptScale = Float(scale)
        let identity = (offset: SIMD2<Float>(0, 0), slope: SIMD2<Float>(1, 1))
        let world = proj.affine
        let rectVector = SIMD4(Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height))

        // The instance buffer: route, then the aircraft marker, then the border.
        let instances = frame.instances.contents().assumingMemoryBound(to: SIMD4<Float>.self)
        var count = 0
        for s in routeSegments { instances[count] = s; count += 1 }
        // The plan's dashed legs, from the aircraft through its points: the route's own draws take them (same casing, same dashes).
        // Cut into pieces of one route spacing, so the dash phase runs on as it does along a route.
        // A leg that cannot be flown has no dashes: it gets X marks instead, in the marker's ink line.
        var marker: [SIMD4<Float>] = []
        let trim = CornerMapPlan.ringRadiusPt * scale / proj.pixelsPerMetre
        for leg in plan.legs {
            let start: SIMD2<Double>
            if let from = leg.from { start = from } else if let aircraft { start = SIMD2(aircraft.east, aircraft.north) } else { continue }
            if leg.failed {
                let a = proj.point(east: start.x, north: start.y), b = proj.point(east: leg.to.x, north: leg.to.y)
                let pa = SIMD2(Double(a.x), Double(a.y)), pb = SIMD2(Double(b.x), Double(b.y))
                let full = simd_distance(pa, pb)
                guard full > 1e-6 else { continue }
                let ring = CornerMapPlan.ringRadiusPt * scale
                let d = (pb - pa) / full
                let from = leg.from == nil ? pa : pa + d * ring
                let to = pb - d * ring
                if simd_dot(to - from, d) > 0 {
                    marker += CornerMapPlan.crossSegments(from: from, to: to, every: CornerMapPlan.crossEveryPt * scale,
                                                          size: CornerMapPlan.crossSizePt * scale)
                }
                continue
            }
            let segs = CornerMapPlan.legSegments(from: start, to: leg.to, step: routeSpacing, trimStart: leg.from == nil ? 0 : trim, trimEnd: trim,
                                                 limit: Self.overlayCapacity - 64 - count)
            for s in segs { instances[count] = s; count += 1 }
        }
        let routeCount = count
        // The way back (join path or circling loop): thinner dashes, drawn after the legs, with its own casing.
        let joinStart = count
        for (a, b) in zip(plan.joinPath, plan.joinPath.dropFirst()) {
            for s in CornerMapPlan.legSegments(from: a, to: b, step: routeSpacing, limit: Self.overlayCapacity - 64 - count) {
                instances[count] = s; count += 1
            }
        }
        if let circle = plan.circle {
            let sides = 48
            for k in 0..<sides {
                let a0 = Double(k) / Double(sides) * 2 * .pi, a1 = Double(k + 1) / Double(sides) * 2 * .pi
                let p = circle.centre + SIMD2(sin(a0), cos(a0)) * circle.radius, q = circle.centre + SIMD2(sin(a1), cos(a1)) * circle.radius
                for s in CornerMapPlan.legSegments(from: p, to: q, step: routeSpacing, limit: Self.overlayCapacity - 64 - count) {
                    instances[count] = s; count += 1
                }
            }
        }
        let joinCount = count - joinStart
        if let aircraft {
            let p = proj.point(east: aircraft.east, north: aircraft.north)
            let f = SIMD2<Double>(sin(aircraft.heading), -cos(aircraft.heading))
            let side = SIMD2<Double>(-f.y, f.x)
            let c = SIMD2<Double>(Double(p.x), Double(p.y))
            let length = CornerMapStyle.chevronLengthPt * scale
            let half = CornerMapStyle.chevronWidthPt * scale / 2
            let nose = c + f * length * 0.5
            let tail = c - f * length * 0.5
            marker.append(seg(nose, tail + side * half))
            marker.append(seg(nose, tail - side * half))
            let r = CornerMapStyle.ringRadiusPt * scale
            for k in 0..<CornerMapStyle.ringSegments {
                let a0 = Double(k) / Double(CornerMapStyle.ringSegments) * 2 * .pi
                let a1 = Double(k + 1) / Double(CornerMapStyle.ringSegments) * 2 * .pi
                marker.append(seg(c + SIMD2(cos(a0), sin(a0)) * r, c + SIMD2(cos(a1), sin(a1)) * r))
            }
        }
        // The tick across the join path at J1, in pixels, in the marker's ink line.
        if plan.joinPath.count >= 2, let j1 = plan.joinPath.last, let j0 = plan.joinPath.dropLast().last {
            let a = proj.point(east: j0.x, north: j0.y), b = proj.point(east: j1.x, north: j1.y)
            let c = SIMD2<Double>(Double(b.x), Double(b.y))
            let d = c - SIMD2<Double>(Double(a.x), Double(a.y))
            let length = simd_length(d)
            if length > 1e-6 {
                let side = SIMD2(-d.y, d.x) / length * CornerMapStyle.joinTickHalfPt * scale
                marker.append(seg(c - side, c + side))
            }
        }
        // A ring at each plan point (the number inside it is a text run), in the aircraft marker's outlined ink line.
        let planRing = CornerMapPlan.ringRadiusPt * scale
        for ring in plan.rings {
            let pp = proj.point(east: ring.point.x, north: ring.point.y)
            let c = SIMD2<Double>(Double(pp.x), Double(pp.y))
            if ring.crossed { marker += CornerMapPlan.cross(at: c, half: planRing) }
            for k in 0..<CornerMapStyle.ringSegments {
                let a0 = Double(k) / Double(CornerMapStyle.ringSegments) * 2 * .pi
                let a1 = Double(k + 1) / Double(CornerMapStyle.ringSegments) * 2 * .pi
                marker.append(seg(c + SIMD2(cos(a0), sin(a0)) * planRing, c + SIMD2(cos(a1), sin(a1)) * planRing))
            }
        }
        let markerStart = count
        for s in marker where count < Self.overlayCapacity { instances[count] = s; count += 1 }
        let markerCount = count - markerStart
        let borderStart = count
        let x0 = Double(rect.minX), y0 = Double(rect.minY), x1 = Double(rect.maxX), y1 = Double(rect.maxY)
        let border = [seg(SIMD2(x0, y0), SIMD2(x1, y0)), seg(SIMD2(x1, y0), SIMD2(x1, y1)),
                      seg(SIMD2(x1, y1), SIMD2(x0, y1)), seg(SIMD2(x0, y1), SIMD2(x0, y0))]
        for s in border where count < Self.overlayCapacity { instances[count] = s; count += 1 }

        func setDraw(_ k: Int, _ u: MapUniforms, instanceOffset: Int) -> MTL4ArgumentTable {
            frame.overlayUniforms[k].contents().storeBytes(of: u, as: MapUniforms.self)
            let table = frame.overlayTables[k]
            table.setAddress(frame.instances.gpuAddress + UInt64(instanceOffset * 16), index: 0)
            table.setAddress(frame.overlayUniforms[k].gpuAddress, index: 1)
            return table
        }
        func uniforms(_ offset: SIMD2<Float>, _ slope: SIMD2<Float>, color: SIMD3<Float>, width: Float,
                      dashOn: Float = 0, dashPeriod: Float = 0, along: Float = 0) -> MapUniforms {
            MapUniforms(viewport: viewport, offset: offset, slope: slope, color: SIMD4(color, 1), widthPx: width,
                        dashOn: dashOn, dashPeriod: dashPeriod, along: along, rect: .zero)
        }

        encoder.setScissorRect(MTLScissorRect(x: Int(rect.minX), y: Int(rect.minY), width: Int(rect.width), height: Int(rect.height)))
        encoder.setDepthStencilState(depthNone)

        // The texture, only when it is for the current key (until it is built, the border alone shows).
        let si = index % slots.count
        if let builtKey = builtKeys[si], builtKey == pendingKey, let texture = textures[si] {
            // The texture pass wrote this slot's texture earlier in this command buffer: a barrier orders the read after it.
            encoder.barrier(afterQueueStages: .fragment, beforeStages: .fragment, visibilityOptions: .device)
            let full = size == .full
            encoder.setRenderPipelineState(full ? quadFadePipeline : quadPipeline)
            let table = frame.overlayTables[0]
            frame.overlayUniforms[0].contents().storeBytes(of: MapUniforms(viewport: viewport, offset: identity.offset,
                                                                            slope: identity.slope,
                                                                            color: full ? SIMD4(palette.background, 1) : SIMD4(0, 0, 0, 1),
                                                                            widthPx: full ? Self.fullBackgroundOpacity : 0,
                                                                            dashOn: 0, dashPeriod: 0, along: 0,
                                                                            rect: rectVector), as: MapUniforms.self)
            table.setTexture(texture.gpuResourceID, index: 0)
            table.setAddress(frame.overlayUniforms[0].gpuAddress, index: 1)
            encoder.setArgumentTable(table, stages: [.vertex, .fragment])
            encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 6)
        }

        encoder.setRenderPipelineState(segPipeline)
        let routeWidth = Float(CornerMapStyle.routeWidthPt) * ptScale
        let casing = Float(CornerMapStyle.routeCasingPt) * ptScale
        let dashStep = Float(routeSpacing * proj.pixelsPerMetre)
        if routeCount > 0 {
            let t1 = setDraw(1, uniforms(world.offset, world.slope, color: SIMD3(0, 0, 0), width: routeWidth + 2 * casing),
                             instanceOffset: 0)
            encoder.setArgumentTable(t1, stages: [.vertex, .fragment])
            encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: routeCount)
            let t2 = setDraw(2, uniforms(world.offset, world.slope, color: ink, width: routeWidth,
                                         dashOn: Float(CornerMapStyle.routeDashOnPt) * ptScale,
                                         dashPeriod: Float(CornerMapStyle.routeDashPeriodPt) * ptScale, along: dashStep),
                             instanceOffset: 0)
            encoder.setArgumentTable(t2, stages: [.vertex, .fragment])
            encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: routeCount)
        }
        if joinCount > 0 {
            let thin = Float(CornerMapStyle.joinWidthPt) * ptScale, thinCasing = Float(CornerMapStyle.joinCasingPt) * ptScale
            let t6 = setDraw(6, uniforms(world.offset, world.slope, color: SIMD3(0, 0, 0), width: thin + 2 * thinCasing),
                             instanceOffset: joinStart)
            encoder.setArgumentTable(t6, stages: [.vertex, .fragment])
            encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: joinCount)
            let t7 = setDraw(7, uniforms(world.offset, world.slope, color: ink, width: thin,
                                         dashOn: Float(CornerMapStyle.joinDashOnPt) * ptScale,
                                         dashPeriod: Float(CornerMapStyle.joinDashPeriodPt) * ptScale, along: dashStep),
                             instanceOffset: joinStart)
            encoder.setArgumentTable(t7, stages: [.vertex, .fragment])
            encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: joinCount)
        }
        let t3 = setDraw(3, uniforms(identity.offset, identity.slope, color: ink,
                                     width: Float(CornerMapStyle.borderPt) * ptScale), instanceOffset: borderStart)
        encoder.setArgumentTable(t3, stages: [.vertex, .fragment])
        encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: border.count)

        // The aircraft last: black outline first, then the ink line over it.
        if markerCount > 0 {
            let ink0 = Float(CornerMapStyle.aircraftLinePt) * ptScale
            let outline = Float(CornerMapStyle.aircraftOutlinePt) * ptScale
            let t4 = setDraw(4, uniforms(identity.offset, identity.slope, color: SIMD3(0, 0, 0),
                                         width: ink0 + 2 * outline), instanceOffset: markerStart)
            encoder.setArgumentTable(t4, stages: [.vertex, .fragment])
            encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: markerCount)
            let t5 = setDraw(5, uniforms(identity.offset, identity.slope, color: ink, width: ink0),
                             instanceOffset: markerStart)
            encoder.setArgumentTable(t5, stages: [.vertex, .fragment])
            encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: markerCount)
        }
        encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: drawableWidth, height: drawableHeight))
    }

    /// Which of the two full-map image draws: the dimmed flight behind the map, or the preview's frame.
    enum ImageDraw: Int { case background = 8, preview = 9 }

    /// Draws `texture` (the paused flight's frame) scaled into `rect` at `brightness` (M2b). The frame was resolved by an
    /// earlier pass of the same command buffer: a barrier orders the read after it.
    func encodeImage(encoder: MTL4RenderCommandEncoder, slot index: Int, draw: ImageDraw, texture: MTLTexture, rect: CGRect,
                     drawableWidth: Int, drawableHeight: Int, brightness: Float) {
        let frame = slots[index % slots.count]
        let k = draw.rawValue
        let viewport = SIMD2(Float(drawableWidth), Float(drawableHeight))
        let rectVector = SIMD4(Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height))
        frame.overlayUniforms[k].contents().storeBytes(of: MapUniforms(viewport: viewport, offset: .zero, slope: SIMD2(1, 1),
                                                                        color: SIMD4(0, 0, 0, 1), widthPx: brightness, dashOn: 0,
                                                                        dashPeriod: 0, along: 0, rect: rectVector), as: MapUniforms.self)
        let table = frame.overlayTables[k]
        table.setTexture(texture.gpuResourceID, index: 0)
        table.setAddress(frame.overlayUniforms[k].gpuAddress, index: 1)
        encoder.barrier(afterQueueStages: .all, beforeStages: .fragment, visibilityOptions: .device)
        encoder.setDepthStencilState(depthNone)
        encoder.setRenderPipelineState(imagePipeline)
        encoder.setArgumentTable(table, stages: [.vertex, .fragment])
        encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 6)
    }

    private func seg(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD4<Float> {
        SIMD4(Float(a.x), Float(a.y), Float(b.x), Float(b.y))
    }
}
