import Foundation
import Metal

/// The exposure has a 180° shutter. Sample on a small subpixel circle to
/// smooth fine glass edges and specular highlights as the camera moves.
@MainActor
struct Shutter {
    let count: Int?
    let image, sum: MTLTexture
    private let pipeline: MTLComputePipelineState

    init(device: MTLDevice, library: MTLLibrary, output: MTLTexture, count: Int?) throws {
        self.count = count
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: output.pixelFormat,
            width: output.width, height: output.height, mipmapped: false)
        desc.storageMode = .private
        desc.usage = [.renderTarget, .shaderRead]
        image = device.makeTexture(descriptor: desc)!
        desc.pixelFormat = .rgba32Float
        desc.usage = [.shaderRead, .shaderWrite]
        sum = device.makeTexture(descriptor: desc)!
        pipeline = try device.makeComputePipelineState(function: library.makeFunction(name: "expose")!)
    }

    /// Override the adaptive exposure for previews, proofs and stills.
    /// The long lateral slide moves type across sixty pixels of the HD
    /// image in a single exposure. Twice as far in the 4K master.
    func samples(at t: Double, loop: Bool) -> Int {
        if let count { return count }
        if loop { return Cover.swishes.contains { $0.contains(t) } ? 39 : 25 }
        let large = image.width > 1920
        // Fast window changes move whole rows of defocused text past the
        // lens. Keep their aperture samples as dense as the lateral tab slide.
        if Edit.racks.contains(where: { $0.contains(t) }) ||
            (Edit.chart..<(Edit.chart + Edit.slideDuration)).contains(t) {
            return large ? 125 : 65
        }
        let close = Edit.closeUps.contains { $0.contains(t) }
        let sweep = Edit.swishes.contains { $0.contains(t) }
        if close && sweep { return large ? 49 : 39 }
        if close || sweep { return large ? 49 : 25 }
        if Edit.holds.contains(where: { $0.contains(t) }) { return 9 }
        return large ? 25 : 15
    }

    /// Order lens and subpixel samples independently. Each pair of rays
    /// crosses the pupil on a diameter, and each set covers the whole disk.
    /// Each stride is coprime to its count. The offsets minimise streaks on
    /// text and glass edges, checked against densely sampled exposures.
    private func pattern(_ n: Int) -> (screen: Double, stride: Int, first: Int) {
        switch n {
        case 9: (2, 5, 2)
        case 15: (7, 11, 9)
        case 25: (8, 21, 4)
        case 39: (16, 35, 2)
        case 49: (19, 45, 13)
        case 65: (27, 61, 16)
        case 125: (48, 81, 70)
        default: ((Double(n) * 0.381966).rounded(), 1, 0)
        }
    }

    func pupil(_ index: Int, count: Int) -> CGPoint {
        let p = pattern(count)
        let j = (index * p.stride + p.first) % count
        let k = (j / 2 + 1) % (count / 2 + 1)
        let radius = sqrt(Double(2 * k) / Double(count)) * (j.isMultiple(of: 2) ? 1 : -1)
        let angle = Double(k) * .pi * 0.61803398875
        return point(cos(angle) * radius, sin(angle) * radius)
    }

    func viewport(_ index: Int, count: Int) -> MTLViewport {
        let p = pattern(count)
        let phase = Double(index) * 2 * .pi / Double(count) * p.screen
        // Keep the total reconstruction footprint close to one pixel
        // after the shader's own bilinear texture lookup.
        let radius = 0.316
        let dx = radius * cos(phase)
        let dy = radius * sin(phase)
        return MTLViewport(originX: dx, originY: dy, width: Double(image.width), height: Double(image.height),
                           znear: 0, zfar: 1)
    }

    func accumulate(_ index: Int, count: Int, into output: MTLTexture, on buffer: MTLCommandBuffer) {
        let mix = buffer.makeComputeCommandEncoder()!
        mix.setComputePipelineState(pipeline)
        mix.setTexture(image, index: 0)
        mix.setTexture(sum, index: 1)
        mix.setTexture(output, index: 2)
        var step = SIMD2<UInt32>(UInt32(index), UInt32(count))
        mix.setBytes(&step, length: MemoryLayout.size(ofValue: step), index: 0)
        let w = pipeline.threadExecutionWidth
        let group = MTLSize(width: w, height: min(8, pipeline.maxTotalThreadsPerThreadgroup / w), depth: 1)
        let grid = MTLSize(width: image.width, height: image.height, depth: 1)
        mix.dispatchThreads(grid, threadsPerThreadgroup: group)
        mix.endEncoding()
    }
}
