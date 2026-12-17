import AVFoundation
import Combine
import Foundation

/// 曲谱插件数据层：远程曲库拉取 + 本地缓存 + 收藏/最近/导入/求谱。
/// 远程库在我们自己的服务器（i 域名 /qupu/ 静态文件），加歌不发版；
/// 拉不到时用本地缓存，缓存也没有就显示空态，绝不挡其他功能。

/// 谱页沉浸状态（158）：曲谱详情打开时主窗口收起迷你栏/底栏，
/// 谱页只留自己的一个底部控制区，不再三层叠罗汉压字；
/// 返回/关闭后计数归零，迷你栏/底栏恢复。用计数支持播放页
/// sheet 内再开谱页等嵌套。
@MainActor
final class QupuChromeState: ObservableObject {
    static let shared = QupuChromeState()
    @Published private(set) var detailCount = 0
    var isDetailActive: Bool { detailCount > 0 }
    func enterDetail() { detailCount += 1 }
    func leaveDetail() { detailCount = max(0, detailCount - 1) }
}

/// 求谱来源类型（158 弹窗三入口+手动兜底）。
enum QupuRequestSource: String, Codable {
    case search, link, localFile, manual, library
}

/// 一条求谱记录：歌名/歌手/歌曲标识/平台链接/本地文件引用。
/// 本地文件只存本机沙盒，不上传（真连通通道未建）。
struct QupuRequestRecord: Codable, Identifiable, Hashable {
    var id: String = UUID().uuidString
    var title: String
    var artist: String
    var source: QupuRequestSource = .manual
    var songID: String?
    var link: String?
    var localFileName: String?
    /// 沙盒内相对路径（Documents 下），后续扒谱凭此拿到原曲文件。
    var localFileRelativePath: String?
    var durationSeconds: Double?
    var createdAt: Date = Date()
}

@MainActor
final class QupuStore: ObservableObject {
    static let shared = QupuStore()

    static let baseURL = URL(string: "https://i.zxcvbnm123.kdns.fr/qupu/")!

    @Published private(set) var songs: [QupuSongEntry] = []
    @Published private(set) var isLoading = false
    @Published private(set) var loadFailed = false
    @Published private(set) var favorites: Set<String> = []
    @Published private(set) var recents: [String] = []
    @Published private(set) var imported: [QupuSongEntry] = []
    /// 我的修改版（按歌 id 本地保存，不覆盖其他来源版本）。
    @Published private(set) var editedScores: [String: QupuEditedScore] = [:]
    /// 每首歌上次选择的谱版本 id。
    @Published private(set) var versionChoices: [String: String] = [:]
    /// 已请求 Uaena 扒谱的歌曲 id（本地求谱队列状态，未请求/已请求待扒；
    /// 扒好下发缓存后由曲库逐小节数据体现为 Uaena 扒谱版（已缓存））。
    @Published private(set) var transcribeRequestedIDs: Set<String> = []
    /// Uaena 扒谱版自定义名（按歌 id 本地保存，远程更新不冲掉）。
    @Published private(set) var transcribedCustomNames: [String: String] = [:]
    /// 求谱队列（158 结构化记录，含来源/链接/本地文件引用）。
    @Published private(set) var requestRecords: [QupuRequestRecord] = []
    /// 每首对齐校准（160 偏移/速度微调，本地记住）。
    @Published private(set) var calibrations: [String: QupuCalibration] = [:]
    /// 手动锚点（160 点行重锚，优先级最高，远程更新不冲掉）。
    @Published private(set) var manualAnchors: [String: [QupuAnchorPoint]] = [:]

    private var scoreCache: [String: QupuScore] = [:]
    private var loadedOnce = false

    private enum Keys {
        static let favorites = "uaena.qupu.favorites"
        static let recents = "uaena.qupu.recents"
        static let importedIndex = "uaena.qupu.importedIndex"
        static let requests = "uaena.qupu.requests"
        static let edited = "uaena.qupu.edited"
        static let versionChoices = "uaena.qupu.versionChoices"
        static let transcribeRequested = "uaena.qupu.transcribeRequested"
        static let transcribedNames = "uaena.qupu.transcribedNames"
        static let requestsData = "uaena.qupu.requestsData"
        static let calibrations = "uaena.qupu.calibrations"
        static let manualAnchors = "uaena.qupu.manualAnchors"
    }

