import Foundation
import simd

// The dots along the shared borders on the corner map (1.4 suburb names): where the dots sit, in drawable pixels. Pure:
// the renderer writes the result into the slot's dot buffer.

public enum BorderDots {
    /// Points every `spacing` along a polyline, starting at its first point. The arc length carries across corners, so
    /// the spacing is even along the whole line. Zero-length segments are skipped.
    public static func positions(along line: [SIMD2<Double>], spacing: Double) -> [SIMD2<Double>] {
        guard spacing > 0, let first = line.first else { return [] }
        var out = [first]
        var next = spacing
        var walked = 0.0
        for i in 1..<max(line.count, 1) {
            let a = line[i - 1], b = line[i]
            let length = simd_distance(a, b)
            guard length > 0 else { continue }
            while next <= walked + length {
                out.append(a + (b - a) * ((next - walked) / length))
                next += spacing
            }
            walked += length
        }
        return out
    }

    /// The dots for projected border polylines, as (x, y, radius, 0) in pixels, for the texture pass. Only dots whose
    /// disc reaches `rect` are kept. Stops at `capacity`.
    public static func instances(lines: [[SIMD2<Double>]], projection: CornerMapProjection, rect: CGRect,
                                 spacing: Double, radius: Double, capacity: Int) -> [SIMD4<Float>] {
        var out: [SIMD4<Float>] = []
        let reach = rect.insetBy(dx: -radius, dy: -radius)
        for line in lines where out.count < capacity {
            let pixels = line.map { p -> SIMD2<Double> in
                let q = projection.point(east: p.x, north: p.y)
                return SIMD2(Double(q.x), Double(q.y))
            }
            // A polyline whose box misses the rect has no dot in it.
            var lo = SIMD2(Double.infinity, Double.infinity), hi = SIMD2(-Double.infinity, -Double.infinity)
            for q in pixels { lo = pointwiseMin(lo, q); hi = pointwiseMax(hi, q) }
            guard lo.x <= reach.maxX, hi.x >= reach.minX, lo.y <= reach.maxY, hi.y >= reach.minY else { continue }
            for d in positions(along: pixels, spacing: spacing) where out.count < capacity {
                guard d.x >= reach.minX, d.x <= reach.maxX, d.y >= reach.minY, d.y <= reach.maxY else { continue }
                out.append(SIMD4(Float(d.x), Float(d.y), Float(radius), 0))
            }
        }
        return out
    }
}
