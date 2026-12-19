import Foundation
import os.log

/// One imported LX Music custom-source script.
struct CustomSource: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var summary: String
    var version: String
    var author: String
    var homepage: String
    var script: String
    /// Where an online import came from, for re-downloading.
    var sourceURL: String?
    var isEnabled: Bool
    var importedAt: Date
    /// Platforms and tiers from the last successful load, shown before loading again.
    var capabilities: [String: [String]]?

    var info: [String: String] {
        ["name": name, "description": summary, "version": version, "author": author,
         "homepage": homepage, "rawScript": script]
    }
}

/// The user's imported audio sources: stored in Application Support, tried in
/// list order before the built-in platforms. Scripts are evaluated only when a
/// track needs them or the settings page is open.
@MainActor
final class CustomSourceStore: ObservableObject {
    static let shared = CustomSourceStore()

    enum Status: Equatable {
        case idle
        case loading
        case ready
        case failed(String)
    }

    enum Latency: Equatable {
        case measuring
        case measured(milliseconds: Int)
        case failed(String)
    }

    enum ImportError: LocalizedError {
        case empty, tooLarge, notScript, invalidURL, download(Int)

        var errorDescription: String? {
            switch self {
            case .empty: return String(localized: "文件为空")
            case .tooLarge: return String(localized: "脚本超过 5 MB")
            case .notScript: return String(localized: "不是有效的音源脚本")
            case .invalidURL: return String(localized: "请输入 http 或 https 链接")
            case .download(let status): return String(localized: "下载失败（HTTP \(status)）")
            }
        }
    }

    static let maximumScriptSize = 5 * 1024 * 1024
    private static let log = Logger(subsystem: "wow.caicai.coda", category: "custom-source")

    /// 音源每日自动追踪上游更新（默认开，设置可关）。
    @Published var autoUpdateDaily: Bool {
        didSet { UserDefaults.standard.set(autoUpdateDaily, forKey: Self.autoUpdateKey) }
    }
    private static let autoUpdateKey = "uaena.sourceAutoUpdateDaily"
    private static let lastAutoUpdateKey = "uaena.sourceAutoUpdateLast"
    @Published private(set) var sources: [CustomSource] = []
    @Published private(set) var statuses: [String: Status] = [:]
    @Published private(set) var updateNotices: [String: LXScriptRuntime.UpdateNotice] = [:]

    /// Last latency check of each loaded script; not stored.
    @Published private(set) var latencies: [String: Latency] = [:]

    private var measurements: [String: Task<Void, Never>] = [:]
    private var runtimes: [String: LXScriptRuntime] = [:]
    /// Finishes only once the runtime is registered, so every waiter can use it.
    private var loading: [String: (token: UUID, task: Task<LXScriptRuntime.Capabilities, Error>)] = [:]
    /// 加载失败冷却（日志审查：聚合API CF 初始化超时反复重试）：失败后
    /// 10 分钟内快速失败跳过该源，不再每次播放都等 12 秒初始化；
    /// 手动停用/重新启用（unload）清除冷却。
    private var loadFailureCooldownUntil: [String: Date] = [:]
    private static let loadFailureCooldown: TimeInterval = 10 * 60
    /// 153：连续加载失败计数。聚合 CF 每约 10 分钟超时重试、从未赢
    /// 竞速（152 日志）：连续失败 3 次本进程停用该源，至下次启动或
    /// 手动刷新/停用再启用（unload 清除）才重试，不再后台反复唤醒。
    private var consecutiveLoadFailures: [String: Int] = [:]
    private var processDisabledSources: Set<String> = []
    private let fileURL: URL

    nonisolated static var bundledStudioSourcesURL: URL? {
        let bundle = Bundle.main.url(forResource: "Coda_CodaCore", withExtension: "bundle").flatMap(Bundle.init(url:)) ?? .module
        return bundle.url(forResource: "LXStudioSources", withExtension: "json")
    }

    nonisolated static var bundledFreeSourcesURL: URL? {
        let bundle = Bundle.main.url(forResource: "Coda_CodaCore", withExtension: "bundle").flatMap(Bundle.init(url:)) ?? .module
        return bundle.url(forResource: "LXFreeSources", withExtension: "json")
    }

    nonisolated static var bundledCatalogSourcesURL: URL? {
        let bundle = Bundle.main.url(forResource: "Coda_CodaCore", withExtension: "bundle").flatMap(Bundle.init(url:)) ?? .module
        return bundle.url(forResource: "LXCatalog", withExtension: "json")
    }

    struct BundledFreeCatalog: Codable {
        let sources: [CustomSource]
        let preferredNames: [String]
    }