    private init() {
        let defaults = UserDefaults.standard
        favorites = Set(defaults.stringArray(forKey: Keys.favorites) ?? [])
        recents = defaults.stringArray(forKey: Keys.recents) ?? []
        if let data = defaults.data(forKey: Keys.importedIndex),
           let decoded = try? JSONDecoder().decode([QupuSongEntry].self, from: data) {
            imported = decoded
        }
        if let data = defaults.data(forKey: Keys.edited),
           let decoded = try? JSONDecoder().decode([String: QupuEditedScore].self, from: data) {
            editedScores = decoded
        }
        versionChoices = defaults.dictionary(forKey: Keys.versionChoices) as? [String: String] ?? [:]
        transcribeRequestedIDs = Set(defaults.stringArray(forKey: Keys.transcribeRequested) ?? [])
        transcribedCustomNames = defaults.dictionary(forKey: Keys.transcribedNames) as? [String: String] ?? [:]
        if let data = defaults.data(forKey: Keys.requestsData),
           let decoded = try? JSONDecoder().decode([QupuRequestRecord].self, from: data) {
            requestRecords = decoded
        }
        if let data = defaults.data(forKey: Keys.calibrations),
           let decoded = try? JSONDecoder().decode([String: QupuCalibration].self, from: data) {
            calibrations = decoded
        }
        if let data = defaults.data(forKey: Keys.manualAnchors),
           let decoded = try? JSONDecoder().decode([String: [QupuAnchorPoint]].self, from: data) {
            manualAnchors = decoded
        }
        songs = Self.readCachedIndex() ?? QupuSeedData.index
    }

    func addManualAnchor(songID: String, barIndex: Int, time: Double) {
        var list = manualAnchors[songID] ?? []
        list.removeAll { $0.barIndex == barIndex }
        list.append(QupuAnchorPoint(barIndex: barIndex, time: time, source: "manual"))
        manualAnchors[songID] = list.sorted { $0.time < $1.time }
        if let data = try? JSONEncoder().encode(manualAnchors) {
            UserDefaults.standard.set(data, forKey: Keys.manualAnchors)
        }
    }

    func calibration(songID: String) -> QupuCalibration {
        calibrations[songID] ?? QupuCalibration()
    }

    func setCalibration(songID: String, _ calibration: QupuCalibration) {
        var value = calibration
        value.offset = min(max(value.offset, -30), 30)
        value.speed = min(max(value.speed, 0.7), 1.3)
        if value.isDefault {
            calibrations.removeValue(forKey: songID)
        } else {
            calibrations[songID] = value
        }
        if let data = try? JSONEncoder().encode(calibrations) {
            UserDefaults.standard.set(data, forKey: Keys.calibrations)
        }
    }

    var allSongs: [QupuSongEntry] { imported + songs }
    var artists: [String] {
        var seen = Set<String>()
        var result: [String] = []
        // IU、赵雷置顶，其余按出现顺序。
        for name in ["IU", "赵雷"] where allSongs.contains(where: { $0.artist == name }) {
            if seen.insert(name).inserted { result.append(name) }
        }
        for song in allSongs where seen.insert(song.artist).inserted {
            result.append(song.artist)
        }
        return result
    }

    func songs(byArtist artist: String) -> [QupuSongEntry] {
        allSongs.filter { $0.artist == artist }
    }
    var favoriteSongs: [QupuSongEntry] { allSongs.filter { favorites.contains($0.id) } }
    var recentSongs: [QupuSongEntry] {
        recents.compactMap { id in allSongs.first { $0.id == id } }
    }

    func search(_ query: String) -> [QupuSongEntry] {
        let q = QupuText.normalize(query)
        guard !q.isEmpty else { return allSongs }
        return allSongs.filter { song in
            ([song.title, song.artist] + song.aliases)
                .map(QupuText.normalize)
                .contains { $0.contains(q) }
        }
    }

