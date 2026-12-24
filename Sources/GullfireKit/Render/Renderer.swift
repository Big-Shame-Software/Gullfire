import Dispatch
import Foundation
import Metal
import QuartzCore
import simd

public enum RenderError: Error, Equatable {
    case noDevice
    case shaderCompile(String)
    case gpu(String)
}

/// Uniform block shared with `Shaders.source` (struct `U`). Keep the field order identical.
struct Uniforms {
    var vp: simd_float4x4
    var viewport: SIMD2<Float>
    var widthPx: Float
    var bias: Float
    var color: SIMD4<Float>
    var fadeDist: Float
    /// The draw distance in metres, or 0 for none: lines fade to nothing over its last fifth (the shader's `edge`).
    var cutoff: Float = 0
    /// The eye in render space, for the distance the cutoff measures.
    var eye: SIMD3<Float> = .zero
}

/// The boundary globe's uniforms (B1): the shader's `GU`. Same layout rules as `Uniforms`.
struct GlobeUniforms {
    var vp: simd_float4x4
    var viewport: SIMD2<Float>
    var radiusPx: Float
    var fadeStart: Float
    var color: SIMD4<Float>
    var fadeFull: Float
    var nearest: Float
    var eye: SIMD3<Float>
}

/// The latest completed frame's GPU time and any GPU error. Written by Metal's feedback thread,
/// read on the caller's thread. This class is the only state shared across threads.
private final class GPUStats: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds = 0.0
    private var error: String?

    func store(seconds: Double, error: String?) {
        lock.lock()
        self.seconds = seconds
        if let error { self.error = error }
        lock.unlock()
    }

    func read() -> (seconds: Double, error: String?) {
        lock.lock()
        defer { lock.unlock() }
        let e = error
        error = nil
        return (seconds, e)
    }
}

/// Everything one in-flight frame writes to, so the CPU can prepare the next frame while the GPU
/// still reads this one.
private final class FrameSlot {
    let allocator: MTL4CommandAllocator
    let commandBuffer: MTL4CommandBuffer
    /// Index 0 for solids; index 1 + `LineGroup.rawValue` for each line group.
    let uniforms: [MTLBuffer]
    let solidTable: MTL4ArgumentTable
    let lineTables: [MTL4ArgumentTable]
    /// The aircraft: its own uniforms (index 0 solids, 1 lines) and tables.
    let aircraftUniforms: [MTLBuffer]
    let aircraftSolidTable: MTL4ArgumentTable
    let aircraftLineTable: MTL4ArgumentTable
    /// The boundary globe (B1): its uniforms and table, the table's points bound by `loadGlobe`.
    var globeUniforms: MTLBuffer?
    var globeTable: MTL4ArgumentTable?
    /// A terrain package's dot field: its uniforms and table, the table's points bound at init. Nil for a city.
    var terrainDotUniforms: MTLBuffer?
    var terrainDotTable: MTL4ArgumentTable?

    init(allocator: MTL4CommandAllocator, commandBuffer: MTL4CommandBuffer, uniforms: [MTLBuffer],
         solidTable: MTL4ArgumentTable, lineTables: [MTL4ArgumentTable],
         aircraftUniforms: [MTLBuffer], aircraftSolidTable: MTL4ArgumentTable, aircraftLineTable: MTL4ArgumentTable) {
        self.allocator = allocator
        self.commandBuffer = commandBuffer
        self.uniforms = uniforms
        self.solidTable = solidTable
        self.lineTables = lineTables
        self.aircraftUniforms = aircraftUniforms
        self.aircraftSolidTable = aircraftSolidTable
        self.aircraftLineTable = aircraftLineTable
    }
}

/// Metal 4 renderer for one city package and one size.
///
/// Each frame: solids into the depth buffer only, then one instanced draw per line group with
/// `max` blending. Geometry is the package's memory-mapped buffers, wrapped without copying.
///
/// Two modes. The headless tool renders and waits, then reads pixels back. The app renders into
/// each window drawable without waiting, with as many frames in flight as it has drawables.
/// Every buffer and texture the GPU touches is in a residency set; a missing entry draws nothing
/// and reports no error, so the set is updated on every size change.
public final class Renderer {
    /// Frames the GPU may hold at once. Two for the app. The layer itself holds three drawables (`maximumDrawableCount = 3`, App/MetalView.swift).
    public static let framesInFlight = 2

    public private(set) var width: Int
    public private(set) var height: Int
    public let device: MTLDevice

