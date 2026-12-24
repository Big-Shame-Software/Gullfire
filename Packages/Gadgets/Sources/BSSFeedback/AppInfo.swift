import Foundation

/// The running app, as the build sees it: name, version, build number and configuration.
public struct AppInfo: Codable, Equatable, Sendable {
    public var name: String
    public var version: String
    public var build: String
    public var configuration: String

    public init(name: String, version: String, build: String, configuration: String) {
        self.name = name
        self.version = version
        self.build = build
        self.configuration = configuration
    }

    /// Reads the bundle's name, version and build. `configuration` is "Debug" or "Release" for this compile.
    public static func current(bundle: Bundle = .main) -> AppInfo {
        let info = bundle.infoDictionary ?? [:]
        #if DEBUG
        let configuration = "Debug"
        #else
        let configuration = "Release"
        #endif
        return AppInfo(
            name: info["CFBundleName"] as? String ?? "App",
            version: info["CFBundleShortVersionString"] as? String ?? "?",
            build: info["CFBundleVersion"] as? String ?? "?",
            configuration: configuration
        )
    }

    /// The running macOS version: "27.1", or "27.1.2" when there is a patch number.
    public static func macOSVersion(_ v: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> String {
        v.patchVersion == 0 ? "\(v.majorVersion).\(v.minorVersion)" : "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
}
