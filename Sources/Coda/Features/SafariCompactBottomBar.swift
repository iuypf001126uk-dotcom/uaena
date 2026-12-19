import Combine
import SwiftUI

/// 168：底栏设置切片——只订阅底栏用到的键，SettingsManager 其他写入
/// （EQ/音源等）不触发底栏 SwiftUI 重 diff。上游另有 safari 滚动收缩/
/// 搜索页签两键，本地收起走自有 MergeBottomBar/BottomBarScrollWatcher 定版，
/// 不引用，避免无谓缺键。
@MainActor
final class BottomBarPreferences: ObservableObject {
    static let shared = BottomBarPreferences()

    @Published private(set) var enhancedFeaturesEnabled: Bool
    @Published private(set) var appleMusicBarLiveLyricsEnabled: Bool
    @Published private(set) var titleMarqueeEnabled: Bool
    @Published private(set) var lowPowerMode: Bool

    private var cancellables: Set<AnyCancellable> = []

    private init() {
        let s = SettingsManager.shared
        self.enhancedFeaturesEnabled = s.enhancedFeaturesEnabled
        self.appleMusicBarLiveLyricsEnabled = s.appleMusicBarLiveLyricsEnabled
        self.titleMarqueeEnabled = s.titleMarqueeEnabled
        self.lowPowerMode = s.lowPowerMode

        s.$enhancedFeaturesEnabled.removeDuplicates().sink { [weak self] in self?.enhancedFeaturesEnabled = $0 }.store(in: &cancellables)
        s.$appleMusicBarLiveLyricsEnabled.removeDuplicates().sink { [weak self] in self?.appleMusicBarLiveLyricsEnabled = $0 }.store(in: &cancellables)
        s.$titleMarqueeEnabled.removeDuplicates().sink { [weak self] in self?.titleMarqueeEnabled = $0 }.store(in: &cancellables)
        s.$lowPowerMode.removeDuplicates().sink { [weak self] in self?.lowPowerMode = $0 }.store(in: &cancellables)
    }
}

/// 168：底栏实时歌词独立叶子视图。LyricsCursor 观察与 180ms 时钟都只在
/// 本叶子内，歌词行推进不重 diff 周围玻璃胶囊/按钮/几何；180ms 时钟兜底
/// 刷新当前行（游标推进仍靠 PlayerService 时钟同步）。
/// `showsSubtitleWhenNoLyric == false` 时只显标题行（本地 inline 迷你栏定版，
/// 实时歌词也不撑高）；为 true 时副行显实时歌词，无歌词回退歌手/专辑。
struct BottomBarLiveTrackLabels: View {
    let title: String
    let fallbackSubtitle: String
    let showsSubtitleWhenNoLyric: Bool
    let liveLyricsEnabled: Bool
    let marqueeEnabled: Bool
    let marqueePrefix: String
    let trackID: Int
    let lyrics: ParsedLyrics?
    var spacing: CGFloat = 1.5
    var titleFont: Font = .subheadline.weight(.semibold)
    var subtitleFont: Font = .caption
    var titleColor: Color = .primary
    var fallbackSubtitleColor: Color = .secondary
    var lyricColor: Color = Theme.accent
    var showsSearchBadge: Bool = false

    @ObservedObject private var lyricsCursor = PlayerService.shared.lyricsCursor
    @State private var lyricTick: UInt = 0

