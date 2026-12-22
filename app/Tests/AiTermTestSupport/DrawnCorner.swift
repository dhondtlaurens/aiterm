import AppKit
import SwiftUI

/// Which of `candidates` a view's corners are drawn at, read off its pixels rather than the token it names: the
/// radius whose rounded rectangle, drawn at the same size, covers the view's own shape best. `inset` looks at what
/// is drawn that far inside the edge, and `isInk` says which of its pixels belong to the shape; by default every
/// pixel that is not clear.
@MainActor public func drawnCorner(of view: some View, size: CGSize, inset: CGFloat = 0, among candidates: [CGFloat],
                                   isInk: (NSColor) -> Bool = { $0.alphaComponent > 0.5 }) -> CGFloat? {
    let region = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
    guard let drawn = shape(of: view, size: size, region: region, isInk: isInk) else { return nil }
    let misses = candidates.compactMap { radius -> (radius: CGFloat, count: Int)? in
        let reference = RoundedRectangle(cornerRadius: radius).fill(Color.white)
        guard let shape = shape(of: reference, size: region.size, region: CGRect(origin: .zero, size: region.size),
                                isInk: { $0.alphaComponent > 0.5 }), shape.count == drawn.count else { return nil }
        return (radius, zip(shape, drawn).count { $0 != $1 })
    }
    return misses.min { $0.count < $1.count }?.radius
}

/// Whether each pixel of `region` is ink, row by row.
@MainActor private func shape(of view: some View, size: CGSize, region: CGRect, isInk: (NSColor) -> Bool) -> [Bool]? {
    let host = testHost(view.frame(width: size.width, height: size.height), size: size, appearance: NSAppearance(named: .darkAqua))
    settle(host)
    guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let scale = CGFloat(bitmap.pixelsWide) / size.width
    var pixels: [Bool] = []
    for y in Int(region.minY * scale)..<Int(region.maxY * scale) {
        for x in Int(region.minX * scale)..<Int(region.maxX * scale) {
            pixels.append(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB).map(isInk) ?? false)
        }
    }
    return pixels
}
