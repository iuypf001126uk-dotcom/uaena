import Foundation

/// 曲谱插件数据层：远程曲库拉取 + 本地缓存 + 收藏/最近/导入/求谱。
/// 远程库在我们自己的服务器（i 域名 /qupu/ 静态文件），加歌不发版；
/// 拉不到时用本地缓存，缓存也没有就显示空态，绝不挡其他功能。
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

    private var scoreCache: [String: QupuScore] = [:]
    private var loadedOnce = false

    private enum Keys {
        static let favorites = "uaena.qupu.favorites"
        static let recents = "uaena.qupu.recents"
        static let importedIndex = "uaena.qupu.importedIndex"
        static let requests = "uaena.qupu.requests"
        static let edited = "uaena.qupu.edited"
        static let versionChoices = "uaena.qupu.versionChoices"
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
        songs = Self.readCachedIndex() ?? QupuSeedData.index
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
            songs = decoded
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

    // MARK: - 求谱（先本地记录，服务器接口就绪后可上报；不含账号信息）

    func submitRequest(title: String, artist: String) {
        let defaults = UserDefaults.standard
        var list = defaults.stringArray(forKey: Keys.requests) ?? []
        let item = "\(title) - \(artist)"
        if !list.contains(item) { list.append(item) }
        defaults.set(Array(list.suffix(50)), forKey: Keys.requests)
        RunLog.info(.app, "曲谱求谱已记录：\(item)")
        Task {
            var request = URLRequest(url: Self.baseURL.appendingPathComponent("request"))
            request.httpMethod = "POST"
            request.timeoutInterval = 10
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(
                withJSONObject: ["title": title, "artist": artist])
            _ = try? await URLSession.shared.data(for: request)
        }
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