    /// Kept alive so the memory-mapped data behind the buffers outlives them.
    private let city: CityPackage
    /// True for the headless tool, which reads pixels back. False in the app, which draws into
    /// each window drawable and needs no resolve texture of its own.
    private let offscreen: Bool
    private let queue: MTL4CommandQueue
    private let solidPipeline: MTLRenderPipelineState
    private let linePipeline: MTLRenderPipelineState
    private let pointPipeline: MTLRenderPipelineState
    /// Terrain packages only: the dot field's pipeline, buffer and count. Nil and 0 for a city.
    private let terrainDotPipeline: MTLRenderPipelineState?
    private let terrainDotBuffer: MTLBuffer?
    private let terrainDotCount: Int
    /// Number of line groups drawn: the five `LineGroup`s for a city, the manifest's `terrainLines` for terrain.
    private let isTerrain: Bool
    private let terrainGroups: [Manifest.LineGroupRange]
    /// The dot field's lightness (the palette's line colour times this): E7 by default (the owner's choice for the 3D view, D-0094), `TerrainStyle.dotLightnessDim` for E8.
    public var terrainDotLightness: Float = TerrainStyle.dotLightness
    #if DEBUG
    /// Demo only (TM2b): overrides the lightness and the width scale of each terrain line group, in the manifest's order. Nil (the
    /// default) draws the TerrainStyle look. Compiled out of release builds.
    public var debugTerrainLineStyle: [(lightness: Float, width: Float)]?
    #endif
    private let depthWrite: MTLDepthStencilState
    private let depthRead: MTLDepthStencilState
    private let solidBuffer: MTLBuffer
    private let lineBuffer: MTLBuffer
    private let slots: [FrameSlot]
    private let residency: MTLResidencySet
    /// The corner map (Tab): drawn over the city each frame, its texture rebuilt only when its inputs change.
    private let corner: CornerMapRenderer
    /// The HUD's text (1.4 step 3): drawn over the scene and the corner map, with no depth. Set `hudRects` and `hudRuns`
    /// before each frame; an empty list draws nothing.
    private let text: TextRenderer
    public var hudRects: [TextRect] = []
    public var hudRuns: [TextRun] = []
    /// The 3D view's labels (1.4 step 4): rectangles and runs with a depth, drawn after the scene (depth tested, so a label
    /// behind a building is hidden) and before the HUD. Set by the app each frame from `LabelPlacer` and `LabelFrame`.
    public var labelRects: [TextRect] = []
    public var labelRuns: [TextRun] = []
    /// The corner map's mode. Off draws nothing and costs nothing.
    public var mapMode: CornerMapMode {
        get { corner.mode }
        set { corner.mode = newValue }
    }
    /// The corner map's size: 1.4's small corner, the big one, or full (Shift-Tab).
    public var mapSize: CornerMapSize {
        get { corner.size }
        set { corner.size = newValue }
    }
    /// A panel over the map this frame (the L panel), in drawable pixels: the map's names under it are left out. Nil for none.
    public var mapCovered: CGRect? {
        get { corner.covered }
        set { corner.covered = newValue }
    }
    /// The label switches the corner map draws by (L1): town and district names, borders. Set by the app.
    public var mapLabels: LabelSwitches {
        get { corner.labels }
        set { corner.labels = newValue }
    }
    /// The open map's own landmarks, drawn as names on the corner and full map under the Landmarks switch (P1b). Set by the app.
    public var mapOwnLandmarks: [OwnLandmark] {
        get { corner.ownLandmarkList }
        set { corner.setOwnLandmarks(newValue) }
    }
    /// True while the map is on at full size: the frame is drawn in two passes, the scene into this slot's frame texture, then that
    /// frame dimmed behind the map and shrunk into the preview (M2b).
    public var drawsFullMap: Bool { corner.mode.isOn && corner.size == .full }
    /// Where the full map's preview is drawn in the last prepared frame, for a click (nil unless the map is at full size).
    public var mapPreview: FullMapPreview? { drawsFullMap ? corner.preview : nil }
    /// The paused flight's frame at full size, one per frame slot (as the map's textures are), so a frame never resolves into
    /// a texture an earlier frame in flight is still sampling. Made at the first full frame; private storage.
    private var previewTextures: [MTLTexture?] = Array(repeating: nil, count: Renderer.framesInFlight)
    /// Frame textures no longer drawn into (full has ended, or the size changed), with the frame number at which they
    /// were retired. They leave the residency set once every frame that could have used them has finished.
    private var retiredPreviews: [(texture: MTLTexture, at: Int)] = []
    /// Frame textures held now, drawn into or waiting for release (tests).
    var fullFrameTexturesHeld: Int { previewTextures.compactMap { $0 }.count + retiredPreviews.count }
    /// Frames rendered so far, for retiring the frame textures.
    private var frameNumber = 0
    /// Frames since the last one drawn at full size.
    private var framesSinceFull = 0
    /// Takes the corner map's roads from a package whose map.bin was written after launch (automatic names, 1.4 D8).
    public func reloadCornerRoads(city: CityPackage) throws {
        guard let map = try city.mapRoads() else { return }
        try corner.reloadRoads(map)
    }

    /// The route the corner map draws (the flown route), set by the app. Nil draws no route.
    public var mapRoute: Route?
    /// The aircraft the corner map marks, set by the app every frame. Independent of the 3D aircraft's visibility.
    public var mapAircraft: AircraftPose?
    /// The click-to-fly plan's points (east, north, metres) the corner map marks with numbered rings and joins with dashed
    /// legs from the aircraft, set by the app every frame. Empty draws nothing.
    public var mapPlan: CornerMapPlan.Draw {
        get { corner.plan }
        set { corner.plan = newValue }
    }
    /// Where the corner map was drawn in the last frame, for a click: nil while the map is off or before its first frame.
    public var mapPickGeometry: (projection: CornerMapProjection, rect: CGRect, scale: Double)? {
        CornerMapPick.takesClicks(mode: corner.mode, size: corner.size) ? corner.pickGeometry : nil
    }
    /// Map texture builds so far, the main-thread encode time of the last one, and the time from the map being asked
    /// for to its first texture (measurement only).
    public var mapStats: (builds: Int, encodeMs: Double, readyMs: Double?) {
        (corner.rebuilds, corner.lastEncodeMs, corner.lastReadyMs)
    }
    private let inflight = DispatchSemaphore(value: Renderer.framesInFlight)
    private let stats = GPUStats()
    private var nextSlot = 0
    public private(set) var target: OffscreenTarget
    /// Time the last frame spent in `inflight.wait()`, milliseconds (measurement only).
    public private(set) var lastInflightWaitMs = 0.0
    /// Start-up milestones with absolute `CACurrentMediaTime()` values, for the performance log.
    public private(set) var startupTimes: [(name: String, t: Double)] = []

