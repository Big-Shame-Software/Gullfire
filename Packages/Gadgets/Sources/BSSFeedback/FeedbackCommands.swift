import AppKit
import OSLog
import SwiftUI

/// Help › Report an Issue…, which opens the app's GitHub new-issue page with the app and macOS versions filled in.
///
/// Give the app's public repository, e.g. `FeedbackCommands(repository: "Big-Shame-Software/Staged")`. With no
/// repository, or one that isn't `owner/name`, the Help menu gets nothing. The owner's own notes, ideas and manual
/// checks go through Ledger's Quick Note, not through the app.
public struct FeedbackCommands: Commands {
    private let link: IssueLink?

    public init(repository: String? = nil) {
        link = repository.flatMap(IssueLink.init(repository:))
        if let repository, link == nil {
            Logger(subsystem: "BSSFeedback", category: "help")
                .error("Report an Issue… left out: \(repository, privacy: .public) isn't owner/name")
        }
    }

    public var body: some Commands {
        CommandGroup(after: .help) {
            if let link {
                Button("Report an Issue…") {
                    NSWorkspace.shared.open(link.url(app: .current(), macOS: AppInfo.macOSVersion()))
                }
            }
        }
    }
}
