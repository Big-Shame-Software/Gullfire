import Foundation
import simd

/// P1a (D-0110): the height of an own landmark's label. It sits at a fixed height above the local ground at its point: 0 on a
/// Town map, the terrain there on a Country map. One constant, for P1b to use; the owner judges it in the hand test.
public enum OwnLandmarkLabel {
    public static let heightAboveGroundM: Double = 50
}

/// P1a (D-0110): what an own landmark needs to know about a map: where it is on the Earth (if anywhere) and its extent in local
/// metres. "Outside the map" is always tested against the extent, for clicked and typed points alike.
public struct LandmarkMap: Sendable, Equatable {
    public let origin: Manifest.Origin
    public let extent: Manifest.Extent

    public init(origin: Manifest.Origin, extent: Manifest.Extent) {
        self.origin = origin
        self.extent = extent
    }

    public init(entry: CityEntry) {
        self.init(origin: entry.origin, extent: entry.extent)
    }

    public init(manifest: Manifest) {
        self.init(origin: manifest.origin, extent: manifest.extentM)
    }

    /// False for the placeholder origin 0,0 (within 1e-6) that game and mesh maps and the generated Country maps use (D-0058,
    /// D-0080): such a map takes clicked points only; typed coordinates and links are refused there.
    public var hasRealPosition: Bool { !(abs(origin.lat) < 1e-6 && abs(origin.lon) < 1e-6) }

    public var frame: LocalFrame { LocalFrame(lon0: origin.lon, lat0: origin.lat) }

    /// Whether a point in local metres is on the map (the extent's edges count as on it). Non-finite points are not.
    public func contains(east: Double, north: Double) -> Bool {
        east.isFinite && north.isFinite
            && east >= extent.minEast && east <= extent.maxEast && north >= extent.minNorth && north <= extent.maxNorth
    }

    /// The point in local metres. Only meaningful on a map with a real position.
    public func local(lat: Double, lon: Double) -> SIMD2<Double> { frame.metres(lon: lon, lat: lat) }

    /// Whether a latitude and longitude is on the map. Always false on a map with no real position.
    public func contains(lat: Double, lon: Double) -> Bool {
        guard hasRealPosition, lat.isFinite, lon.isFinite else { return false }
        let p = local(lat: lat, lon: lon)
        return contains(east: p.x, north: p.y)
    }
}
