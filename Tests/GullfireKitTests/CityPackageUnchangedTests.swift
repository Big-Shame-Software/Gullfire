import CryptoKit
import Foundation
import Testing
@testable import GullfireKit

/// City packages must not change by one byte when terrain support is added (TM1, D-0096). This writes a small city
/// package (buildings, a building part, water and roads) with the city writer and compares every file's SHA-256 with
/// the hashes recorded at fe30bf7, before the terrain fields were added to `Manifest`.
@Suite("City package unchanged")
struct CityPackageUnchangedTests {
    /// SHA-256 of each file, recorded at fe30bf7 (the tree before TM1).
    static let expected: [String: String] = [
        "landmarks.json": "33138b130d99ea71b75fd1f6f2481c920db1e104aab32b32c240ad8b403887f2",
        "lines.bin": "c40213903a2ef29927e830e1cfdf80b6886e7e8d7c5ea05c756f035e2c5e3e1b",
        "manifest.json": "84fecfe9d968697f5e5adf2d56acb30b8da2da75b414e93856aaf1838b686bf1",
        "obstacles.bin": "cb469c3b411a871db833cfaa6a25c817eeba47c55059bae9bed8ed3057d27232",
        "solids.bin": "dd0133f4ec84272e5548898f4aed323eb6762329769b0381ec16e6d8b260e056",
    ]

    static func square(lon: Double, lat: Double, size: Double = 0.00028) -> String {
        let x0 = lon, x1 = lon + size, y0 = lat, y1 = lat + size * 0.65
        return "[[[\(x0), \(y0)], [\(x1), \(y0)], [\(x1), \(y1)], [\(x0), \(y1)], [\(x0), \(y0)]]]"
    }

    static func makeCity() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CityUnchanged-\(UUID().uuidString)", isDirectory: true)
        let raw = dir.appendingPathComponent("raw", isDirectory: true)
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        let source = """
        {"city": "Golden", "bbox": {"minLon": 9.99, "minLat": 49.99, "maxLon": 10.01, "maxLat": 50.01},
         "origin": {"lon": 10.0, "lat": 50.0}, "overtureRelease": "none: test", "attribution": "Generated.",
         "licences": [{"dataset": "Generated", "license": "CC0-1.0", "count": 6}]}
        """
        try source.write(to: raw.appendingPathComponent("source.json"), atomically: true, encoding: .utf8)
        let buildings = [
            #"{"type": "Feature", "id": "b1", "properties": {"names": {"primary": "Tall"}, "height": 180}, "geometry": {"type": "Polygon", "coordinates": \#(square(lon: 10.002, lat: 50.002))}}"#,
            #"{"type": "Feature", "id": "b2", "properties": {"num_floors": 7}, "geometry": {"type": "Polygon", "coordinates": \#(square(lon: 9.995, lat: 49.996))}}"#,
            #"{"type": "Feature", "id": "b3", "properties": {}, "geometry": {"type": "Polygon", "coordinates": \#(square(lon: 10.006, lat: 49.994))}}"#,
            #"{"type": "Feature", "id": "b4", "properties": {"has_parts": true, "height": 40}, "geometry": {"type": "Polygon", "coordinates": \#(square(lon: 9.993, lat: 50.006))}}"#,
        ].joined(separator: "\n") + "\n"
        try buildings.write(to: raw.appendingPathComponent("building.geojsonl"), atomically: true, encoding: .utf8)
        let parts = #"{"type": "Feature", "id": "p1", "properties": {"building_id": "b4", "height": 55, "min_height": 10}, "geometry": {"type": "Polygon", "coordinates": \#(square(lon: 9.993, lat: 50.006, size: 0.0002))}}"# + "\n"
        try parts.write(to: raw.appendingPathComponent("building_part.geojsonl"), atomically: true, encoding: .utf8)
        let water = #"{"type": "Feature", "properties": {"subtype": "lake"}, "geometry": {"type": "Polygon", "coordinates": [[[9.99, 50.0], [9.997, 50.0], [9.997, 50.004], [9.99, 50.004], [9.99, 50.0]]]}}"# + "\n"
        try water.write(to: raw.appendingPathComponent("water_clipped.geojsonl"), atomically: true, encoding: .utf8)
        let roads = [
            #"{"type": "Feature", "id": "s1", "properties": {"class": "primary"}, "geometry": {"type": "LineString", "coordinates": [[9.991, 49.992], [10.0, 49.998], [10.009, 50.008]]}}"#,
            #"{"type": "Feature", "id": "s2", "properties": {"class": "footway"}, "geometry": {"type": "LineString", "coordinates": [[9.991, 50.008], [10.009, 49.992]]}}"#,
        ].joined(separator: "\n") + "\n"
        try roads.write(to: raw.appendingPathComponent("segment.geojsonl"), atomically: true, encoding: .utf8)
        return dir
    }

    static func hashes(_ dir: URL) throws -> [String: String] {
        var out: [String: String] = [:]
        for name in expected.keys {
            let data = try Data(contentsOf: dir.appendingPathComponent(name))
            out[name] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        return out
    }

    @Test func theCityWriterWritesTheSameBytesAsBeforeTerrain() throws {
        let dir = try Self.makeCity()
        defer { try? FileManager.default.removeItem(at: dir) }
        let manifest = try PackageWriter.write(cityDirectory: dir)
        #expect(manifest.formatVersion == 1)
        let got = try Self.hashes(dir)
        #expect(got == Self.expected)
    }
}
