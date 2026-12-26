import AppKit
import Metal
import SwiftUI
import AiTermUI

typealias Vector = SIMD4<Float>

enum Effect: Int, CaseIterable {
    case image, dissolve, revision, unfold, backdrop, guides, light, feather, pane, ring, border, letters, sky, flare, exchange, crystal, relief, orbitLight, focus, broadcast, label, planet, reflection, pressed

    // Each terminal glyph is twice as tall as it is wide.
    var columns: Int {
        switch self {
        case .letters: 96
        case .planet: 52
        default: 0
        }
    }

    /// A single set of names for Swift and the shader compiled from this checkout.
    static var header: String {
        let ids = allCases.map { "constant int fx_\($0) = \($0.rawValue);" }
        let grids = allCases.filter { $0.columns > 0 }.map { "constant uint \($0)Width = \($0.columns)u;" }
        let cell = "constant float2 atlasCell = float2(\(Space.inset)f, \(ANSI.step)f);"
        return (ids + grids + [cell, "constant float fx_headerRadius = \(Radius.panel / Pane.header)f;"]).joined(separator: "\n")
    }
}

func vec(_ a: Double = 0, _ b: Double = 0, _ c: Double = 0, _ d: Double = 0) -> Vector {
    Vector(Float(a), Float(b), Float(c), Float(d))
}

extension CGRect {
    var vector: Vector { vec(minX, minY, width, height) }
    var centrePoint: CGPoint { point(midX, midY) }
}

extension Color {
    @MainActor var rgba: Vector {
        let c = NSColor(self).usingColorSpace(.sRGB)!
        return vec(c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent)
    }
}

/// A plate's coordinates stay in native points, independent of bitmap density.
struct Plate {
    let texture: MTLTexture
    let size: CGSize
    var bounds: CGRect { CGRect(origin: .zero, size: size) }
}

/// Keep this in step with Layer in Stage.metal. A card vertex carries its
/// perspective divide so all fragments (including fine type) sample in one pass.
private struct Layer {
    var frame, crop, camera, angles, style, colour, fx, params, clip, mask, lens: Vector
}

struct RenderError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

@MainActor
final class Stage {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let width: Int, height: Int
    let root: URL
    private let pipeline: MTLRenderPipelineState
    private let letters: MTLRenderPipelineState
    private let planet: MTLRenderPipelineState
    let grind: MTLComputePipelineState
    private let relief: MTLRenderPipelineState
    private let crystal: MTLRenderPipelineState
    private let targets: [MTLTexture]
    private let paper: MTLTexture
    private let shutter: Shutter?
    private var encoder: MTLRenderCommandEncoder!
    private var offscreenWidth: Int?
    private var pupil = CGPoint.zero
    private var mask = Vector.zero
    private(set) var time: Double = 0
    private var originals: [String: Plate] = [:]
    private var used: Set<String> = []

