import SwiftUI
#if os(iOS)
import CoreMotion
import UIKit
#endif

/// One signed-in platform's account as the library header shows it.
struct LibraryAccountEntry: Identifiable, Equatable {
    let provider: MusicProvider
    let nickname: String
    let avatarURL: String?
    var id: MusicProvider { provider }
}

extension LibraryAccountEntry {
    /// Every signed-in, enabled account, in the user's platform order.
    @MainActor static var enabled: [LibraryAccountEntry] {
        let mode = AggregateMode.shared, account = AccountStore.shared
        return mode.providers.compactMap { provider in
            if provider == account.provider, let profile = account.profile {
                return LibraryAccountEntry(provider: provider, nickname: profile.nickname, avatarURL: profile.avatarUrl)
            }
            guard let item = mode.account(of: provider) else { return nil }
            return LibraryAccountEntry(provider: provider, nickname: item.nickname, avatarURL: item.avatarURL)
        }
    }
}

/// A shortcut beyond cloud, recents and downloads: a labeled capsule where the
/// header has room, else an item of its "more" menu.
struct LibraryShortcut: Identifiable {
    let title: String
    let icon: String
    let action: () -> Void
    var id: String { icon }
}

/// 161 音乐库顶部（用户 2026-12-18 两图定版）：一排平台账号头像
/// （设置里选了几个音乐平台就出现几个，全选全显、没选不显、一个
/// 都没选整排不显示），头像右下角平台徽标、下方平台名，当前平台
/// 红色描边圈+加粗，未登录灰色默认头像；功能入口（云盘/最近/下载
/// 与更多里的收藏/播客/听歌报告等）排在头像排下方。点头像切换
/// 当前平台，沿用现有账号切换逻辑。
struct LibraryAccountHeader: View {
    typealias Entry = LibraryAccountEntry

    let entries: [Entry]
    let hasCloud: Bool
    let onLogin: () -> Void
    let onCloud: () -> Void
    let onRecents: () -> Void
    let onDownloads: () -> Void
    let extras: [LibraryShortcut]

    @ObservedObject private var aggregate = AggregateMode.shared
    @ObservedObject private var account = AccountStore.shared
    @State private var width: CGFloat = 0
    @StateObject private var fluid = FluidAvatarEngine()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var headerVisible = false

    static var height: CGFloat { 100 }

    /// 设置里选中的平台：已启用且已登录或以游客选中的平台，
    /// 按用户平台顺序。酷我等未预置插件不在注册表里，不会出现。
    private var selectedProviders: [MusicProvider] { aggregate.browsingProviders }
    private var currentProvider: MusicProvider? {
        if selectedProviders.contains(account.provider) { return account.provider }
        return selectedProviders.first
    }
    private func entry(for provider: MusicProvider) -> Entry? {
        entries.first { $0.provider == provider }
    }

