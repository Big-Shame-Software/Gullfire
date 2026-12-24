import Foundation

/// The new-issue page of an app's public GitHub repository, with the app and macOS versions already filled in.
///
/// Nothing from the Mac goes into the page except the app's name, version, build and the macOS version: no paths,
/// user names or hardware details. The person reads and edits the page before anything is sent, and GitHub sends it.
public struct IssueLink: Equatable, Sendable {
    /// `owner/name`, as in `Big-Shame-Software/Staged`.
    public let repository: String

    /// Nil unless `repository` is `owner/name`: an owner of letters, digits and single hyphens (not at either end),
    /// and a name of letters, digits, `.`, `-` and `_` that isn't `.` or `..`.
    public init?(repository: String) {
        let parts = repository.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, Self.validOwner(parts[0]), Self.validName(parts[1]) else { return nil }
        self.repository = repository
    }

    /// `https://github.com/<repository>/issues/new?body=…`.
    public func url(app: AppInfo, macOS: String) -> URL {
        let query = "body=" + Self.encode(Self.body(app: app, macOS: macOS))
        // The repository was checked in init, so this always parses.
        return URL(string: "https://github.com/\(repository)/issues/new?\(query)")!
    }

    /// The text the issue starts with.
    public static func body(app: AppInfo, macOS: String) -> String {
        """
        **App:** \(app.name) \(app.version) (\(app.build))
        **macOS:** \(macOS)

        ### What happened


        ### What you expected


        ### Steps to see it again

        """
    }

    /// Percent-encodes everything except unreserved characters, so `&`, `=`, `+` and `#` in a name stay text.
    static func encode(_ text: String) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    private static func validOwner(_ s: Substring) -> Bool {
        !s.isEmpty && s.count <= 39 && s.first != "-" && s.last != "-" && !s.contains("--")
            && s.unicodeScalars.allSatisfy { isASCIIAlnum($0) || $0 == "-" }
    }

    private static func validName(_ s: Substring) -> Bool {
        !s.isEmpty && s.count <= 100 && s != "." && s != ".."
            && s.unicodeScalars.allSatisfy { isASCIIAlnum($0) || $0 == "-" || $0 == "_" || $0 == "." }
    }

    private static func isASCIIAlnum(_ c: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(c) || ("A"..."Z").contains(c) || ("0"..."9").contains(c)
    }
}