    private convenience init() {
        let file = CodaDirectories.applicationSupport("CustomSources").appendingPathComponent("sources.json")
        self.init(
            fileURL: file,
            catalogURL: Self.bundledCatalogSourcesURL,
            freeSourcesURL: Self.bundledFreeSourcesURL,
            studioSourcesURL: Self.bundledStudioSourcesURL
        )
    }

    init(
        fileURL: URL,
        catalogURL: URL? = nil,
        freeSourcesURL: URL? = nil,
        studioSourcesURL: URL? = nil
    ) {
        autoUpdateDaily = UserDefaults.standard.object(forKey: Self.autoUpdateKey) as? Bool ?? true
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode([CustomSource].self, from: data) {
            sources = Self.enabledFirst(stored)
        }
        importBundledCatalogIfNeeded(studioSourcesURL, markerName: "lx-studio-20261214.installed")
        importBundledFreeCatalogIfNeeded(freeSourcesURL, markerName: "lx-free-restore-20261215.installed")
        importBundledCatalogIfNeeded(catalogURL, markerName: "lx-catalog-restore-20261215.installed")
    }

    private func importBundledFreeCatalogIfNeeded(_ catalogURL: URL?, markerName: String) {
        let marker = fileURL.deletingLastPathComponent().appendingPathComponent(markerName)
        guard let catalogURL else { return }
        // 153：升版检查按构建号门控——同一构建只查一次，避免每次
        // 启动都解码整个预置目录（启动期重活不新增）。
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let checkedKey = "uaena.presetCatalogCheckedBuild"
        if FileManager.default.fileExists(atPath: marker.path),
           UserDefaults.standard.string(forKey: checkedKey) == build, !build.isEmpty {
            return
        }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let payload = try JSONDecoder().decode(BundledFreeCatalog.self, from: Data(contentsOf: catalogURL))
            var changed = false
            if !FileManager.default.fileExists(atPath: marker.path) {
                for item in payload.sources where !sources.contains(where: { $0.id == item.id || $0.name == item.name }) {
                    sources.append(item)
                    changed = true
                }
                try Data().write(to: marker, options: .atomic)
            }
            // 153：预置源升版通道。此前只首次导入，App 更新带的
            // 新版预置（如 Dialen v1.0.13）到不了老安装。只升
            // preset-* 且无来源链接（未被自动更新接管）、包内版本
            // 严格更新的条目，保留用户启用状态；其余一律不动。
            for item in payload.sources where item.id.hasPrefix("preset-") {
                guard let index = sources.firstIndex(where: { $0.id == item.id }),
                      sources[index].sourceURL == nil,
                      Self.isNewerVersion(item.version, than: sources[index].version)
                else { continue }
                var upgraded = item
                upgraded.isEnabled = sources[index].isEnabled
                upgraded.importedAt = sources[index].importedAt
                sources[index] = upgraded
                changed = true
                RunLog.info(.source, "预置音源升版 \(item.name) → \(item.version)")
            }
            // 169：预置源来源链接回填。168 及以前预置条目无 sourceURL，
            // 每日自动更新只处理有来源链接的源；同版本升版通道不会替换
            // 条目，老安装升上来必须在这里补上包内 sourceURL 才接得上
            // 自动更新。只补 preset-* 条目，不动脚本与启用状态；包内
            // 无链接的（清理版上游含推广、禁止指回原版）保持无链接。
            for item in payload.sources where item.id.hasPrefix("preset-") {
                guard let address = item.sourceURL,
                      let index = sources.firstIndex(where: { $0.id == item.id }),
                      sources[index].sourceURL != address
                else { continue }
                sources[index].sourceURL = address
                changed = true
                RunLog.info(.source, "预置音源接上自动更新 \(item.name)")
            }
            if changed {
                sources = Self.enabledFirst(sources)
                try JSONEncoder().encode(sources).write(to: fileURL, options: .atomic)
            }
            UserDefaults.standard.set(build, forKey: checkedKey)
        } catch {
            Self.log.error("free catalog import failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// 数字分段比较（忽略 v 前缀与非数字后缀），如 v1.0.13 > v1.0.11。
    private static func isNewerVersion(_ candidate: String, than current: String) -> Bool {
        func parts(_ version: String) -> [Int] {
            version.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        }
        let a = parts(candidate), b = parts(current)
        guard !a.isEmpty, !b.isEmpty else { return false }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private func importBundledCatalogIfNeeded(_ catalogURL: URL?, markerName: String) {
        let marker = fileURL.deletingLastPathComponent().appendingPathComponent(markerName)
        guard let catalogURL, !FileManager.default.fileExists(atPath: marker.path) else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let catalog = try JSONDecoder().decode([CustomSource].self, from: Data(contentsOf: catalogURL))
            for item in catalog where !sources.contains(where: { $0.id == item.id || $0.name == item.name }) {
                sources.append(item)
            }
            sources = Self.enabledFirst(sources)
            try JSONEncoder().encode(sources).write(to: fileURL, options: .atomic)
            try Data().write(to: marker, options: .atomic)
        } catch {
            Self.log.error("studio catalog import failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Enabled sources first, each group keeping its relative order.
    private static func enabledFirst(_ sources: [CustomSource]) -> [CustomSource] {
        sources.filter(\.isEnabled) + sources.filter { !$0.isEnabled }
    }

    var enabledSources: [CustomSource] { sources.filter(\.isEnabled) }
    var hasEnabledSources: Bool { sources.contains(where: \.isEnabled) }

    // MARK: - Import

    /// Imports a script file; an existing source with the same name is replaced.
    @discardableResult
    func importScript(_ data: Data, fileName: String, sourceURL: String? = nil) async throws -> CustomSource {
        guard !data.isEmpty else { throw ImportError.empty }
        guard data.count <= Self.maximumScriptSize else { throw ImportError.tooLarge }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            throw ImportError.notScript
        }
        let source = try upsert(script: text, fallbackName: (fileName as NSString).deletingPathExtension, sourceURL: sourceURL)
        RunLog.info(.source, "导入音源 \(source.name) \(source.version)（\(sourceURL == nil ? "本地文件" : "在线链接")）")
        _ = try? await capabilities(of: source.id)
        return source
    }

    /// Adds or replaces (by name) a source without loading it.
    @discardableResult
    private func upsert(script text: String, fallbackName: String, sourceURL: String?,
                        isEnabled: Bool? = nil, matchingID: String? = nil) throws -> CustomSource {
        guard !text.isEmpty else { throw ImportError.empty }
        guard text.utf8.count <= Self.maximumScriptSize else { throw ImportError.tooLarge }
        guard text.contains("lx") else { throw ImportError.notScript }
        let header = Self.header(of: text)
        let name = header["name"].flatMap { $0.isEmpty ? nil : $0 } ?? (fallbackName.isEmpty ? String(localized: "未命名音源") : fallbackName)
        let existing = sources.firstIndex { item in
            matchingID.map { $0 == item.id } ?? (item.name == String(name.prefix(48)))
        }
        let source = CustomSource(
            id: existing.map { sources[$0].id } ?? UUID().uuidString,
            name: String(name.prefix(48)),
            summary: String((header["description"] ?? "").prefix(200)),
            version: String((header["version"] ?? "").prefix(24)),
            author: "Uaena",
            homepage: "",
            script: text,
            sourceURL: sourceURL,
            isEnabled: isEnabled ?? existing.map { sources[$0].isEnabled } ?? true,
            importedAt: Date(),
            capabilities: nil)
        if let existing {
            sources[existing] = source
        } else {
            sources.append(source)
        }
        sources = Self.enabledFirst(sources)
        unload(source.id)
        save()
        return source
    }

    func repositorySource(repo: String, path: String) -> CustomSource? {
        sources.first { item in
            guard let address = item.sourceURL, let url = URL(string: address),
                  url.host?.lowercased() == "raw.githubusercontent.com" else { return false }
            let parts = url.pathComponents.dropFirst()
            return parts.count >= 4 && parts.prefix(2).joined(separator: "/").lowercased() == repo &&
                parts.dropFirst(3).joined(separator: "/") == path
        }
    }

    @discardableResult
    func applyRepositoryScript(_ script: String, repo: String, path: String, url: URL) throws -> Bool {
        let header = Self.header(of: script)
        guard let name = header["name"], !name.isEmpty, script.contains("lx") else { return false }
        let previous = repositorySource(repo: repo, path: path)
        if sources.contains(where: { $0.name == String(name.prefix(48)) && $0.id != previous?.id }) { return false }
        try upsert(script: script, fallbackName: name, sourceURL: url.absoluteString,
                   isEnabled: previous?.isEnabled ?? false, matchingID: previous?.id)
        return true
    }

    func importOnline(_ address: String) async throws -> CustomSource {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { throw ImportError.invalidURL }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ImportError.download(http.statusCode)
        }
        return try await importScript(data, fileName: url.lastPathComponent, sourceURL: url.absoluteString)
    }

    /// Reads `@name`, `@version` and similar tags from the leading comment block.
    nonisolated static func header(of script: String) -> [String: String] {
        guard let start = script.range(of: "/*"), let end = script.range(of: "*/", range: start.upperBound..<script.endIndex),
              script[script.startIndex..<start.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return [:] }
        var fields: [String: String] = [:]
        for line in script[start.upperBound..<end.lowerBound].split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: "* \t!"))
            guard trimmed.hasPrefix("@") else { continue }
            let parts = trimmed.dropFirst().split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard let key = parts.first, fields[String(key)] == nil else { continue }
            fields[String(key)] = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
        }
        return fields
    }

