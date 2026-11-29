import CoreGraphics
import CoreText
import Foundation
import Metal
import AppKit
import simd

// The Metal text path (1.4 step 3, spike 3): Core Text rasterises each (size, character) once, at its exact pixel size,
// into an R8 atlas; each glyph is one instanced quad; a run may have a black plate behind it; the HUD is drawn with no
// depth test. Labels in step 4 will set `depth` per glyph and use a depth-tested pipeline (the attachment is memoryless,
// as in Offscreen.swift). Atlas texels for a solid colour sit at the atlas origin (a 2 by 2 white block), so plates and
// rules are glyph instances too.

/// Shaders for text: one instance per glyph quad, sampled from the atlas, or solid (plates).
enum TextShaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct TU { float2 viewport; float2 pad; };
    struct GI { float4 rect; float4 uv; float4 colour; float4 extra; };
    struct TOut { float4 pos [[position]]; float2 local; float4 uv; float4 colour; float solid; };
    vertex TOut textV(uint vid [[vertex_id]], uint iid [[instance_id]], const device GI *g [[buffer(0)]], constant TU &u [[buffer(1)]]) {
        const float2 c[6] = { {0,0},{1,0},{0,1},{0,1},{1,0},{1,1} };
        GI q = g[iid];
        float2 local = c[vid] * q.rect.zw;
        float2 pix = q.rect.xy + local;
        // extra.z = 1 for a label: its depth (reverse-Z, from the anchor) is tested against the scene; the HUD has none.
        float z = q.extra.z > 0.5 ? q.extra.y : 0.0;
        TOut o;
        o.pos = float4(pix.x / u.viewport.x * 2.0 - 1.0, 1.0 - pix.y / u.viewport.y * 2.0, z, 1.0);
        o.local = local;
        o.uv = q.uv;
        o.colour = q.colour;
        o.solid = q.extra.x;
        return o;
    }
    fragment float4 textF(TOut i [[stage_in]], texture2d<float, access::read> atlas [[texture(0)]]) {
        float coverage = 1.0;
        if (i.solid < 0.5) {
            float2 t = i.uv.xy + floor(i.local);
            coverage = atlas.read(uint2(t)).r;
        }
        return float4(i.colour.rgb, i.colour.a * coverage);
    }
    """
}

/// The HUD font's metrics at a pixel size, from Core Text (the monospaced system font, SF Mono). Cached per size; the
/// lock makes it safe from any thread, and the layout code asks it once per size.
public enum TextFont {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [Int: TextMetrics] = [:]

    public static func metrics(pixelSize: Int) -> TextMetrics {
        lock.lock()
        defer { lock.unlock() }
        if let m = cache[pixelSize] { return m }
        let font = NSFont.monospacedSystemFont(ofSize: CGFloat(pixelSize), weight: .regular) as CTFont
        var glyph = CTFontGetGlyphWithName(font, "M" as CFString)
        var advance = CGSize.zero
        CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        let leading = CTFontGetLeading(font)
        let m = TextMetrics(advance: Double(ceil(advance.width)), lineHeight: Double(ceil(ascent + descent + leading)),
                            ascent: Double(ceil(ascent)))
        cache[pixelSize] = m
        return m
    }
}

/// A solid rectangle drawn before the runs (the strip's black band and its ink rule). Drawn in drawable pixels. With a
/// `depth` it is a label's piece: drawn in the scene, hidden by nearer geometry (see `TextRenderer`).
public struct TextRect: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var colour: SIMD3<Float>
    public var alpha: Float
    /// The reverse-Z depth to test against the scene, or nil for the HUD (drawn on top).
    public var depth: Float?

    public init(x: Double, y: Double, width: Double, height: Double, colour: SIMD3<Float>, alpha: Float = 1, depth: Float? = nil) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.colour = colour
        self.alpha = alpha
        self.depth = depth
    }
}

/// One glyph instance as the shader reads it (64 bytes). `rect` is x, y, width, height in drawable pixels from the
/// top left; `uv` is the atlas cell's top left (x, y) and the cell's size (z, w) in texels.
struct GlyphInstance {
    var rect: SIMD4<Float>
    var uv: SIMD4<Float>
    var colour: SIMD4<Float>
    /// x: 1 for a solid quad (a plate), 0 for a glyph. y: the depth. z: 1 for a label (depth tested), 0 for the HUD.
    var extra: SIMD4<Float>
}

/// A black plate behind a run, drawn first so the text sits on it.
public struct TextPlate: Sendable, Equatable {
    public var colour: SIMD3<Float>
    public var alpha: Float
    /// Pixels added on every side of the run's box.
    public var padding: Double

    public init(colour: SIMD3<Float> = .zero, alpha: Float = 1, padding: Double = 4) {
        self.colour = colour
        self.alpha = alpha
        self.padding = padding
    }
}

/// One line of text to draw: where its top left is, in drawable pixels, its font size in pixels, its ink and opacity.
/// `tracking` adds letter spacing in pixels; `depth` makes it a label (depth tested in the scene) instead of HUD text.
public struct TextRun: Sendable, Equatable {
    public var text: String
    public var x: Double
    public var y: Double
    public var pixelSize: Int
    public var ink: SIMD3<Float>
    public var opacity: Float
    public var plate: TextPlate?
    public var tracking: Double
    public var depth: Float?

    public init(text: String, x: Double, y: Double, pixelSize: Int, ink: SIMD3<Float>, opacity: Float = 1, plate: TextPlate? = nil,
                tracking: Double = 0, depth: Float? = nil) {
        self.text = text
        self.x = x
        self.y = y
        self.pixelSize = pixelSize
        self.ink = ink
        self.opacity = opacity
        self.plate = plate
        self.tracking = tracking
        self.depth = depth
    }
}

/// The glyph atlas: an R8 texture of rasterised characters, packed in shelves. Grows by doubling its height when full;
/// the old texture stays resident for the frames still in flight (see `TextRenderer`).
final class GlyphAtlas {
    struct Cell {
        let x: Int
        let y: Int
        let width: Int
        let height: Int
    }

    static let width = 2048
    /// The solid block at the origin, for plates and rules.
    static let solidSize = 2

    private(set) var height = 1024
    private(set) var pixels: [UInt8]
    private var cells: [UInt32: Cell] = [:]
    /// Shelf packing: the x of the next free slot on the current shelf, the shelf's top, and its height.
    private var shelfX = 0
    private var shelfY = 0
    private var shelfHeight = 0
    private(set) var generation = 0
    /// Set when the texture must be (re)created with the current size.
    private(set) var grew = false

    private let device: MTLDevice
    private(set) var texture: MTLTexture

    init(device: MTLDevice) throws {
        self.device = device
        pixels = [UInt8](repeating: 0, count: Self.width * height)
        texture = try Self.makeTexture(device: device, height: height)
        // The solid block.
        for y in 0..<Self.solidSize { for x in 0..<Self.solidSize { pixels[y * Self.width + x] = 255 } }
        shelfX = Self.solidSize
        shelfHeight = Self.solidSize
        upload(region: Cell(x: 0, y: 0, width: Self.solidSize, height: Self.solidSize))
    }

    static func makeTexture(device: MTLDevice, height: Int) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead]
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { throw RenderError.gpu("could not create the glyph atlas") }
        return t
    }

    /// Metrics for a pixel size (see `TextFont`).
    func metrics(pixelSize: Int) -> TextMetrics {
        TextFont.metrics(pixelSize: pixelSize)
    }

    /// The atlas cell of a character at a size, rasterising it on first use. Nil when the character has no ink (a space).
    func cell(scalar: UInt32, pixelSize: Int) -> Cell? {
        let key = UInt32(pixelSize) << 24 | scalar
        if let c = cells[key] { return c }
        let m = metrics(pixelSize: pixelSize)
        let w = Int(m.advance), h = Int(m.lineHeight)
        guard let spot = reserve(width: w, height: h) else { return nil }
        guard let scalarValue = Unicode.Scalar(scalar) else { return nil }
        // Rasterise: white ink on black, the baseline `ascent` below the top of the cell.
        let font = NSFont.monospacedSystemFont(ofSize: CGFloat(pixelSize), weight: .regular) as CTFont
        var bitmap = [UInt8](repeating: 0, count: w * h)
        bitmap.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            context.setFillColor(gray: 1, alpha: 1)
            var utf16 = Array(String(scalarValue).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
            CTFontGetGlyphsForCharacters(font, &utf16, &glyphs, utf16.count)
            var glyph = glyphs.first ?? 0
            var position = CGPoint(x: 0, y: CGFloat(h) - CGFloat(m.ascent))
            CTFontDrawGlyphs(font, &glyph, &position, 1, context)
        }
        for row in 0..<h {
            let dst = (spot.y + row) * Self.width + spot.x
            for col in 0..<w { pixels[dst + col] = bitmap[row * w + col] }
        }
        let cell = spot
        cells[key] = cell
        upload(region: cell)
        return cell
    }

    /// Finds room for a w by h cell: the current shelf, else a new shelf, else more height (the texture grows).
    private func reserve(width w: Int, height h: Int) -> Cell? {
        if shelfX + w > Self.width {
            shelfY += shelfHeight
            shelfX = 0
            shelfHeight = 0
        }
        if shelfY + h > height {
            grow(to: max(height * 2, shelfY + h))
        }
        let spot = Cell(x: shelfX, y: shelfY, width: w, height: h)
        shelfX += w
        shelfHeight = max(shelfHeight, h)
        return spot
    }

    private func grow(to newHeight: Int) {
        var bigger = [UInt8](repeating: 0, count: Self.width * newHeight)
        bigger.replaceSubrange(0..<pixels.count, with: pixels)
        pixels = bigger
        height = newHeight
        generation += 1
        grew = true
    }

    /// Writes a cell's texels into the texture. A new texture after growth is written whole by `replaceTexture`.
    private func upload(region c: Cell) {
        guard !grew else { return }
        pixels.withUnsafeBufferPointer { buffer in
            let start = c.y * Self.width + c.x
            texture.replace(region: MTLRegionMake2D(c.x, c.y, c.width, c.height), mipmapLevel: 0,
                            withBytes: buffer.baseAddress! + start, bytesPerRow: Self.width)
        }
    }

    /// After growth: a new texture of the grown size, with every texel written. The caller keeps the old one resident
    /// until the frames that read it have finished.
    func replaceTexture() throws -> (old: MTLTexture, new: MTLTexture) {
        let old = texture
        let made = try Self.makeTexture(device: device, height: height)
        pixels.withUnsafeBufferPointer { buffer in
            made.replace(region: MTLRegionMake2D(0, 0, Self.width, height), mipmapLevel: 0,
                         withBytes: buffer.baseAddress!, bytesPerRow: Self.width)
        }
        texture = made
        grew = false
        return (old, made)
    }
}

/// The HUD's text on the Metal side: the atlas, one pipeline and one draw per frame, and per-frame-slot instance buffers
/// and argument tables (as the corner map does). Nothing is allocated per frame once the atlas is warm.
final class TextRenderer {
    /// Instances a frame may draw; more are dropped (the HUD is a few hundred glyphs).
    static let capacity = 16_384

    private let device: MTLDevice
    private let residency: MTLResidencySet
    let atlas: GlyphAtlas
    private let pipeline: MTLRenderPipelineState
    private let depthNone: MTLDepthStencilState
    private let framesInFlight: Int
    private var instances: [MTLBuffer] = []
    private var uniforms: [MTLBuffer] = []
    private var tables: [MTL4ArgumentTable] = []
    /// Textures replaced by growth, with the frame count when each was retired; released after the frames in flight.
    private var retired: [(texture: MTLTexture, frame: Int)] = []
    private var frame = 0
    private var scratch: [GlyphInstance] = []
    /// The number of HUD instances and label instances the last `prepare` wrote for each slot. Labels follow the HUD.
    private(set) var lastCount = [Int](repeating: 0, count: 0)
    private(set) var lastLabelCount = [Int](repeating: 0, count: 0)
    /// Labels: depth tested against the scene, no writes.
    private let depthTest: MTLDepthStencilState

    init(device: MTLDevice, compiler: MTL4Compiler, residency: MTLResidencySet, framesInFlight: Int) throws {
        self.device = device
        self.residency = residency
        self.framesInFlight = framesInFlight
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: TextShaders.source, options: nil)
        } catch {
            throw RenderError.shaderCompile("text: \(error)")
        }
        func function(_ name: String) -> MTL4LibraryFunctionDescriptor {
            let f = MTL4LibraryFunctionDescriptor()
            f.name = name
            f.library = library
            return f
        }
        let d = MTL4RenderPipelineDescriptor()
        d.vertexFunctionDescriptor = function("textV")
        d.fragmentFunctionDescriptor = function("textF")
        d.rasterSampleCount = OffscreenTarget.sampleCount
        let colour = d.colorAttachments[0]!
        colour.pixelFormat = .bgra8Unorm
        colour.blendingState = .enabled
        colour.sourceRGBBlendFactor = .sourceAlpha
        colour.destinationRGBBlendFactor = .oneMinusSourceAlpha
        colour.sourceAlphaBlendFactor = .one
        colour.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try compiler.makeRenderPipelineState(descriptor: d)

        let depth = MTLDepthStencilDescriptor()
        depth.depthCompareFunction = .always
        depth.isDepthWriteEnabled = false
        guard let none = device.makeDepthStencilState(descriptor: depth) else {
            throw RenderError.gpu("could not create the text depth state")
        }
        depthNone = none
        let test = MTLDepthStencilDescriptor()
        test.depthCompareFunction = .greater     // reverse-Z: nearer geometry has the larger depth
        test.isDepthWriteEnabled = false
        guard let tested = device.makeDepthStencilState(descriptor: test) else {
            throw RenderError.gpu("could not create the label depth state")
        }
        depthTest = tested

        atlas = try GlyphAtlas(device: device)

        let tableDescriptor = MTL4ArgumentTableDescriptor()
        tableDescriptor.maxBufferBindCount = 2
        tableDescriptor.maxTextureBindCount = 1
        for _ in 0..<framesInFlight {
            guard let buffer = device.makeBuffer(length: Self.capacity * MemoryLayout<GlyphInstance>.stride, options: .storageModeShared),
                  let u = device.makeBuffer(length: MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared) else {
                throw RenderError.gpu("could not create the text buffers")
            }
            instances.append(buffer)
            uniforms.append(u)
            tables.append(try device.makeArgumentTable(descriptor: tableDescriptor))
        }
        lastCount = [Int](repeating: 0, count: framesInFlight)
        lastLabelCount = [Int](repeating: 0, count: framesInFlight)
    }

    /// Allocations the renderer's residency set must hold at start. The renderer commits them with its own set.
    var allocations: [MTLAllocation] { [atlas.texture] + instances + uniforms }

    /// Writes this frame's glyph instances into the slot's buffer: the HUD first, then the labels. Runs are drawn in order
    /// within each batch: plates first, then the glyphs of each run. Call once per frame, before the frame's encoder (the
    /// slot's previous frame has finished).
    func prepare(slot: Int, rects: [TextRect], runs: [TextRun], labelRects: [TextRect], labelRuns: [TextRun],
                 drawableWidth: Int, drawableHeight: Int) {
        frame += 1
        scratch.removeAll(keepingCapacity: true)
        // Items without a depth (the HUD, label text and borders) first; items with a depth (label stems) after them.
        appendInstances(rects: rects, runs: runs, depthed: false)
        appendInstances(rects: labelRects, runs: labelRuns, depthed: false)
        let hudCount = min(scratch.count, Self.capacity)
        appendInstances(rects: labelRects, runs: labelRuns, depthed: true)
        let count = min(scratch.count, Self.capacity)
        let index = slot % framesInFlight
        lastCount[index] = hudCount
        lastLabelCount[index] = count - hudCount
        let target = instances[index].contents().assumingMemoryBound(to: GlyphInstance.self)
        for i in 0..<count { target[i] = scratch[i] }
        uniforms[index].contents().storeBytes(of: SIMD4(Float(drawableWidth), Float(drawableHeight), 0, 0), as: SIMD4<Float>.self)
        retire()
    }

    /// The instances of the rectangles and runs with (`depthed`) or without a depth, in order, appended to `scratch`.
    private func appendInstances(rects: [TextRect], runs: [TextRun], depthed: Bool) {
        for rect in rects where (rect.depth != nil) == depthed {
            scratch.append(GlyphInstance(rect: SIMD4(Float(rect.x), Float(rect.y), Float(rect.width), Float(rect.height)),
                                         uv: SIMD4(0, 0, Float(GlyphAtlas.solidSize), Float(GlyphAtlas.solidSize)),
                                         colour: SIMD4(rect.colour, rect.alpha),
                                         extra: SIMD4(1, Float(rect.depth ?? 0), rect.depth == nil ? 0 : 1, 0)))
        }
        for run in runs where run.opacity > 0 && !run.text.isEmpty && (run.depth != nil) == depthed {
            let base = atlas.metrics(pixelSize: run.pixelSize)
            let metrics = TextMetrics(advance: base.advance + run.tracking, lineHeight: base.lineHeight, ascent: base.ascent)
            let geometry = TextLayout.geometry(run.text, metrics: metrics)
            let depth = Float(run.depth ?? 0), isLabel: Float = run.depth == nil ? 0 : 1
            if let plate = run.plate {
                let p = plate.padding
                let rect = SIMD4<Float>(Float(run.x - p), Float(run.y - p), Float(geometry.width + 2 * p), Float(geometry.height + 2 * p))
                scratch.append(GlyphInstance(rect: rect, uv: SIMD4(0, 0, Float(GlyphAtlas.solidSize), Float(GlyphAtlas.solidSize)),
                                             colour: SIMD4(plate.colour, plate.alpha * run.opacity), extra: SIMD4(1, depth, isLabel, 0)))
            }
            for glyph in geometry.glyphs {
                guard let cell = atlas.cell(scalar: glyph.scalar, pixelSize: run.pixelSize) else { continue }
                scratch.append(GlyphInstance(rect: SIMD4(Float(run.x + glyph.x), Float(run.y), Float(cell.width), Float(cell.height)),
                                             uv: SIMD4(Float(cell.x), Float(cell.y), Float(cell.width), Float(cell.height)),
                                             colour: SIMD4(run.ink, run.opacity), extra: SIMD4(0, depth, isLabel, 0)))
            }
        }
    }

    /// Growth: the new atlas joins the residency set and the old one stays in it until the frames in flight have
    /// finished (a frame still reads the old texture). Then the old one leaves the set.
    private func retire() {
        if atlas.grew, let swap = try? atlas.replaceTexture() {
            residency.addAllocations([swap.new])
            residency.commit()
            retired.append((swap.old, frame))
        }
        let expired = retired.filter { frame - $0.frame > framesInFlight }
        if !expired.isEmpty {
            residency.removeAllocations(expired.map { $0.texture as MTLAllocation })
            residency.commit()
            retired.removeAll { frame - $0.frame > framesInFlight }
        }
    }

    /// Draws the slot's labels (depth tested against the scene) and then the HUD (no depth) in the current pass. The buffer
    /// holds the HUD's instances first, then the labels', so the labels are drawn from the HUD's count on.
    func encode(encoder: MTL4RenderCommandEncoder, slot: Int) {
        let index = slot % framesInFlight
        let hud = lastCount[index], labels = lastLabelCount[index]
        guard hud + labels > 0 else { return }
        let table = tables[index]
        table.setAddress(instances[index].gpuAddress, index: 0)
        table.setAddress(uniforms[index].gpuAddress, index: 1)
        table.setTexture(atlas.texture.gpuResourceID, index: 0)
        encoder.setRenderPipelineState(pipeline)
        encoder.setArgumentTable(table, stages: [.vertex, .fragment])
        if labels > 0 {
            encoder.setDepthStencilState(depthTest)
            encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: labels, baseInstance: hud)
        }
        if hud > 0 {
            encoder.setDepthStencilState(depthNone)
            encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: hud)
        }
    }
}
