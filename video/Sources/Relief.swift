import Metal
import simd
import SwiftUI
import AiTermUI
@testable import AiTerm

/// A camera exposure moves through many angles without changing the glass.
/// Keep the measured outlines and colours independent of the lighting and pose.
@MainActor
struct Relief {
    let key: String
    let hasLogo: Bool
    let surface: Imprint
    var uniforms: [Vector]

    private static let sheet = [GlassMaterial.sheetEdge.rgba]
        + GlassMaterial.sheet.stops.map { $0.color.rgba }
        + GlassMaterial.sheetWall.stops.map { $0.color.rgba }

    init(_ mark: StackMark?, at t: Double, axes: Vector, focus: Double, above: Vector, strength: Vector, glow: GlassLight?) {
        let item = mark?.glass
        let foot = item.map { Isometry.foot($0.foot(at: t)) } ?? .zero
        var lights = Vector.zero
        if let item, item.isConnected {
            for i in 0..<4 { lights[i] = Float(GlassMotion.arrive(t, late: 0.2 + 0.02 * Double(i))) }
        }
        var spot = Vector.zero, lamp = Vector.zero
        if let item, let glow, glow.power > 0 {
            let pose = item.panes[glow.pane].pose(at: t, reach: item.reach)
            let lit = point(0, glow.point.y).applying(pose.front)
            let yz = Isometry.yz(lit.x, lit.y)
            spot = vec(glow.point.x, yz.x, yz.y, glow.radius)
            lamp = glow.tint.rgba
            lamp.w = Float(glow.power)
        }
        // Match CastStack, then one CastPane per part of this mark.
        uniforms = [
            axes, vec(foot.x, foot.y, Double(item?.scale ?? 1), Double(item?.panes.count ?? 0)),
            lights, spot, lamp, above, strength, vec(focus)
        ] + Self.sheet
        guard let item, let mark else {
            key = "field-empty"
            surface = Imprint()
            hasLogo = false
            return
        }
        let stock = Stock.forMark(mark)
        hasLogo = stock.hasLogo
        let shape = GlassMotion.arrive(t, late: 0) == 0 ? 0 : (t < 1.5 ? t : 1)
        key = stock.key + String(shape)
        surface = shape == 0 ? stock.flat : shape == 1 ? stock.raised : Imprint(item.panes, at: shape)
        for (i, pane) in item.panes.enumerated() {
            let pose = pane.pose(at: t, reach: item.reach)
            let origin = Isometry.yz(pose.front.tx, pose.front.ty)
            let up = Isometry.yz(pose.front.c, pose.front.d)
            let back = Isometry.yz(pose.depth.dx, pose.depth.dy)
            uniforms += [
                surface.slices[2 * i], vec(origin.x, origin.y, up.x, up.y),
                vec(back.x, back.y, GlassMotion.ease(t, 0.4 + pane.late, 1.04), pane.glass.face.stops[1].location)
            ]
            uniforms += stock.pigments[i]
        }
    }

    private struct Stock {
        let key: String
        let hasLogo: Bool
        let pigments: [[Vector]]
        let flat, raised: Imprint

        @MainActor private static var originals = [StackMark: Stock]()
        @MainActor static func forMark(_ mark: StackMark) -> Stock {
            if let stored = originals[mark] { return stored }
            let panes = mark.glass.panes
            let pigments = panes.map { pane -> [Vector] in
                let material = pane.glass
                let logo = pane.logo
                var stops = [
                    vec(Double(logo?.middle.x ?? 0), Double(logo?.middle.y ?? 0), Double(logo?.size ?? 0)),
                    logo?.glow.rgba ?? .zero, pane.inks.first?.colour.rgba ?? .zero,
                    material.top.rgba, material.side.rgba, material.bevel.rgba, material.shine.rgba, material.back.rgba
                ]
                stops += material.face.stops.map { $0.color.rgba }
                stops += material.rim.stops.map { $0.color.rgba }
                return stops
            }
            let result = Stock(key: "field-\(originals.count)-", hasLogo: panes.contains { $0.logo != nil },
                               pigments: pigments, flat: Imprint(panes, at: 0), raised: Imprint(panes, at: 1))
            originals[mark] = result
            return result
        }
    }
}

