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
    /// Overlay draws per frame: texture, route casing, route dash, border, aircraft outline, aircraft ink.
    private static let overlayDraws = 6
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

    private var roads: MapRoads?
    private var roadBuffer: MTLBuffer?
    /// Road buffers replaced by `reloadRoads` (none in practice: the app reloads only a map that had no road file). Kept so
    /// that frames still in flight can read them.
    private var retiredRoadBuffers: [MTLBuffer] = []
    private let extent: MapBox
    private let prep: MapPrep
    private var waterBuffers: (whole: MTLBuffer?, near: MTLBuffer?) = (nil, nil)
    private var waterCounts: (whole: Int, near: Int) = (0, 0)
    private var waterAttached = false
    /// The shared borders' segments (the casing) and their count, attached with the water.
    private var borderBuffer: MTLBuffer?
    private var borderCount = 0
    /// The place names: the key they were laid out for, the names placed, and the text runs drawn this frame.
    private var namesKey: BuildKey?
    private var placedNames: [PlacedName] = []
    /// The place name runs for this frame (near view only). The renderer draws them with the HUD's text.
    private(set) var nameRuns: [TextRun] = []

    private let device: MTLDevice
    private let residency: MTLResidencySet
    private let segTexturePipeline: MTLRenderPipelineState
    private let segPipeline: MTLRenderPipelineState
    private let quadPipeline: MTLRenderPipelineState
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

        // The water and the road pages are prepared on a background queue. Nothing waits for it on the main thread.
        let prep = MapPrep()
        self.prep = prep
        let box = extent
        let roadData = map?.data
        DispatchQueue.global(qos: .utility).async {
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
        func pipeline(_ vertex: String, _ fragment: String, samples: Int) throws -> MTLRenderPipelineState {
            let d = MTL4RenderPipelineDescriptor()
            d.vertexFunctionDescriptor = function(vertex)
            d.fragmentFunctionDescriptor = function(fragment)
            d.rasterSampleCount = samples
            let colour = d.colorAttachments[0]!
            colour.pixelFormat = .bgra8Unorm
            colour.blendingState = .disabled
            return try compiler.makeRenderPipelineState(descriptor: d)
        }
        segTexturePipeline = try pipeline("segV", "segF", samples: 1)
        segPipeline = try pipeline("segV", "segF", samples: OffscreenTarget.sampleCount)
        quadPipeline = try pipeline("quadV", "quadF", samples: OffscreenTarget.sampleCount)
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
        let rect = CornerMapLayout.rect(drawable: CGSize(width: drawableWidth, height: drawableHeight), scale: scale)
        if let aircraft {
            near = (near ?? NearWindow(centreEast: aircraft.east, centreNorth: aircraft.north))
                .updated(east: aircraft.east, north: aircraft.north)
        } else if near == nil {
            near = NearWindow(centreEast: extent.minEast + extent.width / 2, centreNorth: extent.minNorth + extent.height / 2)
        }
        let box = mode == .near ? (near?.box ?? extent) : extent
        updateRoute(route)
        let key = BuildKey(mode: mode, box: box, width: Int(rect.width), height: Int(rect.height), scale: scale,
                           line: palette.line, background: palette.background)
        pendingKey = key
        updateNames(key: key, aircraft: aircraft, rect: rect)
    }

    /// The pixel size of the place names at a scale.
    static func nameSize(scale: Double) -> Int { max(1, Int((PlaceNames.textPt * scale).rounded())) }

    /// The place names of the near view. They are laid out again when the key changes (a recentre or a new size), from
    /// the places once they are prepared; the names under the aircraft's marker are left out, every frame. Main thread.
    private func updateNames(key: BuildKey, aircraft: AircraftPose?, rect: CGRect) {
        guard key.mode == .near, let places = prep.result()?.extras.places, !places.isEmpty else {
            nameRuns = []
            namesKey = nil
            return
        }
        let scale = key.scale
        let proj = CornerMapProjection(box: key.box, in: rect)
        var square: CGRect?
        if let aircraft {
            let c = proj.point(east: aircraft.east, north: aircraft.north)
            let r = (CornerMapStyle.ringRadiusPt + CornerMapStyle.aircraftLinePt / 2 + CornerMapStyle.aircraftOutlinePt) * scale
            square = CGRect(x: Double(c.x) - r, y: Double(c.y) - r, width: 2 * r, height: 2 * r)
        }
        if namesKey != key {
            namesKey = key
            let reference = aircraft.map { SIMD2($0.east, $0.north) }
                ?? SIMD2(key.box.minEast + key.box.width / 2, key.box.minNorth + key.box.height / 2)
            let metrics = TextFont.metrics(pixelSize: Self.nameSize(scale: scale))
            let layoutStart = CACurrentMediaTime()
            placedNames = PlaceNames.layout(index: places, window: key.box, reference: reference, projection: proj, rect: rect,
                                            metrics: metrics, padding: PlaceNames.platePt * scale, aircraftSquare: square)
            if ProcessInfo.processInfo.environment["GULLFIRE_MAP_LOG"] == "1" {
                print(String(format: "gullfire-map: names layout %.3f ms, %d names", (CACurrentMediaTime() - layoutStart) * 1000,
                             placedNames.count))
            }
        }
        nameRuns = placedNames.compactMap { name in
            if let square, name.plate.intersects(square) { return nil }
            return TextRun(text: name.text, x: Double(name.textOrigin.x), y: Double(name.textOrigin.y),
                           pixelSize: Self.nameSize(scale: scale), ink: key.line * 0.9, opacity: 1,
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
        let borderLines = key.mode.showsBorders ? prepared.extras.borders : []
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
        if key.mode.showsBorders, borderCount > 0, let borderBuffer {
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

    /// Encodes this frame's overlay into the frame's main pass: the texture (when current), the route with its casing, the
    /// border, and the aircraft marker last.
    func encodeOverlay(encoder: MTL4RenderCommandEncoder, slot index: Int, drawableWidth: Int, drawableHeight: Int,
                       palette: Palette, aircraft: AircraftPose?) {
        guard mode.isOn else { return }
        let scale = CornerMapLayout.scale(drawableHeight: Double(drawableHeight))
        let rect = CornerMapLayout.rect(drawable: CGSize(width: drawableWidth, height: drawableHeight), scale: scale)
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
        let routeCount = count
        var marker: [SIMD4<Float>] = []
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
            encoder.setRenderPipelineState(quadPipeline)
            let table = frame.overlayTables[0]
            frame.overlayUniforms[0].contents().storeBytes(of: MapUniforms(viewport: viewport, offset: identity.offset,
                                                                            slope: identity.slope, color: SIMD4(0, 0, 0, 1),
                                                                            widthPx: 0, dashOn: 0, dashPeriod: 0, along: 0,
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

    private func seg(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD4<Float> {
        SIMD4(Float(a.x), Float(a.y), Float(b.x), Float(b.y))
    }
}
