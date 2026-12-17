import SwiftUI
#if os(iOS)
import UIKit
#endif

// 一起听页面：建房/房间码加入、二维码与分享邀请、成员、当前歌曲与播控、
// 队列、搜索点歌。高透毛玻璃与现有风格一致；页面坏了不影响核心播放。

struct UaenaTogetherView: View {
    /// 悬浮窗内嵌时不显示页面标题、底部留白收小。
    var embedded = false
    @ObservedObject private var manager = UaenaTogetherManager.shared
    @ObservedObject private var settings = SettingsManager.shared
    // 150 闪退根因修复：悬浮窗挂在 IOSMainWindow 的 overlay 上，位于
    // .environmentObject(player) 作用域之外，iOS 根部也没注入；进房后
    // nowPlayingCard 首次访问 @EnvironmentObject 直接 fatal 闪退。
    // 改观察单例，与 manager/settings 同模式，任何层级都安全。
    @ObservedObject private var player = PlayerService.shared

    @State private var nickname = UserDefaults.standard.string(forKey: "uaena.together.nickname") ?? ""
    @State private var joinCode = ""
    @State private var searchText = ""
    @State private var searchResults: [Track] = []
    @State private var searching = false
    @State private var searchTask: Task<Void, Never>?
    @State private var showShare = false
    @State private var qrImage: PlatformImage?
    @State private var qrRoomCode: String?
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                headerCard
                if manager.inRoom {
                    roomCard
                    nowPlayingCard
                    queueCard
                    searchCard
                } else {
                    joinCard
                }
                if let status = manager.statusText {
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 8)
                }
                Text("只同步歌曲和播放状态，各自用自己的账号听，不传音频和登录信息。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, embedded ? 24 : 150)
        }
        .modifier(TogetherTitleModifier(embedded: embedded))
        .onAppear { refreshQRCode() }
        .onChange(of: manager.roomCode) { _ in refreshQRCode() }
        #if os(iOS)
        .sheet(isPresented: $showShare) {
            if let text = manager.shareText {
                TogetherShareSheet(items: [text])
            }
        }
        #endif
    }

    // MARK: 卡片

    private var headerCard: some View {
        HStack(spacing: 14) {
            Image(systemName: "person.2.wave.2.fill")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 56, height: 56)
                .compatGlass(interactive: false, in: Circle(), extraFaceOpacity: GlassSurfaceStyle.floatingExtraFaceOpacity)
            VStack(alignment: .leading, spacing: 4) {
                Text("一起听")
                    .font(.system(size: 22, weight: .bold))
                Text(manager.inRoom
                     ? "房间 \(manager.roomCode ?? "") · \(manager.members.count) 人在听"
                     : "和朋友听同一首歌，切歌暂停都同步")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if manager.phase == .reconnecting {
                ProgressView()
            }
        }
        .padding(16)
        .compatGlass(interactive: false, in: RoundedRectangle(cornerRadius: 22, style: .continuous), extraFaceOpacity: GlassSurfaceStyle.floatingExtraFaceOpacity)
    }

    private var joinCard: some View {
        VStack(spacing: 14) {
            TextField("你的昵称（对方能看到）", text: $nickname)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .onChange(of: nickname) { value in
                    UserDefaults.standard.set(value, forKey: "uaena.together.nickname")
                }

            Button {
                RunLog.info(.app, "一起听点击创建房间")
                manager.createRoom(nickname: nickname)
            } label: {
                Label(manager.phase == .connecting ? "正在建房…" : "创建房间", systemImage: "plus.circle.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .disabled(manager.phase == .connecting)

            HStack {
                Rectangle().fill(Color.secondary.opacity(0.25)).frame(height: 1)
                Text("或输入房间码加入").font(.caption).foregroundStyle(.secondary)
                Rectangle().fill(Color.secondary.opacity(0.25)).frame(height: 1)
            }

            HStack(spacing: 10) {
                TextField("6 位房间码", text: $joinCode)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.characters)
                    #endif
                    .font(.system(.title3, design: .monospaced).weight(.semibold))
                Button("加入") {
                    RunLog.info(.app, "一起听点击加入房间")
                    manager.joinRoom(code: joinCode, nickname: nickname)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(manager.phase == .connecting || joinCode.trimmingCharacters(in: .whitespaces).count != 6)
            }
        }
        .padding(16)
        .compatGlass(interactive: false, in: RoundedRectangle(cornerRadius: 22, style: .continuous), extraFaceOpacity: GlassSurfaceStyle.floatingExtraFaceOpacity)
    }

    private var roomCard: some View {
        VStack(spacing: 14) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("房间码")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(manager.roomCode ?? "------")
                        .font(.system(size: 34, weight: .bold, design: .monospaced))
                        .textSelection(.enabled)
                    Text(manager.isHost ? "你是房主" : "房主在房间里")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                // 二维码只在房间码变化时生成一次并缓存：body 每次重绘都新建
                // CIContext 生成二维码是重活，失败降级为不显示，绝不拖崩页面。
                if let qr = qrImage {
                    #if os(iOS)
                    Image(uiImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 92, height: 92)
                        .padding(6)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    #else
                    Image(nsImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 92, height: 92)
                        .padding(6)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    #endif
                }
            }

            if !manager.members.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("成员（\(manager.members.count)/8）")
                        .font(.subheadline.weight(.semibold))
                    ForEach(manager.members) { member in
                        HStack(spacing: 8) {
                            Image(systemName: member.id == manager.hostId ? "crown.fill" : "person.fill")
                                .foregroundStyle(member.id == manager.hostId ? Theme.accent : .secondary)
                                .frame(width: 20)
                            Text(member.name)
                            if member.id == manager.myId {
                                Text("我").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .font(.subheadline)
                    }
                }
            }

            HStack(spacing: 10) {
                Button {
                    #if os(iOS)
                    showShare = true
                    #endif
                } label: {
                    Label("分享邀请", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                Button {
                    manager.syncCurrentToRoom()
                } label: {
                    Label("同步当前歌曲", systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
            }

            HStack(spacing: 10) {
                Button(role: .destructive) {
                    manager.leaveRoom()
                } label: {
                    Text("离开房间")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                if manager.isHost {
                    Button(role: .destructive) {
                        manager.dissolveRoom()
                    } label: {
                        Text("解散房间")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(16)
        .compatGlass(interactive: false, in: RoundedRectangle(cornerRadius: 22, style: .continuous), extraFaceOpacity: GlassSurfaceStyle.floatingExtraFaceOpacity)
    }

    private var nowPlayingCard: some View {
        VStack(spacing: 14) {
            // 当前歌曲以本地实际播放为准（与迷你栏/进度/播控同一来源，
            // 切歌实时刷新）；本地没歌时才显示房间状态的歌。
            // 151 前标题取房间状态、进度取本地，两边能对不上。
            let display: (title: String, artist: String, cover: URL?)? =
                player.currentTrack.map { ($0.name, $0.artistNames, $0.album.picUrl.flatMap { URL(string: $0) }) }
                ?? manager.roomState?.track.map { ($0.title, $0.artist, $0.coverURL) }
            if let display {
                HStack(spacing: 14) {
                    CachedAsyncImage(url: display.cover, animated: false) {
                        Color.white.opacity(0.25)
                            .overlay {
                                Image(systemName: "music.note")
                                    .foregroundStyle(.secondary)
                            }
                    }
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(display.title)
                            .font(.headline)
                            .lineLimit(2)
                        Text(display.artist)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
            } else {
                Text("房间里还没选歌，在下面搜一首点上")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if player.currentTrack != nil, player.duration > 0 {
                VStack(spacing: 4) {
                    Slider(
                        value: Binding(
                            get: { scrubbing ? scrubValue : min(player.progress, player.duration) },
                            set: { scrubValue = $0 }
                        ),
                        in: 0...max(player.duration, 1),
                        onEditingChanged: { editing in
                            scrubbing = editing
                            if !editing { manager.seek(to: scrubValue) }
                        }
                    )
                    .tint(Theme.accent)
                    HStack {
                        Text(Self.timeText(scrubbing ? scrubValue : player.progress))
                        Spacer()
                        Text(Self.timeText(player.duration))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 28) {
                controlButton(icon: "backward.fill", size: 26) { manager.previous() }
                controlButton(icon: player.isPlaying ? "pause.circle.fill" : "play.circle.fill", size: 54) {
                    manager.togglePlayPause()
                }
                controlButton(icon: "forward.fill", size: 26) { manager.next() }
            }
            Text("双方都能切歌、暂停、拖进度")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .compatGlass(interactive: false, in: RoundedRectangle(cornerRadius: 22, style: .continuous), extraFaceOpacity: GlassSurfaceStyle.floatingExtraFaceOpacity)
    }

    private func controlButton(icon: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: max(size + 18, 48), height: max(size + 18, 48))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var queueCard: some View {
        let queue = manager.roomState?.queue ?? []
        // 高亮以本地实际播放的歌为准（身份对），不只看房间索引，
        // 本地切歌/自动下一首后立刻跟上。
        let playingIdentity = player.currentTrack.map { TogetherWireTrack(track: $0).identity }
        if !queue.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("队列（\(queue.count) 首，点一首立即切）")
                    .font(.subheadline.weight(.semibold))
                ForEach(Array(queue.enumerated()), id: \.offset) { index, wire in
                    Button {
                        manager.selectQueueIndex(index)
                    } label: {
                        HStack(spacing: 12) {
                            Text("\(index + 1)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 24)
                            CachedAsyncImage(url: wire.coverURL, animated: false) {
                                Color.white.opacity(0.25)
                            }
                            .frame(width: 42, height: 42)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(wire.title)
                                    .font(.subheadline.weight(wire.identity == playingIdentity ? .bold : .regular))
                                    .lineLimit(1)
                                Text(wire.artist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if wire.identity == playingIdentity {
                                Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "pause.fill")
                                    .foregroundStyle(Theme.accent)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
            .compatGlass(interactive: false, in: RoundedRectangle(cornerRadius: 22, style: .continuous), extraFaceOpacity: GlassSurfaceStyle.floatingExtraFaceOpacity)
        }
    }

    private var searchCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("点歌")
                .font(.subheadline.weight(.semibold))
            HStack(spacing: 10) {
                TextField("搜歌名或歌手", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .onSubmit { runSearch() }
                Button(searching ? "搜索中" : "搜索") { runSearch() }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .disabled(searching || searchText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            ForEach(searchResults) { track in
                HStack(spacing: 12) {
                    CachedAsyncImage(url: track.album.picUrl.flatMap { URL(string: $0) }, animated: false) {
                        Color.white.opacity(0.25)
                    }
                    .frame(width: 42, height: 42)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.name).font(.subheadline).lineLimit(1)
                        Text(track.artistNames).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button("下一首") { manager.enqueue(track, playNow: false) }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                    Button("立即播") { manager.enqueue(track, playNow: true) }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accent)
                }
            }
        }
        .padding(16)
        .compatGlass(interactive: false, in: RoundedRectangle(cornerRadius: 22, style: .continuous), extraFaceOpacity: GlassSurfaceStyle.floatingExtraFaceOpacity)
    }

    private func refreshQRCode() {
        guard let code = manager.roomCode, !code.isEmpty else {
            qrImage = nil; qrRoomCode = nil; return
        }
        guard qrRoomCode != code else { return }
        qrRoomCode = code
        qrImage = FoliaCastServer.makeQRCodeImage(from: "uaena://together/\(code)", scale: 6)
        RunLog.info(.app, "一起听二维码生成\(qrImage == nil ? "失败（已降级不显示）" : "成功") 房间 \(code)")
    }

    private func runSearch() {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        searching = true
        searchTask?.cancel()
        searchTask = Task { [weak manager] in
            defer { searching = false }
            do {
                let page = try await AggregateSearch().search(keyword, .songs, 20, 0)
                guard !Task.isCancelled else { return }
                searchResults = page.songs ?? []
                if searchResults.isEmpty {
                    ToastCenter.shared.show("没搜到这首歌")
                }
            } catch {
                guard !Task.isCancelled else { return }
                ToastCenter.shared.show("搜索失败，稍后再试")
                RunLog.warning(.app, "一起听点歌搜索失败：\(error.localizedDescription)")
            }
            _ = manager
        }
    }

    private static func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }
}

#if os(iOS)
private struct TogetherShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif

private struct TogetherTitleModifier: ViewModifier {
    let embedded: Bool
    func body(content: Content) -> some View {
        if embedded {
            content
        } else {
            content
                .appTabRootNavigationTitle("一起听")
                .compatHiddenToolbarBackground()
        }
    }
}

/// 一起听悬浮入口（插件开启后出现，底栏永不出现一起听）：
/// 小胶囊可拖动、松手贴边，点击打开悬浮窗，所有功能在悬浮窗内操作。
/// 开关关闭或远程关闭时入口消失（离房由设置/远程开关处理）。
struct UaenaTogetherFloatingHost: View {
    @ObservedObject private var manager = UaenaTogetherManager.shared
    @ObservedObject private var settings = SettingsManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var expanded = false
    @State private var dragOffset: CGSize = .zero
    @State private var settledOffset: CGSize = .zero
    @State private var dragging = false
    @State private var restoredPosition = false
    @AppStorage("uaena.together.floatDX") private var savedDX: Double = 0
    @AppStorage("uaena.together.floatDY") private var savedDY: Double = 0
    /// 胶囊隐藏（往边缘一滑隐藏，边缘小把手/设置里恢复；不关插件、
    /// 不离房，连接与同步保持）。持久化，重启保持用户选择。
    @AppStorage("uaena.together.floatHidden") private var floatHidden = false
    /// 滑出动画进行中，防重复触发/误点。
    @State private var hiding = false
    /// 弹窗标题区横滑收起的跟手位移与收起动画锁。
    @State private var panelDragX: CGFloat = 0
    @State private var panelDismissing = false

    private var visible: Bool { settings.togetherEnabled && manager.remoteEnabled }

    var body: some View {
        GeometryReader { proxy in
            if visible {
                ZStack(alignment: .bottomTrailing) {
                    if expanded {
                        Color.black.opacity(0.28)
                            .ignoresSafeArea()
                            .onTapGesture { expanded = false }
                            .transition(.opacity)
                        panel(screen: proxy.size)
                            .offset(x: panelDragX)
                            .frame(maxWidth: min(proxy.size.width - 24, 560))
                            .padding(.horizontal, 12)
                            .padding(.bottom, 96)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else if floatHidden {
                        // 152：把手出现在胶囊隐藏的同一侧、同一高度
                        // 原地等候，不再固定跑到右下角（151 真机反馈
                        // 「往边缘滑动直接跑到下面去了」：胶囊在左上
                        // 滑出隐藏，把手却出现在右下）。
                        edgeHandle(screen: proxy.size)
                            .padding(.trailing, 0)
                            .padding(.bottom, 168)
                            .transition(.opacity)
                    } else {
                        floatingButton(screen: proxy.size)
                            .offset(x: settledOffset.width + dragOffset.width,
                                    y: settledOffset.height + dragOffset.height)
                            .padding(.trailing, 14)
                            .padding(.bottom, 168)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .animation(.spring(response: 0.38, dampingFraction: 0.86), value: expanded)
                .onChange(of: visible) { isVisible in
                    if !isVisible { expanded = false }
                }
                .onChange(of: expanded) { isExpanded in
                    // 152：横滑收起后 panelDragX 延迟复位（见弹窗
                    // 手势），重新打开时先归零，避免弹窗停在屏外。
                    if isExpanded { panelDragX = 0 }
                }
                .onAppear {
                    if !restoredPosition {
                        restoredPosition = true
                        settledOffset = CGSize(width: savedDX, height: savedDY)
                    }
                }
            }
        }
        .allowsHitTesting(visible)
    }

    private var statusDotColor: Color {
        switch manager.phase {
        case .inRoom: return .green
        case .connecting, .reconnecting: return .orange
        case .idle: return .secondary
        }
    }

    /// 隐藏后的极小边缘把手：半透明贴边，点一下恢复胶囊。
    /// 152：位置与胶囊隐藏时一致——隐藏侧由 savedDX 决定（0=右边缘，
    /// 负值=左边缘），高度用 savedDY（与胶囊同一钳制范围），箭头
    /// 朝屏内。151 把手固定右下角，胶囊在别处滑出隐藏后把手
    /// 「跑到下面去了」，与原地隐藏的预期不符。
    private func edgeHandle(screen: CGSize) -> some View {
        let onLeft = savedDX < -1
        let handleY = min(max(CGFloat(savedDY), -(screen.height - 360)), 110)
        return Button {
            floatHidden = false
            RunLog.info(.app, "一起听胶囊已恢复显示（边缘把手，\(onLeft ? "左" : "右")侧 y=\(Int(handleY))）")
        } label: {
            VStack(spacing: 3) {
                Image(systemName: onLeft ? "chevron.right" : "chevron.left")
                    .font(.system(size: 10, weight: .bold))
                if manager.inRoom {
                    Circle().fill(statusDotColor).frame(width: 6, height: 6)
                }
            }
            .foregroundStyle(Theme.accent)
            .frame(width: 16, height: 48)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.thinMaterial)
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(colorScheme == .dark ? Color.black.opacity(GlassSurfaceStyle.floatingFaceOpacity) : Color.white.opacity(GlassSurfaceStyle.floatingFaceOpacity))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.primary.opacity(0.14), lineWidth: 1)
            }
            .contentShape(Rectangle().inset(by: -10))
        }
        .buttonStyle(.plain)
        .opacity(0.75)
        .accessibilityLabel("显示一起听悬浮按钮")
        // 与胶囊同一坐标系：底边距 168 为原点，左边缘时横移到
        // 屏幕左侧（把手宽 16），纵向与隐藏时胶囊同高。
        .offset(x: onLeft ? -(screen.width - 16) : 0, y: handleY)
    }

    private func floatingButton(screen: CGSize) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "person.2.wave.2.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.accent)
            Text(manager.inRoom ? "一起听 \(manager.members.count)人" : "一起听")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.primary)
            if manager.phase == .reconnecting {
                ProgressView().controlSize(.small)
            } else if manager.inRoom {
                Circle().fill(statusDotColor).frame(width: 8, height: 8)
                if manager.roomState?.playing == true {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .background {
            // 149：透明毛玻璃——thinMaterial 真模糊 + 面色 0.20
            // （底栏 extraFaceOpacity 0.10 再加约 10%），不再白实底，
            // 红图标与「一起听」粗体字仍清晰。
            Capsule().fill(.thinMaterial)
            Capsule().fill(colorScheme == .dark ? Color.black.opacity(GlassSurfaceStyle.floatingFaceOpacity) : Color.white.opacity(GlassSurfaceStyle.floatingFaceOpacity))
        }
        .overlay { Capsule().stroke(Color.primary.opacity(0.16), lineWidth: 1) }
        .contentShape(Capsule().inset(by: -14))
        .shadow(color: .black.opacity(0.28), radius: 12, y: 5)
        .scaleEffect(dragging ? 1.06 : 1)
        .animation(.spring(response: 0.28, dampingFraction: 0.8), value: dragging)
        // 单手势区分点击/拖动/滑动隐藏：移动超过 8pt 才算拖动跟手，
        // 松手未拖动才打开，避免点击与拖动、页面滚动手势互相抢占。
        // 151：往边缘一滑即隐藏（不要长按）。判定（横向须占主导，
        // |tx|>=|ty|，竖向挪位置不误藏），满足任一即隐藏：
        // ① 快速甩向一侧：预测终点比松手点再多滑 >=50pt（速度够快），
        //    且净横移同向 >=16pt——不用真滑出屏幕；
        // ② 慢拖贴边：松手时胶囊外缘距该侧屏幕边缘 <=18pt，
        //    且净横移朝该边缘 >=30pt。
        // 普通拖动松手在中间：照旧吸附最近边缘并持久化，不隐藏。
        .highPriorityGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    guard !hiding else { return }
                    let d = hypot(value.translation.width, value.translation.height)
                    if d > 8 { dragging = true }
                    if dragging { dragOffset = value.translation }
                }
                .onEnded { value in
                    guard !hiding else { return }
                    if !dragging {
                        expanded = true
                        return
                    }
                    dragging = false
                    let capsuleWidth: CGFloat = manager.inRoom ? 150 : 118
                    let tx = value.translation.width
                    let ty = value.translation.height
                    let totalX = settledOffset.width + tx
                    let centerX = screen.width - 14 - capsuleWidth / 2 + totalX
                    let leftX = -(screen.width - 28 - capsuleWidth)
                    let newY = min(max(settledOffset.height + ty,
                                       -(screen.height - 360)), 110)
                    // 滑动隐藏判定：side>0 朝右边缘，side<0 朝左边缘。
                    var hideSide: CGFloat = 0
                    if abs(tx) >= abs(ty), tx != 0 {
                        let side: CGFloat = tx > 0 ? 1 : -1
                        let flickExtra = (value.predictedEndTranslation.width - tx) * side
                        let edgeGap = side > 0
                            ? screen.width - (centerX + capsuleWidth / 2)
                            : centerX - capsuleWidth / 2
                        if (flickExtra >= 50 && abs(tx) >= 16)
                            || (edgeGap <= 18 && abs(tx) >= 30) {
                            hideSide = side
                        }
                    }
                    if hideSide != 0 {
                        // 滑出边缘动画后隐藏；位置记在隐藏侧，恢复时回原处。
                        // 不关插件、不离房、不断同步，右边缘把手/设置可恢复。
                        hiding = true
                        let snapX: CGFloat = hideSide > 0 ? 0 : leftX
                        let outX = snapX + hideSide * (capsuleWidth + 48)
                        withAnimation(.easeIn(duration: 0.26)) {
                            settledOffset = CGSize(width: outX, height: newY)
                            dragOffset = .zero
                        }
                        savedDX = Double(snapX)
                        savedDY = Double(newY)
                        RunLog.info(.app, "一起听胶囊滑动隐藏（\(hideSide > 0 ? "右" : "左")边缘 y=\(Int(newY))，原地横向滑出，把手同侧同高，连接保持）")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                            floatHidden = true
                            settledOffset = CGSize(width: snapX, height: newY)
                            hiding = false
                        }
                        return
                    }
                    // 松手贴边：按胶囊中心所在半屏吸附左右边缘，纵向钳制在可视区。
                    let snapRight = centerX > screen.width / 2
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                        settledOffset = CGSize(width: snapRight ? 0 : leftX, height: newY)
                        dragOffset = .zero
                    }
                    savedDX = Double(snapRight ? 0 : leftX)
                    savedDY = Double(newY)
                }
        )
        .accessibilityLabel("一起听悬浮入口，往边缘滑动可隐藏")
    }

    private func panel(screen: CGSize) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "person.2.wave.2.fill")
                    .foregroundStyle(Theme.accent)
                Text("一起听")
                    .font(.headline)
                if manager.phase == .reconnecting {
                    ProgressView().controlSize(.small)
                    Text("重连中…").font(.caption).foregroundStyle(.secondary)
                } else if manager.inRoom {
                    Circle().fill(statusDotColor).frame(width: 8, height: 8)
                    Text("房间 \(manager.roomCode ?? "") · \(manager.members.count) 人")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    expanded = false
                } label: {
                    Image(systemName: "chevron.down.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(.secondary)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起一起听悬浮窗")
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 8)
            // 标题栏自带毛玻璃底色+分隔线：下方滚动内容（离开/解散
            // 按钮等）滚到顶部时被整齐裁在标题栏下方，不再透过
            // 透明标题栏与标题文字重叠裁切。
            .background {
                Rectangle().fill(.thinMaterial)
                Rectangle()
                    .fill(colorScheme == .dark ? Color.black.opacity(0.28) : Color.white.opacity(0.28))
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color.primary.opacity(0.10)).frame(height: 1)
            }
            .contentShape(Rectangle())
            // 弹窗往边缘一滑收起（主方式，不要长按）：只挂在标题区，
            // 窗内滚动队列/点歌/拖进度/播控都不受影响。横向须明显
            // 占主导（|tx|>|ty|*1.5），竖向滑动绝不触发；松手位移
            // >=70pt 或快速甩（预测终点再多滑 >=60pt 且位移 >=24pt）
            // 即滑出收回胶囊，不离房不断同步。收起箭头保留作备用。
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        guard !panelDismissing else { return }
                        let tx = value.translation.width
                        let ty = value.translation.height
                        if abs(tx) > abs(ty) * 1.5 { panelDragX = tx }
                    }
                    .onEnded { value in
                        guard !panelDismissing else { return }
                        let tx = value.translation.width
                        let ty = value.translation.height
                        let flickExtra = value.predictedEndTranslation.width - tx
                        let horizontal = abs(tx) > abs(ty) * 1.5
                        let shouldDismiss = horizontal
                            && (abs(tx) >= 70 || (abs(tx) >= 24 && abs(flickExtra) >= 60
                                                  && (flickExtra > 0) == (tx > 0)))
                        if shouldDismiss {
                            panelDismissing = true
                            let side: CGFloat = tx > 0 ? 1 : -1
                            RunLog.info(.app, "一起听弹窗滑动收起（\(side > 0 ? "右" : "左")边缘，连接保持）")
                            withAnimation(.easeIn(duration: 0.24)) {
                                panelDragX = side * (screen.width + 40)
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) {
                                expanded = false
                                panelDismissing = false
                                // 152：panelDragX 不能与 expanded 同帧
                                // 归零——弹窗移除过渡是 .move(.bottom)，
                                // 同帧归零会让已滑出边缘的弹窗先跳回
                                // 屏幕中间再往下掉（「跑到下面去了」）。
                                // 延迟到移除动画结束后再复位；重新
                                // 打开时 onChange(expanded) 会先归零。
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                                    if !expanded { panelDragX = 0 }
                                }
                            }
                        } else {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                                panelDragX = 0
                            }
                        }
                    }
            )
            .zIndex(1)
            UaenaTogetherView(embedded: true)
        }
        // 固定高度：滚动时弹窗尺寸/顶边不再随内容浮动，消除滚动
        // 重影重叠；compositingGroup 让毛玻璃与内容一次合成。
        .frame(height: screen.height * 0.78)
        .compositingGroup()
        .background {
            // 149：透明毛玻璃——thinMaterial 真模糊（比底栏玻璃模糊
            // 更强）+ 面色 0.20（底栏 0.10 再加约 10%），不再白实底；
            // 不要太透：窗内卡片面色 0.25 叠加，字保持可读。
            RoundedRectangle(cornerRadius: 26, style: .continuous).fill(.thinMaterial)
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(colorScheme == .dark ? Color.black.opacity(GlassSurfaceStyle.floatingFaceOpacity) : Color.white.opacity(GlassSurfaceStyle.floatingFaceOpacity))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(Color.primary.opacity(0.14), lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .shadow(color: .black.opacity(0.3), radius: 18, y: 8)
    }
}