    init(width: Int, root: URL, samples: Int? = 1) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue()
        else { throw RenderError("A Metal device is required") }
        self.root = root
        self.device = device
        self.queue = queue
        self.width = width
        self.height = width * 9 / 16
        let shaders = root.appending(path: "video/Shaders")
        var source = try String(contentsOf: shaders.appending(path: "Stage.metal"), encoding: .utf8)
        source = source.replacingOccurrences(of: "#include \"Effect.h\"", with: Effect.header)
        for module in ["Glass", "Moon", "Planets", "Crystal", "Relief"] {
            let body = try String(contentsOf: shaders.appending(path: "\(module).metal"), encoding: .utf8)
            source = source.replacingOccurrences(of: "#include \"\(module).metal\"", with: body)
        }
        let library = try device.makeLibrary(source: source, options: nil)
        let spec = MTLRenderPipelineDescriptor()
        spec.vertexFunction = library.makeFunction(name: "project")
        spec.fragmentFunction = library.makeFunction(name: "composite")
        let format: MTLPixelFormat = .bgra8Unorm
        let blend = spec.colorAttachments[0]!
        blend.isBlendingEnabled = true
        blend.sourceRGBBlendFactor = .one
        blend.destinationRGBBlendFactor = .oneMinusSourceAlpha
        blend.sourceAlphaBlendFactor = .one
        blend.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        blend.pixelFormat = format
        pipeline = try device.makeRenderPipelineState(descriptor: spec)
        spec.fragmentFunction = library.makeFunction(name: "crystal")
        crystal = try device.makeRenderPipelineState(descriptor: spec)
        spec.fragmentFunction = library.makeFunction(name: "relief")
        relief = try device.makeRenderPipelineState(descriptor: spec)
        grind = try device.makeComputePipelineState(function: library.makeFunction(name: "grind")!)
        spec.vertexFunction = library.makeFunction(name: "orbit")
        spec.fragmentFunction = library.makeFunction(name: "letter")
        letters = try device.makeRenderPipelineState(descriptor: spec)
        spec.vertexFunction = library.makeFunction(name: "planet")
        planet = try device.makeRenderPipelineState(descriptor: spec)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.renderTarget, .shaderRead, .shaderWrite]
        targets = (0..<2).map { _ in device.makeTexture(descriptor: desc)! }
        shutter = samples != 1 ? try Shutter(device: device, library: library, output: targets[0], count: samples) : nil
        desc.width = 1
        desc.height = 1
        paper = device.makeTexture(descriptor: desc)!
        var white = UInt32.max
        paper.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &white, bytesPerRow: 4)
    }

    func plate(_ image: CGImage, scale: Double, mipmaps: Bool = true) -> Plate {
        let w = image.width, h = image.height
        let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: mipmaps)
        spec.usage = .shaderRead
        spec.storageMode = .shared
        let texture = device.makeTexture(descriptor: spec)!
        let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: context.data!, bytesPerRow: w * 4)
        if mipmaps {
            let buffer = queue.makeCommandBuffer()!
            let encoder = buffer.makeBlitCommandEncoder()!
            encoder.generateMipmaps(for: texture)
            encoder.endEncoding()
            buffer.commit()
        }
        return Plate(texture: texture, size: CGSize(width: Double(w) / scale, height: Double(h) / scale))
    }

    func cached(_ key: String, scale: Double = 4, _ make: () -> CGImage) -> Plate {
        retained(key) { plate(make(), scale: scale) }
    }

    func retained(_ key: String, _ make: () -> Plate) -> Plate {
        used.insert(key)
        if let original = originals[key] { return original }
        let original = make()
        originals[key] = original
        return original
    }

    /// Hold a live composition on a texture without a trip through the CPU.
    /// Keep a second pixel in each direction for the window fold. The command
    /// buffer is queued before the one that samples this plate.
    func capture(_ key: String, _ draw: () -> Void) -> Plate {
        used.insert(key)
        if let original = originals[key] { return original }
        let density = width <= 4096 ? 2 : 1
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: targets[0].pixelFormat,
            width: width * density, height: height * density, mipmapped: true)
        desc.storageMode = .private
        desc.usage = [.renderTarget, .shaderRead]
        let texture = device.makeTexture(descriptor: desc)!
        let buffer = queue.makeCommandBuffer()!
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.colorAttachments[0].storeAction = .store
        let outer = encoder
        offscreenWidth = texture.width
        encoder = buffer.makeRenderCommandEncoder(descriptor: pass)!
        encoder.setRenderPipelineState(pipeline)
        draw()
        encoder.endEncoding()
        encoder = outer
        offscreenWidth = nil
        let blit = buffer.makeBlitCommandEncoder()!
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        buffer.commit()
        let original = Plate(texture: texture, size: gate.size)
        originals[key] = original
        return original
    }

    /// A cut can run the camera through a shot at a different speed.
    func at(_ instant: Double, _ take: () -> Void) {
        let clock = time
        time = instant
        take()
        time = clock
    }

    /// One frame can be on the GPU while Swift builds the next one.
    /// Use one queue for all exposures and alternate the two readbacks.
    /// A target is always drained before it is reused, even on sparse cuts.
    func render(_ frames: [Int], loop: Bool = false, still: Bool = false,
                write: (Int, Data) throws -> Void) throws {
        var pending: Exposure?
        for (i, frame) in frames.enumerated() {
            try autoreleasepool {
                let exposure = expose(frame: frame, loop: loop, still: still, into: targets[i % targets.count])
                if let pending { try write(pending.frame, pending.pixels()) }
                pending = exposure
            }
        }
        if let pending { try write(pending.frame, pending.pixels()) }
    }

    private struct Exposure {
        let frame: Int
        let image: MTLTexture
        let command: MTLCommandBuffer

        func pixels() throws -> Data {
            command.waitUntilCompleted()
            if let error = command.error { throw error }
            let w = image.width, h = image.height
            var data = Data(count: w * h * 4)
            data.withUnsafeMutableBytes { p in
                image.getBytes(p.baseAddress!, bytesPerRow: w * 4,
                               from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            }
            return data
        }
    }

    /// One exposure. All subframes read the same originals and
    /// motion curves. Only the resolved frame crosses from Metal to the CPU.
    private func expose(frame: Int, loop: Bool, still: Bool, into target: MTLTexture) -> Exposure {
        let rate = Double(loop ? Cover.fps : Edit.fps)
        let centre = Double(frame) / rate
        let count = shutter?.samples(at: centre, loop: loop) ?? 1
        let exposure = loop ? 0.38 - 0.19 * during(centre, 8.73, 10.11, 0.12)
                            : 0.5 - 0.27 * during(centre, 68.37, 69.15, 0.13)
        used.removeAll(keepingCapacity: true)
        let command = queue.makeCommandBuffer()!
        for i in 0..<count {
            let start = (Double(i) + 0.5) / Double(count) - 0.5
            let instant = still ? centre : centre + start * exposure / rate
            time = loop ? instant : max(0, instant)
            pupil = shutter?.pupil(i, count: count) ?? .zero
            mask = .zero
            let pass = MTLRenderPassDescriptor()
            let colour = pass.colorAttachments[0]!
            colour.texture = shutter?.image ?? target
            colour.loadAction = .clear
            colour.clearColor = MTLClearColorMake(0, 0, 0, 1)
            colour.storeAction = .store
            encoder = command.makeRenderCommandEncoder(descriptor: pass)!
            encoder.setRenderPipelineState(pipeline)
            if let shutter { encoder.setViewport(shutter.viewport(i, count: count)) }
            if loop { cover() } else { scene() }
            encoder.endEncoding()
            shutter?.accumulate(i, count: count, into: target, on: command)
        }
        command.commit()
        encoder = nil
        originals = originals.filter { used.contains($0.key) }
        return Exposure(frame: frame, image: target, command: command)
    }

    func png(_ pixels: Data, to url: URL) throws {
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: info),
                            provider: CGDataProvider(data: pixels as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        try image.writePNG(url)
    }

    /// Confine an in-header stack to the window. A close-up can grow freely
    /// above the header and then passes back through the same gate.
    func aperture(top: Double = 0, bottom: Double = gate.height, right: Double = gate.maxX + 460,
                  feather: Double = 0) {
        mask = top == 0 && bottom == gate.height && feather == 0 ? .zero : vec(top, bottom, feather, right)
    }

    func draw(_ art: Plate? = nil, in frame: CGRect, on camera: Camera = Camera(), crop: CGRect? = nil,
              radius: Double = 0, edge: Double = 0, shadow: Double = 0, alpha: Double = 1, depth: Double = 0,
              colour: Color = Palette.onAccent, mode: Effect = .image, params: Vector = .zero,
              clip: CGRect? = nil, outline: [Vector] = [], field: MTLTexture? = nil, at presentation: Double? = nil) {
        guard alpha > 0.0001, frame.width > 0, frame.height > 0 else { return }
        var uv = vec(0, 0, 1, 1)
        if let art, let crop {
            uv = crop.vector / vec(art.size.width, art.size.height, art.size.width, art.size.height)
        }
        let iris = mode == .relief ? 1 : camera.iris
        var layer = Layer(frame: frame.vector, crop: uv,
            camera: vec(camera.focus.x, camera.focus.y, camera.centre.x, camera.centre.y),
            angles: vec(camera.pitch, camera.yaw, camera.roll, camera.scale),
            style: vec(radius, edge, shadow, alpha), colour: colour.rgba, fx: vec(depth, Double(mode.rawValue), presentation ?? time, Double(offscreenWidth ?? width)),
            params: params, clip: clip?.vector ?? .zero, mask: mask,
            lens: vec(pupil.x * iris, pupil.y * iris, camera.focalScale, camera.iris))
        encoder.setVertexBytes(&layer, length: MemoryLayout<Layer>.stride, index: 0)
        encoder.setFragmentBytes(&layer, length: MemoryLayout<Layer>.stride, index: 0)
        if outline.isEmpty {
            encoder.setFragmentBytes(&layer, length: MemoryLayout<Vector>.stride, index: 1)
        } else {
            outline.withUnsafeBytes { bytes in
                precondition(bytes.count <= 4096)
                encoder.setFragmentBytes(bytes.baseAddress!, length: bytes.count, index: 1)
            }
        }
        encoder.setFragmentTexture(art?.texture ?? paper, index: 0)
        encoder.setFragmentTexture(field ?? paper, index: 1)
        if mode == .letters || mode == .planet {
            encoder.setRenderPipelineState(mode == .letters ? letters : planet)
            let count = mode.columns * (mode.columns / 2)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
            encoder.setRenderPipelineState(pipeline)
        } else {
            if mode == .crystal { encoder.setRenderPipelineState(crystal) }
            if mode == .relief { encoder.setRenderPipelineState(relief) }
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            if mode == .crystal || mode == .relief { encoder.setRenderPipelineState(pipeline) }
        }
    }

    func backdrop(light: Color = Palette.muted, energy: Double = 1) {
        draw(in: gate, colour: light, mode: .backdrop, params: vec(energy))
    }
}
