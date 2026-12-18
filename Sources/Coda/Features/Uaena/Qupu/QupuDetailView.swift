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
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismissPage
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
    // 157 预览时间轴：没有原曲音频时按拍速推进并如实标注，不假装播原曲。
    @State private var previewPlaying = false
    @State private var previewPosition: Double = 0
    @State private var userScrolledAway = false
    @State private var lastVisibleLine = 0
    @State private var showTranscribeRename = false
    @State private var showRequestSheet = false
    /// 158 平滑时钟：30fps 插值锚定真实播放位置，游标/高亮连续推进不跳格。
    @State private var smoothPosition: Double = 0
    /// 每行小节数（手机 2 / iPad 宽屏 3），随可用宽度更新。
    @State private var tabPerRow = 2
    /// 159 自适应：可用宽高（横竖屏/分屏即时重排，不拉宽竖屏布局）。
    @State private var viewport: CGSize = .zero
    /// 160 锚定映射缓存（小节/行各一份，输入变化时重建，不每帧算匹配）。
    @State private var barAnchor: QupuAnchorMap?
    @State private var lineAnchor: QupuAnchorMap?
    /// 161 性能：版本小节只在谱/移调/修改版变化时生成一次并缓存。
    /// 此前 versions 是计算属性，50fps 平滑时钟每次重绘都会把
    /// 全部版本的 49 小节重新生成多遍，主线程被打满（160 日志
    /// 05:58–06:00 CPU 86%–95%、主线程最高 94%）。
    @State private var cachedVersions: [QupuScoreVersion] = []
    /// 162 iPad 专属：工具区默认折叠，谱面做主体（手机不走此分支）。
    @State private var showPadTools = false
    private var isLandscape: Bool { viewport.width > viewport.height && viewport.height > 0 }
    /// 162 只修 iPad：宽幅 iPad（横/竖屏）走紧凑头部；分屏窄宽与手机走原布局不变。
    private var isPadLayout: Bool { isPad && viewport.width >= 700 }
    private var compactHeight: Bool { viewport.height > 0 && viewport.height < 520 }
    private var contentMaxWidth: CGFloat { isPad ? (isLandscape ? 1180 : 980) : .infinity }
    private var tabRowHeight: CGFloat { compactHeight ? 196 : (isLandscape ? 222 : 240) }
    private func adaptivePerRow(width: CGFloat) -> Int {
        width >= 1050 ? 4 : (width >= 640 ? 3 : 2)
    }
    /// 159 不透底衬底：全局背景层 + 全强度 regularMaterial，
    /// 谱面不再从顶部指法图/底部控制区后面透出来叠字。
    private var chromeBackground: some View {
        ZStack {
            UaenaBackgroundLayer(fullScreen: false)
            Rectangle().fill(.regularMaterial)
        }
    }
    private var isPad: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }
    private func rowStart(for bar: Int) -> Int { bar - bar % max(tabPerRow, 1) }
    @State private var transcribeRenameText = ""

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
    private var versions: [QupuScoreVersion] { cachedVersions }
    private var versionsKey: String {
        let edited = store.editedScores[entry.id]
        return "\(score?.lines.count ?? -1)|\(transpose)|\(edited?.hashValue ?? 0)"
            + "|\(store.transcribedCustomNames[entry.id] ?? "")"
    }
    private func refreshVersions() {
        guard let score else { cachedVersions = []; return }
        cachedVersions = QupuVersionBuilder.versions(
            entry: entry, score: score, transpose: transpose,
            edited: store.editedScores[entry.id],
            transcribedCustomName: store.transcribedCustomNames[entry.id])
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
    /// 160 校准后时间：偏移延后/提前 + 速度倍率（每首记住）。
    private var calibratedTime: Double {
        let calibration = store.calibration(songID: entry.id)
        return max((timelinePosition - calibration.offset) * calibration.speed, 0)
    }
    /// 160 谱面连续小节位置：同步歌词锚定/首句锚定/加权兜底，
    /// 不再全曲线性（159 线性使歌词片段系统性抢拍，谱比歌快）。
    private var barPosition: Double {
        guard !bars.isEmpty else { return 0 }
        if let barAnchor { return min(max(barAnchor.position(at: calibratedTime), 0),
                                      Double(bars.count)) }
        return timelineFraction * Double(bars.count)
    }
    private var anchorModeLabel: String? {
        guard isFollowing, let barAnchor else { return nil }
        // 161 标签带当前段等效速度，真机一眼能定位哪段过慢。
        if let pace = barAnchor.pace(at: calibratedTime) {
            return barAnchor.mode.label
                + String(format: " · %.1f秒/小节", pace)
        }
        return barAnchor.mode.label
    }
    private var currentBarIndex: Int? {
        _ = lyricsCursor.activeIndex
        guard !bars.isEmpty else { return nil }
        if isFollowing {
            return min(Int(barPosition), bars.count - 1)
        }
        if autoScroll { return min(scrollBar, bars.count - 1) }
        return nil
    }
    /// 统一时间轴：真播放用实际播放位置；否则预览时间轴（标注）。
    private var isFollowing: Bool {
        (isCurrentSong && player.duration > 0) || previewPlaying || previewPosition > 0
    }
    private var isPreviewTimeline: Bool { !(isCurrentSong && player.duration > 0) && isFollowing }
    private var timelineDuration: Double {
        if isCurrentSong, player.duration > 0 { return player.duration }
        // 160 预览拍速：无拍速按 72（159 默认 80 把约 49 小节压到
        // 约 147 秒，预览推进明显快于原曲）。
        let bpm = Double(tempo ?? 72)
        let barsDuration = Double(max(bars.count, 1) * beatsPerBar) * 60.0 / max(bpm, 30)
        return max(barsDuration, 30)
    }
    private var rawTimelinePosition: Double {
        if isCurrentSong, player.duration > 0 { return min(max(player.progress, 0), player.duration) }
        return min(max(previewPosition, 0), timelineDuration)
    }
    private var timelinePosition: Double {
        // 跟随时用平滑插值位置；未跟随（暂停预览等）用原始位置。
        isFollowing ? min(max(smoothPosition, 0), timelineDuration) : rawTimelinePosition
    }
    private var timelineFraction: Double {
        timelineDuration > 0 ? min(max(timelinePosition / timelineDuration, 0), 1) : 0
    }
    private var currentChordName: String? {
        if let bar = currentBarIndex, bars.indices.contains(bar) {
            return bars[bar].chord
        }
        return bars.first?.chord ?? score?.allChords.first.map { QupuTranspose.chord($0, by: transpose) }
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
        GeometryReader { geometry in
        ScrollViewReader { proxy in
          VStack(spacing: 0) {
            currentChordHeader
            // 163: iPad 头部固定在谱面滚动区上方，不随谱面滚走
            // （录屏实证：跟随滚动后标题/信息/乐器/工具全不见）。
            if isPadLayout {
                padHeader
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .frame(maxWidth: contentMaxWidth)
                    .frame(maxWidth: .infinity)
                    .background { chromeBackground }
                    .overlay(alignment: .bottom) { Divider().opacity(0.4) }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if isPadLayout {
                        EmptyView()
                    } else {
                        header
                        infoRow
                        versionRow
                        rangeBar
                        toolChips
                    }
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
                .padding(.horizontal, 18)
                .padding(.top, 6) // 左右避让一起听边缘把手（16pt）
                .frame(maxWidth: contentMaxWidth)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 28)
            }
            // 157 颜色统一：不自带死黑底，透出主窗口的页面底/全局自定义背景，
            // 与音乐库/设置/播放页一致；谱面卡片走半透明毛玻璃衬底。
            .background(Color.clear)
            .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { _ in
                if isFollowing { userScrolledAway = true }
            })
            .overlay(alignment: .bottom) {
                if isFollowing, userScrolledAway {
                    returnCapsule(proxy)
                        .padding(.bottom, 14)
                }
            }
            // 159 真留位：底部控制区是布局内一整条，谱面滚动区在它
            // 上方结束，不再靠 safeAreaInset 叠在谱面上透底压字。
            bottomBar(proxy)
          }
            .onChange(of: scrollBar) { bar in
                withAnimation(.linear(duration: 1.1)) {
                    proxy.scrollTo("qupu-row-\(rowStart(for: bar))", anchor: .center)
                }
            }
            // 159 连续平滑滚动：跟随时钟每 50ms 微移锚点（行内进度
            // 连续推进），短线性动画首尾相接，不再 0.25 秒一跳；
            // 用户滑离后停跟随。
            .onChange(of: Int(timelinePosition * 20)) { _ in
                guard isFollowing, !userScrolledAway else { return }
                withAnimation(.linear(duration: 0.07)) {
                    if kind == .tab || kind == .function, let bar = currentBarIndex {
                        let rowProgress = bars.isEmpty ? 0
                            : (barPosition - Double(rowStart(for: bar)))
                              / Double(max(tabPerRow, 1))
                        let anchorY = 0.58 - min(max(rowProgress, 0), 1) * 0.16
                        proxy.scrollTo("qupu-row-\(rowStart(for: bar))",
                                       anchor: UnitPoint(x: 0.5, y: anchorY))
                    } else if let score, let line = highlightedLineIndex(score) {
                        let progress = lineProgress(lineIndex: line, lineCount: score.lines.count)
                        proxy.scrollTo("qupu-line-\(line)",
                                       anchor: UnitPoint(x: 0.5, y: 0.56 - progress * 0.12))
                    }
                }
            }
        }
        .onAppear {
            viewport = geometry.size
            tabPerRow = adaptivePerRow(width: geometry.size.width)
        }
        .onChange(of: geometry.size) { size in
            viewport = size
            tabPerRow = adaptivePerRow(width: size.width)
        }
        }
        .navigationTitle(entry.title)
        .navigationBarTitleDisplayMode(isPadLayout ? .inline : .automatic)
        // 163: iPad 返回不好点（录屏实证：系统返回小且贴左上角，
        // 点按还触发左侧账号栏）。iPad 改大热区自定义返回
        // 64x44，手机保持系统返回与原排版不动。
        .navigationBarBackButtonHidden(isPadLayout)
        .toolbar {
            if isPadLayout {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        dismissPage()
                    } label: {
                        HStack(spacing: 2) {
                            Image(systemName: "chevron.left")
                                .font(.body.weight(.semibold))
                            Text("返回").font(.body)
                        }
                        .foregroundStyle(Theme.accent)
                        .frame(width: 64, height: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("返回")
                }
            }
        }
        .task {
            store.markRecent(entry)
            if instrument == .piano { kind = .function }
            if instrument == .sing { kind = .chord }
            if let loaded = await store.score(for: entry) {
                score = loaded
                refreshVersions()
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
        .task(id: previewPlaying) {
            guard previewPlaying else { return }
            while !Task.isCancelled && previewPlaying {
                try? await Task.sleep(nanoseconds: 20_000_000)
                if Task.isCancelled || !previewPlaying { break }
                previewPosition += 0.02 * scrollSpeed
                if previewPosition >= timelineDuration {
                    if loopSection { previewPosition = 0 }
                    else { previewPlaying = false; previewPosition = 0 }
                }
            }
        }
        .task(id: isFollowing) {
            guard isFollowing else { return }
            smoothPosition = rawTimelinePosition
            var last = Date()
            while !Task.isCancelled {
                // 161 后台不推进平滑时钟：谱页留在层级里时 50fps
                // 循环曾在后台继续打满主线程（日志后台主线程 94%）。
                if scenePhase != .active {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    last = Date()
                    continue
                }
                try? await Task.sleep(nanoseconds: 20_000_000)
                if Task.isCancelled { break }
                let now = Date()
                let dt = min(max(now.timeIntervalSince(last), 0), 0.2)
                last = now
                let target = rawTimelinePosition
                let next: Double
                if previewPlaying {
                    next = target
                } else if isCurrentSong && player.isPlaying {
                    // 预测+低通校正：真实位置约 80ms 一报，插值后连续推进。
                    let predicted = smoothPosition + dt
                    let drift = target - predicted
                    next = abs(drift) > 1.2 ? target : predicted + drift * 0.18
                } else {
                    next = target
                }
                // 数值不变不写状态，避免无谓整页重绘。
                if abs(next - smoothPosition) > 0.001 { smoothPosition = next }
            }
        }
        .task(id: versionsKey) { refreshVersions() }
        .task(id: anchorKey) { rebuildAnchors() }
        .task(id: isCurrentSong) {
            // 160 锚定需要同步歌词：谱页播原曲时主动加载（播放页
            // 之外默认不加载），拿到逐句时间戳后锚点自动重建。
            if isCurrentSong { await player.loadCurrentLyricsIfNeeded() }
        }
        .onAppear { QupuChromeState.shared.enterDetail() }
        .onDisappear {
            QupuChromeState.shared.leaveDetail()
            metronome.stop()
            autoScroll = false
            previewPlaying = false
        }
        .sheet(isPresented: $showRequestSheet) {
            QupuRequestSheet(prefillTitle: entry.title, prefillArtist: entry.artist,
                             prefillSongID: entry.id)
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


    // MARK: - 162 iPad 专属紧凑头部（手机不走此分支，布局不变）
    // 根因：161 头部六段（歌手/信息/版本/音域/乐器工具/对齐）全宽竖排在
    // 谱面前，iPad 宽屏下乐器胶囊 expand 均分整宽异常巨大，歌手居中全宽
    // 与导航大标题分离，谱面被压到下方窄条。iPad 改为：标题歌手相邻一行、
    // 信息一行流式小标签、乐器紧凑分段、其余工具默认折叠，谱面紧随其后。

    private func padInfoPill(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .compatGlass(interactive: false, in: Capsule(),
                         extraFaceOpacity: GlassSurfaceStyle.chromeExtraFaceOpacity)
    }

    private var padHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.title)
                        .font(.title2.weight(.bold))
                        .lineLimit(1)
                    Text(entry.artist)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 12)
                kindMenu
            }
            QupuFlowLayout(spacing: 6, lineSpacing: 6) {
                padInfoPill("\(displayKey ?? "-")调 · \(capoHint > 0 ? "夹\(capoHint)品" : "不夹")")
                // 种子无拍速时显式「—」，不再只剩「拍速」二字看似数值丢失。
                padInfoPill(tempo.map { "拍速 \($0)" } ?? "拍速 —")
                padInfoPill("可弹 \(difficulty.playablePercent)%")
                padInfoPill("拍号 \(score?.timeSignature ?? entry.timeSignature ?? "4/4")")
                padInfoPill("原唱调 \(originalKey ?? "-")")
                padInfoPill("\(displayKey ?? "-")调演唱推荐音域 \(vocalRange)")
                if let version = selectedVersion, !version.note.isEmpty {
                    padInfoPill(version.note)
                }
            }
            HStack(alignment: .center, spacing: 8) {
                // 乐器紧凑分段：固定宽，四个完整可见，不再均分整屏。
                HStack(spacing: 4) {
                    ForEach(QupuInstrument.allCases) { item in
                        Button {
                            instrument = item
                            if item == .piano { kind = .function }
                            if item == .sing { kind = .chord }
                            if item == .guitar || item == .ukulele { kind = .tab }
                        } label: {
                            Text(item.title)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .frame(width: 68)
                                .padding(.vertical, 7)
                                .foregroundStyle(instrument == item ? Color.white : Color.primary)
                                .background { if instrument == item { Capsule().fill(Theme.accent) } }
                                .compatGlass(interactive: true, in: Capsule(),
                                             extraFaceOpacity: GlassSurfaceStyle.chromeExtraFaceOpacity)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                chip(showPadTools ? "收起工具" : "工具", selected: showPadTools) {
                    showPadTools.toggle()
                }
                Spacer(minLength: 8)
                padVersionControls
            }
            if showPadTools {
                HStack(spacing: 7) {
                    chip("转调-", selected: false) { transpose = max(-11, transpose - 1) }
                    Text(transpose == 0 ? "原调" : "\(transpose > 0 ? "+" : "")\(transpose)")
                        .font(.caption.monospacedDigit())
                        .frame(minWidth: 34)
                    chip("转调+", selected: false) { transpose = min(11, transpose + 1) }
                    chip("字号-", selected: false) { fontSize = max(13, fontSize - 1) }
                    chip("字号+", selected: false) { fontSize = min(24, fontSize + 1) }
                    chip("修改曲", selected: false) { showEditor = true }
                    chip(autoScroll ? "停滚动" : "自动滚动", selected: autoScroll) {
                        scrollBar = currentBarIndex ?? 0
                        autoScroll.toggle()
                    }
                    Spacer(minLength: 0)
                }
                if autoScroll {
                    HStack(spacing: 8) {
                        Text("滚动速度").font(.caption).foregroundStyle(.secondary)
                        Slider(value: $scrollSpeed, in: 0.3...2.5)
                    }
                }
                calibrationRow
            }
        }
        .aboveHorizontalScroller()
        .alert("Uaena 扒谱版改名", isPresented: $showTranscribeRename) {
            TextField("Uaena 扒谱版", text: $transcribeRenameText)
            Button("保存") {
                store.setTranscribedCustomName(songID: entry.id,
                                               name: transcribeRenameText)
            }
            Button("恢复默认") {
                store.setTranscribedCustomName(songID: entry.id, name: nil)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("改名只改显示的名字，本地保存，不影响谱数据与缓存；远程更新不会冲掉自定义名。")
        }
    }

    /// iPad 头部右侧：谱版本选择 + 让 Uaena 扒谱入口/状态（与手机版同功能）。
    @ViewBuilder
    private var padVersionControls: some View {
        let all = versions
        let transcribed = all.first(where: { $0.kind == .transcribed })
        HStack(spacing: 8) {
            if all.count > 1 {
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
                        Text("谱版本 · \(selectedVersion?.title ?? "选择版本")")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .compatGlass(interactive: true, in: Capsule(),
                                 extraFaceOpacity: GlassSurfaceStyle.chromeExtraFaceOpacity)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            if transcribed != nil {
                Label("已缓存 · 离线可看", systemImage: "checkmark.seal")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Button {
                    transcribeRenameText = store.transcribedCustomNames[entry.id] ?? ""
                    showTranscribeRename = true
                } label: {
                    Label("改名", systemImage: "pencil")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .compatGlass(interactive: true, in: Capsule(),
                                     extraFaceOpacity: GlassSurfaceStyle.chromeExtraFaceOpacity)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            } else if store.hasRequestedTranscribe(songID: entry.id) {
                Label("已请求 Uaena 扒谱，扒好会缓存到这首歌里", systemImage: "clock")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Button {
                    showRequestSheet = true
                } label: {
                    Label("让 Uaena 扒谱", systemImage: "hand.raised")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .compatGlass(interactive: true, in: Capsule(),
                                     extraFaceOpacity: GlassSurfaceStyle.chromeExtraFaceOpacity)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var header: some View {
        // 158 去重：歌名已在导航栏标题，页内只留歌手一行，不再挤爆。
        Text(entry.artist)
            .font(.subheadline).foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .aboveHorizontalScroller()
    }

    /// 顶部固定当前和弦大指法图（158：六线/功能/和弦/歌词模式都显示，
    /// 随进行自动切换；固定在谱面上方不随滚动消失，同参考录屏）。
    @ViewBuilder
    private var currentChordHeader: some View {
        if isFollowing, let chord = currentChordName {
            VStack(spacing: 2) {
                QupuCurrentChordDiagram(chord: chord, instrument: instrument)
                    .animation(.easeInOut(duration: 0.25), value: chord)
                    // 横屏高度紧：指法图缩小占高，谱面多露一行。
                    .scaleEffect(compactHeight ? 0.62 : (isLandscape ? 0.82 : 1))
                    .frame(height: compactHeight ? 96 : (isLandscape ? 128 : nil))
                if isPreviewTimeline {
                    Text("预览时间轴（未播原曲，按拍速跟随）")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, compactHeight ? 2 : 6)
            .background { chromeBackground }
            .overlay(alignment: .bottom) { Divider().opacity(0.4) }
        }
    }

    private var infoRow: some View {
        HStack(alignment: .top, spacing: 18) {
            infoCell(value: "\(displayKey ?? "-")调", label: capoHint > 0 ? "夹\(capoHint)品" : "不夹")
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
                Text(currentChordName ?? "Am").font(.caption.weight(.bold).monospaced())
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.primary.opacity(0.5)))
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

    /// 谱版本选择 + 让 Uaena 扒谱入口/状态（157 轻量预留）：
    /// 未请求显示「让 Uaena 扒谱」，点击只记录本地求谱队列；
    /// 已请求显示「已请求 Uaena 扒谱」；扒好缓存后版本选择器优先
    /// 显示「Uaena 扒谱版（已缓存）」，名字可自定义/恢复默认。
    /// 不假装已实时连通或已开始扒。
    @ViewBuilder
    private var versionRow: some View {
        let all = versions
        let transcribed = all.first(where: { $0.kind == .transcribed })
        VStack(alignment: .leading, spacing: 6) {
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
                    Spacer(minLength: 0)
                }
            }
            HStack(spacing: 8) {
                if let transcribed {
                    Label("已缓存 · 离线可看",
                          systemImage: "checkmark.seal")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Button {
                        transcribeRenameText = store.transcribedCustomNames[entry.id] ?? ""
                        showTranscribeRename = true
                    } label: {
                        Label("改名", systemImage: "pencil")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .compatGlass(interactive: true, in: Capsule(),
                                         extraFaceOpacity: GlassSurfaceStyle.chromeExtraFaceOpacity)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                } else if store.hasRequestedTranscribe(songID: entry.id) {
                    Label("已请求 Uaena 扒谱，扒好会缓存到这首歌里",
                          systemImage: "clock")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Button {
                        showRequestSheet = true
                    } label: {
                        Label("让 Uaena 扒谱", systemImage: "hand.raised")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .compatGlass(interactive: true, in: Capsule(),
                                         extraFaceOpacity: GlassSurfaceStyle.chromeExtraFaceOpacity)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    Text("扒好后缓存到这首歌")
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
        }
        .aboveHorizontalScroller()
        .alert("Uaena 扒谱版改名", isPresented: $showTranscribeRename) {
            TextField("Uaena 扒谱版", text: $transcribeRenameText)
            Button("保存") {
                store.setTranscribedCustomName(songID: entry.id,
                                               name: transcribeRenameText)
            }
            Button("恢复默认") {
                store.setTranscribedCustomName(songID: entry.id, name: nil)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("改名只改显示的名字，本地保存，不影响谱数据与缓存；远程更新不会冲掉自定义名。")
        }
    }

    private var rangeText: Text {
        let parts = vocalRange.components(separatedBy: "–").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2 {
            return Text("\(displayKey ?? "-")调演唱推荐音域 ")
                + Text(parts[0])
                + Text(" – ")
                + Text(parts[1]).foregroundColor(Theme.accent)
        }
        return Text("\(displayKey ?? "-")调演唱推荐音域 \(vocalRange)")
    }

    private var rangeBar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "mic").font(.caption)
                rangeText.font(.caption).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                Text("我的音域").font(.caption).underline()
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 2)
            }
            .padding(.vertical, 2)
            HStack(spacing: 14) {
                Text("拍号 \(score?.timeSignature ?? entry.timeSignature ?? "4/4")")
                Text("原唱调 \(originalKey ?? "-")")
                if let version = selectedVersion {
                    Text(version.note)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    /// 工具区两行（158）：乐器四选一整行均分、转调/字号/修改曲/
    /// 自动滚动第二行，全部完整可见不溢出不横滑藏字。
    private var toolChips: some View {
        VStack(spacing: 7) {
            HStack(spacing: 7) {
                ForEach(QupuInstrument.allCases) { item in
                    chip(item.title, selected: instrument == item, expand: true) {
                        instrument = item
                        if item == .piano { kind = .function }
                        if item == .sing { kind = .chord }
                        if item == .guitar || item == .ukulele { kind = .tab }
                    }
                }
            }
            HStack(spacing: 7) {
                chip("转调-", selected: false) { transpose = max(-11, transpose - 1) }
                Text(transpose == 0 ? "原调" : "\(transpose > 0 ? "+" : "")\(transpose)")
                    .font(.caption.monospacedDigit())
                    .frame(minWidth: 34)
                chip("转调+", selected: false) { transpose = min(11, transpose + 1) }
                chip("字号-", selected: false) { fontSize = max(13, fontSize - 1) }
                chip("字号+", selected: false) { fontSize = min(24, fontSize + 1) }
                chip("修改曲", selected: false) { showEditor = true }
                chip(autoScroll ? "停滚动" : "自动滚动", selected: autoScroll) {
                    scrollBar = currentBarIndex ?? 0
                    autoScroll.toggle()
                }
                Spacer(minLength: 0)
            }
            if autoScroll {
                HStack(spacing: 8) {
                    Text("滚动速度").font(.caption).foregroundStyle(.secondary)
                    Slider(value: $scrollSpeed, in: 0.3...2.5)
                }
            }
            calibrationRow
        }
        .aboveHorizontalScroller()
    }

    /// 160 对齐微调：谱比歌快点「谱快了」延后 1 秒，谱慢了提前；
    /// 速度倍率整体放慢/加快。每首记住，下次打开自动生效。
    private var calibrationRow: some View {
        let calibration = store.calibration(songID: entry.id)
        return HStack(spacing: 7) {
            Text("对齐").font(.caption).foregroundStyle(.secondary)
            chip("谱快了", selected: false) {
                var value = calibration
                value.offset += 0.1
                store.setCalibration(songID: entry.id, value)
            }
            chip("谱慢了", selected: false) {
                var value = calibration
                value.offset -= 0.1
                store.setCalibration(songID: entry.id, value)
            }
            Text(String(format: "偏移 %+.1fs", calibration.offset))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            chip("速度-", selected: false) {
                var value = calibration
                value.speed -= 0.02
                store.setCalibration(songID: entry.id, value)
            }
            Text("\(Int((calibration.speed * 100).rounded()))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            chip("速度+", selected: false) {
                var value = calibration
                value.speed += 0.02
                store.setCalibration(songID: entry.id, value)
            }
            if isFollowing, let bar = currentBarIndex {
                chip("现在唱到这行", selected: false) {
                    store.addManualAnchor(songID: entry.id, barIndex: bar,
                                          time: timelinePosition)
                }
            }
            if !calibration.isDefault {
                chip("重置", selected: false) {
                    store.setCalibration(songID: entry.id, QupuCalibration())
                }
            }
            Spacer(minLength: 0)
            if let anchorModeLabel {
                Text(anchorModeLabel)
                    .font(.caption2).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func chip(_ title: String, selected: Bool, expand: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .frame(maxWidth: expand ? .infinity : nil)
                .padding(.horizontal, expand ? 4 : 11)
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
                             cursorFraction: cursorFraction, perRow: tabPerRow,
                             rowHeight: tabRowHeight) { chord in
                selectedChord = chord
            }
            chordStrip(score)
        case .function:
            functionView(score)
            chordStrip(score)
        case .chord:
            if instrument == .sing { jianpuBlock(score) }
            chordScoreView(score)
        case .lyrics:
            scoreLines(score, showChords: false)
        }
        if metronome.isRunning {
            QupuMetronomeView(metronome: metronome, beatsPerBar: beatsPerBar)
        }
    }

    private var cursorFraction: Double {
        guard isFollowing, !bars.isEmpty else { return 0 }
        return barPosition - floor(barPosition)
    }

    /// 锚定输入指纹：小节/行数、同步歌词条数、时长、版本变化即重建。
    private var anchorKey: String {
        let syncedCount = isCurrentSong ? (player.lyrics?.synchronizedLines.count ?? 0) : 0
        return "\(bars.count)|\(score?.lines.count ?? 0)|\(syncedCount)"
            + "|\(Int(timelineDuration))|\(selectedVersion?.id ?? "")|\(isCurrentSong)"
            + "|\(store.manualAnchors[entry.id]?.count ?? 0)"
    }

    private func rebuildAnchors() {
        let synced: [(time: Double, text: String)] = isCurrentSong
            ? (player.lyrics?.synchronizedLines ?? []).map { ($0.time, $0.text) }
            : []
        // 161 名义小节时长：有拍速按拍速；无拍速按整首时长估
        // 全曲小节数，钳制在常见慢歌区间，避免尾段被全曲时长拉慢。
        // 165 修正估算：原按全曲 72 小节估，《Love wins all》
        // 271 秒得 3.76 秒/小节，明显慢于有拍速种子谱的名义值
        // （拍速 80–106 对应 2.26–3.0 秒/小节），再经段速度上限
        // 放大成整首 4.44 秒/小节——164 真机「谱跟不上」的主因。
        // 全曲实际通常 85–95 小节（该歌同步歌词行距中位数
        // 4.85 秒≈2 小节，反推约 2.4 秒/小节），改按 88 小节估、
        // 钳制 2.6–3.6：该歌名义 3.08 秒/小节，段速度上限
        // 1.08 倍后约 3.33 秒/小节，比 164 快约 25%，仍慢于真实
        // 和弦轮换，不矫枉过正抢拍。
        let nominalBar: Double
        if let tempo {
            nominalBar = Double(beatsPerBar) * 60.0 / Double(max(tempo, 30))
        } else if isCurrentSong, timelineDuration > 60 {
            nominalBar = min(max(timelineDuration / 88, 2.6), 3.6)
        } else {
            nominalBar = Double(beatsPerBar) * 60.0 / 72.0
        }
        if !bars.isEmpty {
            barAnchor = QupuAnchorEngine.build(
                units: bars.map {
                    QupuAnchorEngine.Unit(lyric: $0.lyric, section: $0.section,
                                          beats: $0.beats)
                },
                syncedLines: synced, duration: timelineDuration,
                manualAnchors: store.manualAnchors[entry.id] ?? [],
                nominalUnitSeconds: nominalBar)
            // 165 锚点诊断日志（不含凭据）：下次谱速反馈可直接
            // 从日志核对模式/名义小节时长/各段落点，不再靠猜。
            if let barAnchor {
                let pointsText = barAnchor.points
                    .map { String(format: "%.1fs@%.0f", $0.time, $0.position) }
                    .joined(separator: " ")
                RunLogStore.shared.log(
                    category: .lyrics, level: .info,
                    message: "曲谱锚定 \(entry.id) \(barAnchor.mode.label)"
                        + " 小节\(bars.count) 同步歌词\(synced.count)行"
                        + " 时长\(Int(timelineDuration))s"
                        + String(format: " 名义%.2fs/小节", nominalBar)
                        + " 落点[\(pointsText)]")
            }
        }
        if let score, !score.lines.isEmpty {
            let nominalLine = nominalBar
                * Double(max(bars.count, 1)) / Double(max(score.lines.count, 1))
            lineAnchor = QupuAnchorEngine.build(
                units: score.lines.map {
                    QupuAnchorEngine.Unit(lyric: $0.plainText, section: $0.section)
                },
                syncedLines: synced, duration: timelineDuration,
                nominalUnitSeconds: nominalLine)
        }
    }

    // MARK: - 和弦谱（157 录屏形态）

    @ViewBuilder
    private func chordScoreView(_ score: QupuScore) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionStrip("前奏")
            QupuIntroStaffView(beatsPerBar: beatsPerBar)
                .padding(.horizontal, 6)
            scoreLines(score, showChords: true, chordMode: true)
        }
        .qupuScoreSurface()
        .overlay(alignment: .bottomTrailing) {
            if isFollowing {
                Text("\(fmtTime(timelinePosition)) / \(fmtTime(timelineDuration))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(8)
            }
        }
    }

    private func sectionStrip(_ name: String) -> some View {
        Text(name)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.14))
    }

    private func fmtTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// 滑离光标后的胶囊：回到光标 / 从这里播（录屏形态）。
    private func returnCapsule(_ proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 0) {
            Button {
                userScrolledAway = false
                withAnimation {
                    if kind == .tab, let bar = currentBarIndex {
                        proxy.scrollTo("qupu-row-\(rowStart(for: bar))", anchor: .center)
                    } else if let score, let line = highlightedLineIndex(score) {
                        proxy.scrollTo("qupu-line-\(line)", anchor: .center)
                    }
                }
            } label: {
                Label("回到光标", systemImage: "arrow.down")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            Button {
                playFromVisibleLine()
            } label: {
                Label("从这里播", systemImage: "play.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .background(Theme.accent, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .compatGlass(interactive: true, in: Capsule(),
                     extraFaceOpacity: GlassSurfaceStyle.floatingExtraFaceOpacity)
        .contentShape(Capsule())
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
    }

    private func playFromVisibleLine() {
        guard let score, !score.lines.isEmpty else { return }
        let line = Double(min(max(lastVisibleLine, 0), score.lines.count - 1))
        // 160 从这里播按锚点反查时间，不再按行数比例线性估。
        let target = lineAnchor?.time(atPosition: line)
            ?? (line / Double(score.lines.count)) * timelineDuration
        userScrolledAway = false
        if isCurrentSong, player.duration > 0 {
            player.seek(to: min(max(target, 0), player.duration))
            if !player.isPlaying { player.togglePlayPause() }
        } else {
            previewPosition = min(max(target, 0), timelineDuration)
            previewPlaying = true
        }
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
                        .contentShape(Rectangle())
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
        .qupuScoreSurface()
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
        .qupuScoreSurface()
    }

    @ViewBuilder
    private func scoreLines(_ score: QupuScore, showChords: Bool, chordMode: Bool = false) -> some View {
        let highlight = highlightedLineIndex(score)
        VStack(alignment: .leading, spacing: chordMode ? 2 : 12) {
            ForEach(Array(score.lines.enumerated()), id: \.element.id) { index, line in
                VStack(alignment: .leading, spacing: 3) {
                    if let section = line.section,
                       index == 0 || score.lines[index - 1].section != section,
                       !(chordMode && section == "前奏") {
                        if chordMode {
                            sectionStrip(section)
                        } else {
                            Text(section)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.primary.opacity(0.10))
                        }
                    }
                    // 前奏行已由节奏斜线谱呈现，和弦谱正文从主歌起。
                    if !(chordMode && line.section == "前奏") {
                        lineView(line, lineIndex: index, lineCount: score.lines.count,
                                 highlighted: highlight == index, showChords: showChords,
                                 chordMode: chordMode)
                    }
                }
                .id("qupu-line-\(index)")
                .onAppear { if userScrolledAway { lastVisibleLine = index } }
            }
        }
        .padding(.vertical, 6)
        .modifier(QupuOptionalScoreSurface(enabled: !chordMode))
    }

    /// 160 行连续位置（和弦/歌词模式与六线同锚定口径）。
    private func linePosition(_ score: QupuScore) -> Double {
        if let lineAnchor {
            return min(max(lineAnchor.position(at: calibratedTime), 0),
                       Double(score.lines.count))
        }
        return timelineFraction * Double(score.lines.count)
    }

    private func highlightedLineIndex(_ score: QupuScore) -> Int? {
        _ = lyricsCursor.activeIndex
        guard isFollowing, !score.lines.isEmpty else { return nil }
        return min(Int(linePosition(score)), score.lines.count - 1)
    }

    /// 当前行内已唱比例 0...1（逐词卡拉 OK 高亮用）。
    private func lineProgress(lineIndex: Int, lineCount: Int) -> Double {
        guard isFollowing, lineCount > 0, let score else { return 0 }
        return min(max(linePosition(score) - Double(lineIndex), 0), 1)
    }

    @ViewBuilder
    private func lineView(_ line: QupuScoreLine, lineIndex: Int, lineCount: Int,
                          highlighted: Bool, showChords: Bool, chordMode: Bool = false) -> some View {
        let pink = Theme.accent
        let progress = highlighted ? lineProgress(lineIndex: lineIndex, lineCount: lineCount) : 0
        // 159 歌词对齐：中文无空格时逐字成词，卡拉 OK 逐字推进，
        // 不再整句一个词一跳；有空格（英文/韩文）仍按词。
        let tokens = line.segments.flatMap { segment -> [String] in
            let text = segment.lyric.trimmingCharacters(in: .whitespaces)
            if text.contains(" ") {
                return text.split(separator: " ").map(String.init)
            }
            return text.map(String.init)
        }
        let sungExact = progress * Double(max(tokens.count, 1))
        let sungCount = Int(sungExact.rounded(.down))
        VStack(alignment: .leading, spacing: 1) {
            if showChords {
                // 和弦名用现有主题强调色在歌词上方左对齐（多和弦行按段排布）。
                HStack(alignment: .firstTextBaseline, spacing: 18) {
                    ForEach(line.segments) { segment in
                        if let chord = segment.chord {
                            Button { selectedChord = QupuTranspose.chord(chord, by: transpose) } label: {
                                Text(QupuTranspose.chord(chord, by: transpose))
                                    .font(.system(size: max(fontSize - 2, 12), weight: .semibold, design: .monospaced))
                                    .foregroundStyle(pink)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if chordMode {
                    Text("__").font(.system(size: fontSize)).foregroundStyle(.secondary)
                }
                if tokens.isEmpty {
                    Text(line.plainText.isEmpty ? "—" : line.plainText)
                        .font(.system(size: fontSize))
                        .foregroundStyle(highlighted ? pink : .primary)
                } else {
                    // 逐词高亮：唱到的词变粉红；换和弦处的词加下划线。
                    FlowTokens(tokens: tokens, sungCount: highlighted ? sungCount : 0,
                               currentFraction: highlighted ? sungExact - Double(sungCount) : 0,
                               fontSize: fontSize, pink: pink)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, chordMode ? 5 : 3)
        .background {
            if highlighted {
                // 当前行淡强调色底（沿用 156 高亮口径），半透明透背景。
                Rectangle().fill(Theme.accent.opacity(0.14))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { lastVisibleLine = lineIndex }
    }

    // MARK: - 底部（段落导航+星级 / 工具行 / 大播放键）

    private func bottomBar(_ proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 0) {
            // 段落导航条 + 难度星级
            HStack(spacing: 0) {
                ScrollViewReader { sectionProxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                            Button {
                                userScrolledAway = false
                                scrollBar = section.bar
                                withAnimation {
                                    proxy.scrollTo("qupu-row-\(rowStart(for: section.bar))",
                                                   anchor: .top)
                                }
                            } label: {
                                HStack(alignment: .top, spacing: 1) {
                                    Text(section.name).font(.caption.weight(.semibold))
                                    let occurrence = sections.prefix(while: { $0.bar <= section.bar })
                                        .filter { $0.name == section.name }.count
                                    if occurrence > 1 {
                                        Text("\(occurrence)").font(.system(size: 8, weight: .bold))
                                    }
                                }
                                .foregroundStyle(currentSectionBar == section.bar
                                                 ? Theme.accent : Color.primary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, compactHeight ? 5 : 9)
                                .background(currentSectionBar == section.bar
                                            ? Theme.accent.opacity(0.16) : Color.clear)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id("qupu-section-\(section.bar)")
                        }
                    }
                }
                .onChange(of: currentSectionBar) { bar in
                    guard let bar,
                          let section = sections.last(where: { $0.bar == bar })
                    else { return }
                    withAnimation(.easeInOut(duration: 0.3)) {
                        sectionProxy.scrollTo("qupu-section-\(section.bar)", anchor: .center)
                    }
                }
                }
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    Image(systemName: "star.fill").font(.caption2)
                    Text(String(format: "%.1f", difficulty.stars))
                        .font(.caption.monospacedDigit())
                }
                .foregroundStyle(Theme.accent)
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
                if isFollowing {
                    Text("\(fmtTime(timelinePosition)) / \(fmtTime(timelineDuration))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if isSearchingTrack { ProgressView() }
                Button {
                    if previewPlaying {
                        previewPlaying = false
                    } else {
                        Task { await playWithCountIn() }
                    }
                } label: {
                    ZStack {
                        Circle().fill(Theme.accent)
                            .frame(width: compactHeight ? 48 : 62,
                                   height: compactHeight ? 48 : 62)
                        if isFollowing {
                            // 录屏形态：主题强调色圆键显示剩余时间倒数。
                            Text(fmtTime(max(timelineDuration - timelinePosition, 0)))
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                        } else {
                            Image(systemName: "play.fill")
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
            .padding(.vertical, compactHeight ? 4 : 8)
        }
        // 158 单一底部控制区：迷你栏/底栏已在谱页收起（QupuChromeState），
        // 这里不再给悬浮栏留位；背景走全局背景层+强模糊材质，谱面不透底压字，
        // 配色与外面统一、开全局就全局一样。
        .frame(maxWidth: .infinity)
        .background { chromeBackground }
        .overlay(alignment: .top) { Divider().opacity(0.4) }
    }

    /// 当前段落以起始小节标识（159：同名段落 主歌/主歌² 不再全亮）。
    private var currentSectionBar: Int? {
        guard let current = currentBarIndex else { return sections.first?.bar }
        return sections.last(where: { $0.bar <= current })?.bar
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
        if !isCurrentSong, previewPosition > 0 {
            previewPlaying = true
            return
        }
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
                // 没找到原曲：走预览时间轴并标注，不假装播原曲。
                previewPosition = 0
                previewPlaying = true
                ToastCenter.shared.show("没找到原曲，先按预览时间轴跟随")
                return
            }
            previewPlaying = false
            previewPosition = 0
            player.play(tracks: [best], source: .none)
            RunLog.info(.playback, "曲谱点播原曲：\(entry.title)")
        } catch {
            previewPosition = 0
            previewPlaying = true
            ToastCenter.shared.show("原曲搜索失败，先按预览时间轴跟随")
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
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var store = QupuStore.shared
    @State private var instrument: QupuInstrument = .guitar
    @State private var showRequestSheet = false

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
                        Text("可以先浏览曲库，或让 Uaena 扒谱，扒好会缓存到这首歌里。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button {
                            showRequestSheet = true
                        } label: {
                            Label("让 Uaena 扒谱", systemImage: "hand.raised")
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
        .sheet(isPresented: $showRequestSheet) {
            QupuRequestSheet(prefillTitle: track.name, prefillArtist: track.artistNames,
                             prefillSongID: nil)
        }
    }

    @Environment(\.dismiss) private var dismiss
    private func dismissSheet() { dismiss() }
}

/// 逐词歌词流：唱到的词粉红，未唱 primary。
private struct FlowTokens: View {
    let tokens: [String]
    let sungCount: Int
    /// 当前词内已唱比例 0...1（158 逐词平滑推进，词内按比例着色）。
    var currentFraction: Double = 0
    let fontSize: Double
    let pink: Color
    var body: some View {
        QupuFlowLayout(spacing: 5, lineSpacing: 4) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { index, token in
                if index == sungCount, currentFraction > 0 {
                    ZStack(alignment: .leading) {
                        Text(token).font(.system(size: fontSize))
                        Text(token).font(.system(size: fontSize).weight(.bold))
                            .foregroundStyle(pink)
                            .mask(alignment: .leading) {
                                GeometryReader { proxy in
                                    Rectangle()
                                        .frame(width: proxy.size.width
                                               * min(max(currentFraction, 0), 1))
                                }
                            }
                    }
                } else {
                    Text(token)
                        .font(.system(size: fontSize))
                        .foregroundStyle(index < sungCount ? pink : Color.primary)
                        .fontWeight(index == sungCount - 1 ? .bold : .regular)
                }
            }
        }
    }
}

/// 和弦谱外层已统一谱面底时，内层不再叠一层。
private struct QupuOptionalScoreSurface: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled { content.qupuScoreSurface() } else { content }
    }
}
