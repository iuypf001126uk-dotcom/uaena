import SwiftUI
#if os(iOS)
import UIKit
#endif

/// 曲谱详情（156 按参考图重排）：深色谱面、紧凑信息行、右上谱种下拉
/// （六线谱/功能谱/和弦谱/只看歌词同页切换）、底部段落导航+工具行+大播放键。
/// 玻璃参数全部引用 GlassSurfaceStyle 单一真源，与底栏/迷你栏同步。
/// 播放走现有搜索/播放链路，不新开播放器；不改播放核心。
struct QupuDetailView: View {
    let entry: QupuSongEntry
    @State var instrument: QupuInstrument

    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var lyricsCursor = PlayerService.shared.lyricsCursor
    @ObservedObject private var store = QupuStore.shared
    @StateObject private var metronome = QupuMetronome()

    @State private var score: QupuScore?
    @State private var loadFailed = false
    @State private var kind: QupuScoreKind = .tab
    @State private var transpose = 0
    @State private var fontSize: Double = 16
    @State private var autoScroll = false
    @State private var scrollSpeed: Double = 1.0
    @State private var scrollBar = 0
    @State private var selectedChord: String?
    @State private var isSearchingTrack = false
    @State private var landscape = false
    @State private var showEditor = false
    @State private var selectedVersionID: String?
    @State private var countIn = false
    @State private var loopSection = false

