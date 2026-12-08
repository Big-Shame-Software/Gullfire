import Foundation
import Testing
@testable import GullfireKit

/// The map's own landmark height (D-0055): `landmarkMinHeight` in raw/source.json decides which named buildings
/// become landmarks, and is recorded as `minHeightM` in landmarks.json. Each test builds a tiny package in a
/// temporary folder, so no city data is needed.
@Suite("LandmarkHeight")
struct LandmarkHeightTests {
    /// A square building of about 20 m, `lon` and `lat` at its south-west corner.
    static func building(_ id: String, name: String?, height: Double, lon: Double, lat: Double) -> String {
        let x0 = lon, x1 = lon + 0.00028, y0 = lat, y1 = lat + 0.00018
        let names = name.map { #""names": {"primary": "\#($0)"}, "# } ?? ""
        return #"{"type": "Feature", "id": "\#(id)", "properties": {\#(names)"height": \#(height)}, "geometry": {"type": "Polygon", "coordinates": [[[\#(x0), \#(y0)], [\#(x1), \#(y0)], [\#(x1), \#(y1)], [\#(x0), \#(y1)], [\#(x0), \#(y0)]]]}}"#
    }

    /// A city folder with raw/source.json (plus `extra` JSON fields) and three buildings: "Low" 80 m, "High" 160 m,
    /// and an unnamed 200 m one. The buildings sit inside the box, near its origin.
    static func makeCity(extra: String = "") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LandmarkHeight-\(UUID().uuidString)", isDirectory: true)
        let raw = dir.appendingPathComponent("raw", isDirectory: true)
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        let source = """
        {"city": "Test", "bbox": {"minLon": 9.99, "minLat": 49.99, "maxLon": 10.01, "maxLat": 50.01},
         "origin": {"lon": 10.0, "lat": 50.0}, "overtureRelease": "none: test", "attribution": "Generated.",
         "licences": [{"dataset": "Generated", "license": "CC0-1.0", "count": 3}]\(extra)}
        """
        try source.write(to: raw.appendingPathComponent("source.json"), atomically: true, encoding: .utf8)
        let buildings = [
            building("b-low", name: "Low", height: 80, lon: 10.002, lat: 50.002),
            building("b-high", name: "High", height: 160, lon: 10.004, lat: 50.002),
            building("b-unnamed", name: nil, height: 200, lon: 10.006, lat: 50.002),
        ].joined(separator: "\n") + "\n"
        try buildings.write(to: raw.appendingPathComponent("building.geojsonl"), atomically: true, encoding: .utf8)
        // The other layers the packer reads: present, empty.
        for file in ["building_part.geojsonl", "water_clipped.geojsonl", "segment.geojsonl"] {
            try Data().write(to: raw.appendingPathComponent(file))
        }
        return dir
    }

    static func landmarks(in dir: URL) throws -> PackageWriter.LandmarkFile {
        try JSONDecoder().decode(PackageWriter.LandmarkFile.self,
                                 from: Data(contentsOf: dir.appendingPathComponent("landmarks.json")))
    }

    @Test func withoutTheKeyTheDefaultIs150() throws {
        let dir = try Self.makeCity()
        defer { try? FileManager.default.removeItem(at: dir) }
        try PackageWriter.write(cityDirectory: dir)
        let file = try Self.landmarks(in: dir)
        #expect(file.minHeightM == 150)
        #expect(file.landmarks.map(\.name) == ["High"])
    }

    @Test func aLowerHeightMakesLowBuildingsLandmarks() throws {
        let dir = try Self.makeCity(extra: #", "landmarkMinHeight": 60"#)
        defer { try? FileManager.default.removeItem(at: dir) }
        try PackageWriter.write(cityDirectory: dir)
        let file = try Self.landmarks(in: dir)
        #expect(file.minHeightM == 60)
        // Tallest first. The unnamed 200 m building is never a landmark.
        #expect(file.landmarks.map(\.name) == ["High", "Low"])
        #expect(file.landmarks.map(\.heightM) == [160, 80])
    }

    @Test func aHeightOfZeroIsRefused() throws {
        let dir = try Self.makeCity(extra: #", "landmarkMinHeight": 0"#)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(throws: (any Error).self) {
            try PackageWriter.write(cityDirectory: dir)
        }
    }

    @Test func aHeightAboveAThousandIsRefused() throws {
        let dir = try Self.makeCity(extra: #", "landmarkMinHeight": 1001"#)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(throws: (any Error).self) {
            try PackageWriter.write(cityDirectory: dir)
        }
    }
}
