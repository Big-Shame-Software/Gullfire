import Foundation
import Testing
@testable import GullfireKit

/// Automatic names (1.4 D8): when the build runs, its progress text, the Settings line, leftover cleanup, cancellation and
/// a restart after an interrupted run. Fixtures are temporary folders; no installed map is read or written.
@Suite("Automatic names")
struct NamesBuildTests {
    /// A package folder with a manifest and landmarks; `raw` says whether its raw roads are kept.
    static func folder(raw: Bool) throws -> URL {
        let folder = try LabelDataTests.fixture(segments: LabelDataTests.roadLines, areas: nil)
        if !raw {
            try FileManager.default.removeItem(at: folder.appendingPathComponent("raw", isDirectory: true))
        }
        return folder
    }

    static func exists(_ folder: URL, _ name: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }

    static func write(_ folder: URL, _ name: String, _ text: String = "x") throws {
        try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    // MARK: progress text

    @Test(arguments: [(-1.0, "ADDING NAMES … 0%"), (0.0, "ADDING NAMES … 0%"), (0.4, "ADDING NAMES … 40%"),
                      (0.559, "ADDING NAMES … 55%"), (0.999, "ADDING NAMES … 99%"), (1.0, "ADDING NAMES … 99%"),
                      (3.0, "ADDING NAMES … 99%")])
    func progressTextRoundsDownAndStopsAt99(fraction: Double, text: String) {
        #expect(NamesBuild.progressText(fraction) == text)
    }

    @Test func resultTextsAreTheOnesTheHUDShows() {
        #expect(NamesBuild.addedText == "NAMES ADDED")
        #expect(NamesBuild.failedText == "NAMES NOT ADDED")
        #expect(NamesBuild.resultSeconds == 3)
    }

    // MARK: whether to build

    @Test(arguments: [
        (true, false, false, true),    // raw kept, no files: build
        (true, true, false, true),     // raw kept, map.bin only: build
        (true, false, true, true),     // raw kept, labels.json only: build
        (true, true, true, false),     // raw kept, both there: nothing to do
        (false, false, false, false),  // no raw: nothing to build from
        (false, true, false, false),   // no raw, map.bin only: still nothing to build from
    ])
    func buildsOnlyWhenRawIsKeptAndAFileIsMissing(raw: Bool, mapBin: Bool, labels: Bool, expected: Bool) throws {
        let folder = try Self.folder(raw: raw)
        if mapBin { try Self.write(folder, MapRoads.fileName) }
        if labels { try Self.write(folder, Labels.fileName) }
        #expect(NamesBuild.hasRawRoads(directory: folder) == raw)
        #expect(NamesBuild.needsBuild(directory: folder) == expected)
    }

    // MARK: the Settings line

    @Test func settingsLineAppearsOnlyForAMapWithNoNamesAndNoRawRoads() throws {
        let noRaw = try Self.folder(raw: false)
        #expect(NamesBuild.missingNamesLine(directory: noRaw, recipeId: "cookcounty")
                == "No street names: run Tools/build_city.sh cookcounty --labels")

        try Self.write(noRaw, Labels.fileName)
        #expect(NamesBuild.missingNamesLine(directory: noRaw, recipeId: "cookcounty") == nil)

        let withRaw = try Self.folder(raw: true)
        #expect(NamesBuild.missingNamesLine(directory: withRaw, recipeId: "cookcounty") == nil)
    }

    // MARK: format 1 labels and the division points

    static let formatOneLabels = #"{"format": 1, "streets": [], "landmarks": [], "areas": []}"#
    static let formatTwoLabels = #"{"format": 2, "streets": [], "landmarks": [], "areas": [], "places": [], "borders": [], "home": null}"#

    /// A folder with raw roads, map.bin and a labels.json of the given text, and the division points file when asked.
    static func formatFolder(labels: String, points: Bool) throws -> URL {
        let folder = try Self.folder(raw: true)
        try Self.write(folder, Labels.fileName, labels)
        try Self.write(folder, MapRoads.fileName)
        if points {
            try Self.write(folder, NamesBuild.rawDivisionPointsPath, "")
        }
        return folder
    }