    func match(trackName: String, artistNames: String) -> QupuSongEntry? {
        allSongs.first { $0.matches(trackName: trackName, artistNames: artistNames) }
    }

    // MARK: - 远程拉取与缓存

    func loadIfNeeded() async {
        guard !loadedOnce else { return }
        loadedOnce = true
        await refresh()
    }

    func refresh() async {
        isLoading = true
        defer { isLoading = false }
        var request = URLRequest(url: Self.baseURL.appendingPathComponent("index.json"))
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            let decoded = try JSONDecoder().decode([QupuSongEntry].self, from: data)
            songs = decoded + QupuSeedData.index.filter { seed in !decoded.contains(where: { $0.id == seed.id }) }
            loadFailed = false
            Self.writeCachedIndex(data)
            RunLog.info(.app, "曲谱曲库已更新：\(decoded.count) 首")
        } catch {
            if songs.isEmpty { songs = QupuSeedData.index }
            loadFailed = songs.isEmpty
            RunLog.warning(.app, "曲谱曲库拉取失败，用本地缓存（\(songs.count) 首）：\(error.localizedDescription)")
        }
    }

    func score(for entry: QupuSongEntry) async -> QupuScore? {
        if let cached = scoreCache[entry.id] { return cached }
        if entry.id.hasPrefix("imported-") {
            guard let text = Self.readImportedText(id: entry.id) else { return nil }
            let parsed = QupuChordPro.parse(text)
            scoreCache[entry.id] = parsed
            return parsed
        }
        // 先本地缓存文件，离线可看；再远程拉取并回写缓存。
        if let text = Self.readCachedScore(file: entry.file) ?? QupuSeedData.scoreText(file: entry.file) {
            let parsed = QupuChordPro.parse(text)
            scoreCache[entry.id] = parsed
            Task { await self.fetchScore(entry) }
            return parsed
        }
        return await fetchScore(entry)
    }

    @discardableResult
    private func fetchScore(_ entry: QupuSongEntry) async -> QupuScore? {
        var request = URLRequest(url: Self.baseURL.appendingPathComponent(entry.file))
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let text = String(data: data, encoding: .utf8) else { return scoreCache[entry.id] }
        Self.writeCachedScore(file: entry.file, text: text)
        let parsed = QupuChordPro.parse(text)
        scoreCache[entry.id] = parsed
        return parsed
    }

    // MARK: - 收藏 / 最近

    func toggleFavorite(_ entry: QupuSongEntry) {
        if favorites.contains(entry.id) { favorites.remove(entry.id) }
        else { favorites.insert(entry.id) }
        UserDefaults.standard.set(Array(favorites), forKey: Keys.favorites)
    }

    func markRecent(_ entry: QupuSongEntry) {
        recents.removeAll { $0 == entry.id }
        recents.insert(entry.id, at: 0)
        recents = Array(recents.prefix(30))
        UserDefaults.standard.set(recents, forKey: Keys.recents)
    }

    // MARK: - 用户导入（ChordPro / 纯文本谱，粘贴导入）

    @discardableResult
    func importScore(text: String) -> QupuSongEntry? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 10 else { return nil }
        let parsed = QupuChordPro.parse(trimmed)
        let title = parsed.title ?? trimmed.components(separatedBy: .newlines).first ?? "导入的曲谱"
        let id = "imported-\(abs(trimmed.hashValue))"
        let entry = QupuSongEntry(
            id: id, title: title, artist: parsed.artist ?? "我的导入",
            key: parsed.key, tempo: parsed.tempo, timeSignature: parsed.timeSignature,
            capo: parsed.capo,
            instruments: QupuInstrument.allCases.map(\.rawValue),
            file: "", source: "用户导入")
        Self.writeImportedText(id: id, text: trimmed)
        imported.removeAll { $0.id == id }
        imported.insert(entry, at: 0)
        if let data = try? JSONEncoder().encode(imported) {
            UserDefaults.standard.set(data, forKey: Keys.importedIndex)
        }
        scoreCache[id] = parsed
        RunLog.info(.app, "曲谱已导入：\(title)")
        return entry
    }

    func deleteImported(_ entry: QupuSongEntry) {
        imported.removeAll { $0.id == entry.id }
        favorites.remove(entry.id)
        recents.removeAll { $0 == entry.id }
        if let data = try? JSONEncoder().encode(imported) {
            UserDefaults.standard.set(data, forKey: Keys.importedIndex)
        }
        UserDefaults.standard.set(Array(favorites), forKey: Keys.favorites)
        UserDefaults.standard.set(recents, forKey: Keys.recents)
    }

    // MARK: - 修改版与版本选择（本地保存）

    func saveEdited(_ edited: QupuEditedScore) {
        editedScores[edited.songID] = edited
        persistEdited()
        versionChoices[edited.songID] = "user"
        persistVersionChoices()
        RunLog.info(.app, "曲谱修改已保存：\(edited.title)")
    }

    func removeEdited(songID: String) {
        editedScores.removeValue(forKey: songID)
        persistEdited()
        if versionChoices[songID] == "user" {
            versionChoices.removeValue(forKey: songID)
            persistVersionChoices()
        }
    }

    func chooseVersion(songID: String, versionID: String) {
        versionChoices[songID] = versionID
        persistVersionChoices()
    }

    private func persistEdited() {
        if let data = try? JSONEncoder().encode(editedScores) {
            UserDefaults.standard.set(data, forKey: Keys.edited)
        }
    }
    private func persistVersionChoices() {
        UserDefaults.standard.set(versionChoices, forKey: Keys.versionChoices)
    }

    // MARK: - 让 Uaena 扒谱（157 轻量预留：本地记录请求+状态+缓存口径，
    // 不假装实时连通；真连通还差求谱队列上传/接收/扒好下发通道）

    /// 点「让 Uaena 扒谱」：只记录请求（歌名/歌手/歌曲标识）到本地
    /// 求谱队列并置「已请求 Uaena 扒谱」状态；扒好后谱按歌曲 id
    /// 缓存本地（及远程曲库），下次直接用缓存，不重复扒。
    func requestTranscribe(_ entry: QupuSongEntry) {
        transcribeRequestedIDs.insert(entry.id)
        UserDefaults.standard.set(Array(transcribeRequestedIDs),
                                  forKey: Keys.transcribeRequested)
        submitRequest(title: entry.title, artist: entry.artist, songID: entry.id, source: .library)
    }

    func hasRequestedTranscribe(songID: String) -> Bool {
        transcribeRequestedIDs.contains(songID)
    }

    /// 扒完的版本名可自定义：本地保存，显示改后名；传 nil/空恢复默认
    /// 「Uaena 扒谱版」。改名不影响谱数据与缓存，远程更新不冲掉。
    func setTranscribedCustomName(songID: String, name: String?) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty || trimmed == "Uaena 扒谱版" {
            transcribedCustomNames.removeValue(forKey: songID)
        } else {
            transcribedCustomNames[songID] = trimmed
        }
        UserDefaults.standard.set(transcribedCustomNames, forKey: Keys.transcribedNames)
    }

    // MARK: - 求谱（先本地记录，服务器接口就绪后可上报；不含账号信息）

    func submitRequest(title: String, artist: String, songID: String? = nil,
                       source: QupuRequestSource = .manual, link: String? = nil,
                       localFileName: String? = nil,
                       localFileRelativePath: String? = nil,
                       durationSeconds: Double? = nil) {
        let record = QupuRequestRecord(
            title: title, artist: artist, source: source, songID: songID,
            link: link, localFileName: localFileName,
            localFileRelativePath: localFileRelativePath,
            durationSeconds: durationSeconds)
        requestRecords.removeAll {
            $0.title == title && $0.artist == artist && $0.source == source
                && $0.link == link && $0.localFileRelativePath == localFileRelativePath
        }
        if let songID {
            transcribeRequestedIDs.insert(songID)
            UserDefaults.standard.set(Array(transcribeRequestedIDs),
                                      forKey: Keys.transcribeRequested)
        }
        requestRecords.append(record)
        requestRecords = Array(requestRecords.suffix(50))
        if let data = try? JSONEncoder().encode(requestRecords) {
            UserDefaults.standard.set(data, forKey: Keys.requestsData)
        }
        // 旧版字符串队列同步一份，兼容已装版本的记录口径。
        let defaults = UserDefaults.standard
        var list = defaults.stringArray(forKey: Keys.requests) ?? []
        let item = "\(title) - \(artist)"
        if !list.contains(item) { list.append(item) }
        defaults.set(Array(list.suffix(50)), forKey: Keys.requests)
        RunLog.info(.app, "曲谱求谱已记录：\(item)（来源 \(source.rawValue)）")
        Task {
            var request = URLRequest(url: Self.baseURL.appendingPathComponent("request"))
            request.httpMethod = "POST"
            request.timeoutInterval = 10
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var payload: [String: String] = ["title": title, "artist": artist,
                                             "source": source.rawValue]
            if let songID { payload["songID"] = songID }
            if let link { payload["link"] = link }
            // 本地文件只上报文件名/时长，文件本身只存本机不上传。
            if let localFileName { payload["localFileName"] = localFileName }
            if let durationSeconds { payload["durationSeconds"] = String(Int(durationSeconds)) }
            request.httpBody = try? JSONSerialization.data(withJSONObject: payload)
            _ = try? await URLSession.shared.data(for: request)
        }
    }

    /// 本地音乐文件复制进沙盒 Documents/uaena-qupu-requests/，
    /// 返回相对路径+文件名+时长；失败返回 nil。文件不上传。
    func importLocalAudio(url: URL) async -> (relativePath: String, fileName: String, duration: Double?)? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let manager = FileManager.default
        guard let documents = manager.urls(for: .documentDirectory, in: .userDomainMask).first
        else { return nil }
        let folder = documents.appendingPathComponent("uaena-qupu-requests", isDirectory: true)
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let fileName = url.lastPathComponent
        let destination = folder.appendingPathComponent("\(UUID().uuidString)-\(fileName)")
        do {
            try manager.copyItem(at: url, to: destination)
        } catch {
            RunLog.warning(.app, "曲谱本地文件复制失败：\(error.localizedDescription)")
            return nil
        }
        let asset = AVURLAsset(url: destination)
        let duration = try? await asset.load(.duration).seconds
        let relative = "uaena-qupu-requests/\(destination.lastPathComponent)"
        return (relative, fileName, (duration?.isFinite == true && (duration ?? 0) > 0) ? duration : nil)
    }

    // MARK: - 文件缓存

    private static var cacheDirectory: URL? {
        let manager = FileManager.default
        guard let base = manager.urls(for: .cachesDirectory, in: .userDomainMask).first
        else { return nil }
        let dir = base.appendingPathComponent("uaena-qupu", isDirectory: true)
        try? manager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func readCachedIndex() -> [QupuSongEntry]? {
        guard let dir = cacheDirectory,
              let data = try? Data(contentsOf: dir.appendingPathComponent("index.json"))
        else { return nil }
        return try? JSONDecoder().decode([QupuSongEntry].self, from: data)
    }

    private static func writeCachedIndex(_ data: Data) {
        guard let dir = cacheDirectory else { return }
        try? data.write(to: dir.appendingPathComponent("index.json"), options: .atomic)
    }

    private static func scoreCacheURL(file: String) -> URL? {
        guard let dir = cacheDirectory else { return nil }
        let name = file.replacingOccurrences(of: "/", with: "_")
        return dir.appendingPathComponent(name)
    }

    private static func readCachedScore(file: String) -> String? {
        guard let url = scoreCacheURL(file: file) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    private static func writeCachedScore(file: String, text: String) {
        guard let url = scoreCacheURL(file: file) else { return }
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func importedURL(id: String) -> URL? {
        guard let dir = cacheDirectory else { return nil }
        return dir.appendingPathComponent("\(id).cho")
    }

    private static func readImportedText(id: String) -> String? {
        guard let url = importedURL(id: id) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    private static func writeImportedText(id: String, text: String) {
        guard let url = importedURL(id: id) else { return }
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}