    var body: some View {
        VStack(alignment: .center, spacing: 14) {
            if !selectedProviders.isEmpty {
                avatarRow
                if let current = currentProvider,
                   let nickname = entry(for: current)?.nickname,
                   !nickname.isEmpty {
                    Text(nickname)
                        .font(.system(size: 20, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            } else {
                Button(action: onLogin) {
                    Text("登录 Coda")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            functionGrid
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    /// 166 流体头像：原头像排范围以内自由流动，随手机倾斜像水一样
    /// 改变方向（重力+浮力+碰撞避让+边界约束），不扩大占位。
    /// 页面不可见/后台/减动效时停传感器与动画时钟，防功耗。
    private var avatarRow: some View {
        let count = max(selectedProviders.count, 1)
        let available = width > 0 ? width : 360
        let itemWidth = min(88, max(62, (available - CGFloat(count - 1) * 12) / CGFloat(count)))
        let side = min(72, max(52, itemWidth - 14))
        let itemHeight = side + 25
        let areaHeight = itemHeight + 18
        let running = headerVisible && scenePhase == .active && !reduceMotion
        return TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !running)) { context in
            ZStack {
                ForEach(Array(selectedProviders.enumerated()), id: \.element) { index, provider in
                    avatarItem(provider, side: side, itemWidth: itemWidth)
                        .offset(fluid.offset(at: index))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: areaHeight)
            .onChange(of: context.date) { _ in
                fluid.step(now: context.date, count: count,
                           area: CGSize(width: available, height: areaHeight),
                           item: CGSize(width: itemWidth, height: itemHeight))
            }
        }
        .onAppear {
            headerVisible = true
            fluid.step(now: Date(), count: count,
                       area: CGSize(width: available, height: areaHeight),
                       item: CGSize(width: itemWidth, height: itemHeight))
            fluid.setActive(scenePhase == .active && !reduceMotion)
        }
        .onDisappear {
            headerVisible = false
            fluid.setActive(false)
        }
        .onChange(of: scenePhase) { phase in
            fluid.setActive(headerVisible && phase == .active && !reduceMotion)
        }
        .onChange(of: reduceMotion) { reduced in
            fluid.setActive(headerVisible && scenePhase == .active && !reduced)
            if reduced { fluid.reset() }
        }
    }

    private func avatarItem(_ provider: MusicProvider, side: CGFloat,
                            itemWidth: CGFloat) -> some View {
        let isCurrent = provider == currentProvider
        let accountEntry = entry(for: provider)
        return Button {
            select(provider)
        } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .bottomTrailing) {
                    Group {
                        if let url = accountEntry?.avatarURL.flatMap(URL.init(string:)) {
                            CachedAsyncImage(url: url) { placeholder(side: side) }
                        } else {
                            placeholder(side: side)
                        }
                    }
                    .frame(width: side, height: side)
                    .clipShape(Circle())
                    .overlay(
                        Circle().strokeBorder(
                            isCurrent ? Color.red : Color.primary.opacity(0.08),
                            lineWidth: isCurrent ? 3 : 1))
                    PlatformMark(provider: provider, size: 18)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(.background))
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
                        .offset(x: 4, y: 4)
                }
                Text(provider.name)
                    .font(.system(size: 13, weight: isCurrent ? .bold : .regular))
                    .foregroundStyle(isCurrent ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(width: itemWidth)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(provider.name)
        .accessibilityValue(isCurrent ? "当前平台" : "")
    }

    private func placeholder(side: CGFloat) -> some View {
        ZStack {
            Circle().fill(Color.primary.opacity(0.10))
            Image(systemName: "person.fill")
                .font(.system(size: side * 0.42))
                .foregroundStyle(.secondary)
        }
    }

    /// 点头像切换当前平台：已登录账号设为默认上下文并启用；
    /// 未登录（游客选中）点头像走登录。
    private func select(_ provider: MusicProvider) {
        guard provider != currentProvider else { return }
        guard let item = aggregate.account(of: provider) else {
            onLogin()
            return
        }
        Task {
            aggregate.setEnabled(true, provider: provider)
            try? await MusicAccountManager.shared.makeBase(item)
            await aggregate.refresh(force: true)
        }
    }

    /// 166 功能入口压成一排小图标小字（总高约 44pt），点击不变，
    /// 文字完整显示不截断。
    private var functionGrid: some View {
        HStack(alignment: .top, spacing: 2) {
            functionItem(title: String(localized: "云盘"), icon: "icloud",
                         disabled: !hasCloud, action: onCloud)
            functionItem(title: String(localized: "最近"), icon: "clock",
                         action: onRecents)
            functionItem(title: String(localized: "下载"), icon: "arrow.down",
                         action: onDownloads)
            ForEach(extras) { extra in
                functionItem(title: extra.title, icon: extra.icon, action: extra.action)
            }
        }
    }

    private func functionItem(title: String, icon: String,
                              disabled: Bool = false,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        .accessibilityLabel(title)
    }
}

/// One round icon-only shortcut.
private struct LibraryShortcutCircle: View {
    let icon: String
    /// Only the menu keeps the glass's own touch response; it opens in place.
    var interactive = false
    var side: CGFloat = 48

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: side * 20 / 48, weight: .semibold))
            .frame(width: side, height: side)
            .libraryGlass(in: Circle(), interactive: interactive)
    }
}

/// One shortcut as an icon and its name in a capsule, for wide headers.
private struct LibraryShortcutCapsule: View {
    static let height: CGFloat = 44
    let title: String
    let icon: String

    var body: some View {
        LibraryShortcutCapsuleLabel(title: title, icon: icon)
            .libraryGlass(in: Capsule())
    }
}

/// The capsule's content at its full size, without the glass.
private struct LibraryShortcutCapsuleLabel: View {
    let title: String
    let icon: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .frame(height: LibraryShortcutCapsule.height)
    }
}

extension View {
    /// The one surface every button of the library page sits on. On iOS before 26
    /// the glass does not take taps, so the shape does (see AGENTS.md).
    func libraryGlass(in shape: some Shape, interactive: Bool = false) -> some View {
        #if os(macOS)
        compatGlass(in: shape)
            .contentShape(Rectangle())
        #else
        compatGlass(interactive: interactive, in: shape)
            .contentShape(shape)
        #endif
    }
}

/// 166 流体头像物理引擎：头像像水里的漂浮物，受重力（手机倾斜）、
/// 浮力、弱锚点弹簧、互相碰撞避让与边界约束，在原头像排范围内
/// 自由流动。30fps 步进，≤5 个刚体；不可见/后台时由视图停表并
/// 停传感器，静止时只剩缓慢漂移，不抖动。
@MainActor
final class FluidAvatarEngine: ObservableObject {
    @Published private(set) var offsets: [CGSize] = []
    private var velocities: [CGVector] = []
    private var lastStep: Date?
    private var gravity = CGVector(dx: 0, dy: 0)
    private var seed: [Double] = []
    #if os(iOS)
    private let motion = CMMotionManager()
    #endif