    @Test func aFormatOneLabelsWithKeptDivisionPointsIsRebuilt() throws {
        #expect(NamesBuild.needsBuild(directory: try Self.formatFolder(labels: Self.formatOneLabels, points: true)))
    }

    @Test func aFormatOneLabelsWithoutDivisionPointsIsLeftAlone() throws {
        #expect(!NamesBuild.needsBuild(directory: try Self.formatFolder(labels: Self.formatOneLabels, points: false)))
    }

    @Test func aFormatTwoLabelsIsLeftAloneWhetherOrNotThePointsAreKept() throws {
        #expect(!NamesBuild.needsBuild(directory: try Self.formatFolder(labels: Self.formatTwoLabels, points: true)))
        #expect(!NamesBuild.needsBuild(directory: try Self.formatFolder(labels: Self.formatTwoLabels, points: false)))
    }

    @Test func aFormatOneRebuildAddsThePlacesAndMatchesThePackTool() throws {
        // The app's automatic build and `gullfire-pack labels` both call LabelBuilder.build; on two copies of one package
        // they must write the same bytes, with places.
        let source = try LabelPlacesTests.folder(points: LabelPlacesTests.kindPoints, areas: [
            LabelPlacesTests.area("p-city", "locality", "Alpha City", [LabelPlacesTests.square(0, 0, 100, 100)]),
            LabelPlacesTests.area("p-town", "locality", "Beta Town", [LabelPlacesTests.square(100, 0, 200, 100)]),
        ])
        defer { try? FileManager.default.removeItem(at: source) }
        let app = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let pack = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.copyItem(at: source, to: app)
        try FileManager.default.copyItem(at: source, to: pack)
        defer { try? FileManager.default.removeItem(at: app); try? FileManager.default.removeItem(at: pack) }
        // Make the copies look like an installed format 1 map: the first build wrote format 2, so write format 1 back.
        for folder in [app, pack] {
            try Self.write(folder, Labels.fileName, Self.formatOneLabels)
            try Self.write(folder, MapRoads.fileName)
        }
        #expect(NamesBuild.needsBuild(directory: app))

        let job = NamesBuildJob(directory: app)
        job.run(excludedNames: ["Trump"])
        #expect(job.state == .finished)
        try LabelBuilder.build(cityDirectory: pack, excludedNames: ["Trump"], progress: { _ in })

        for name in [Labels.fileName, MapRoads.fileName] {
            #expect(try Data(contentsOf: app.appendingPathComponent(name)) == Data(contentsOf: pack.appendingPathComponent(name)))
        }
        let labels = try Labels.read(from: app.appendingPathComponent(Labels.fileName))
        #expect(labels.format == 2)
        #expect(labels.places.map(\.name) == ["Alpha City", "Beta Town"])
        #expect(!NamesBuild.needsBuild(directory: app))
    }

    /// The real-data check of the app's path. Run by hand: GULLFIRE_APP_PATH_COPY names a copy of a package folder
    /// (raw/, manifest.json, landmarks.json); the app's automatic build (NamesBuildJob, with the shipped excluded names)
    /// writes its labels.json and map.bin into that copy. Skipped when the variable is not set.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GULLFIRE_APP_PATH_COPY"] != nil))
    func theAppBuildOnACopyOfARealPackage() throws {
        let copy = URL(fileURLWithPath: ProcessInfo.processInfo.environment["GULLFIRE_APP_PATH_COPY"] ?? "", isDirectory: true)
        let recipes = LabelDataTests.root.appendingPathComponent("Resources/Recipes/recipes.json")
        let excluded = try RecipeList.load(recipes).excludedNames ?? []
        let job = NamesBuildJob(directory: copy)
        job.run(excludedNames: excluded)
        #expect(job.state == .finished)
    }

    // MARK: leftovers, cancellation and restart

