import Foundation

/// 远程控制（最小外挂版）：助理改自有服务器 remote-config.json
/// （dls 为主、i 域名回退），App 启动与每小时拉取：日志上报开关、维护指令（立即上报日志/
/// 清缓存/清日志，每条只执行一次）。更新开关由 ReleaseChecker 同读该文件。
/// 拉不到用默认值。不执行任意代码，不碰账号凭据。
@MainActor
public final class RemoteControl {
    public static let shared = RemoteControl()

    struct Config: Decodable {
        var logUpload: LogUpload?
        var together: Together?
        var xiangsheng: Xiangsheng?
        var qupu: Qupu?
        var automix: Automix?
        var announcement: UaenaAnnouncement?
        var commands: [Command] = []
        struct Together: Decodable { var enabled: Bool?; var baseUrl: String? }
        struct Xiangsheng: Decodable { var enabled: Bool? }
        struct Qupu: Decodable { var enabled: Bool? }
        struct Automix: Decodable { var resyncEnabled: Bool? }
        struct LogUpload: Decodable { var enabled: Bool? }
        struct Command: Decodable {
            var id: String
            var action: String
            var expiresAt: String?
        }
        enum CodingKeys: String, CodingKey { case logUpload, together, xiangsheng, qupu, announcement, commands, automix }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            logUpload = try c.decodeIfPresent(LogUpload.self, forKey: .logUpload)
            together = try c.decodeIfPresent(Together.self, forKey: .together)
            xiangsheng = try c.decodeIfPresent(Xiangsheng.self, forKey: .xiangsheng)
            qupu = try c.decodeIfPresent(Qupu.self, forKey: .qupu)
            announcement = try c.decodeIfPresent(UaenaAnnouncement.self, forKey: .announcement)
            commands = try c.decodeIfPresent([Command].self, forKey: .commands) ?? []
            automix = try c.decodeIfPresent(Automix.self, forKey: .automix)
        }
    }

    /// 153：smart 混播校正 seek 远程开关（默认开；拉不到配置保持开，
    /// 出问题时改 remote-config.json 的 automix.resyncEnabled=false 远程关）。
    private(set) var automixResyncEnabled = true
    private var timer: Timer?
    private static let executedKey = "uaena.remote.executedCommands"

    private var configURLs: [URL] { CodaIdentity.remoteConfigURLs }

    public func start() {
        guard timer == nil else { return }
        _Concurrency.Task { await refresh() }
        let timer = Timer(timeInterval: 3600, repeats: true) { _ in
            DispatchQueue.main.async { RemoteControl.shared.kick() }
        }
        timer.tolerance = 300
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func kick() { _Concurrency.Task { await refresh() } }

    func refresh() async {
        // 169：dls 为主、i 域名回退；都拉不到保持默认值（fail-open）。
        var decoded: Config?
        for url in configURLs {
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            request.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let cfg = try? JSONDecoder().decode(Config.self, from: data)
            else { continue }
            decoded = cfg
            break
        }
        guard let decoded else { return }
        LogUploader.shared.remoteEnabled = decoded.logUpload?.enabled
        UaenaTogetherManager.shared.applyRemoteConfig(enabled: decoded.together?.enabled, baseUrl: decoded.together?.baseUrl)
        if let enabled = decoded.xiangsheng?.enabled {
            SettingsManager.shared.xiangshengRemoteEnabled = enabled
        }
        if let enabled = decoded.qupu?.enabled {
            SettingsManager.shared.qupuRemoteEnabled = enabled
        }
        if let resync = decoded.automix?.resyncEnabled {
            automixResyncEnabled = resync
        }
        UaenaAnnouncementManager.shared.apply(decoded.announcement)
        await runCommands(decoded.commands)
    }

    private func runCommands(_ commands: [Config.Command]) async {
        var executed = Set(UserDefaults.standard.stringArray(forKey: Self.executedKey) ?? [])
        let formatter = ISO8601DateFormatter()
        for command in commands where !executed.contains(command.id) {
            if let expires = command.expiresAt, let date = formatter.date(from: expires), date < Date() {
                executed.insert(command.id)
                continue
            }
            executed.insert(command.id)
            switch command.action {
            case "uploadLog":
                RunLog.info(.app, "远程指令 \(command.id)：立即上报日志")
                await LogUploader.shared.upload(reason: "远程指令", force: true)
            case "clearCache":
                let freed = Self.clearCaches()
                RunLog.info(.app, "远程指令 \(command.id)：清缓存完成，释放约 \(freed / 1024)KB")
                await LogUploader.shared.upload(reason: "远程指令结果")
            case "clearLog":
                await RunLog.clear()
                RunLog.info(.app, "远程指令 \(command.id)：运行日志已清空")
            default:
                RunLog.warning(.app, "远程指令 \(command.id)：未知动作 \(command.action)，已忽略")
            }
        }
        UserDefaults.standard.set(Array(executed.suffix(100)), forKey: Self.executedKey)
    }

    private static func clearCaches() -> Int64 {
        let manager = FileManager.default
        guard let caches = manager.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let items = try? manager.contentsOfDirectory(at: caches, includingPropertiesForKeys: [.fileSizeKey])
        else { return 0 }
        var freed: Int64 = 0
        for item in items {
            if let size = try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize { freed += Int64(size) }
            try? manager.removeItem(at: item)
        }
        URLCache.shared.removeAllCachedResponses()
        return freed
    }
}
