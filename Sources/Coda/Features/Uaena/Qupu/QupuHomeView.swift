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
            VStack(alignment: .leading, spacing: 10) {
                Text(title)
                    .font(.title3.weight(.bold))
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

    private func songRow(_ song: QupuSongEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: instrument.icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 42, height: 42)
                .compatGlass(in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 3) {
                Text(song.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(songSubtitle(song))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if store.favorites.contains(song.id) {
                Image(systemName: "heart.fill")
                    .foregroundStyle(Theme.accent)
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .compatGlass(interactive: true, in: RoundedRectangle(cornerRadius: 16))
        .contentShape(RoundedRectangle(cornerRadius: 16))
    }

    private func songSubtitle(_ song: QupuSongEntry) -> String {
        var parts = [song.artist]
        if let key = song.key, !key.isEmpty { parts.append("\(key) 调") }
        if let tempo = song.tempo { parts.append("\(tempo) BPM") }
        return parts.joined(separator: " · ")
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
                Label("求谱", systemImage: "hand.raised")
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
                Text("提交后我们人工整理进曲库，加歌不用更新软件。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .navigationTitle("求谱")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("提交") {
                        QupuStore.shared.submitRequest(
                            title: title.trimmingCharacters(in: .whitespaces),
                            artist: artist.trimmingCharacters(in: .whitespaces))
                        ToastCenter.shared.show("求谱已提交")
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