    func offset(at index: Int) -> CGSize {
        offsets.indices.contains(index) ? offsets[index] : .zero
    }

    func reset() {
        // 停在当前位置（减动效时不跳回中心叠成一团），只清速度。
        velocities = velocities.map { _ in .zero }
        lastStep = nil
    }

    /// 传感器只在页面可见且前台时开；关时清零重力，头像靠弹簧回稳。
    func setActive(_ active: Bool) {
        #if os(iOS)
        if active {
            guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
            motion.deviceMotionUpdateInterval = 1.0 / 30
            motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
                guard let self, let g = data?.gravity else { return }
                self.gravity = Self.screenGravity(g)
            }
        } else {
            motion.stopDeviceMotionUpdates()
            gravity = .zero
            lastStep = nil
        }
        #endif
    }

    #if os(iOS)
    /// CoreMotion 重力（设备坐标）换算到屏幕坐标（x 右、y 下），
    /// 横屏方向一并换算，iPad 横屏同样正确。
    private static func screenGravity(_ g: CMAcceleration) -> CGVector {
        let orientation = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .interfaceOrientation ?? .portrait
        switch orientation {
        case .portraitUpsideDown: return CGVector(dx: -g.x, dy: g.y)
        case .landscapeLeft: return CGVector(dx: -g.y, dy: -g.x)
        case .landscapeRight: return CGVector(dx: g.y, dy: g.x)
        default: return CGVector(dx: g.x, dy: -g.y)
        }
    }
    #endif

