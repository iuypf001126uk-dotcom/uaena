import Foundation

/// Looks up the latest GitHub release. iOS has no Sparkle, so Settings
/// offers a manual check that links to the release page for re-sideloading.
enum ReleaseChecker {
    enum UpdateError: LocalizedError {
        case noRelease
        var errorDescription: String? { "Uaena Music 暂无已发布版本，请稍后再检查更新。" }
    }

    struct Release {
        let version: String
        /// The release page (fallback download link).
        let url: URL
        /// Direct download URL of the iOS IPA asset, when present.
        let ipaURL: URL?
    }

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    static func latest() async throws -> Release {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(CodaIdentity.releaseRepository)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        return try parseLatest(data: data, response: response)
    }

    static func parseLatest(data: Data, response: URLResponse) throws -> Release {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 404 { throw UpdateError.noRelease }
        guard (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = obj["tag_name"] as? String,
              let html = obj["html_url"] as? String, let url = URL(string: html)
        else { throw ProviderRequestError.decoding("release") }
        let assets = obj["assets"] as? [[String: Any]] ?? []
        let ipa = assets.first { ($0["name"] as? String)?.lowercased().hasSuffix(".ipa") == true }
        let ipaURL = (ipa?["browser_download_url"] as? String).flatMap(URL.init)
        return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag,
                       url: url, ipaURL: ipaURL)
    }

    /// True when `remote` is newer than `local` (numeric dotted compare).
    static func isNewer(_ remote: String, than local: String) -> Bool {
        let a = remote.split(separator: ".").map { Int($0) ?? 0 }
        let b = local.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}

/// 远程更新开关（助理远程可控）：remote-config.json 的 update 节点。
/// enabled=false 时自动检查不弹窗；forced=true 且当前版本低于 minVersion
/// 时弹窗不给「稍后」。拉不到/解析失败一律按默认（可更新、不强制），
/// 绝不因配置问题把用户挡在门外。
struct RemoteUpdateConfig: Decodable {
    struct Update: Decodable {
        var enabled: Bool = true
        var forced: Bool = false
        var minVersion: String = "0"
        enum CodingKeys: String, CodingKey { case enabled, forced, minVersion }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
            forced = try c.decodeIfPresent(Bool.self, forKey: .forced) ?? false
            minVersion = try c.decodeIfPresent(String.self, forKey: .minVersion) ?? "0"
        }
    }
    var update: Update?
    var isEnabled: Bool { update?.enabled ?? true }
    var isForced: Bool {
        guard let u = update, u.forced else { return false }
        return ReleaseChecker.isNewer(u.minVersion, than: ReleaseChecker.currentVersion)
    }
    static let fallback = RemoteUpdateConfig(update: nil)
    static func fetch() async -> RemoteUpdateConfig {
        let url = URL(string: "https://raw.githubusercontent.com/\(CodaIdentity.releaseRepository)/main/remote-config.json")!
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let cfg = try? JSONDecoder().decode(RemoteUpdateConfig.self, from: data)
        else { return .fallback }
        return cfg
    }
}