    /// Cull tiles outside the view. Ignored for a package without tiles.
    /// False draws everything, as a package without tiles does.
    public var culling = true
    /// The aircraft to draw this frame (set each frame by the app; nil draws none). Needs `loadAircraft` first.
    public var aircraft: AircraftPose?
    private var aircraftSolids: MTLBuffer?
    private var aircraftLines: MTLBuffer?
    private var aircraftTriangleCount = 0
    private var aircraftSegmentCount = 0
    /// The boundary globe (B1): set once per package by `loadGlobe`. Drawn only while `showsGlobe` is true; off encodes nothing,
    /// so the frame is exactly what it was before the globe existed.
    public private(set) var globe: BoundaryGlobe?
    public var showsGlobe = false
    private var globePoints: MTLBuffer?
    private var globePointCount = 0
    /// Distant tiles draw less (LevelOfDetail.swift). Nil draws every tile in full, as today. Applies
    /// only on the tiled path; a package without tiles ignores it.
    public var levelOfDetail: LevelOfDetail? = nil
    /// Tiles whose nearest point is farther than this from the eye (metres) are not drawn: a draw distance, so a very large package
    /// costs what the nearby part costs. Nil draws every tile in view. Tiled packages only.
    public var drawDistance: Float? = nil
    /// Option under test (not shipped on): a budget of line segments in view. When set with a draw distance, the distance in use
    /// shrinks from `drawDistance` (the most) in dense areas, toward about this many segments, and recovers in sparse ones.
    /// It moves a little each frame (about 1.5 s to settle) and not at all within 8% of the wanted value, so the fade edge does not pump.
    public var segmentBudget: Int? = nil
    private var activeDistance: Float? = nil
    public var activeDistanceInUse: Float? { activeDistance ?? drawDistance }
    private func updateActiveDistance() {
        guard let budget = segmentBudget, let cap = drawDistance else { activeDistance = drawDistance; return }
        let current = activeDistance ?? cap
        guard lastSegmentsDrawn > 0 else { activeDistance = current; return }
        // Segments in view grow about with the area, so with the square of the distance.
        let wanted = min(cap, max(2000, current * (Float(budget) / Float(lastSegmentsDrawn)).squareRoot()))
        activeDistance = abs(wanted - current) / current > 0.08 ? current + (wanted - current) * 0.012 : current
    }
    /// An offscreen frame waits for the GPU by default (stills). False lets frames queue up to the in-flight limit, as a window's do.
    #if DEBUG
    private static let skipPassName = ProcessInfo.processInfo.environment["GULLFIRE_SKIP_PASS"]
    #endif
    public var waitsForGPU = true
    /// Statistics for the last frame. Without a tile index, `lastTilesTotal` and `lastTilesDrawn` are 0.
    public private(set) var lastTilesDrawn = 0
    public private(set) var lastTilesTotal = 0
    public private(set) var lastSegmentsDrawn = 0
    /// Draw calls after merging adjacent ranges.
    public private(set) var lastDrawCalls = 0
    /// CPU time from the start of visibility work to `endEncoding()`, milliseconds.
    public private(set) var lastEncodeMs = 0.0

    /// A contiguous range: vertices for solids, instances (segments) for lines.
    private struct Run {
        var first: Int
        var count: Int
    }
    /// Reused every frame, so visibility does not allocate once they have grown.
    private var solidRuns: [Run] = []
    private var lineRuns: [[Run]] = Array(repeating: [], count: LineGroup.allCases.count)

    /// Called at the start-up steps the memory brief measures (marks 2–4). Empty for the tool.
    public typealias Checkpoint = (String) -> Void