    @Test func leftoverPartialFilesAreRemoved() throws {
        let folder = try Self.folder(raw: true)
        try Self.write(folder, MapRoads.fileName + LabelBuilder.partialSuffix)
        try Self.write(folder, Labels.fileName + LabelBuilder.partialSuffix)
        NamesBuild.removeLeftovers(directory: folder)
        #expect(!Self.exists(folder, MapRoads.fileName + LabelBuilder.partialSuffix))
        #expect(!Self.exists(folder, Labels.fileName + LabelBuilder.partialSuffix))
    }

    /// 1.4.1: a map whose names were finished some other way (`build_city.sh --labels`, or no raw folder left) never
    /// rebuilds, so the rebuild cannot clear an old run's partials. The clean-up on open must, and keep the names.
    @Test func leftoversBesideFinishedNamesAreRemovedAndTheNamesKept() throws {
        let folder = try Self.folder(raw: false)
        try Self.write(folder, MapRoads.fileName, "finished map")
        try Self.write(folder, Labels.fileName, "finished labels")
        try Self.write(folder, MapRoads.fileName + LabelBuilder.partialSuffix, "torn")
        try Self.write(folder, Labels.fileName + LabelBuilder.partialSuffix, "torn")
        #expect(!NamesBuild.needsBuild(directory: folder))
        NamesBuild.removeLeftovers(directory: folder)
        #expect(!Self.exists(folder, MapRoads.fileName + LabelBuilder.partialSuffix))
        #expect(!Self.exists(folder, Labels.fileName + LabelBuilder.partialSuffix))
        #expect(try String(contentsOf: folder.appendingPathComponent(MapRoads.fileName), encoding: .utf8) == "finished map")
        #expect(try String(contentsOf: folder.appendingPathComponent(Labels.fileName), encoding: .utf8) == "finished labels")
    }

    @Test func aBuildStoppedMidwayLeavesNoFiles() throws {
        let folder = try Self.folder(raw: true)
        var asked = 0
        #expect(throws: LabelBuildError.cancelled) {
            try LabelBuilder.build(cityDirectory: folder, excludedNames: [], progress: { _ in },
                                   isCancelled: { asked += 1; return asked > 3 })
        }
        #expect(asked > 3)
        for name in [MapRoads.fileName, Labels.fileName] {
            #expect(!Self.exists(folder, name))
            #expect(!Self.exists(folder, name + LabelBuilder.partialSuffix))
        }
    }

    @Test func aRestartAfterAnInterruptedRunFinishesAndClearsThePartials() throws {
        let folder = try Self.folder(raw: true)
        // What a run killed in the middle leaves behind: temporary files, no final names.
        try Self.write(folder, MapRoads.fileName + LabelBuilder.partialSuffix, "torn")
        try Self.write(folder, Labels.fileName + LabelBuilder.partialSuffix, "torn")

        let job = NamesBuildJob(directory: folder)
        job.run(excludedNames: [])
        #expect(job.state == .finished)
        #expect(job.fraction == 1)
        #expect(Self.exists(folder, MapRoads.fileName))
        #expect(Self.exists(folder, Labels.fileName))
        #expect(!Self.exists(folder, MapRoads.fileName + LabelBuilder.partialSuffix))
        #expect(!Self.exists(folder, Labels.fileName + LabelBuilder.partialSuffix))
        #expect(!NamesBuild.needsBuild(directory: folder))
    }

    @Test func aCancelledJobReportsCancelledAndWritesNothing() throws {
        let folder = try Self.folder(raw: true)
        let job = NamesBuildJob(directory: folder)
        job.cancel()
        job.run(excludedNames: [])
        #expect(job.state == .cancelled)
        #expect(!Self.exists(folder, MapRoads.fileName))
        #expect(!Self.exists(folder, Labels.fileName))
    }

    @Test func progressStaysInRangeAndEndsAtOne() throws {
        let folder = try Self.folder(raw: true)
        var seen: [Double] = []
        try LabelBuilder.build(cityDirectory: folder, excludedNames: [], progress: { seen.append($0) })
        #expect(seen.last == 1)
        #expect(seen.allSatisfy { (0...1).contains($0) })
        #expect(seen == seen.sorted())
    }
}
