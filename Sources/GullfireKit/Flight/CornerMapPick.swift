import CoreGraphics
import Foundation
import simd

// The corner map's click (1.5 spike 2, M2a): a point in the drawable becomes a ground point, which the plan flies to. Pure: no
// Metal, no app state. (Until M2a a click also snapped to a street near it on the screen; picking streets is gone, and a plain
// click always flies to the point.)

extension CornerMapProjection {
    /// The ground point (east, north, metres) under a point of the drawable. Nil outside the fitted box: the strip of the
    /// corner's square that the map does not cover has no ground.
    public func ground(at point: CGPoint) -> SIMD2<Double>? {
        guard pixelsPerMetre > 0, fitted.contains(point) else { return nil }
        return SIMD2(box.minEast + (Double(point.x) - fitted.minX) / pixelsPerMetre,
                     box.maxNorth - (Double(point.y) - fitted.minY) / pixelsPerMetre)
    }
}

public enum CornerMapPick {
    /// Whether the corner map takes clicks: only when it is on and at its big or full size. The small map is too small to aim
    /// at, and a stray click on it would end manual flight.
    public static func takesClicks(mode: CornerMapMode, size: CornerMapSize) -> Bool {
        mode.isOn && size != .small
    }
}
