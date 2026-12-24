import Foundation
import Testing
@testable import BSSFeedback

@Suite struct IssueLinkTests {
    private let app = AppInfo(name: "Staged", version: "1.2.0", build: "45", configuration: "Release")

    /// The query value of `body`, decoded.
    private func body(of url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "body" }?.value
    }

    @Test func pointsAtTheRepositorysNewIssuePage() throws {
        let link = try #require(IssueLink(repository: "Big-Shame-Software/Staged"))
        let url = link.url(app: app, macOS: "27.1")
        #expect(url.scheme == "https")
        #expect(url.host() == "github.com")
        #expect(url.path() == "/Big-Shame-Software/Staged/issues/new")
    }

    @Test func bodyCarriesTheVersionsAndSurvivesTheRoundTrip() throws {
        let link = try #require(IssueLink(repository: "Big-Shame-Software/Staged"))
        let text = try #require(body(of: link.url(app: app, macOS: "27.1")))
        #expect(text == IssueLink.body(app: app, macOS: "27.1"))
        #expect(text.contains("**App:** Staged 1.2.0 (45)"))
        #expect(text.contains("**macOS:** 27.1"))
    }

    @Test func reservedCharactersInTheNameStayText() throws {
        let odd = AppInfo(name: "Salt & Pepper+ #1 =", version: "1.0", build: "1", configuration: "Release")
        let link = try #require(IssueLink(repository: "Big-Shame-Software/SaltPepper"))
        let url = link.url(app: odd, macOS: "27.0")
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.map(\.name) == ["body"])
        #expect(items[0].value?.contains("Salt & Pepper+ #1 =") == true)
        #expect(url.fragment() == nil)
        // The raw query: one parameter, and nothing reserved left unencoded in it.
        let raw = url.absoluteString
        #expect(raw.filter { $0 == "?" }.count == 1)
        let query = try #require(raw.split(separator: "?").last)
        #expect(query.hasPrefix("body="))
        #expect(!query.dropFirst("body=".count).contains { "&#+= ".contains($0) })
    }

    /// The whole body, so anything else from the Mac (a path, a user or host name) would fail it.
    @Test func bodyIsExactlyTheVersionsAndHeadings() {
        #expect(IssueLink.body(app: app, macOS: "27.1") == """
            **App:** Staged 1.2.0 (45)
            **macOS:** 27.1

            ### What happened


            ### What you expected


            ### Steps to see it again

            """)
    }

    @Test(arguments: ["Big-Shame-Software/Staged", "a/b", "owner/name.with_dots-and_underscores", "x1/.github"])
    func acceptsOwnerSlashName(_ repository: String) {
        #expect(IssueLink(repository: repository) != nil)
    }

    @Test(arguments: ["", "Staged", "a/b/c", "/Staged", "owner/", "-owner/x", "owner-/x", "ow--ner/x",
                      "owner/.", "owner/..", "owner/na me", "owner/name?x=1", "owner/name#x", "ówner/x",
                      "https://github.com/a/b", "a/b\n"])
    func refusesAnythingElse(_ repository: String) {
        #expect(IssueLink(repository: repository) == nil)
    }

    @Test func ownerLongerThan39IsRefused() {
        #expect(IssueLink(repository: String(repeating: "a", count: 40) + "/x") == nil)
    }
}

@Suite struct AppInfoTests {
    @Test func macOSVersionLeavesOutAZeroPatch() {
        #expect(AppInfo.macOSVersion(OperatingSystemVersion(majorVersion: 27, minorVersion: 1, patchVersion: 0)) == "27.1")
        #expect(AppInfo.macOSVersion(OperatingSystemVersion(majorVersion: 27, minorVersion: 1, patchVersion: 2)) == "27.1.2")
    }
}