    static func resolvedLiveLyric(enabled: Bool, lyrics: ParsedLyrics?, activeIndex: Int?) -> String? {
        // activeIndex 索引的是 synchronizedLines（timeline ?? lines），
        // 不能直接索引 lines，timeline 存在时行数/顺序可能不同。
        guard enabled,
              let lines = lyrics?.synchronizedLines,
              !lines.isEmpty,
              let idx = activeIndex,
              lines.indices.contains(idx) else {
            return nil
        }
        let text = lines[idx].text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    var body: some View {
        let _ = lyricTick
        let liveLyric = Self.resolvedLiveLyric(
            enabled: liveLyricsEnabled,
            lyrics: lyrics,
            activeIndex: lyricsCursor.activeIndex
        )
        let showsSecondary = showsSubtitleWhenNoLyric
        let subtitleText = liveLyric ?? fallbackSubtitle
        let subtitleColor = liveLyric != nil ? lyricColor : fallbackSubtitleColor
        let effectiveSubtitleFont = liveLyric != nil ? subtitleFont.weight(.medium) : subtitleFont

        Group {
            if marqueeEnabled {
                SyncedMarqueePair(
                    resetKey: "\(marqueePrefix):\(trackID):\(title):\(subtitleText):\(showsSecondary)",
                    spacing: spacing,
                    alignment: .leading,
                    showsSecondary: showsSecondary,
                    pauseDuration: liveLyric != nil ? 0.9 : 1.6,
                    speed: liveLyric != nil ? 34 : 28
                ) {
                    titleRow
                } secondary: {
                    Text(subtitleText)
                        .font(effectiveSubtitleFont)
                        .foregroundStyle(subtitleColor)
                        .lineLimit(1)
                }
            } else {
                VStack(alignment: .leading, spacing: spacing) {
                    titleRow
                    if showsSecondary {
                        Text(subtitleText)
                            .font(effectiveSubtitleFont)
                            .foregroundStyle(subtitleColor)
                            .lineLimit(1)
                            .animation(.easeInOut(duration: 0.16), value: liveLyric)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: liveLyricsEnabled) {
            guard liveLyricsEnabled else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 180_000_000)
                if Task.isCancelled { break }
                lyricTick &+= 1
            }
        }
    }

    private var titleRow: some View {
        HStack(spacing: 4) {
            if showsSearchBadge {
                Image(systemName: "safari.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.accentColor)
            }
            Text(title)
                .font(titleFont)
                .foregroundStyle(titleColor)
                .lineLimit(1)
        }
    }
}

#if os(iOS)
import UIKit

/// Safari-style ultra-compact Liquid Glass bottom bar for iPhone portrait:
/// - Left glass circle: 推荐 (Home)
/// - Center glass capsule: Now Playing mini capsule
///   - Tap: open full-screen Now Playing
///   - Swipe Left / Right: Next / Previous song
///   - Swipe Up: jump straight into 探索 (Explore / Search)
/// - Right glass circle: 音乐库 (Library)
struct SafariCompactBottomBar: View {
    @Binding var selectedTab: IOSTab
    let onReselect: (IOSTab) -> Void
    let transitionNamespace: Namespace.ID

    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var prefs = BottomBarPreferences.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    /// 双状态底栏：展开=左首页圆钮+中间迷你胶囊+右曲库圆钮；
    /// 收起=左右圆钮合并进胶囊，只剩迷你胶囊居中。播放停留自动收起，
    /// 点胶囊或上滑展开（展开后再点才进播放页）。
    @State private var collapsed = false
    @State private var collapseTask: Task<Void, Never>?
    @State private var dragOffset: CGSize = .zero
    @State private var activeSwipeHint: String?
    @State private var swipeUpHapticFired = false
    @StateObject private var scrollWatcher = BottomBarScrollWatcher()

    private let circleSize: CGFloat = 48
    private let capsuleHeight: CGFloat = 52

    var body: some View {
        HStack(spacing: collapsed ? 0 : 8) {
            // Left circular glass button: 推荐 (Home)
            Button {
                dismissKeyboardIfNeeded()
                triggerLightHaptic()
                if selectedTab == .home {
                    onReselect(.home)
                } else {
                    selectedTab = .home
                }
            } label: {
                Image(systemName: selectedTab == .home ? "house.fill" : "house")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(selectedTab == .home ? Color.accentColor : Color.secondary)
                    .frame(width: circleSize, height: circleSize)
                    .compatGlass(interactive: true, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("推荐")
            .frame(width: collapsed ? 0 : circleSize)
            .opacity(collapsed ? 0 : 1)
            .offset(x: collapsed ? 34 : 0)
            .allowsHitTesting(!collapsed)

            // Center swipeable floating mini-player capsule
            centerCapsule
                .offset(x: dragOffset.width, y: dragOffset.height)
                .nowPlayingTransitionSource(in: transitionNamespace)
                .gesture(capsuleSwipeGesture)

            // 相声 circular glass button: 德圆徽 (Xiangsheng)
            Button {
                dismissKeyboardIfNeeded()
                triggerLightHaptic()
                if selectedTab == .xiangsheng {
                    onReselect(.xiangsheng)
                } else {
                    selectedTab = .xiangsheng
                }
            } label: {
                XiangshengDeIcon()
                    .frame(width: 24, height: 24)
                    .foregroundStyle(selectedTab == .xiangsheng ? Color.accentColor : Color.secondary)
                    .frame(width: circleSize, height: circleSize)
                    .compatGlass(interactive: true, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("相声")
            .frame(width: collapsed ? 0 : circleSize)
            .opacity(collapsed ? 0 : 1)
            .offset(x: collapsed ? -34 : 0)
            .allowsHitTesting(!collapsed)

            // Right circular glass button: 音乐库 (Library)
            Button {
                dismissKeyboardIfNeeded()
                triggerLightHaptic()
                if selectedTab == .library {
                    onReselect(.library)
                } else {
                    selectedTab = .library
                }
            } label: {
                Image(uiImage: LibraryStackIcon.tabBarImage)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
                    .foregroundStyle(selectedTab == .library ? Color.accentColor : Color.secondary)
                    .frame(width: circleSize, height: circleSize)
                    .compatGlass(interactive: true, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("音乐库")
            .frame(width: collapsed ? 0 : circleSize)
            .opacity(collapsed ? 0 : 1)
            .offset(x: collapsed ? -34 : 0)
            .allowsHitTesting(!collapsed)
        }
        .padding(.horizontal, 14)
        .overlay(alignment: .top) {
            if let hint = activeSwipeHint {
                Text(hint)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .compatGlass(interactive: false, in: Capsule())
                    .offset(y: -46 + min(0, dragOffset.height * 0.6))
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .zIndex(50)
        .animation(.interactiveSpring(response: 0.42, dampingFraction: 0.82), value: collapsed)
        .animation(.interactiveSpring(response: 0.28, dampingFraction: 0.78), value: dragOffset)
        .onAppear {
            scheduleCollapse()
            scrollWatcher.onScrollDown = { collapseNow() }
            scrollWatcher.onScrollStop = { expand() }
            scrollWatcher.start()
        }
        .onChange(of: player.isPlaying) { _ in scheduleCollapse() }
        .onChange(of: selectedTab) { _ in expand() }
        .onDisappear { collapseTask?.cancel(); scrollWatcher.stop() }
        .animation(.easeOut(duration: 0.16), value: activeSwipeHint)
    }

    private var centerCapsule: some View {
        HStack(spacing: 10) {
            // Cover thumbnail (or subtle Explore indicator when idle)
            ZStack {
                if let track = player.currentTrack {
                    CachedAsyncImage(url: track.album.picUrl?.resizedImageURL(120), animated: false)
                        .frame(width: 36, height: 36)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.miniCover, style: .continuous))
                        .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
                } else {
                    RoundedRectangle(cornerRadius: Theme.Radius.miniCover, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 36, height: 36)
                        .overlay(
                            Image(systemName: selectedTab == .search ? "safari.fill" : "music.note")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(selectedTab == .search ? Color.accentColor : Color.secondary)
                        )
                }
            }

            // 168：实时歌词叶子（180ms 时钟在叶子内）；跑马灯保留本地门控
            // （播放中/非省电/未开播放页/前台），玻璃与胶囊高度定版不变。
            BottomBarLiveTrackLabels(
                title: player.currentTrack?.name ?? "未在播放",
                fallbackSubtitle: subtitleText,
                showsSubtitleWhenNoLyric: true,
                liveLyricsEnabled: prefs.enhancedFeaturesEnabled && prefs.appleMusicBarLiveLyricsEnabled && player.hasCurrentTrack,
                marqueeEnabled: prefs.titleMarqueeEnabled && player.isPlaying && !prefs.lowPowerMode && !player.showNowPlaying && scenePhase == .active,
                marqueePrefix: "safari",
                trackID: player.currentTrack?.id ?? 0,
                lyrics: player.lyrics,
                spacing: 1.5,
                titleFont: .subheadline.weight(.semibold),
                subtitleFont: .caption2,
                titleColor: .primary,
                fallbackSubtitleColor: .secondary,
                lyricColor: Theme.accent,
                showsSearchBadge: selectedTab == .search
            )

            Button {
                triggerLightHaptic()
                if player.hasCurrentTrack {
                    player.togglePlayPause()
                } else {
                    selectedTab = .search
                }
            } label: {
                Image(systemName: player.hasCurrentTrack ? (player.isPlaying ? "pause.fill" : "play.fill") : "magnifyingglass")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .frame(height: capsuleHeight)
        .frame(maxWidth: .infinity)
        .compatGlass(interactive: true, in: Capsule())
        .contentShape(Capsule())
        .onTapGesture {
            dismissKeyboardIfNeeded()
            if collapsed {
                expand()
            } else if player.hasCurrentTrack {
                player.showNowPlaying = true
            } else {
                selectedTab = .search
            }
        }
    }

    private var subtitleText: String {
        if let track = player.currentTrack {
            if !track.artistNames.isEmpty {
                return track.artistNames
            }
            return track.album.name
        }
        return "上划进探索 · 左右滑切歌"
    }

    private var capsuleSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .local)
            .onChanged { value in
                let dx = value.translation.width
                let dy = value.translation.height
                if abs(dy) > abs(dx) && dy < 0 {
                    // Vertical upward swipe -> Explore (haptic once crossing threshold, matching CodaTweak feel)
                    dragOffset = CGSize(width: 0, height: max(-22, dy * 0.35))
                    if dy < -26 {
                        if !swipeUpHapticFired {
                            swipeUpHapticFired = true
                            triggerLightHaptic()
                        }
                        activeSwipeHint = "松手进入探索"
                    } else {
                        activeSwipeHint = "上划进入探索"
                    }
                } else if abs(dx) > abs(dy) {
                    // Horizontal swipe -> Prev / Next track
                    dragOffset = CGSize(width: max(-26, min(26, dx * 0.32)), height: 0)
                    if dx < -24 {
                        activeSwipeHint = "下一首"
                    } else if dx > 24 {
                        activeSwipeHint = "上一首"
                    } else {
                        activeSwipeHint = nil
                    }
                }
            }
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                dragOffset = .zero
                activeSwipeHint = nil
                swipeUpHapticFired = false

                if dy < -32 && abs(dy) > abs(dx) {
                    triggerLightHaptic()
                    if collapsed {
                        expand()
                        return
                    }
                    if selectedTab == .search {
                        onReselect(.search)
                    } else {
                        selectedTab = .search
                    }
                } else if abs(dx) > 36 && abs(dx) > abs(dy) {
                    guard player.hasCurrentTrack else { return }
                    let impact = UIImpactFeedbackGenerator(style: .medium)
                    impact.impactOccurred()
                    if dx < 0 {
                        player.next()
                    } else {
                        player.previous()
                    }
                }
            }
    }

    private func expand() {
        if collapsed { collapsed = false }
        scheduleCollapse()
    }

    private func collapseNow() {
        guard settings.mergeBottomBar else { return }
        collapseTask?.cancel()
        if player.hasCurrentTrack { collapsed = true }
    }

    /// 静止 4 秒自动合二为一；暂停/无歌保持展开方便导航。
    private func scheduleCollapse() {
        collapseTask?.cancel()
        guard settings.mergeBottomBar, player.isPlaying, player.hasCurrentTrack else {
            collapsed = false
            return
        }
        collapseTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, player.isPlaying else { return }
            collapsed = true
        }
    }

    private func dismissKeyboardIfNeeded() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func triggerLightHaptic() {
        let impact = UIImpactFeedbackGenerator(style: .light)
        impact.impactOccurred()
    }
}


/// 底栏二合一（独立开关，默认开；与 Safari 极简胶囊互斥，Safari 开时
/// 用 Safari）：静止/没滑动时两栏——上面听歌迷你栏、下面界面导航栏
/// （推荐/探索/相声/音乐库）；上下滑动时听歌栏滑进导航栏合成为一个
/// 状态栏（左当前页圆钮 + 听歌胶囊 + 右音乐库圆钮），停滚保持约 5 秒
/// 后展开回两栏。听歌栏左右滑切歌。参考旧仓 coda-build-work 的
/// chromeMerged 实现，时序按机主定版改为滑动合并、5 秒展开。
/// 底栏二合一状态机。触发不用轮询找 ScrollView：144 的轮询在全窗口
/// 视图树里挑「面积最大」的滚动视图，四个标签页同时存活时挑中的常是
/// 隐藏页，当前页滑动测不到、永不合并（真机「滑动没有合并」根因）。
/// 改回旧版做好的路径：页面容器 simultaneousGesture 直接喂到这里。
@MainActor
final class MergeBottomBarController: ObservableObject {
    @Published private(set) var merged = false
    private var expandTask: Task<Void, Never>?

    /// 上下滑动即合并，并作废待展开，滑动中不横跳。
    func mergeNow() {
        expandTask?.cancel()
        expandTask = nil
        if !merged { merged = true }
    }

    func expandNow() {
        expandTask?.cancel()
        expandTask = nil
        if merged { merged = false }
    }

    /// 松手/停滚后保持合并约 5 秒再展开；期间再滑动会作废这次展开。
    func scheduleExpand() {
        guard merged else { return }
        expandTask?.cancel()
        expandTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            merged = false
        }
    }
}

struct MergeBottomBar: View {
    @Binding var selectedTab: IOSTab
    let onReselect: (IOSTab) -> Void
    let transitionNamespace: Namespace.ID
    @ObservedObject var controller: MergeBottomBarController

    @EnvironmentObject private var player: PlayerService
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var merged: Bool { controller.merged }

    private var mergeAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15)
                     : .spring(response: 0.55, dampingFraction: 0.78)
    }

    var body: some View {
        Group {
            if merged {
                mergedBar
                    .transition(.asymmetric(
                        insertion: .offset(y: 26)
                            .combined(with: .scale(scale: 0.88, anchor: .bottom))
                            .combined(with: .opacity),
                        removal: .offset(y: 18)
                            .combined(with: .scale(scale: 0.92, anchor: .bottom))
                            .combined(with: .opacity)))
            } else {
                twoBars
                    .transition(.asymmetric(
                        insertion: .offset(y: 20)
                            .combined(with: .scale(scale: 0.94, anchor: .bottom))
                            .combined(with: .opacity),
                        removal: .offset(y: 30)
                            .combined(with: .scale(scale: 0.90, anchor: .bottom))
                            .combined(with: .opacity)))
            }
        }
        .padding(.horizontal, Theme.Layout.FloatingChrome.horizontalMargin)
        .animation(mergeAnimation, value: merged)
    }

    /// 静止两栏：上听歌迷你栏，下导航栏。
    private var twoBars: some View {
        VStack(spacing: Theme.Layout.FloatingChrome.barSpacing) {
            miniBar(presentation: .legacyOverlay)
                .frame(height: Theme.Layout.FloatingChrome.miniPlayerHeight)
            GlassTabBar(items: IOSTab.barItems, selection: $selectedTab, onReselect: onReselect)
                .frame(height: Theme.Layout.FloatingChrome.tabBarHeight)
        }
    }

    /// 合并态一个状态栏：左当前页圆钮 + 听歌胶囊 + 右音乐库圆钮。
    private var mergedBar: some View {
        HStack(spacing: 6) {
            circleButton(tab: selectedTab)
            miniBar(presentation: .bottomAccessory)
                .frame(maxWidth: .infinity)
            circleButton(tab: .library)
        }
        .padding(5)
        // 154：合并态 extraFaceOpacity 与两栏 0.06 统一（153 为 0.10）。
        .modifier(FloatingGlassSurface(shape: Capsule(), interactive: true, extraFaceOpacity: GlassSurfaceStyle.chromeExtraFaceOpacity))
    }

    private func miniBar(presentation: IOSMiniPlayerBar.Presentation) -> some View {
        IOSMiniPlayerBar(presentation: presentation, transitionNamespace: transitionNamespace)
            .nowPlayingTransitionSource(in: transitionNamespace)
            .simultaneousGesture(trackSwipeGesture)
    }

    /// 听歌栏左右滑切歌（左滑下一首、右滑上一首），不影响点按与上划进播放页。
    private var trackSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 14)
            .onEnded { value in
                let dx = value.translation.width
                guard abs(dx) > 36, abs(dx) > abs(value.translation.height),
                      player.hasCurrentTrack else { return }
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                if dx < 0 { player.next() } else { player.previous() }
            }
    }

    private func circleButton(tab: IOSTab) -> some View {
        let item = IOSTab.barItems.first { $0.tab == tab } ?? IOSTab.barItems[0]
        return Button {
            controller.expandNow()
            if tab != selectedTab {
                selectedTab = tab
            } else if tab == .library {
                onReselect(tab)
            }
        } label: {
            TabBarItemLabel(title: nil, icon: item.icon, isSelected: tab == selectedTab,
                            metrics: .init(iconSize: 24, libraryIconSize: 27, titleSize: 10, spacing: 0))
                .frame(width: 48, height: 48)
                .background(Circle().fill(Color.primary.opacity(0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(item.title))
    }

}

/// 页面滚动监听：向下滚动收起底栏，停止滚动展开（随后静止计时合二为一）。
@MainActor
final class BottomBarScrollWatcher: ObservableObject {
    var onScrollDown: (() -> Void)?
    /// 上下任一方向滚动（底栏二合一用）；Safari 胶囊仍用 onScrollDown。
    var onScrollAny: (() -> Void)?
    var onScrollStop: (() -> Void)?
    private var timer: Timer?
    private var lastOffset: CGFloat?
    private var lastMoveAt = Date.distantPast
    private var wasScrolling = false

    func start() {
        stop()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }
    func stop() { timer?.invalidate(); timer = nil }

    private func tick() {
        guard let scroll = Self.mainScrollView() else { return }
        let offset = scroll.contentOffset.y
        defer { lastOffset = offset }
        guard let last = lastOffset else { return }
        let delta = offset - last
        if abs(delta) > 6 {
            lastMoveAt = Date()
            wasScrolling = true
            onScrollAny?()
            if delta > 6 { onScrollDown?() }
        } else if abs(delta) > 2 {
            lastMoveAt = Date()
            wasScrolling = true
        } else if wasScrolling, Date().timeIntervalSince(lastMoveAt) > 0.6 {
            wasScrolling = false
            onScrollStop?()
        }
    }

    private static func mainScrollView() -> UIScrollView? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var best: UIScrollView?
        var bestArea: CGFloat = 0
        func walk(_ view: UIView) {
            if let scroll = view as? UIScrollView, scroll.isScrollEnabled,
               scroll.contentSize.height > scroll.bounds.height + 40 {
                let area = scroll.bounds.width * scroll.bounds.height
                if area > bestArea { bestArea = area; best = scroll }
            }
            view.subviews.forEach(walk)
        }
        for scene in scenes { scene.windows.forEach(walk) }
        return best
    }
}

#endif