    // MARK: - 每日自动追踪上游

    /// 每天最多一次：有来源链接的源重新下载比对，变了就替换（保留启用状态，
    /// 作者/联系方式清理为 Uaena）；失败保留旧源，不影响播放。
    /// 无来源链接的预置源靠脚本自身 updateAlert 提示 + App 更新带新版。
    func autoUpdateIfDue(force: Bool = false) async {
        guard autoUpdateDaily || force else { return }
        let last = UserDefaults.standard.double(forKey: Self.lastAutoUpdateKey)
        guard force || Date().timeIntervalSince1970 - last >= 24 * 3600 else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastAutoUpdateKey)
        for source in sources {
            guard let address = source.sourceURL,
                  let url = URL(string: address),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { continue }
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
                  data.count <= Self.maximumScriptSize,
                  let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16),
                  text.contains("lx"), text != source.script else { continue }
            if let updated = try? upsert(script: text, fallbackName: source.name,
                                         sourceURL: address, isEnabled: source.isEnabled,
                                         matchingID: source.id) {
                RunLog.info(.source, "音源自动更新 \(updated.name) \(source.version) → \(updated.version)")
            }
        }
        // GitHub 仓库订阅源一并每日同步
        await SourceRepositorySubscriptions.shared.refresh(force: true)
    }

    // MARK: - Editing

    func setEnabled(_ id: String, _ enabled: Bool) {
        guard let index = sources.firstIndex(where: { $0.id == id }) else { return }
        RunLog.info(.source, "\(enabled ? "启用" : "停用")音源 \(sources[index].name)")
        sources[index].isEnabled = enabled
        sources = Self.enabledFirst(sources)
        if !enabled { unload(id) }
        save()
    }

    func remove(_ id: String) {
        if let source = sources.first(where: { $0.id == id }) { RunLog.info(.source, "删除音源 \(source.name)") }
        unload(id)
        sources.removeAll { $0.id == id }
        statuses[id] = nil
        updateNotices[id] = nil
        save()
    }

    func reload(_ id: String) async {
        if let source = sources.first(where: { $0.id == id }) { RunLog.info(.source, "重新载入音源 \(source.name)") }
        unload(id)
        _ = try? await capabilities(of: id)
    }

    /// Loads every enabled script so the settings page can show what each offers.
    func loadEnabled() async {
        // 159 分批限并发、160 再放缓（每批 2 个、批间歇 300ms）：
        // 启动预热时 20 个 JS 音源一起加载会顶主线程，159 真机回
        // 前台出现 688ms 主线程卡顿，疑与预热批次恢复叠加有关。
        let pending = enabledSources.filter {
            runtimes[$0.id] == nil && loading[$0.id] == nil
        }
        for batchStart in stride(from: 0, to: pending.count, by: 2) {
            let batch = Array(pending[batchStart..<min(batchStart + 2, pending.count)])
            await withTaskGroup(of: Void.self) { group in
                for source in batch {
                    group.addTask { _ = try? await self.capabilities(of: source.id) }
                }
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    // MARK: - Latency

    var isMeasuringLatency: Bool { latencies.values.contains(.measuring) }

    /// Measures every enabled script. Only runs when the user asks: each check
    /// is a real request to the script's service.
    func measureLatencies() {
        for source in enabledSources { measureLatency(source.id) }
    }

    @discardableResult
    func measureLatency(_ id: String) -> Task<Void, Never>? {
        if let running = measurements[id] { return running }
        guard sources.contains(where: { $0.id == id && $0.isEnabled }) else { return nil }
        latencies[id] = .measuring
        let task = Task {
            let result: Latency
            do {
                let (runtime, capabilities) = try await runtime(for: id)
                result = .measured(milliseconds: try await CustomAudioSource.measureLatency(runtime: runtime, capabilities: capabilities))
            } catch {
                result = .failed(PlaybackFailure.describe(error))
            }
            // Cancelled when the script was unloaded, so the result is stale.
            guard !Task.isCancelled else { return }
            measurements[id] = nil
            latencies[id] = result
        }
        measurements[id] = task
        return task
    }

    // MARK: - Runtimes

    /// The loaded runtime and its declared platforms, loading the script on first use.
    func runtime(for id: String) async throws -> (LXScriptRuntime, LXScriptRuntime.Capabilities) {
        let capabilities = try await capabilities(of: id)
        guard let runtime = runtimes[id] else { throw LXScriptRuntime.RuntimeError.notLoaded }
        return (runtime, capabilities)
    }

    @discardableResult
    private func capabilities(of id: String) async throws -> LXScriptRuntime.Capabilities {
        if let pending = loading[id] { return try await pending.task.value }
        guard let source = sources.first(where: { $0.id == id }) else { throw LXScriptRuntime.RuntimeError.notLoaded }
        if runtimes[id] != nil { return source.capabilities ?? [:] }
        if processDisabledSources.contains(id) {
            throw LXScriptRuntime.RuntimeError.initTimedOut
        }
        // 153：聚合 CF 温度 serious+ 不重试（后台偏热尤其），其余源照常。
        if id == "preset-juhe", PerformanceMonitor.shared.thermalTier >= 1 {
            throw LXScriptRuntime.RuntimeError.initTimedOut
        }
        if let until = loadFailureCooldownUntil[id], until > Date() {
            throw LXScriptRuntime.RuntimeError.initTimedOut
        }

        let runtime = LXScriptRuntime(name: source.name)
        runtime.onUpdateNotice = { [weak self] notice in
            Task { @MainActor in self?.updateNotices[id] = notice }
        }
        statuses[id] = .loading
        let token = UUID()
        let task = Task { try await self.load(source, into: runtime, token: token) }
        loading[id] = (token, task)
        return try await task.value
    }

    private func load(_ source: CustomSource, into runtime: LXScriptRuntime, token: UUID) async throws -> LXScriptRuntime.Capabilities {
        let id = source.id
        do {
            let capabilities = try await runtime.load(script: source.script, info: source.info)
            // A newer import, reload or removal replaced this load while it ran.
            guard loading[id]?.token == token else { throw LXScriptRuntime.RuntimeError.notLoaded }
            loading[id] = nil
            consecutiveLoadFailures[id] = nil
            runtimes[id] = runtime
            statuses[id] = capabilities.isEmpty ? .failed(String(localized: "脚本没有声明可用的平台")) : .ready
            if capabilities.isEmpty {
                RunLog.warning(.source, "音源 \(source.name) 已加载，但没有声明可用的平台")
            } else {
                RunLog.info(.source, "音源 \(source.name) 已加载：\(capabilities.keys.sorted().joined(separator: "、"))")
                // Tiers in words Coda does not know are never asked: say which, to add them.
                let unknown = Set(capabilities.values.flatMap(LXQualityToken.unknown)).sorted()
                if !unknown.isEmpty {
                    RunLog.info(.source, "音源 \(source.name) 声明了未识别的音质：\(unknown.joined(separator: "、"))")
                }
            }
            if let index = sources.firstIndex(where: { $0.id == id }), sources[index].capabilities != capabilities {
                sources[index].capabilities = capabilities
                save()
            }
            return capabilities
        } catch {
            runtime.close()
            if loading[id]?.token == token {
                loading[id] = nil
                statuses[id] = .failed(error.localizedDescription)
                loadFailureCooldownUntil[id] = Date().addingTimeInterval(Self.loadFailureCooldown)
                let failures = (consecutiveLoadFailures[id] ?? 0) + 1
                consecutiveLoadFailures[id] = failures
                if failures >= 3 {
                    processDisabledSources.insert(id)
                    RunLog.warning(.source, "音源 \(source.name) 连续失败 \(failures) 次，本次运行停用（手动刷新可重试）")
                }
            }
            Self.log.error("load script=\(source.name, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            RunLog.error(.source, "音源 \(source.name) 加载失败：\(RunLog.describe(error))")
            throw error
        }
    }

    private func unload(_ id: String) {
        measurements.removeValue(forKey: id)?.cancel()
        latencies[id] = nil
        loading[id]?.task.cancel()
        loading[id] = nil
        runtimes.removeValue(forKey: id)?.close()
        loadFailureCooldownUntil[id] = nil
        consecutiveLoadFailures[id] = nil
        processDisabledSources.remove(id)
        statuses[id] = .idle
        updateNotices[id] = nil
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(sources)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            Self.log.error("save error=\(error.localizedDescription, privacy: .public)")
        }
    }
}