    func step(now: Date, count: Int, area: CGSize, item: CGSize) {
        guard count > 0, area.width > 0 else { return }
        if offsets.count != count {
            let spacing0: CGFloat = 12
            let rowWidth0 = item.width * CGFloat(count) + spacing0 * CGFloat(count - 1)
            let startX0 = (area.width - rowWidth0) / 2 + item.width / 2
            offsets = (0..<count).map {
                CGSize(width: startX0 + CGFloat($0) * (item.width + spacing0) - area.width / 2,
                       height: 0)
            }
            velocities = Array(repeating: .zero, count: count)
            seed = (0..<count).map { Double($0) * 1.7 + 0.6 }
            lastStep = now
            return
        }
        let dt = min(max(now.timeIntervalSince(lastStep ?? now), 0), 1.0 / 20)
        lastStep = now
        guard dt > 0 else { return }

        // 锚点：一排均布的中心位（与旧固定排版同位），偏移相对锚点。
        let spacing: CGFloat = 12
        let rowWidth = item.width * CGFloat(count) + spacing * CGFloat(count - 1)
        let startX = (area.width - rowWidth) / 2 + item.width / 2
        let anchorY = area.height / 2
        let t = now.timeIntervalSinceReferenceDate

        var pos = (0..<count).map { i in
            CGPoint(x: startX + CGFloat(i) * (item.width + spacing) + offsets[i].width,
                    y: anchorY + offsets[i].height)
        }
        for i in 0..<count {
            var v = velocities[i]
            // 重力（倾斜）+ 浮力上浮 + 缓慢漂移（静止时也不死板）
            v.dx += (gravity.dx * 300 + CGFloat(sin(t * 0.7 + seed[i])) * 14) * dt
            v.dy += (gravity.dy * 300 - 26 + CGFloat(cos(t * 0.55 + seed[i] * 1.3)) * 10) * dt
            // 弱弹簧回锚点：保持大致分布，不全挤到一边
            let anchor = CGPoint(x: startX + CGFloat(i) * (item.width + spacing), y: anchorY)
            v.dx += (anchor.x - pos[i].x) * 1.6 * dt
            v.dy += (anchor.y - pos[i].y) * 2.2 * dt
            // 阻尼（水里拖曳感）+ 限速
            let damp = pow(0.12, dt)
            v.dx *= damp; v.dy *= damp
            let speed = hypot(v.dx, v.dy)
            if speed > 240 { v.dx *= 240 / speed; v.dy *= 240 / speed }
            velocities[i] = v
            pos[i].x += v.dx * dt
            pos[i].y += v.dy * dt
        }
        // 碰撞避让：圆近似（半径取头像半宽），推开并交换法向速度分量
        let radius = item.width * 0.42
        if count > 1 {
            for i in 0..<(count - 1) {
                for j in (i + 1)..<count {
                    var dx = pos[j].x - pos[i].x
                    var dy = pos[j].y - pos[i].y
                    var dist = hypot(dx, dy)
                    let minDist = radius * 2
                    if dist < 0.01 { dx = 0.01; dy = 0; dist = 0.01 }
                    if dist < minDist {
                        let push = (minDist - dist) / 2
                        let nx = dx / dist, ny = dy / dist
                        pos[i].x -= nx * push; pos[i].y -= ny * push
                        pos[j].x += nx * push; pos[j].y += ny * push
                        let rvx = velocities[j].dx - velocities[i].dx
                        let rvy = velocities[j].dy - velocities[i].dy
                        let rel = rvx * nx + rvy * ny
                        if rel < 0 {
                            let impulse = -rel * 0.6
                            velocities[i].dx -= impulse * nx; velocities[i].dy -= impulse * ny
                            velocities[j].dx += impulse * nx; velocities[j].dy += impulse * ny
                        }
                    }
                }
            }
        }
        // 边界约束：不出原头像排范围，碰边软反弹
        let halfW = item.width / 2, halfH = item.height / 2
        for i in 0..<count {
            if pos[i].x < halfW { pos[i].x = halfW; velocities[i].dx = abs(velocities[i].dx) * 0.45 }
            if pos[i].x > area.width - halfW { pos[i].x = area.width - halfW; velocities[i].dx = -abs(velocities[i].dx) * 0.45 }
            if pos[i].y < halfH { pos[i].y = halfH; velocities[i].dy = abs(velocities[i].dy) * 0.45 }
            if pos[i].y > area.height - halfH { pos[i].y = area.height - halfH; velocities[i].dy = -abs(velocities[i].dy) * 0.45 }
        }
        // ZStack 把每项居中，偏移相对区域中心。
        offsets = (0..<count).map { i in
            CGSize(width: pos[i].x - area.width / 2,
                   height: pos[i].y - anchorY)
        }
    }
}
