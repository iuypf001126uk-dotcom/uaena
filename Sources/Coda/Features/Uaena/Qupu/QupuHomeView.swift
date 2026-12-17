import SwiftUI

/// 曲谱插件首页：乐器切换、歌手专区（IU/赵雷置顶）、推荐/收藏/最近、搜索、
/// 导入与求谱。状态全部在插件自己的 QupuStore，与相声互不共享。
struct UaenaQupuView: View {
    @ObservedObject private var store = QupuStore.shared
    @State private var instrument: QupuInstrument = .guitar
    @State private var query = ""
    @State private var showImport = false
    @State private var showRequest = false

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
            .padding(.bottom, 150)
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

private struct QupuRequestSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var artist = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("歌名", text: $title)
                TextField("歌手", text: $artist)
                Text("提交到求谱队列，Uaena 扒好后会缓存到这首歌里（远程曲库更新，加歌不用更新软件）。当前为队列提交，不是实时连接。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .navigationTitle("让 Uaena 扒谱")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("提交") {
                        QupuStore.shared.submitRequest(
                            title: title.trimmingCharacters(in: .whitespaces),
                            artist: artist.trimmingCharacters(in: .whitespaces))
                        ToastCenter.shared.show("已记下，扒好会缓存到这首歌里")
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
