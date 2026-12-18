import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

/// 曲谱插件首页：乐器切换、歌手专区（IU/赵雷置顶）、推荐/收藏/最近、搜索、
/// 导入与求谱。状态全部在插件自己的 QupuStore，与相声互不共享。
struct UaenaQupuView: View {
    @ObservedObject private var store = QupuStore.shared
    @State private var instrument: QupuInstrument = .guitar
    @State private var query = ""
    @State private var showImport = false
    @State private var showRequest = false
    private var isPad: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                    .aboveHorizontalScroller()
                instrumentPicker
                    .aboveHorizontalScroller()
                if !query.isEmpty {
                    songSection(title: "搜索结果", songs: filtered(store.search(query)))
                } else {
                    if !store.recentSongs.isEmpty {
                        songSection(title: "最近看过", songs: filtered(store.recentSongs))
                    }
                    if !store.favoriteSongs.isEmpty {
                        songSection(title: "我的收藏", songs: filtered(store.favoriteSongs))
                    }
                    ForEach(store.artists, id: \.self) { artist in
                        songSection(title: artist, songs: filtered(store.songs(byArtist: artist)))
                    }
                    if store.allSongs.isEmpty {
                        emptyState
                    }
                }
                footerActions
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            // 165 首页底部留白：原 150 小于迷你栏+底栏+底部安全区
            // 实际占用（约 182），滚到底最后一张卡被双栏压住重叠
            // （164 手机截图）。按双栏 clearance + 安全区余量留足，
            // 手机 iPad 同改；配色/玻璃参数不动。
            .padding(.bottom, Theme.Layout.FloatingChrome.fullChromeClearance + 44)
            .frame(maxWidth: isPad ? 1180 : .infinity) // 163: iPad 横屏与详情页同宽，不再窄一截
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("曲谱")
        .task { await store.loadIfNeeded() }
        .refreshable { await store.refresh() }
        .sheet(isPresented: $showImport) { QupuImportSheet() }
        .sheet(isPresented: $showRequest) { QupuRequestSheet() }
    }

    private func filtered(_ songs: [QupuSongEntry]) -> [QupuSongEntry] {
        songs.filter { $0.supports(instrument) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜歌名或歌手", text: $query)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .compatGlass(in: Capsule())
            .contentShape(Capsule())

            if store.isLoading && store.allSongs.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在拉曲库…").font(.subheadline).foregroundStyle(.secondary)
                }
            } else if store.loadFailed {
                Text("曲库暂时拉不到，下拉重试；已看过的谱离线可看。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var instrumentPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(QupuInstrument.allCases) { item in
                    Button {
                        instrument = item
                    } label: {
                        Label(item.title, systemImage: item.icon)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .foregroundStyle(instrument == item ? Color.white : Color.primary)
                            .background {
                                if instrument == item {
                                    Capsule().fill(Theme.accent)
                                }
                            }
                            .compatGlass(interactive: true, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func songSection(title: String, songs: [QupuSongEntry]) -> some View {
        if !songs.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.title3.weight(.bold))
                    .padding(.bottom, 6)
                    .aboveHorizontalScroller()
                ForEach(songs) { song in
                    NavigationLink {
                        QupuDetailView(entry: song, instrument: instrument)
                    } label: {
                        songRow(song)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// 157 搜索结果行（录屏信息，外面同款列表行+分隔线，不做大块
    /// 圆角卡）：歌名+歌手、弹唱谱·调、指法小图预览压歌词上方、
    /// 作者、右下难度标记。整页连续排版，同一背景铺满。
    private func songRow(_ song: QupuSongEntry) -> some View {
        let chords = previewChords(song)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                    Text(song.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if store.favorites.contains(song.id) {
                    Image(systemName: "heart.fill").foregroundStyle(Theme.accent)
                }
                Text("弹唱谱\(song.key.map { " · \($0)调" } ?? "")")
                    .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            if !chords.isEmpty {
                HStack(alignment: .bottom, spacing: 10) {
                    ForEach(chords, id: \.self) { chord in
                        QupuFingeringDiagram(chord: chord,
                                             instrument: instrument == .piano ? .piano : (instrument == .sing ? .guitar : instrument),
                                             compact: true)
                            .scaleEffect(0.78)
                            .frame(width: 46, height: 58)
                    }
                    Spacer(minLength: 0)
                }
                Text(previewLyric(song))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack(spacing: 6) {
                Text("Uaena 曲库整理").font(.caption2).foregroundStyle(.secondary)
                if let tempo = song.tempo {
                    Text("\(tempo) 拍速").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                HStack(spacing: 2) {
                    Image(systemName: "star.fill").font(.caption2)
                    Text(String(format: "%.1f", song.difficulty ?? 2.0))
                        .font(.caption2.monospacedDigit())
                }
                .foregroundStyle(Theme.accent)
            }
            Divider().padding(.top, 4)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private func previewScore(_ song: QupuSongEntry) -> QupuScore? {
        guard let text = QupuSeedData.scoreText(file: song.file) else { return nil }
        return QupuChordPro.parse(text)
    }
    private func previewChords(_ song: QupuSongEntry) -> [String] {
        if let score = previewScore(song), !score.allChords.isEmpty {
            return Array(score.allChords.prefix(4))
        }
        return [song.key ?? "C"]
    }
    private func previewLyric(_ song: QupuSongEntry) -> String {
        previewScore(song)?.lines.first(where: { !$0.plainText.trimmingCharacters(in: .whitespaces).isEmpty })?
            .plainText.trimmingCharacters(in: .whitespaces) ?? "点开看谱 · 歌词片段请支持正版"
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "music.note.list")
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)
            Text("曲库还是空的")
                .font(.headline)
            Text("下拉刷新，或导入你自己的谱。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }

    private var footerActions: some View {
        HStack(spacing: 10) {
            Button { showImport = true } label: {
                Label("导入曲谱", systemImage: "square.and.arrow.down")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .compatGlass(interactive: true, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            Button { showRequest = true } label: {
                Label("让 Uaena 扒谱", systemImage: "hand.raised")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .compatGlass(interactive: true, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - 导入 / 求谱

private struct QupuImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("粘贴 ChordPro 或纯文本谱（歌词里用 [C] 标和弦），导入后只存在本机。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                TextEditor(text: $text)
                    .font(.body.monospaced())
                    .frame(minHeight: 260)
                    .overlay(RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.primary.opacity(0.15)))
                Spacer(minLength: 0)
            }
            .padding(16)
            .navigationTitle("导入曲谱")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") {
                        if QupuStore.shared.importScore(text: text) != nil {
                            ToastCenter.shared.show("曲谱已导入")
                            dismiss()
                        } else {
                            ToastCenter.shared.show("内容太短，导入失败")
                        }
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).count < 10)
                }
            }
        }
    }
}

/// 「让 Uaena 扒谱」弹窗（158）：弹窗内直接搜索歌曲点选、粘贴各大
/// 音乐平台分享链接、选本地音乐文件，手动输入兜底；从谱页/播放页
/// 进入自动预填当前歌。配色与外面统一、开全局跟随全局、整页连续
/// 不分块。提交只记本地求谱队列，不假装实时连通；本地文件只存本机。
struct QupuRequestSheet: View {
    var prefillTitle: String = ""
    var prefillArtist: String = ""
    var prefillSongID: String? = nil

    @Environment(\.dismiss) private var dismiss
    @StateObject private var filePicker = FilePicker()
    @State private var title = ""
    @State private var artist = ""
    @State private var songID: String?
    @State private var source: QupuRequestSource = .manual
    @State private var searchQuery = ""
    @State private var searchResults: [Track] = []
    @State private var searching = false
    @State private var searchFailed = false
    @State private var linkText = ""
    @State private var linkNote = ""
    @State private var localFileName: String?
    @State private var localRelativePath: String?
    @State private var localDuration: Double?
    @State private var importingFile = false

    private var isPad: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }
    private var canSubmit: Bool {
        !title.trimmingCharacters(in: .whitespaces).isEmpty
            || !linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || localRelativePath != nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    searchSection
                    Divider().opacity(0.4)
                    linkSection
                    Divider().opacity(0.4)
                    localSection
                    Divider().opacity(0.4)
                    manualSection
                    Text("提交到求谱队列，Uaena 扒好后会缓存到这首歌里，下次直接看（远程曲库更新，加歌不用更新软件）。当前为队列提交，不是实时连接；本地文件只存在本机，不上传。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(18)
                .frame(maxWidth: isPad ? 640 : .infinity, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background { UaenaBackgroundLayer() }
            .navigationTitle("让 Uaena 扒谱")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("提交") { submit() }
                        .disabled(!canSubmit)
                }
            }
        }
        .filePickerHost(filePicker)
        .onAppear {
            if title.isEmpty { title = prefillTitle }
            if artist.isEmpty { artist = prefillArtist }
            if songID == nil { songID = prefillSongID }
            if !prefillTitle.isEmpty { source = .library }
        }
        #if os(iOS)
        .presentationDetents(isPad ? [.large] : [.large])
        .presentationDragIndicator(.visible)
        #endif
    }

    // MARK: 搜索选歌（接现有聚合搜索音源）

    private var searchSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("搜索歌曲", systemImage: "magnifyingglass")
                .font(.subheadline.weight(.semibold))
            HStack(spacing: 8) {
                TextField("搜歌名或歌手，点选自动填好", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { Task { await runSearch() } }
                if searching { ProgressView() }
                Button("搜索") { Task { await runSearch() } }
                    .font(.subheadline.weight(.semibold))
                    .disabled(searchQuery.trimmingCharacters(in: .whitespaces).isEmpty || searching)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .compatGlass(in: Capsule())
            .contentShape(Capsule())
            if searchFailed {
                Text("没搜到或搜索失败，可以粘贴分享链接、选本地文件，或手动填写。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(searchResults) { track in
                Button { pick(track) } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.name).font(.body.weight(.semibold))
                                .foregroundStyle(.primary).lineLimit(1)
                            Text(track.artistNames).font(.caption)
                                .foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Text(fmtDuration(track.duration))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        if songID == "track-\(track.id)" {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Theme.accent)
                        }
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider().opacity(0.35)
            }
        }
    }

    @MainActor private func runSearch() async {
        let keyword = searchQuery.trimmingCharacters(in: .whitespaces)
        guard !keyword.isEmpty else { return }
        searching = true
        searchFailed = false
        defer { searching = false }
        do {
            let page = try await AggregateSearch().search(keyword, .songs, 20, 0)
            searchResults = page.songs ?? []
            searchFailed = searchResults.isEmpty
        } catch {
            searchResults = []
            searchFailed = true
        }
    }

    private func pick(_ track: Track) {
        title = track.name
        artist = track.artistNames
        songID = "track-\(track.id)"
        source = .search
        ToastCenter.shared.show("已选《\(track.name)》，点提交即可")
    }

    // MARK: 分享链接（网易云/QQ音乐/酷狗/汽水/B站/YouTube 等）

    private var linkSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("粘贴分享链接", systemImage: "link")
                .font(.subheadline.weight(.semibold))
            TextField("网易云/QQ音乐/酷狗/汽水/B站/YouTube 等分享链接或分享文字",
                      text: $linkText, axis: .vertical)
                .lineLimit(2...4)
                .autocorrectionDisabled()
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .compatGlass(in: RoundedRectangle(cornerRadius: 12))
                .contentShape(RoundedRectangle(cornerRadius: 12))
                .onChange(of: linkText) { parseLink($0) }
            if !linkNote.isEmpty {
                Text(linkNote).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// 尽量从分享文字/链接解析歌名歌手填好；解析不到保留链接原样进队列。
    private func parseLink(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { linkNote = ""; return }
        source = .link
        let platform = Self.platformName(in: text)
        // 《歌名》形态（网易云/QQ 等分享文字常见）。
        if let open = text.firstIndex(of: "《"),
           let close = text.firstIndex(of: "》"), open < close {
            let name = String(text[text.index(after: open)..<close])
                .trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { title = name }
            // 《歌名》- 歌手 / 歌手《歌名》两种常见顺序。
            let after = String(text[text.index(after: close)...])
            if let dash = after.firstIndex(where: { $0 == "-" || $0 == "—" }) {
                let singer = String(after[after.index(after: dash)...])
                    .components(separatedBy: CharacterSet(charactersIn: " \n（("))
                    .first?.trimmingCharacters(in: .whitespaces) ?? ""
                if !singer.isEmpty, !singer.hasPrefix("http") { artist = singer }
            }
        }
        linkNote = platform.map { "已识别\($0)链接，提交时链接一并进求谱队列" }
            ?? "链接将原样存进求谱记录，提交时一并进队列"
    }

    private static func platformName(in text: String) -> String? {
        let lower = text.lowercased()
        let table: [(String, String)] = [
            ("music.163.com", "网易云音乐"), ("163cn.tv", "网易云音乐"),
            ("y.qq.com", "QQ音乐"), ("c.y.qq.com", "QQ音乐"),
            ("kugou.com", "酷狗音乐"), ("kuwo.cn", "酷我音乐"),
            ("qishui", "汽水音乐"), ("douyin.com", "抖音/汽水"),
            ("bilibili.com", "B站"), ("b23.tv", "B站"),
            ("youtube.com", "YouTube"), ("youtu.be", "YouTube"),
            ("music.apple.com", "Apple Music"), ("spotify.com", "Spotify"),
        ]
        return table.first { lower.contains($0.0) }?.1
    }

    private static func extractedLink(in text: String) -> String? {
        guard let range = text.range(of: #"https?://[^\s，。；、）)]+"#,
                                     options: .regularExpression) else { return nil }
        return String(text[range])
    }

    // MARK: 本地音乐文件

    private var localSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("本地音乐文件", systemImage: "folder")
                .font(.subheadline.weight(.semibold))
            HStack(spacing: 10) {
                Button {
                    pickLocalFile()
                } label: {
                    Label(importingFile ? "正在复制…" : "选择音频文件",
                          systemImage: "square.and.arrow.down")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .compatGlass(interactive: true, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(importingFile)
                if importingFile { ProgressView() }
                Spacer(minLength: 0)
            }
            if let localFileName {
                HStack(spacing: 8) {
                    Image(systemName: "music.note").foregroundStyle(Theme.accent)
                    Text(localFileName).font(.subheadline).lineLimit(1)
                    if let localDuration {
                        Text(fmtDuration(localDuration))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button("移除") {
                        self.localFileName = nil
                        localRelativePath = nil
                        localDuration = nil
                        if source == .localFile { source = .manual }
                    }
                    .font(.caption.weight(.semibold))
                }
                Text("已复制到本机保存，求谱记录关联该文件，后续扒谱能拿到原曲；文件不上传。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func pickLocalFile() {
        filePicker.present([.audio], asCopy: true) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            importingFile = true
            Task {
                let imported = await QupuStore.shared.importLocalAudio(url: url)
                importingFile = false
                guard let imported else {
                    ToastCenter.shared.show("本地文件复制失败，换个文件再试")
                    return
                }
                localFileName = imported.fileName
                localRelativePath = imported.relativePath
                localDuration = imported.duration
                source = .localFile
                if title.trimmingCharacters(in: .whitespaces).isEmpty {
                    title = (imported.fileName as NSString).deletingPathExtension
                }
            }
        }
    }

    // MARK: 手动填写（兜底）

    private var manualSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("歌名 / 歌手", systemImage: "pencil")
                .font(.subheadline.weight(.semibold))
            TextField("歌名", text: $title)
                .autocorrectionDisabled()
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .compatGlass(in: RoundedRectangle(cornerRadius: 12))
                .contentShape(RoundedRectangle(cornerRadius: 12))
            TextField("歌手", text: $artist)
                .autocorrectionDisabled()
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .compatGlass(in: RoundedRectangle(cornerRadius: 12))
                .contentShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    private func submit() {
        let cleanTitle = title.trimmingCharacters(in: .whitespaces)
        let cleanArtist = artist.trimmingCharacters(in: .whitespaces)
        let rawLink = linkText.trimmingCharacters(in: .whitespacesAndNewlines)
        QupuStore.shared.submitRequest(
            title: cleanTitle.isEmpty ? "分享链接歌曲" : cleanTitle,
            artist: cleanArtist,
            songID: songID,
            source: source,
            link: rawLink.isEmpty ? nil : (Self.extractedLink(in: rawLink) ?? rawLink),
            localFileName: localFileName,
            localFileRelativePath: localRelativePath,
            durationSeconds: localDuration)
        ToastCenter.shared.show("已记下，扒好会缓存到这首歌里")
        dismiss()
    }

    private func fmtDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