/// Each slice contains two signed distance fields, the native outline and
/// its face ink. Rigid motion and the camera can reuse the same slices.
@MainActor
struct Imprint {
    private var paths = [Vector]()
    private(set) var slices = [Vector]()

    init(_ panes: [GlassPane] = [], at t: Double = 0) {
        for pane in panes {
            let face = pane.shape(GlassMotion.arrive(t, late: pane.late + 0.08))
            let ink = pane.inks.flatMap { $0.shape(GlassMotion.arrive(t, late: pane.late + 0.06 + $0.late)) }
            let start = paths.count
            var bounds = CGRect.null
            for line in face { append(line, to: &bounds) }
            let middle = paths.count
            var scratch = CGRect.null
            for line in ink { append(line, to: &scratch) }
            let padded = bounds.insetBy(dx: -4, dy: -4)
            slices += [padded.vector, vec(Double(start), Double(middle), Double(paths.count))]
        }
    }

    /// Native corners are sampled for a 232 pt header. In a macro lens a
    /// light would jump between those facets. Fit a shared tangent through
    /// each original vertex, preserving the straight runs and end points.
    private mutating func append(_ line: [CGPoint], to bounds: inout CGRect) {
        typealias XY = SIMD2<Double>
        let count = line.count
        guard count > 2 else { return }
        let points = line.map { XY($0.x, $0.y) }
        var tangents = [XY]()
        for (i, p) in points.enumerated() {
            let a = p - points[(i + count - 1) % count], b = points[(i + 1) % count] - p
            let l = length(a), r = length(b)
            let left = a / max(0.0001, l), right = b / max(0.0001, r)
            let v = l > 2.5 * r ? left : r > 2.5 * l ? right : left + right
            tangents.append(v / max(0.0001, length(v)))
        }
        for i in points.indices {
            let next = (i + 1) % count
            let a = points[i], b = points[next], span = length(b - a)
            guard span > 0.0001 else { continue }
            let m = tangents[i], n = tangents[next]
            let steps = dot(m, n) > 0.99999 ? 1 : min(6, Int(ceil(span)))
            var from = a
            for j in 1...steps {
                let t = Double(j) / Double(steps), u = 1 - t
                let h = t * t * (3 - 2 * t)
                let to = a + (b - a) * h + (u * m - t * n) * (t * u * span)
                paths.append(vec(from.x, from.y, to.x - from.x, to.y - from.y))
                bounds = bounds.union(CGRect(origin: point(to.x, to.y), size: .zero))
                from = to
            }
        }
    }

    func cast(device: MTLDevice, queue: MTLCommandQueue, pipeline: MTLComputePipelineState) -> Plate {
        let size = slices.isEmpty ? 1 : 288
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float,
            width: size, height: size, mipmapped: false)
        descriptor.textureType = .type2DArray
        descriptor.arrayLength = max(1, slices.count / 2)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite]
        let texture = device.makeTexture(descriptor: descriptor)!
        let plate = Plate(texture: texture, size: CGSize(width: size, height: size))
        guard !slices.isEmpty else { return plate }
        let buffer = queue.makeCommandBuffer()!
        let encoder = buffer.makeComputeCommandEncoder()!
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(texture, index: 0)
        slices.withUnsafeBytes { bytes in
            encoder.setBytes(bytes.baseAddress!, length: bytes.count, index: 0)
        }
        paths.withUnsafeBytes { bytes in
            let data = device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count)!
            encoder.setBuffer(data, offset: 0, index: 1)
        }
        let group = MTLSize(width: pipeline.threadExecutionWidth, height: 4, depth: 1)
        let count = MTLSize(width: size, height: size, depth: descriptor.arrayLength)
        encoder.dispatchThreads(count, threadsPerThreadgroup: group)
        encoder.endEncoding()
        buffer.commit()
        return plate
    }
}