    public init(city: CityPackage, width: Int, height: Int, offscreen: Bool = true,
                checkpoint: Checkpoint = { _ in }) throws {
        var milestones: [(name: String, t: Double)] = [("renderer init begins", CACurrentMediaTime())]
        guard let device = MTLCreateSystemDefaultDevice() else { throw RenderError.noDevice }
        self.device = device
        self.city = city
        let terrain = city.isTerrain
        isTerrain = terrain
        let groups = terrain ? (city.manifest.terrainLines ?? []) : []
        terrainGroups = groups
        self.width = width
        self.height = height
        self.offscreen = offscreen

        guard let queue = device.makeMTL4CommandQueue() else {
            throw RenderError.gpu("could not create a Metal 4 command queue")
        }
        self.queue = queue

        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: terrain ? Shaders.source + Shaders.terrainSource : Shaders.source, options: nil)
        } catch {
            throw RenderError.shaderCompile("\(error)")
        }
        milestones.append(("shader library compiled", CACurrentMediaTime()))
        checkpoint("shader library compiled")
        let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())

        func function(_ name: String) -> MTL4LibraryFunctionDescriptor {
            let f = MTL4LibraryFunctionDescriptor()
            f.name = name
            f.library = library
            return f
        }
        func pipeline(_ vertex: String, _ fragment: String, blendLines: Bool) throws -> MTLRenderPipelineState {
            let d = MTL4RenderPipelineDescriptor()
            d.vertexFunctionDescriptor = function(vertex)
            d.fragmentFunctionDescriptor = function(fragment)
            d.rasterSampleCount = OffscreenTarget.sampleCount
            let colour = d.colorAttachments[0]!
            colour.pixelFormat = .bgra8Unorm
            if blendLines {
                colour.blendingState = .enabled
                colour.rgbBlendOperation = .max
                colour.alphaBlendOperation = .max
                colour.sourceRGBBlendFactor = .one
                colour.destinationRGBBlendFactor = .one
                colour.sourceAlphaBlendFactor = .one
                colour.destinationAlphaBlendFactor = .one
            } else {
                colour.writeMask = []
            }
            return try compiler.makeRenderPipelineState(descriptor: d)
        }
        solidPipeline = try pipeline("solidV", "solidF", blendLines: false)
        linePipeline = try pipeline("lineV", "lineF", blendLines: true)
        pointPipeline = try pipeline("pointV", "pointF", blendLines: true)
        terrainDotPipeline = terrain ? try pipeline("terrainPointV", "pointF", blendLines: true) : nil
        milestones.append(("pipelines built", CACurrentMediaTime()))
        checkpoint("pipelines built")
        let residencySet = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
        corner = try CornerMapRenderer(device: device, queue: queue, residency: residencySet, city: city,
                                       compiler: compiler, framesInFlight: Renderer.framesInFlight)
        text = try TextRenderer(device: device, compiler: compiler, residency: residencySet,
                                framesInFlight: Renderer.framesInFlight)

        func depthState(write: Bool) throws -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = .greater     // reverse-Z
            d.isDepthWriteEnabled = write
            guard let state = device.makeDepthStencilState(descriptor: d) else {
                throw RenderError.gpu("could not create a depth state")
            }
            return state
        }
        depthWrite = try depthState(write: true)
        depthRead = try depthState(write: false)

        solidBuffer = try Renderer.sharedBuffer(city.solids, device: device)
        lineBuffer = try Renderer.sharedBuffer(city.lines, device: device)
        let dotBuffer: MTLBuffer?
        if terrain, let points = city.points, points.count > 0 {
            dotBuffer = try Renderer.sharedBuffer(points, device: device)
            terrainDotCount = points.count / 16
        } else {
            dotBuffer = nil
            terrainDotCount = 0
        }
        terrainDotBuffer = dotBuffer

        let tableDescriptor = MTL4ArgumentTableDescriptor()
        tableDescriptor.maxBufferBindCount = 2
        var built: [FrameSlot] = []
        for _ in 0..<Renderer.framesInFlight {
            guard let allocator = device.makeCommandAllocator(),
                  let commandBuffer = device.makeCommandBuffer() else {
                throw RenderError.gpu("could not create a command allocator or buffer")
            }
            var uniforms: [MTLBuffer] = []
            for _ in 0...max(LineGroup.allCases.count, groups.count) {
                guard let buffer = device.makeBuffer(length: MemoryLayout<Uniforms>.stride, options: .storageModeShared) else {
                    throw RenderError.gpu("could not create a uniform buffer")
                }
                uniforms.append(buffer)
            }
            let solidTable = try device.makeArgumentTable(descriptor: tableDescriptor)
            solidTable.setAddress(solidBuffer.gpuAddress, index: 0)
            solidTable.setAddress(uniforms[0].gpuAddress, index: 1)
            var lineTables: [MTL4ArgumentTable] = []
            for group in LineGroup.allCases where !terrain {
                let table = try device.makeArgumentTable(descriptor: tableDescriptor)
                let first = city.manifest.lineGroups[group.rawValue].first
                table.setAddress(lineBuffer.gpuAddress + UInt64(first * 24), index: 0)
                table.setAddress(uniforms[1 + group.rawValue].gpuAddress, index: 1)
                lineTables.append(table)
            }
            for (i, group) in groups.enumerated() {
                let table = try device.makeArgumentTable(descriptor: tableDescriptor)
                table.setAddress(lineBuffer.gpuAddress + UInt64(group.first * 24), index: 0)
                table.setAddress(uniforms[1 + i].gpuAddress, index: 1)
                lineTables.append(table)
            }
            var aircraftUniforms: [MTLBuffer] = []
            for _ in 0..<2 {
                guard let buffer = device.makeBuffer(length: MemoryLayout<Uniforms>.stride, options: .storageModeShared) else {
                    throw RenderError.gpu("could not create an aircraft uniform buffer")
                }
                aircraftUniforms.append(buffer)
            }
            let aircraftSolidTable = try device.makeArgumentTable(descriptor: tableDescriptor)
            aircraftSolidTable.setAddress(aircraftUniforms[0].gpuAddress, index: 1)
            let aircraftLineTable = try device.makeArgumentTable(descriptor: tableDescriptor)
            aircraftLineTable.setAddress(aircraftUniforms[1].gpuAddress, index: 1)
            let slot = FrameSlot(allocator: allocator, commandBuffer: commandBuffer, uniforms: uniforms,
                                 solidTable: solidTable, lineTables: lineTables, aircraftUniforms: aircraftUniforms,
                                 aircraftSolidTable: aircraftSolidTable, aircraftLineTable: aircraftLineTable)
            guard let globeUniforms = device.makeBuffer(length: MemoryLayout<GlobeUniforms>.stride, options: .storageModeShared) else {
                throw RenderError.gpu("could not create the globe's uniform buffer")
            }
            let globeTable = try device.makeArgumentTable(descriptor: tableDescriptor)
            globeTable.setAddress(globeUniforms.gpuAddress, index: 1)
            slot.globeUniforms = globeUniforms
            slot.globeTable = globeTable
            if let terrainDotBuffer = dotBuffer {
                guard let dotUniforms = device.makeBuffer(length: MemoryLayout<GlobeUniforms>.stride, options: .storageModeShared) else {
                    throw RenderError.gpu("could not create the terrain dots' uniform buffer")
                }
                let dotTable = try device.makeArgumentTable(descriptor: tableDescriptor)
                dotTable.setAddress(terrainDotBuffer.gpuAddress, index: 0)
                dotTable.setAddress(dotUniforms.gpuAddress, index: 1)
                slot.terrainDotUniforms = dotUniforms
                slot.terrainDotTable = dotTable
            }
            built.append(slot)
        }
        slots = built
        milestones.append(("argument tables built", CACurrentMediaTime()))

        target = try OffscreenTarget(device: device, width: width, height: height, makeResolve: offscreen)

        var allocations: [MTLAllocation] = [solidBuffer, lineBuffer]
        if let dotBuffer { allocations.append(dotBuffer) }
        for slot in built {
            allocations += slot.uniforms + slot.aircraftUniforms
            if let dotUniforms = slot.terrainDotUniforms { allocations.append(dotUniforms) }
            if let globeUniforms = slot.globeUniforms { allocations.append(globeUniforms) }
        }
        residencySet.addAllocations(allocations + target.allocations + corner.allocations + text.allocations)
        residencySet.commit()
        queue.addResidencySet(residencySet)
        residency = residencySet
        milestones.append(("residency set committed", CACurrentMediaTime()))
        checkpoint("residency set committed")
        startupTimes = milestones
    }

    /// Loads the aircraft's triangles and lines into buffers of their own and makes them resident. Call once, before the first frame
    /// that sets `aircraft`.
    public func loadAircraft(_ model: AircraftModel) throws {
        guard !model.triangles.isEmpty, !model.lines.isEmpty else { return }
        guard let solids = device.makeBuffer(bytes: model.triangles, length: model.triangles.count * 4, options: .storageModeShared),
              let lines = device.makeBuffer(bytes: model.lines, length: model.lines.count * 4, options: .storageModeShared) else {
            throw RenderError.gpu("could not create the aircraft buffers")
        }
        aircraftSolids = solids
        aircraftLines = lines
        aircraftTriangleCount = model.triangles.count / 9
        aircraftSegmentCount = model.lines.count / 6
        for slot in slots {
            slot.aircraftSolidTable.setAddress(solids.gpuAddress, index: 0)
            slot.aircraftLineTable.setAddress(lines.gpuAddress, index: 0)
        }
        residency.addAllocations([solids, lines])
        residency.commit()
    }

    /// Loads the boundary globe's points into a buffer of their own and makes it resident (B1). Call once per package, before
    /// the first frame with `showsGlobe` on; a second call with the same globe does nothing.
    public func loadGlobe(_ globe: BoundaryGlobe) throws {
        guard globe != self.globe else { return }
        // One globe per renderer: the app makes a new renderer for each map, so a second, different globe is a mistake.
        guard globePoints == nil else { throw RenderError.gpu("a different boundary globe is already loaded") }
        let points = globe.points()
        guard let buffer = device.makeBuffer(bytes: points, length: points.count * 4, options: .storageModeShared) else {
            throw RenderError.gpu("could not create the globe's buffer")
        }
        for slot in slots { slot.globeTable?.setAddress(buffer.gpuAddress, index: 0) }
        residency.addAllocations([buffer])
        residency.commit()
        globePoints = buffer
        globePointCount = points.count / 3
        self.globe = globe
    }

    /// Adds a window's layer residency set, so its drawables can be written to. Call once.
    public func attach(layer: CAMetalLayer) {
        queue.addResidencySet(layer.residencySet)
    }

    /// Rebuilds the MSAA and depth textures for a new size. The old ones leave the residency set,
    /// the new ones join it, and the set is committed. Skipping this step draws nothing.
    public func resize(width newWidth: Int, height newHeight: Int) throws {
        guard newWidth != width || newHeight != height else { return }
        let replacement = try OffscreenTarget(device: device, width: newWidth, height: newHeight, makeResolve: offscreen)
        residency.removeAllocations(target.allocations)
        residency.addAllocations(replacement.allocations)
        retirePreviews()
        residency.commit()
        target = replacement
        width = newWidth
        height = newHeight
    }

    /// This slot's frame texture for the full map, at the drawable's size, made when first needed.
    private func fullFrameTexture(slot: Int) throws -> MTLTexture {
        if let texture = previewTextures[slot], texture.width == width, texture.height == height { return texture }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        guard let texture = device.makeTexture(descriptor: d) else {
            throw RenderError.gpu("could not create the full map's \(width)x\(height) frame texture")
        }
        if let old = previewTextures[slot] { retiredPreviews.append((old, frameNumber)) }
        residency.addAllocations([texture])
        residency.commit()
        previewTextures[slot] = texture
        return texture
    }

    /// Moves every slot's frame texture to the retired list (full has ended, or the size changed).
    private func retirePreviews() {
        for case let texture? in previewTextures { retiredPreviews.append((texture, frameNumber)) }
        previewTextures = Array(repeating: nil, count: Renderer.framesInFlight)
    }

    /// Called after the in-flight wait: a texture retired at frame F was last used by frame F - 1, which has finished once
    /// frame F + framesInFlight has passed the wait. Such textures leave the residency set and are released.
    private func releaseRetiredPreviews() {
        let done = retiredPreviews.filter { frameNumber >= $0.at + Renderer.framesInFlight + 1 }
        guard !done.isEmpty else { return }
        residency.removeAllocations(done.map(\.texture))
        residency.commit()
        retiredPreviews.removeAll { frameNumber >= $0.at + Renderer.framesInFlight + 1 }
    }

    /// Wraps mapped file data in a Metal buffer without copying. The size is rounded up to the
    /// 16 KB page Metal requires; the mapping already covers the rounded length.
    static func sharedBuffer(_ data: Data, device: MTLDevice) throws -> MTLBuffer {
        let page = 16_384
        let length = (data.count + page - 1) / page * page
        let buffer = data.withUnsafeBytes { raw -> MTLBuffer? in
            guard let base = raw.baseAddress else { return nil }
            return device.makeBuffer(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), length: length,
                                     options: .storageModeShared, deallocator: nil)
        }
        guard let buffer else { throw RenderError.gpu("could not wrap \(data.count) bytes of package data") }
        return buffer
    }

    /// Renders one frame.
    ///
    /// Offscreen (no drawable): waits for the GPU and returns this frame's GPU time in seconds.
    /// With a drawable: returns at once and presents the frame when the GPU is done. The return
    /// value is then the latest completed frame's GPU time. A GPU error from an earlier frame is
    /// thrown by the next call.
    @discardableResult
    public func render(camera: Camera, palette: Palette, style: LineStyle = .standard,
                       drawHidden: Bool = true, drawable: CAMetalDrawable? = nil) throws -> Double {
        let previous = stats.read()
        if let error = previous.error { throw RenderError.gpu(error) }

        let resolve: MTLTexture
        if let drawable {
            resolve = drawable.texture
        } else if let offscreenResolve = target.resolve {
            resolve = offscreenResolve
        } else {
            throw RenderError.gpu("no resolve texture: the app must pass a drawable")
        }

        let waitStart = CACurrentMediaTime()   // measurement only: the pacing is unchanged
        inflight.wait()
        lastInflightWaitMs = (CACurrentMediaTime() - waitStart) * 1000
        frameNumber += 1
        releaseRetiredPreviews()
        if drawsFullMap {
            framesSinceFull = 0
        } else {
            framesSinceFull += 1
            // Kept a few frames after full ends, so a quick Shift-Tab round does not remake them; then released.
            if framesSinceFull == 30 { retirePreviews() }
        }
        let slotIndex = nextSlot
        let slot = slots[nextSlot]
        nextSlot = (nextSlot + 1) % slots.count
        // The token just granted means the GPU has finished the frame that used this slot.
        slot.allocator.reset()
        updateActiveDistance()

        let vp = camera.viewProjection(aspect: Float(width) / Float(height))
        let viewport = SIMD2(Float(width), Float(height))
        let widthPx = 1.6 * Float(height) / 1440
        for (index, buffer) in slot.uniforms.enumerated() {
            if isTerrain, index > 0 {
                // Terrain line groups, in the manifest's order: "contour", then "index" (D-0094).
                guard index <= terrainGroups.count else { continue }
                let isIndex = terrainGroups[index - 1].name == "index"
                #if DEBUG
                // Demo only (TM2b): a style per terrain line group overrides the lightness and the width scale.
                let styleOverride = debugTerrainLineStyle.flatMap { index - 1 < $0.count ? $0[index - 1] : nil }
                let lightness = styleOverride?.lightness ?? (isIndex ? TerrainStyle.indexLightness : TerrainStyle.contourLightness)
                let widthScale = styleOverride?.width ?? (isIndex ? TerrainStyle.indexWidth : TerrainStyle.contourWidth)
                #else
                let lightness = isIndex ? TerrainStyle.indexLightness : TerrainStyle.contourLightness
                let widthScale = isIndex ? TerrainStyle.indexWidth : TerrainStyle.contourWidth
                #endif
                buffer.contents().storeBytes(
                    of: Uniforms(vp: vp, viewport: viewport, widthPx: widthPx * widthScale, bias: 0.002,
                                 color: SIMD4(palette.line * lightness, 1), fadeDist: TerrainStyle.lineFadeDist,
                                 cutoff: activeDistance ?? drawDistance ?? 0, eye: camera.eye),
                    as: Uniforms.self)
                continue
            }
            let colour: SIMD4<Float>
            if index == 0 {
                colour = SIMD4(0, 0, 0, 1)
            } else {
                let group = LineGroup(rawValue: index - 1)!
                let base = group == .water ? palette.water : palette.line
                colour = SIMD4(base * style.intensity(for: group), 1)
            }
            buffer.contents().storeBytes(of: Uniforms(vp: vp, viewport: viewport, widthPx: widthPx,
                                                      bias: 0.002, color: colour, fadeDist: 600, cutoff: activeDistance ?? drawDistance ?? 0, eye: camera.eye),
                                         as: Uniforms.self)
        }

        // The aircraft: the same view-projection times its model matrix; lines at full brightness and not faded with distance.
        if let pose = aircraft, aircraftSolids != nil {
            let mvp = vp * pose.matrix()
            slot.aircraftUniforms[0].contents().storeBytes(
                of: Uniforms(vp: mvp, viewport: viewport, widthPx: widthPx, bias: 0.002, color: SIMD4(0, 0, 0, 1), fadeDist: 0),
                as: Uniforms.self)
            slot.aircraftUniforms[1].contents().storeBytes(
                of: Uniforms(vp: mvp, viewport: viewport, widthPx: widthPx, bias: 0.002, color: SIMD4(palette.line, 1), fadeDist: 0),
                as: Uniforms.self)
        }

        // A terrain package's dots: radiusPx is half the standard width (a 1x diameter); the shader scales it by the size step.
        // fadeStart carries the draw distance (no fade): dots past it are dropped, as the tiles beyond it are.
        if let buffer = slot.terrainDotUniforms {
            buffer.contents().storeBytes(
                of: GlobeUniforms(vp: vp, viewport: viewport, radiusPx: 0.5 * widthPx, fadeStart: activeDistance ?? drawDistance ?? 0,
                                  color: SIMD4(palette.line * terrainDotLightness, 1), fadeFull: 0,
                                  nearest: TerrainStyle.dotNearest, eye: camera.eye),
                as: GlobeUniforms.self)
        }

        // The boundary globe (B1), only when shown: nothing is written or drawn otherwise.
        let drawsGlobe = showsGlobe && globePointCount > 0
        if drawsGlobe, let globe, let buffer = slot.globeUniforms {
            buffer.contents().storeBytes(
                of: GlobeUniforms(vp: vp, viewport: viewport, radiusPx: BoundaryGlobe.radiusPx1440 * Float(height) / 1440,
                                  fadeStart: globe.fadeStart, color: SIMD4(BoundaryGlobe.ink * BoundaryGlobe.peak, 1),
                                  fadeFull: globe.fadeFull, nearest: BoundaryGlobe.nearestDrawnMetres, eye: camera.eye),
                as: GlobeUniforms.self)
        }

        // Visibility and encode time (measurement is CPU only; nothing here changes what is drawn).
        let encodeStart = CACurrentMediaTime()
        let tiles = culling ? city.manifest.tiles : nil
        if let tiles {
            gatherVisible(vp: vp, eye: camera.eye, fovDegrees: camera.fovDegrees, drawHidden: drawHidden, tiles: tiles)
        } else {
            lastTilesTotal = city.manifest.tiles?.entries.count ?? 0
            lastTilesDrawn = lastTilesTotal
            lastSegmentsDrawn = city.manifest.segmentCount
        }

        // The corner map's inputs for this frame. Its texture, if it changed, is encoded into this frame's commands below.
        if corner.mode.isOn {
            corner.prepare(drawableWidth: width, drawableHeight: height, palette: palette, aircraft: mapAircraft, route: mapRoute)
        }
        // The place names of the near view (1.4 suburb names) are drawn with the HUD's text, after its runs.
        let mapNames = corner.mode.isOn ? corner.nameRuns + corner.planRuns : []
        // At full size: the 3D view's labels are under the map, so none; the preview's frame and title go under the HUD.
        let full = drawsFullMap
        let previewParts = full ? corner.preview.map { Self.previewPlate($0, ink: palette.line, scale: Double(height) / 1440) } : nil
        text.prepare(slot: slotIndex, rects: (previewParts?.rects ?? []) + hudRects,
                     runs: full ? mapNames + (previewParts?.runs ?? []) + hudRuns : (mapNames.isEmpty ? hudRuns : hudRuns + mapNames),
                     labelRects: full ? [] : labelRects, labelRuns: full ? [] : labelRuns, drawableWidth: width, drawableHeight: height)

        // The full map (M2b): the scene goes into a frame texture of its own, and a second pass draws the window from it.
        let fullFrame = drawsFullMap ? try fullFrameTexture(slot: slotIndex) : nil
        let pass = MTL4RenderPassDescriptor()
        pass.colorAttachments[0].texture = target.msaa
        pass.colorAttachments[0].resolveTexture = fullFrame ?? resolve
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .multisampleResolve
        let bg = palette.background
        pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(bg.x), green: Double(bg.y),
                                                            blue: Double(bg.z), alpha: 1)
        pass.depthAttachment.texture = target.depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 0

        let commands = slot.commandBuffer
        commands.beginCommandBuffer(allocator: slot.allocator)
        if corner.mode.isOn {
            corner.encodeTexture(commands: commands, slot: slotIndex, palette: palette)
        }
        guard var encoder = commands.makeRenderCommandEncoder(descriptor: pass) else {
            throw RenderError.gpu("could not create a render encoder")
        }
        var calls = 0
        let tiled = tiles != nil
        #if DEBUG
        // Capture build only: GULLFIRE_SKIP_PASS=solids|lines leaves that pass out, to time the other (a cost split, not a feature).
        let skipPass = Self.skipPassName
        let skipSolids = skipPass == "solids", skipLines = skipPass == "lines"
        #else
        let skipSolids = false, skipLines = false
        #endif
        if drawHidden && !skipSolids {
            encoder.setRenderPipelineState(solidPipeline)
            encoder.setDepthStencilState(depthWrite)
            encoder.setCullMode(.none)
            encoder.setDepthBias(-1, slopeScale: -1.5, clamp: 0)
            encoder.setArgumentTable(slot.solidTable, stages: [.vertex, .fragment])
            if tiled {
                for run in solidRuns {
                    encoder.drawPrimitives(primitiveType: .triangle, vertexStart: run.first, vertexCount: run.count)
                    calls += 1
                }
            } else {
                encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: city.manifest.solidTriangleCount * 3)
                calls += 1
            }
            if aircraft != nil, aircraftSolids != nil {
                encoder.setArgumentTable(slot.aircraftSolidTable, stages: [.vertex, .fragment])
                encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: aircraftTriangleCount * 3)
                calls += 1
            }
        }
        encoder.setRenderPipelineState(linePipeline)
        encoder.setDepthStencilState(depthRead)
        if isTerrain {
            for (g, range) in terrainGroups.enumerated() where !skipLines {
                if tiled {
                    let runs = lineRuns[g]
                    guard !runs.isEmpty else { continue }
                    encoder.setArgumentTable(slot.lineTables[g], stages: [.vertex, .fragment])
                    for run in runs {
                        encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                               instanceCount: run.count, baseInstance: run.first - range.first)
                        calls += 1
                    }
                } else {
                    guard range.count > 0 else { continue }
                    encoder.setArgumentTable(slot.lineTables[g], stages: [.vertex, .fragment])
                    encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: range.count)
                    calls += 1
                }
            }
            if let dotPipeline = terrainDotPipeline, let table = slot.terrainDotTable, terrainDotCount > 0 {
                // After the lines, before the globe: depth read only, so the ridges hide the dots behind them.
                encoder.setRenderPipelineState(dotPipeline)
                encoder.setArgumentTable(table, stages: [.vertex, .fragment])
                encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: terrainDotCount)
                encoder.setRenderPipelineState(linePipeline)
                calls += 1
            }
        }
        for group in LineGroup.allCases where !skipLines && !isTerrain {
            let range = city.manifest.lineGroups[group.rawValue]
            if tiled {
                // Instance IDs are relative to the group's buffer offset, so `baseInstance` is the run's
                // first segment minus the group's first (the table is bound at that offset).
                let runs = lineRuns[group.rawValue]
                guard !runs.isEmpty else { continue }
                encoder.setArgumentTable(slot.lineTables[group.rawValue], stages: [.vertex, .fragment])
                for run in runs {
                    encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                           instanceCount: run.count, baseInstance: run.first - range.first)
                    calls += 1
                }
            } else {
                guard range.count > 0 else { continue }
                encoder.setArgumentTable(slot.lineTables[group.rawValue], stages: [.vertex, .fragment])
                encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: range.count)
                calls += 1
            }
        }
        if drawsGlobe, let table = slot.globeTable {
            // After the solids (depth read only, so buildings hide points) and the city's lines; max blending like the lines.
            encoder.setRenderPipelineState(pointPipeline)
            encoder.setArgumentTable(table, stages: [.vertex, .fragment])
            encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: globePointCount)
            encoder.setRenderPipelineState(linePipeline)
            calls += 1
        }
        if aircraft != nil, aircraftLines != nil {
            encoder.setArgumentTable(slot.aircraftLineTable, stages: [.vertex, .fragment])
            encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: aircraftSegmentCount)
            calls += 1
        }
        if let fullFrame {
            // The scene is in the frame texture. The window's pass: that frame dimmed behind everything, then the map.
            encoder.endEncoding()
            let window = MTL4RenderPassDescriptor()
            window.colorAttachments[0].texture = target.msaa
            window.colorAttachments[0].resolveTexture = resolve
            window.colorAttachments[0].loadAction = .clear
            window.colorAttachments[0].storeAction = .multisampleResolve
            window.colorAttachments[0].clearColor = pass.colorAttachments[0].clearColor
            window.depthAttachment.texture = target.depth
            window.depthAttachment.loadAction = .clear
            window.depthAttachment.storeAction = .dontCare
            window.depthAttachment.clearDepth = 0
            guard let second = commands.makeRenderCommandEncoder(descriptor: window) else {
                throw RenderError.gpu("could not create the full map's render encoder")
            }
            encoder = second
            corner.encodeImage(encoder: encoder, slot: slotIndex, draw: .background, texture: fullFrame,
                               rect: CGRect(x: 0, y: 0, width: width, height: height), drawableWidth: width, drawableHeight: height,
                               brightness: CornerMapRenderer.fullDimBrightness)
            calls += 1
        }
        if corner.mode.isOn {
            corner.encodeOverlay(encoder: encoder, slot: slotIndex, drawableWidth: width, drawableHeight: height,
                                 palette: palette, aircraft: mapAircraft)
        }
        if let fullFrame, let preview = corner.preview {
            corner.encodeImage(encoder: encoder, slot: slotIndex, draw: .preview, texture: fullFrame, rect: preview.image,
                               drawableWidth: width, drawableHeight: height, brightness: 1)
            calls += 1
        }
        // The labels, then the HUD last: the labels are laid out clear of the map and the lists, and the HUD is never covered.
        text.encode(encoder: encoder, slot: slotIndex)
        encoder.endEncoding()
        commands.endCommandBuffer()
        lastDrawCalls = calls
        lastEncodeMs = (CACurrentMediaTime() - encodeStart) * 1000

        let completion: DispatchSemaphore? = (drawable == nil && waitsForGPU) ? DispatchSemaphore(value: 0) : nil
        let stats = self.stats, inflight = self.inflight
        let options = MTL4CommitOptions()
        options.addFeedbackHandler { feedback in
            stats.store(seconds: feedback.gpuEndTime - feedback.gpuStartTime,
                        error: feedback.error?.localizedDescription)
            inflight.signal()
            completion?.signal()
        }
        if let drawable { queue.waitForDrawable(drawable) }
        queue.commit([commands], options: options)
        if let drawable {
            queue.signalDrawable(drawable)
            drawable.present()
            return previous.seconds
        }
        if drawable == nil, !waitsForGPU { return previous.seconds }
        completion?.wait()
        let result = stats.read()
        if let error = result.error { throw RenderError.gpu(error) }
        return result.seconds
    }

    /// The preview's plate: a black title band with its text, and a border round the panel, none of it over the image.
    static func previewPlate(_ preview: FullMapPreview, ink: SIMD3<Float>, scale: Double) -> (rects: [TextRect], runs: [TextRun]) {
        let p = preview.panel, b = preview.border
        var rects = [TextRect(x: p.minX, y: p.minY, width: p.width, height: preview.title.height, colour: .zero)]
        // The sides between the title and the image's edge, and below it, in black, then the ink border on the outside.
        rects.append(TextRect(x: p.minX, y: preview.image.minY, width: preview.image.minX - p.minX, height: preview.image.height + (p.maxY - preview.image.maxY), colour: .zero))
        rects.append(TextRect(x: preview.image.maxX, y: preview.image.minY, width: p.maxX - preview.image.maxX, height: preview.image.height + (p.maxY - preview.image.maxY), colour: .zero))
        rects.append(TextRect(x: preview.image.minX, y: preview.image.maxY, width: preview.image.width, height: p.maxY - preview.image.maxY, colour: .zero))
        rects += [TextRect(x: p.minX, y: p.minY, width: p.width, height: b, colour: ink),
                  TextRect(x: p.minX, y: p.maxY - b, width: p.width, height: b, colour: ink),
                  TextRect(x: p.minX, y: p.minY, width: b, height: p.height, colour: ink),
                  TextRect(x: p.maxX - b, y: p.minY, width: b, height: p.height, colour: ink)]
        let size = max(8, Int((FullMapPreview.textPt * scale).rounded()))
        let metrics = TextFont.metrics(pixelSize: size)
        let pad = preview.image.minX - p.minX
        let run = TextRun(text: FullMapPreview.titleText, x: p.minX + pad,
                          y: p.minY + ((preview.title.height - metrics.lineHeight) / 2).rounded(.down), pixelSize: size, ink: ink)
        return (rects, [run])
    }

    /// Fills `solidRuns` and `lineRuns` with the merged ranges of the tiles whose box can be on screen,
    /// plus the always-drawn ground quad, and sets the tile statistics. Tiles are in ascending order
    /// within each group, so adjacent visible tiles merge into one draw.
    private func gatherVisible(vp: simd_float4x4, eye: SIMD3<Float>, fovDegrees: Float, drawHidden: Bool,
                               tiles: TileIndex) {
        let frustum = Frustum(viewProjection: vp)
        solidRuns.removeAll(keepingCapacity: true)
        for g in lineRuns.indices { lineRuns[g].removeAll(keepingCapacity: true) }
        if drawHidden, tiles.always.solidCount > 0 {
            Renderer.appendRun(&solidRuns, first: tiles.always.solidFirst, count: tiles.always.solidCount)
        }
        var visible = 0
        var segments = 0
        for e in tiles.entries {
            // Render space: x = east, y = up, z = minus north (the same mapping as `StillView.camera`).
            let lo = SIMD3<Float>(Float(e.min[0]), Float(e.min[2]), -Float(e.max[1]))
            let hi = SIMD3<Float>(Float(e.max[0]), Float(e.max[2]), -Float(e.min[1]))
            guard frustum.intersects(min: lo, max: hi) else { continue }
            if let limit = activeDistance ?? drawDistance, LevelOfDetail.distance(from: eye, toBoxMin: lo, max: hi) > limit { continue }
            visible += 1
            if drawHidden, e.solidCount > 0 {
                Renderer.appendRun(&solidRuns, first: e.solidFirst, count: e.solidCount)
            }
            // Level of detail (brief T4): a shorter draw of the same range, so no extra geometry.
            var level = 1
            var tallIndex: Int? = nil
            if let lod = levelOfDetail {
                let distance = LevelOfDetail.distance(from: eye, toBoxMin: lo, max: hi)
                level = lod.level(distance: distance)
                // Brief T4b: at level 3, the buildings past the height cut for this distance.
                if level >= 3, let h = lod.minHeight(distance: distance, fovDegrees: fovDegrees),
                   let cuts = tiles.heightCutsM {
                    tallIndex = LevelOfDetail.heightCut(atOrBelow: h, cuts: cuts)
                }
            }
            if isTerrain {
                // One range per terrain line group; no level of detail.
                for g in 0..<min(terrainGroups.count, e.lines.count) {
                    let range = e.lines[g]
                    guard range.count > 0 else { continue }
                    Renderer.appendRun(&lineRuns[g], first: range.first, count: range.count)
                    segments += range.count
                }
                continue
            }
            for g in lineRuns.indices {
                let range = e.lines[g]
                if level >= 3, g == LineGroup.buildingsDefault.rawValue || g == LineGroup.roads.rawValue { continue }
                let reduced = level >= 2 && g <= LineGroup.buildingsDefault.rawValue
                var count = reduced ? min(range.farCount, range.count) : range.count
                if let i = tallIndex, let tall = range.tallCounts, i < tall.count {
                    // The tall buildings of this tile, not `farCount`, at level 3.
                    count = min(tall[i], range.count)
                }
                guard count > 0 else { continue }
                // A truncated range ends before the next range starts, so it never merges with it.
                Renderer.appendRun(&lineRuns[g], first: range.first, count: count)
                segments += count
            }
        }
        lastTilesDrawn = visible
        lastTilesTotal = tiles.entries.count
        lastSegmentsDrawn = segments
    }

    /// Appends a range, or extends the last one when it ends where this one starts.
    private static func appendRun(_ runs: inout [Run], first: Int, count: Int) {
        if let last = runs.last, last.first + last.count == first {
            runs[runs.count - 1].count += count
        } else {
            runs.append(Run(first: first, count: count))
        }
    }

    /// Resolved pixels of the most recent offscreen frame, BGRA, top row first.
    public func pixels() -> [UInt8] {
        target.readBGRA()
    }

    public func writePNG(to url: URL) throws {
        try Image.writePNG(bgra: pixels(), width: width, height: height, to: url)
    }
}
