import SwiftUI

/// 曲谱详情：弹唱谱/功能谱/唱谱简谱、转调+变调夹、自动滚动、节拍器、
/// 点和弦看指法、播放原曲边听边看。播放走现有搜索/播放链路，不新开播放器。
struct QupuDetailView: View {
    let entry: QupuSongEntry
    @State var instrument: QupuInstrument

    @EnvironmentObject private var player: PlayerService
    /// 只借歌词游标的行变化做高亮刷新触发，避免订阅播放时钟高频重绘谱面。
    @ObservedObject private var lyricsCursor = PlayerService.shared.lyricsCursor
    @ObservedObject private var store = QupuStore.shared
    @StateObject private var metronome = QupuMetronome()

    @State private var score: QupuScore?
    @State private var loadFailed = false
    @State private var transpose = 0
    @State private var fontSize: Double = 17
    @State private var autoScroll = false
    @State private var scrollSpeed: Double = 1.0
    @State private var scrollLine = 0
    @State private var selectedChord: String?
    @State private var isSearchingTrack = false

    private var beatsPerBar: Int {
        let sig = score?.timeSignature ?? entry.timeSignature ?? "4/4"
        return Int(sig.split(separator: "/").first ?? "4") ?? 4
    }
    private var displayKey: String? {
        QupuTranspose.key(score?.key ?? entry.key, by: transpose)
    }
    private var capoHint: Int {
        let base = score?.capo ?? entry.capo ?? 0
        return max(0, base - transpose)
    }
    private var isCurrentSong: Bool {
        guard let track = player.currentTrack else { return false }
        return entry.matches(trackName: track.name, artistNames: track.artistNames)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    titleBlock
                        .aboveHorizontalScroller()
                    instrumentPicker
                    toolbar
                    if let score {
                        if instrument == .sing {
                            jianpuBlock(score)
                        }
                        chordStrip(score)
                        scoreLines(score)
                    } else if loadFailed {
                        Text("曲谱拉取失败，检查网络后返回重试。")
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 30)
                    } else {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在打开曲谱…").foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 30)
                    }
                    QupuMetronomeView(metronome: metronome, beatsPerBar: beatsPerBar)
                    if let source = entry.source, !source.isEmpty {
                        Text(source)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 160)
            }
            .onChange(of: scrollLine) { line in
                withAnimation(.linear(duration: 0.9)) {
                    proxy.scrollTo(line, anchor: .center)
                }
            }
        }
        .navigationTitle(entry.title)
        .task {
            store.markRecent(entry)
            if let loaded = await store.score(for: entry) {
                score = loaded
                if let tempo = loaded.tempo ?? entry.tempo {
                    metronome.bpm = Double(tempo)
                }
            } else {
                loadFailed = true
            }
        }
        .task(id: autoScroll) {
            guard autoScroll, let score, !score.lines.isEmpty else { return }
            while !Task.isCancelled && autoScroll {
                let interval = 2.2 / max(scrollSpeed, 0.2)
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                if Task.isCancelled || !autoScroll { break }
                scrollLine = min(scrollLine + 1, score.lines.count)
                if scrollLine >= score.lines.count { autoScroll = false }
            }
        }
        .onDisappear {
            metronome.stop()
            autoScroll = false
        }
        .sheet(item: Binding(
            get: { selectedChord.map { QupuChordSheetItem(chord: $0) } },
            set: { selectedChord = $0?.chord })) { item in
            VStack(spacing: 14) {
                QupuFingeringDiagram(chord: item.chord, instrument: instrument)
                Text(instrument == .piano ? "钢琴功能谱构成音" : "\(instrument.title)指法")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(24)
            #if os(iOS)
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
            #endif
        }
    }

    // MARK: - 头部与工具

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(entry.title)
                .font(.title2.weight(.bold))
            Text(metaLine)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button {
                    Task { await playOriginal() }
                } label: {
                    Label(isCurrentSong && player.isPlaying ? "正在播放原曲" : "播放原曲",
                          systemImage: isCurrentSong && player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .foregroundStyle(.white)
                        .background(Capsule().fill(Theme.accent))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isSearchingTrack)

                Button {
                    store.toggleFavorite(entry)
                } label: {
                    Image(systemName: store.favorites.contains(entry.id) ? "heart.fill" : "heart")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(store.favorites.contains(entry.id) ? Theme.accent : .primary)
                        .frame(width: 42, height: 42)
                        .compatGlass(interactive: true, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收藏")

                if isSearchingTrack { ProgressView() }
                Spacer(minLength: 0)
            }
        }
    }

    private var metaLine: String {
        var parts = [entry.artist]
        if let key = displayKey, !key.isEmpty {
            parts.append(transpose == 0 ? "\(key) 调" : "\(key) 调（转调 \(transpose > 0 ? "+" : "")\(transpose)）")
        }
        if capoHint > 0 { parts.append("变调夹 \(capoHint) 品") }
        if let tempo = score?.tempo ?? entry.tempo { parts.append("\(tempo) BPM") }
        if let sig = score?.timeSignature ?? entry.timeSignature { parts.append(sig) }
        return parts.joined(separator: " · ")
    }

    private var instrumentPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(QupuInstrument.allCases) { item in
                    Button { instrument = item } label: {
                        Label(item.title, systemImage: item.icon)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .foregroundStyle(instrument == item ? Color.white : Color.primary)
                            .background {
                                if instrument == item { Capsule().fill(Theme.accent) }
                            }
                            .compatGlass(interactive: true, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
        .aboveHorizontalScroller()
    }

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("转调").font(.subheadline.weight(.semibold))
                stepperButton("minus") { transpose = max(-11, transpose - 1) }
                Text(transpose == 0 ? "原调" : "\(transpose > 0 ? "+" : "")\(transpose)")
                    .font(.subheadline.monospacedDigit())
                    .frame(minWidth: 44)
                stepperButton("plus") { transpose = min(11, transpose + 1) }
                if transpose != 0 {
                    Button("还原") { transpose = 0 }
                        .font(.subheadline)
                }
                Spacer(minLength: 0)
                Text("字号").font(.subheadline.weight(.semibold))
                stepperButton("textformat.size.smaller") { fontSize = max(13, fontSize - 1) }
                stepperButton("textformat.size.larger") { fontSize = min(26, fontSize + 1) }
            }
            HStack(spacing: 10) {
                Toggle(isOn: $autoScroll) {
                    Text("自动滚动").font(.subheadline.weight(.semibold))
                }
                .toggleStyle(.switch)
                .fixedSize()
                if autoScroll {
                    Slider(value: $scrollSpeed, in: 0.3...2.5)
                        .frame(maxWidth: 180)
                    Text("速度 \(String(format: "%.1f", scrollSpeed))x")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .compatGlass(in: RoundedRectangle(cornerRadius: 16))
    }

    private func stepperButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 34, height: 34)
                .compatGlass(interactive: true, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 谱面

    @ViewBuilder
    private func chordStrip(_ score: QupuScore) -> some View {
        let chords = score.allChords.map { QupuTranspose.chord($0, by: transpose) }
        if !chords.isEmpty && instrument != .sing {
            VStack(alignment: .leading, spacing: 8) {
                Text("本曲和弦（点看指法）")
                    .font(.subheadline.weight(.semibold))
                    .aboveHorizontalScroller()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(chords, id: \.self) { chord in
                            Button { selectedChord = chord } label: {
                                QupuFingeringDiagram(chord: chord, instrument: instrument)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    @ViewBuilder
    private func jianpuBlock(_ score: QupuScore) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("唱谱 · 简谱")
                .font(.subheadline.weight(.semibold))
            if score.jianpuLines.isEmpty {
                Text("简谱待补，先看下方歌词跟唱。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(score.jianpuLines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: fontSize, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
            if isCurrentSong {
                Text(player.isPlaying ? "跟唱中：高亮行随播放进度走" : "原曲已暂停")
                    .font(.caption)
                    .foregroundStyle(Theme.accent)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .compatGlass(in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private func scoreLines(_ score: QupuScore) -> some View {
        let highlight = highlightedLineIndex(score)
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(score.lines.enumerated()), id: \.element.id) { index, line in
                VStack(alignment: .leading, spacing: 4) {
                    if let section = line.section,
                       index == 0 || score.lines[index - 1].section != section {
                        Text(section)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Theme.accent)
                            .padding(.top, index == 0 ? 0 : 8)
                    }
                    lineView(line, highlighted: highlight == index)
                }
                .id(index + 1)
            }
        }
    }

    /// 唱谱/跟唱高亮：当前播放的就是这首时，按播放进度比例定位行。
    private func highlightedLineIndex(_ score: QupuScore) -> Int? {
        _ = lyricsCursor.activeIndex // 行变化时重算高亮
        guard isCurrentSong, player.duration > 0, !score.lines.isEmpty else { return nil }
        let fraction = min(max(player.progress / player.duration, 0), 1)
        return min(Int(fraction * Double(score.lines.count)), score.lines.count - 1)
    }

    @ViewBuilder
    private func lineView(_ line: QupuScoreLine, highlighted: Bool) -> some View {
        // 歌词上方标和弦：每段一列（和弦在上、歌词在下），自动换行。
        QupuFlowLayout(spacing: 2, lineSpacing: 8) {
            ForEach(line.segments) { segment in
                VStack(alignment: .leading, spacing: 1) {
                    if let chord = segment.chord, instrument != .sing {
                        Button {
                            selectedChord = QupuTranspose.chord(chord, by: transpose)
                        } label: {
                            Text(QupuTranspose.chord(chord, by: transpose))
                                .font(.system(size: max(fontSize - 3, 11), weight: .bold, design: .monospaced))
                                .foregroundStyle(Theme.accent)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else if instrument != .sing {
                        Text(" ")
                            .font(.system(size: max(fontSize - 3, 11), design: .monospaced))
                    }
                    Text(segment.lyric.isEmpty ? " " : segment.lyric)
                        .font(.system(size: fontSize))
                        .foregroundStyle(highlighted ? Theme.accent : .primary)
                        .fontWeight(highlighted ? .bold : .regular)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background {
            if highlighted {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Theme.accent.opacity(0.12))
            }
        }
    }

    // MARK: - 播放原曲

    @MainActor private func playOriginal() async {
        if isCurrentSong {
            player.togglePlayPause()
            return
        }
        isSearchingTrack = true
        defer { isSearchingTrack = false }
        let keyword = "\(entry.title) \(entry.artist)"
        do {
            let aggregate = AggregateSearch()
            let page = try await aggregate.search(keyword, .songs, 20, 0)
            let tracks = page.songs ?? []
            let best = tracks.first {
                entry.matches(trackName: $0.name, artistNames: $0.artistNames)
            } ?? tracks.first
            guard let best else {
                ToastCenter.shared.show("没找到原曲，换个歌名试试")
                return
            }
            player.play(tracks: [best], source: .none)
            RunLog.info(.playback, "曲谱点播原曲：\(entry.title)")
        } catch {
            ToastCenter.shared.show("原曲搜索失败：\(error.localizedDescription)")
        }
    }
}

private struct QupuChordSheetItem: Identifiable {
    var chord: String
    var id: String { chord }
}

/// 简单流式布局：歌词段按宽度换行（iOS 16+ Layout）。
struct QupuFlowLayout: Layout {
    var spacing: CGFloat = 2
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 320
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth, x > 0 {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// 播放页「看曲谱」：按当前歌匹配曲库，匹配不到给求谱/浏览入口。
struct QupuNowPlayingSheet: View {
    let track: Track
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var store = QupuStore.shared
    @State private var instrument: QupuInstrument = .guitar

    var body: some View {
        NavigationStack {
            Group {
                if let entry = store.match(trackName: track.name, artistNames: track.artistNames) {
                    QupuDetailView(entry: entry, instrument: instrument)
                } else {
                    VStack(spacing: 14) {
                        Image(systemName: "music.note.list")
                            .font(.system(size: 42))
                            .foregroundStyle(.tertiary)
                        Text("曲库里还没有《\(track.name)》的谱")
                            .font(.headline)
                        Text("可以先浏览曲库，或提交求谱，我们整理后加进曲库。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button {
                            store.submitRequest(title: track.name, artist: track.artistNames)
                            ToastCenter.shared.show("求谱已提交")
                        } label: {
                            Label("求这首的谱", systemImage: "hand.raised")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 11)
                                .foregroundStyle(.white)
                                .background(Capsule().fill(Theme.accent))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        NavigationLink {
                            UaenaQupuView()
                        } label: {
                            Text("浏览曲库")
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                    .padding(24)
                }
            }
            .navigationTitle("曲谱")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismissSheet() }
                }
            }
        }
        .task { await store.loadIfNeeded() }
    }

    @Environment(\.dismiss) private var dismiss
    private func dismissSheet() { dismiss() }
}
