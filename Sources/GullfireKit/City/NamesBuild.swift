import Foundation

// Automatic names (1.4 D8): a map that lacks map.bin or labels.json, and still has its kept raw/ roads, gets both files
// when the app opens it. This file holds the decisions and the texts; the build itself is `LabelBuilder`, which the app
// and `gullfire-pack labels` share. Nothing here touches the network.
public enum NamesBuild {
    /// The kept road file the automatic build reads, inside the package folder.
    public static let rawRoadsPath = "raw/segment.geojsonl"
    /// The kept division point file the places are read from (format 2 labels.json).
    public static let rawDivisionPointsPath = "raw/" + LabelPlaces.pointsFileName
    /// The notice shown when the names are added.
    public static let addedText = "NAMES ADDED"
    /// The notice shown when a build fails for a reason other than being cancelled.
    public static let failedText = "NAMES NOT ADDED"
    /// How long the finished or failed notice stays, in seconds.
    public static let resultSeconds = 3.0

    /// Whether the map's kept raw roads are there to build from.
    public static func hasRawRoads(directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(rawRoadsPath).path)
    }

    /// Whether opening the map should build its names: the raw roads are present and either map.bin or labels.json is
    /// missing, or labels.json is format 1 (no places yet) and the kept division points are there to add them from.
    public static func needsBuild(directory: URL) -> Bool {
        guard hasRawRoads(directory: directory) else { return false }
        let fm = FileManager.default
        let labels = directory.appendingPathComponent(Labels.fileName)
        let complete = fm.fileExists(atPath: directory.appendingPathComponent(MapRoads.fileName).path)
            && fm.fileExists(atPath: labels.path)
        if !complete { return true }
        let hasPointsToAdd = fm.fileExists(atPath: directory.appendingPathComponent(rawDivisionPointsPath).path)
        return hasPointsToAdd && Labels.storedFormat(at: labels) == 1
    }

    /// The Settings line for a map with no names and no raw roads to make them from: the command that builds them.
    /// Nil when the map has its names or can build them. `recipeId` is the id `build_city.sh` takes (the folder name when
    /// no recipe matches).
    public static func missingNamesLine(directory: URL, recipeId: String) -> String? {
        let labels = directory.appendingPathComponent(Labels.fileName)
        guard !FileManager.default.fileExists(atPath: labels.path), !hasRawRoads(directory: directory) else { return nil }
        return "No street names: run Tools/build_city.sh \(recipeId) --labels"
    }

    /// The HUD text while the names build: "ADDING NAMES … 40%". The percentage is rounded down and stays at 99 until
    /// the build is finished.
    public static func progressText(_ fraction: Double) -> String {
        let percent = min(99, max(0, Int((fraction * 100).rounded(.down))))
        return "ADDING NAMES … \(percent)%"
    }

    /// Deletes leftover temporary files from an interrupted build (map.bin.partial and labels.json.partial).
    public static func removeLeftovers(directory: URL) {
        for name in [MapRoads.fileName, Labels.fileName] {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name + LabelBuilder.partialSuffix))
        }
    }
}

/// One automatic names build running in the background (1.4 D8). The build runs on a utility queue and records its
/// progress and outcome under a lock; the flight reads them each frame, so nothing crosses threads except this object.
public final class NamesBuildJob: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case running, finished, failed, cancelled
    }

    public let directory: URL
    private let lock = NSLock()
    private var storedFraction = 0.0
    private var storedState = State.running
    private var storedCancelled = false

    public init(directory: URL) {
        self.directory = directory
    }

    /// The share of the build done, from 0 to 1.
    public var fraction: Double { lock.withLock { storedFraction } }
    public var state: State { lock.withLock { storedState } }
    /// Asks the build to stop at its next road line. A cancelled build removes its temporary files.
    public func cancel() { lock.withLock { storedCancelled = true } }

    /// Runs the build on the calling thread. Call it from one background queue, so builds never overlap.
    public func run(excludedNames: [String]) {
        do {
            try LabelBuilder.build(cityDirectory: directory, excludedNames: excludedNames,
                                   progress: { value in lock.withLock { storedFraction = value } },
                                   isCancelled: { lock.withLock { storedCancelled } })
            lock.withLock { storedState = .finished }
        } catch LabelBuildError.cancelled {
            lock.withLock { storedState = .cancelled }
        } catch {
            #if DEBUG
            print("gullfire-names: the names build failed in \(directory.lastPathComponent): \(error)")
            #endif
            lock.withLock { storedState = .failed }
        }
    }
}

