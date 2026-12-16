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
                .compatGlass(interactive: false, in: Circle(), extraFaceOpacity: 0.25)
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
        .compatGlass(interactive: false, in: RoundedRectangle(cornerRadius: 22, style: .continuous), extraFaceOpacity: 0.25)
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
        .compatGlass(interactive: false, in: RoundedRectangle(cornerRadius: 22, style: .continuous), extraFaceOpacity: 0.25)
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
        .compatGlass(interactive: false, in: RoundedRectangle(cornerRadius: 22, style: .continuous), extraFaceOpacity: 0.25)
    }

    private var nowPlayingCard: some View {
        VStack(spacing: 14) {
            if let wire = manager.roomState?.track {
                HStack(spacing: 14) {
                    CachedAsyncImage(url: wire.coverURL, animated: false) {
                        Color.white.opacity(0.25)
                            .overlay {
                                Image(systemName: "music.note")
                                    .foregroundStyle(.secondary)
                            }
                    }
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(wire.title)
                            .font(.headline)
                            .lineLimit(2)
                        Text(wire.artist)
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
        .compatGlass(interactive: false, in: RoundedRectangle(cornerRadius: 22, style: .continuous), extraFaceOpacity: 0.25)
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
                                    .font(.subheadline.weight(index == (manager.roomState?.queueIndex ?? -1) ? .bold : .regular))
                                    .lineLimit(1)
                                Text(wire.artist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if index == (manager.roomState?.queueIndex ?? -1) {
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
            .compatGlass(interactive: false, in: RoundedRectangle(cornerRadius: 22, style: .continuous), extraFaceOpacity: 0.25)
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
        .compatGlass(interactive: false, in: RoundedRectangle(cornerRadius: 22, style: .continuous), extraFaceOpacity: 0.25)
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
    /// 胶囊隐藏（长按隐藏，边缘小把手/设置里恢复；不关插件、不离房，
    /// 连接与同步保持）。持久化，重启保持用户选择。
    @AppStorage("uaena.together.floatHidden") private var floatHidden = false
    @State private var showHideMenu = false
    @State private var suppressTapUntil = Date.distantPast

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
                        panel(maxHeight: proxy.size.height * 0.78)
                            .frame(maxWidth: min(proxy.size.width - 24, 560))
                            .padding(.horizontal, 12)
                            .padding(.bottom, 96)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else if floatHidden {
                        edgeHandle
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
                .confirmationDialog("隐藏一起听悬浮按钮？", isPresented: $showHideMenu, titleVisibility: .visible) {
                    Button("隐藏") {
                        floatHidden = true
                        RunLog.info(.app, "一起听胶囊已隐藏（连接保持，边缘把手可恢复）")
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("隐藏不离开房间、不断开同步。屏幕右边缘留一个小把手，点一下恢复；设置里也能恢复显示。")
                }
                .onChange(of: visible) { isVisible in
                    if !isVisible { expanded = false }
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

    /// 隐藏后的极小边缘把手：半透明贴右边缘，点一下恢复胶囊。
    private var edgeHandle: some View {
        Button {
            floatHidden = false
            RunLog.info(.app, "一起听胶囊已恢复显示（边缘把手）")
        } label: {
            VStack(spacing: 3) {
                Image(systemName: "chevron.left")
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
                    .fill(colorScheme == .dark ? Color.black.opacity(0.20) : Color.white.opacity(0.20))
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
            Capsule().fill(colorScheme == .dark ? Color.black.opacity(0.20) : Color.white.opacity(0.20))
        }
        .overlay { Capsule().stroke(Color.primary.opacity(0.16), lineWidth: 1) }
        .contentShape(Capsule().inset(by: -14))
        .shadow(color: .black.opacity(0.28), radius: 12, y: 5)
        .scaleEffect(dragging ? 1.06 : 1)
        .animation(.spring(response: 0.28, dampingFraction: 0.8), value: dragging)
        // 单手势区分点击/拖动：移动超过 8pt 才算拖动跟手，松手未拖动才打开，
        // 避免点击与拖动、页面滚动手势互相抢占导致不好拖。
        .highPriorityGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    let d = hypot(value.translation.width, value.translation.height)
                    if d > 8 { dragging = true }
                    if dragging { dragOffset = value.translation }
                }
                .onEnded { value in
                    if !dragging {
                        // 长按隐藏菜单刚触发时松手不打开悬浮窗。
                        if Date() < suppressTapUntil { return }
                        expanded = true
                        return
                    }
                    dragging = false
                    // 松手贴边：按胶囊中心所在半屏吸附左右边缘，纵向钳制在可视区。
                    let capsuleWidth: CGFloat = manager.inRoom ? 150 : 118
                    let totalX = settledOffset.width + value.translation.width
                    let centerX = screen.width - 14 - capsuleWidth / 2 + totalX
                    let snapRight = centerX > screen.width / 2
                    let leftX = -(screen.width - 28 - capsuleWidth)
                    let newY = min(max(settledOffset.height + value.translation.height,
                                       -(screen.height - 360)), 110)
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                        settledOffset = CGSize(width: snapRight ? 0 : leftX, height: newY)
                        dragOffset = .zero
                    }
                    savedDX = Double(snapRight ? 0 : leftX)
                    savedDY = Double(newY)
                }
        )
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.55)
                .onEnded { _ in
                    guard !dragging else { return }
                    suppressTapUntil = Date().addingTimeInterval(0.8)
                    showHideMenu = true
                }
        )
        .accessibilityLabel("一起听悬浮入口，长按可隐藏")
    }

    private func panel(maxHeight: CGFloat) -> some View {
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
            UaenaTogetherView(embedded: true)
        }
        .frame(maxHeight: maxHeight)
        .background {
            // 149：透明毛玻璃——thinMaterial 真模糊（比底栏玻璃模糊
            // 更强）+ 面色 0.20（底栏 0.10 再加约 10%），不再白实底；
            // 不要太透：窗内卡片面色 0.25 叠加，字保持可读。
            RoundedRectangle(cornerRadius: 26, style: .continuous).fill(.thinMaterial)
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(colorScheme == .dark ? Color.black.opacity(0.20) : Color.white.opacity(0.20))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(Color.primary.opacity(0.14), lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .shadow(color: .black.opacity(0.3), radius: 18, y: 8)
    }
}