    private var beatsPerBar: Int {
        let sig = score?.timeSignature ?? entry.timeSignature ?? "4/4"
        return Int(sig.split(separator: "/").first ?? "4") ?? 4
    }
    private var displayKey: String? {
        QupuTranspose.key(score?.key ?? entry.key, by: transpose)
    }
    private var originalKey: String? { score?.key ?? entry.key }
    private var capoHint: Int {
        max(0, (score?.capo ?? entry.capo ?? 0) - transpose)
    }
    private var tempo: Int? { score?.tempo ?? entry.tempo }
    private var isCurrentSong: Bool {
        guard let track = player.currentTrack else { return false }
        return entry.matches(trackName: track.name, artistNames: track.artistNames)
    }
    private var versions: [QupuScoreVersion] {
        guard let score else { return [] }
        return QupuVersionBuilder.versions(
            entry: entry, score: score, transpose: transpose,
            edited: store.editedScores[entry.id])
    }
    private var selectedVersion: QupuScoreVersion? {
        let all = versions
        let wanted = selectedVersionID ?? store.versionChoices[entry.id]
        return all.first(where: { $0.id == wanted }) ?? all.first
    }
    private var bars: [QupuTabBar] { selectedVersion?.bars ?? [] }
    private var isGeneratedTab: Bool { selectedVersion?.kind == .generated }
    private var difficulty: (stars: Double, playablePercent: Int) {
        if let stars = score?.difficulty ?? entry.difficulty {
            return (stars, QupuTabGenerator.difficulty(chords: score?.allChords ?? []).playablePercent)
        }
        return QupuTabGenerator.difficulty(chords: score?.allChords ?? [])
    }
    private var vocalRange: String {
        if let range = score?.vocalRange ?? entry.vocalRange { return range }
        return "常用音域 A3 – E5"
    }
    private var currentBarIndex: Int? {
        _ = lyricsCursor.activeIndex
        guard !bars.isEmpty else { return nil }
        if isCurrentSong, player.duration > 0 {
            let fraction = min(max(player.progress / player.duration, 0), 1)
            return min(Int(fraction * Double(bars.count)), bars.count - 1)
        }
        if autoScroll { return min(scrollBar, bars.count - 1) }
        return nil
    }
    private var sections: [(name: String, bar: Int)] {
        var result: [(String, Int)] = []
        for (index, bar) in bars.enumerated() {
            if let section = bar.section, result.last?.0 != section {
                result.append((section, index))
            }
        }
        return result
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    header
                    infoRow
                    versionRow
                    rangeBar
                    toolChips
                    if let score {
                        content(score)
                        if let source = entry.source, !source.isEmpty {
                            Text(source)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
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
                }
                .padding(.horizontal, 12)
                .padding(.top, 6)
                // 底部留足：迷你播放栏+底栏+本页工具条都不许盖住谱面文字。
                .padding(.bottom, 280)
            }
            .background(Color.black.opacity(0.92).ignoresSafeArea())
            .environment(\.colorScheme, .dark)
            .safeAreaInset(edge: .bottom) { bottomBar(proxy) }
            .onChange(of: scrollBar) { bar in
                withAnimation(.linear(duration: 0.9)) {
                    proxy.scrollTo("qupu-row-\(bar - bar % 2)", anchor: .center)
                }
            }
            .onChange(of: currentBarIndex) { bar in
                guard autoScroll, let bar else { return }
                withAnimation(.linear(duration: 0.9)) {
                    proxy.scrollTo("qupu-row-\(bar - bar % 2)", anchor: .center)
                }
            }
        }
        .navigationTitle(entry.title)
        .task {
            store.markRecent(entry)
            if instrument == .piano { kind = .function }
            if instrument == .sing { kind = .chord }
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
            guard autoScroll, !bars.isEmpty else { return }
            while !Task.isCancelled && autoScroll {
                let interval = 2.2 / max(scrollSpeed, 0.2)
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                if Task.isCancelled || !autoScroll { break }
                if scrollBar + 1 >= bars.count {
                    if loopSection { scrollBar = 0 } else { autoScroll = false }
                } else {
                    scrollBar += 1
                }
            }
        }
        .onDisappear {
            metronome.stop()
            autoScroll = false
        }
        .sheet(isPresented: $showEditor) {
            if let version = selectedVersion {
                QupuEditorView(entry: entry, baseVersion: version,
                               edited: store.editedScores[entry.id],
                               onSave: { store.saveEdited($0) },
                               onRestore: { store.removeEdited(songID: entry.id) })
            }
        }
        .sheet(item: Binding(
            get: { selectedChord.map { QupuChordSheetItem(chord: $0) } },
            set: { selectedChord = $0?.chord })) { item in
            VStack(spacing: 14) {
                QupuFingeringDiagram(chord: item.chord,
                                     instrument: instrument == .sing ? .guitar : instrument)
                Text(instrument == .piano ? "钢琴功能谱构成音" : "指法")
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

    // MARK: - 头部信息（参考图：调/拍速/可弹% + 右上谱种下拉）

    private var header: some View {
        VStack(spacing: 2) {
            Text(entry.title).font(.headline)
            Text(entry.artist).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .aboveHorizontalScroller()
    }

    private var infoRow: some View {
        HStack(alignment: .top, spacing: 18) {
            infoCell(value: "\(displayKey ?? "-")调", label: capoHint > 0 ? "夹\(capoHint)品" : "不夹品")
            infoCell(value: tempo.map(String.init) ?? "-", label: "拍速")
            infoCell(value: "\(difficulty.playablePercent)%", label: "可弹")
            Spacer(minLength: 0)
            kindMenu
        }
    }

    private func infoCell(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 1) {
                Text(value).font(.title3.weight(.bold)).monospacedDigit()
                Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var kindMenu: some View {
        Menu {
            ForEach(QupuScoreKind.allCases) { item in
                Button {
                    kind = item
                } label: {
                    Label(item.title, systemImage: kind == item ? "checkmark" : item.icon)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: kind.icon)
                Text(kind.title).font(.subheadline.weight(.semibold))
                Image(systemName: "chevron.down").font(.caption2.weight(.bold))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .compatGlass(interactive: true, in: RoundedRectangle(cornerRadius: 10),
                         extraFaceOpacity: GlassSurfaceStyle.chromeExtraFaceOpacity)
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("谱种切换")
    }

    /// 谱版本选择（多版本才显示）：真扒/网上整理/生成可弹/我的修改，
    /// 标注来源性质，记住上次选择。
    @ViewBuilder
    private var versionRow: some View {
        let all = versions
        if all.count > 1 {
            HStack(spacing: 8) {
                Text("谱版本").font(.caption).foregroundStyle(.secondary)
                Menu {
                    ForEach(all) { version in
                        Button {
                            selectedVersionID = version.id
                            store.chooseVersion(songID: entry.id, versionID: version.id)
                        } label: {
                            Label(version.title,
                                  systemImage: selectedVersion?.id == version.id
                                      ? "checkmark" : "music.note.list")
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(selectedVersion?.title ?? "选择版本")
                            .font(.caption.weight(.semibold))
                        Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .compatGlass(interactive: true, in: Capsule(),
                                 extraFaceOpacity: GlassSurfaceStyle.chromeExtraFaceOpacity)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                if let version = selectedVersion {
                    Text(version.note).font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .aboveHorizontalScroller()
        }
    }

    private var rangeBar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "mic").font(.caption)
                Text("\(displayKey ?? "-")调演唱推荐音域 \(vocalRange)")
                    .font(.caption)
                Spacer(minLength: 0)
                Text("我的音域").font(.caption).underline()
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
            HStack(spacing: 14) {
                Text("拍号 \(score?.timeSignature ?? entry.timeSignature ?? "4/4")")
                Text("原唱调 \(originalKey ?? "-")")
                if let version = selectedVersion {
                    Text("\(version.title)：\(version.note)")
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    /// 紧凑工具 chips：乐器/转调/字号/自动滚动一行横滑，不堆大卡片。
    private var toolChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(QupuInstrument.allCases) { item in
                    chip(item.title, selected: instrument == item) {
                        instrument = item
                        if item == .piano { kind = .function }
                        if item == .sing { kind = .chord }
                        if item == .guitar || item == .ukulele { kind = .tab }
                    }
                }
                Divider().frame(height: 18)
                chip("转调-", selected: false) { transpose = max(-11, transpose - 1) }
                Text(transpose == 0 ? "原调" : "\(transpose > 0 ? "+" : "")\(transpose)")
                    .font(.caption.monospacedDigit())
                chip("转调+", selected: false) { transpose = min(11, transpose + 1) }
                chip("字号-", selected: false) { fontSize = max(13, fontSize - 1) }
                chip("字号+", selected: false) { fontSize = min(24, fontSize + 1) }
                chip("修改曲", selected: false) { showEditor = true }
                chip(autoScroll ? "停滚动" : "自动滚动", selected: autoScroll) {
                    scrollBar = currentBarIndex ?? 0
                    autoScroll.toggle()
                }
                if autoScroll {
                    Slider(value: $scrollSpeed, in: 0.3...2.5).frame(width: 110)
                }
            }
            .padding(.vertical, 2)
        }
        .aboveHorizontalScroller()
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background { if selected { Capsule().fill(Theme.accent) } }
                .compatGlass(interactive: true, in: Capsule(),
                             extraFaceOpacity: GlassSurfaceStyle.chromeExtraFaceOpacity)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 谱面四种形态

    @ViewBuilder
    private func content(_ score: QupuScore) -> some View {
        switch kind {
        case .tab:
            QupuTabScoreView(bars: bars, currentBar: currentBarIndex,
                             cursorFraction: cursorFraction) { chord in
                selectedChord = chord
            }
            chordStrip(score)
        case .function:
            functionView(score)
            chordStrip(score)
        case .chord:
            if instrument == .sing { jianpuBlock(score) }
            chordStrip(score)
            scoreLines(score, showChords: true)
        case .lyrics:
            scoreLines(score, showChords: false)
        }
        if metronome.isRunning {
            QupuMetronomeView(metronome: metronome, beatsPerBar: beatsPerBar)
        }
    }

    private var cursorFraction: Double {
        guard isCurrentSong, player.duration > 0, !bars.isEmpty else { return 0 }
        let total = Double(bars.count)
        let position = min(max(player.progress / player.duration, 0), 1) * total
        return position - floor(position)
    }

    /// 功能谱：级数进行 + 每和弦构成音/指法小图，真实可用非占位。
    @ViewBuilder
    private func functionView(_ score: QupuScore) -> some View {
        let key = displayKey ?? "C"
        VStack(alignment: .leading, spacing: 10) {
            Text("功能谱 · \(key) 调级数进行")
                .font(.subheadline.weight(.semibold))
            QupuFlowLayout(spacing: 6, lineSpacing: 8) {
                ForEach(Array(bars.enumerated()), id: \.element.id) { index, bar in
                    Button { selectedChord = bar.chord } label: {
                        VStack(spacing: 1) {
                            Text(QupuTabGenerator.functionLabel(chord: bar.chord, key: key))
                                .font(.headline.weight(.bold))
                                .foregroundStyle(currentBarIndex == index ? Theme.accent : .primary)
                            Text(bar.chord)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                            if let section = bar.section {
                                Text(section).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.white.opacity(currentBarIndex == index ? 0.16 : 0.07),
                                    in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }
            Text("钢琴构成音（点和弦看键盘图）")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(score.allChords.map { QupuTranspose.chord($0, by: transpose) },
                            id: \.self) { chord in
                        Button { selectedChord = chord } label: {
                            QupuFingeringDiagram(chord: chord, instrument: .piano, compact: true)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(12)
        .background(Color.black.opacity(GlassSurfaceStyle.scoreSurfaceOpacity),
                    in: RoundedRectangle(cornerRadius: 10))
    }

    /// 本曲和弦指法小图横滑（参考图小尺寸，不占屏）。
    @ViewBuilder
    private func chordStrip(_ score: QupuScore) -> some View {
        let chords = score.allChords.map { QupuTranspose.chord($0, by: transpose) }
        if !chords.isEmpty && instrument != .sing {
            VStack(alignment: .leading, spacing: 4) {
                Text("本曲和弦（点看指法）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .aboveHorizontalScroller()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(chords, id: \.self) { chord in
                            Button { selectedChord = chord } label: {
                                QupuFingeringDiagram(
                                    chord: chord,
                                    instrument: instrument == .piano ? .piano : instrument,
                                    compact: true)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    @ViewBuilder
    private func jianpuBlock(_ score: QupuScore) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("唱谱 · 简谱").font(.subheadline.weight(.semibold))
            if score.jianpuLines.isEmpty {
                // 简谱数字行在六线谱视图同步呈现；唱谱页给级数进行跟唱。
                Text("主旋律简谱见六线谱下方数字行；这里按和弦级数跟唱。")
                    .font(.caption).foregroundStyle(.secondary)
                Text(bars.map { QupuTabGenerator.functionLabel(chord: $0.chord, key: displayKey ?? "C") }
                    .joined(separator: " – "))
                    .font(.system(size: fontSize, design: .monospaced))
            } else {
                ForEach(Array(score.jianpuLines.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.system(size: fontSize, design: .monospaced))
                }
            }
            if isCurrentSong {
                Text(player.isPlaying ? "跟唱中：高亮随播放进度走" : "原曲已暂停")
                    .font(.caption).foregroundStyle(Theme.accent)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(GlassSurfaceStyle.scoreSurfaceOpacity),
                    in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private func scoreLines(_ score: QupuScore, showChords: Bool) -> some View {
        let highlight = highlightedLineIndex(score)
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(score.lines.enumerated()), id: \.element.id) { index, line in
                VStack(alignment: .leading, spacing: 3) {
                    if let section = line.section,
                       index == 0 || score.lines[index - 1].section != section {
                        Text(section)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white.opacity(0.55))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.white.opacity(0.10))
                    }
                    lineView(line, highlighted: highlight == index, showChords: showChords)
                }
                .id(index + 1)
            }
        }
        .padding(.vertical, 6)
        .background(Color.black.opacity(GlassSurfaceStyle.scoreSurfaceOpacity),
                    in: RoundedRectangle(cornerRadius: 10))
    }

    private func highlightedLineIndex(_ score: QupuScore) -> Int? {
        _ = lyricsCursor.activeIndex
        guard isCurrentSong, player.duration > 0, !score.lines.isEmpty else { return nil }
        let fraction = min(max(player.progress / player.duration, 0), 1)
        return min(Int(fraction * Double(score.lines.count)), score.lines.count - 1)
    }

    @ViewBuilder
    private func lineView(_ line: QupuScoreLine, highlighted: Bool, showChords: Bool) -> some View {
        QupuFlowLayout(spacing: 2, lineSpacing: 8) {
            ForEach(line.segments) { segment in
                VStack(alignment: .leading, spacing: 1) {
                    if showChords {
                        if let chord = segment.chord {
                            Button {
                                selectedChord = QupuTranspose.chord(chord, by: transpose)
                            } label: {
                                Text(QupuTranspose.chord(chord, by: transpose))
                                    .font(.system(size: max(fontSize - 3, 11), weight: .bold, design: .monospaced))
                                    .foregroundStyle(Color(red: 0.92, green: 0.42, blue: 0.42))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(" ").font(.system(size: max(fontSize - 3, 11), design: .monospaced))
                        }
                    }
                    Text(segment.lyric.isEmpty ? "—" : segment.lyric)
                        .font(.system(size: fontSize))
                        .foregroundStyle(highlighted ? Theme.accent : .primary)
                        .fontWeight(highlighted ? .bold : .regular)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background {
            if highlighted {
                RoundedRectangle(cornerRadius: 8).fill(Theme.accent.opacity(0.14))
            }
        }
    }

    // MARK: - 底部（段落导航+星级 / 工具行 / 大播放键）

    private func bottomBar(_ proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 0) {
            // 段落导航条 + 难度星级
            HStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                            Button {
                                scrollBar = section.bar
                                withAnimation {
                                    proxy.scrollTo("qupu-row-\(section.bar - section.bar % 2)",
                                                   anchor: .top)
                                }
                            } label: {
                                Text(section.name)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 9)
                                    .background(currentSectionName == section.name
                                                ? Color.white.opacity(0.14) : Color.clear)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    Image(systemName: "star.fill").font(.caption2)
                    Text(String(format: "%.1f", difficulty.stars))
                        .font(.caption.monospacedDigit())
                }
                .foregroundStyle(Color(red: 0.92, green: 0.42, blue: 0.42))
                .padding(.trailing, 12)
            }
            Divider().opacity(0.4)
            // 工具行 + 大播放键
            HStack(alignment: .center, spacing: 18) {
                if kind == .tab {
                    toolButton("音轨", icon: "slider.horizontal.3",
                               active: metronome.isRunning) {
                        metronome.toggle(beatsPerBar: beatsPerBar)
                    }
                    toolButton("预备拍", icon: "timer", active: countIn) {
                        countIn.toggle()
                    }
                    toolButton("反复", icon: "repeat", active: loopSection) {
                        loopSection.toggle()
                    }
                } else {
                    toolButton("横屏", icon: "rectangle.landscape.rotate", active: landscape) {
                        toggleLandscape()
                    }
                    ShareLink(item: shareText) {
                        toolLabel("分享", icon: "square.and.arrow.up", active: false)
                    }
                    .buttonStyle(.plain)
                    toolButton("收藏", icon: store.favorites.contains(entry.id) ? "heart.fill" : "heart",
                               active: store.favorites.contains(entry.id)) {
                        store.toggleFavorite(entry)
                    }
                }
                Spacer(minLength: 0)
                if isSearchingTrack { ProgressView() }
                Button {
                    Task { await playWithCountIn() }
                } label: {
                    ZStack {
                        Circle().fill(Color(red: 0.85, green: 0.38, blue: 0.38))
                            .frame(width: 62, height: 62)
                        if isCurrentSong && player.duration > 0 {
                            Text(progressText)
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                        } else {
                            Image(systemName: isCurrentSong && player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 24, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(isSearchingTrack)
                .accessibilityLabel("播放原曲")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            // 给悬浮迷你栏/底栏留位，工具条不与之重叠盖字。
            .padding(.bottom, 86)
        }
        .background(.ultraThinMaterial)
        .environment(\.colorScheme, .dark)
    }

    private var currentSectionName: String? {
        guard let current = currentBarIndex else { return sections.first?.name }
        return sections.last(where: { $0.bar <= current })?.name
    }

    private var progressText: String {
        func fmt(_ seconds: Double) -> String {
            let total = max(0, Int(seconds))
            return String(format: "%d:%02d", total / 60, total % 60)
        }
        return "\(fmt(player.progress))/\(fmt(player.duration))"
    }

    private var shareText: String {
        "\(entry.title) - \(entry.artist)（Uaena 曲谱，\(displayKey ?? "-") 调）"
    }

    private func toolLabel(_ title: String, icon: String, active: Bool) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 19, weight: .semibold))
            Text(title).font(.caption2)
        }
        .foregroundStyle(active ? Theme.accent : .primary)
        .frame(minWidth: 44)
        .contentShape(Rectangle())
    }

    private func toolButton(_ title: String, icon: String, active: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) { toolLabel(title, icon: icon, active: active) }
            .buttonStyle(.plain)
    }

    private func toggleLandscape() {
        landscape.toggle()
        #if os(iOS)
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: landscape ? .landscape : .portrait))
        }
        #endif
    }

    // MARK: - 播放原曲（预备拍：先四拍 click 再进歌）

    @MainActor private func playWithCountIn() async {
        if countIn && !isCurrentSong {
            metronome.start(beatsPerBar: beatsPerBar)
            let beat = 60.0 / max(metronome.bpm, 30)
            try? await Task.sleep(nanoseconds: UInt64(beat * Double(beatsPerBar) * 1_000_000_000))
            metronome.stop()
        }
        await playOriginal()
    }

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
