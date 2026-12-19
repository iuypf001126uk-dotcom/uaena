import Foundation

/// All persistent state is scoped to an installation's product identity.
/// Unit-test executables do not carry our Info.plist, so they use the release namespace.
enum CodaIdentity {
    static let releaseBundleIdentifier = "app.uaena.music"
    static let developmentBundleIdentifier = releaseBundleIdentifier + ".dev"

    static func namespace(for bundleIdentifier: String?) -> String {
        bundleIdentifier == developmentBundleIdentifier ? developmentBundleIdentifier : releaseBundleIdentifier
    }

    static var namespace: String { namespace(for: Bundle.main.bundleIdentifier) }
    /// Development builds may carry a suffixed identifier (`.dev2` on devices);
    /// all of them share one folder, apart from the release app's.
    static func syncDirectoryName(for bundleIdentifier: String?) -> String {
        bundleIdentifier?.hasPrefix(developmentBundleIdentifier) == true ? "Coda Dev" : "Coda"
    }
    static var syncDirectoryName: String { syncDirectoryName(for: Bundle.main.bundleIdentifier) }
    static func keychainService(_ purpose: String) -> String { namespace + "." + purpose }

    /// True when executing inside `swift test` / `xctest` / `swiftpm-testing-helper`.
    /// Prevents test processes from querying the user's real macOS login Keychain
    /// and triggering repeated system password prompts.
    static var isRunningUnderUnitTests: Bool {
        let env = ProcessInfo.processInfo.environment
        if env["XCTestConfigurationFilePath"] != nil
            || env["XCTestBundlePath"] != nil
            || env["SWIFT_TESTING_ENABLED"] != nil {
            return true
        }
        let processName = ProcessInfo.processInfo.processName.lowercased()
        if processName.contains("swiftpm-testing-helper")
            || processName.contains("xctest")
            || processName.contains("codapackagetests") {
            return true
        }
        if Bundle.main.bundlePath.hasSuffix(".xctest") {
            return true
        }
        return false
    }

    static var releaseRepository: String {
        Bundle.main.object(forInfoDictionaryKey: "CodaReleaseRepository") as? String ?? "iuypf001126uk-dotcom/uaena-fusion"
    }

    /// 169：remote-config 改指自有服务器（dls 为主、i 域名回退）。
    /// 此前指 GitHub raw，正式仓转 private 后 404，远程开关全部失效。
    /// 拉不到一律走默认（fail-open），绝不挡使用。
    static let remoteConfigURLs: [URL] = [
        URL(string: "https://dls.zxcvbnm123.kdns.fr/remote-config.json")!,
        URL(string: "https://i.zxcvbnm123.kdns.fr/remote-config.json")!,
    ]
}
