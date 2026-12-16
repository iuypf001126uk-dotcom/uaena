import SwiftUI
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
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 36, height: 36)
                        .overlay(
                            Image(systemName: selectedTab == .search ? "safari.fill" : "music.note")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(selectedTab == .search ? Color.accentColor : Color.secondary)
                        )
                }
            }

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 4) {
                    if selectedTab == .search {
                        Image(systemName: "safari.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.accentColor)
                    }
                    CapsuleMarqueeText(
                        text: player.currentTrack?.name ?? "未在播放",
                        font: .subheadline.weight(.semibold),
                        color: .primary,
                        enabled: player.isPlaying && !settings.lowPowerMode && !player.showNowPlaying && scenePhase == .active
                    )
                }
                CapsuleMarqueeText(
                    text: subtitleText,
                    font: .caption2,
                    color: .secondary,
                    enabled: player.isPlaying && !settings.lowPowerMode && !player.showNowPlaying && scenePhase == .active
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)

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

/// 页面滚动监听：向下滚动收起底栏，停止滚动展开（随后静止计时合二为一）。
@MainActor
final class BottomBarScrollWatcher: ObservableObject {
    var onScrollDown: (() -> Void)?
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
        if delta > 6 {
            lastMoveAt = Date()
            if !wasScrolling { wasScrolling = true }
            onScrollDown?()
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

/// Lightweight scrolling marquee label for long track titles/artists inside the
/// compact capsule, inspired by CodaTweak's `CodaMarqueeLabel`. Automatically stays
/// static when text fits or when Low Power Mode is active.
private struct CapsuleMarqueeText: View {
    let text: String
    let font: Font
    let color: Color
    let enabled: Bool

    @State private var containerWidth: CGFloat = 0
    @State private var textWidth: CGFloat = 0
    @State private var offsetX: CGFloat = 0
    @State private var animID = UUID()

    private var overflow: CGFloat {
        max(0, textWidth - containerWidth)
    }

    var body: some View {
        GeometryReader { geo in
            Text(text)
                .font(font)
                .foregroundStyle(color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .background(
                    GeometryReader { textGeo in
                        Color.clear
                            .onAppear { textWidth = textGeo.size.width }
                            .onChange(of: textGeo.size.width) { textWidth = $0 }
                    }
                )
                .offset(x: offsetX)
                .frame(maxHeight: .infinity, alignment: .leading)
                .onAppear { containerWidth = geo.size.width }
                .onChange(of: geo.size.width) { containerWidth = $0 }
        }
        .frame(height: 18)
        .clipped()
        .id(animID)
        .task(id: "\(text)|\(enabled)|\(Int(overflow))") {
            offsetX = 0
            guard enabled, overflow > 6 else { return }
            let travel = overflow + 10
            let duration = max(2.2, Double(travel) / 28.0)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if Task.isCancelled { break }
                withAnimation(.linear(duration: duration)) {
                    offsetX = -travel
                }
                try? await Task.sleep(nanoseconds: UInt64((duration + 1.2) * 1_000_000_000))
                if Task.isCancelled { break }
                withAnimation(.easeInOut(duration: 0.45)) {
                    offsetX = 0
                }
                try? await Task.sleep(nanoseconds: 600_000_000)
            }
        }
        .onChange(of: text) { _ in
            offsetX = 0
        }
    }
}
#endif
