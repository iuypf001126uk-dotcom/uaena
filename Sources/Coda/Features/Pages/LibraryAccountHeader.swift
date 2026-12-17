import SwiftUI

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

    private var avatarRow: some View {
        let count = max(selectedProviders.count, 1)
        let available = width > 0 ? width : 360
        let itemWidth = min(88, max(62, (available - CGFloat(count - 1) * 12) / CGFloat(count)))
        let side = min(72, max(52, itemWidth - 14))
        return HStack(alignment: .top, spacing: 12) {
            Spacer(minLength: 0)
            ForEach(selectedProviders, id: \.self) { provider in
                avatarItem(provider, side: side, itemWidth: itemWidth)
            }
            Spacer(minLength: 0)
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

    /// 功能入口排在头像排下方：云盘/最近/下载 + 更多里的全部入口
    /// 一并平铺，图标+文字胶囊，窄屏 4 列、宽屏一排，不挤歌单区。
    private var functionGrid: some View {
        let columns = width >= 600 ? 7 : 4
        return LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columns),
            spacing: 10
        ) {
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
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .semibold))
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .libraryGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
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
