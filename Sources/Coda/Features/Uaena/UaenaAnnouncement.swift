import Foundation
import SwiftUI

// 软更新公告弹窗（用户定版 2026-12-16）：只要是更新都有毛玻璃弹窗提示，
// 区别只在强制与否。软更新 = 公告提示，不涉及版本更新、不需重装；
// 大更新/强更新 = 版本更新需重装（见 ReleaseChecker/IOSUpdater）。
// remote-config announcement 远程下发，同一公告 id 只弹一次，
// 拉不到配置不弹不挡使用。

struct UaenaAnnouncement: Decodable, Identifiable, Equatable {
    var id: String
    var title: String
    var body: String
    var url: String?
    var button: String?
}

@MainActor
final class UaenaAnnouncementManager: ObservableObject {
    static let shared = UaenaAnnouncementManager()
    @Published var current: UaenaAnnouncement?
    private static let seenKey = "uaena.announcement.seenIds"

    func apply(_ announcement: UaenaAnnouncement?) {
        guard let announcement,
              !announcement.id.trimmingCharacters(in: .whitespaces).isEmpty,
              !announcement.title.trimmingCharacters(in: .whitespaces).isEmpty,
              !announcement.body.trimmingCharacters(in: .whitespaces).isEmpty
        else { return }
        let seen = Set(UserDefaults.standard.stringArray(forKey: Self.seenKey) ?? [])
        guard !seen.contains(announcement.id), current?.id != announcement.id else { return }
        // 版本更新弹窗在场时不叠公告，下轮远程刷新再弹。
        #if os(iOS)
        guard !IOSUpdater.shared.showSheet else { return }
        #endif
        current = announcement
        RunLog.info(.update, "软更新公告弹窗：\(announcement.id)")
    }

    func dismiss() {
        if let id = current?.id {
            var seen = UserDefaults.standard.stringArray(forKey: Self.seenKey) ?? []
            if !seen.contains(id) { seen.append(id) }
            UserDefaults.standard.set(Array(seen.suffix(50)), forKey: Self.seenKey)
        }
        current = nil
    }
}

/// 公告弹窗宿主：挂在主窗口，毛玻璃卡片，可关闭不重复弹。
struct UaenaAnnouncementHost: View {
    @ObservedObject private var manager = UaenaAnnouncementManager.shared
    @Environment(\.openURL) private var openURL

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .sheet(item: $manager.current) { announcement in
                VStack(spacing: 18) {
                    Image(systemName: "megaphone.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(Theme.accent)
                    Text(announcement.title)
                        .font(Theme.Typography.cardTitle)
                        .multilineTextAlignment(.center)
                    Text(announcement.body)
                        .font(Theme.Typography.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if let urlText = announcement.url, let url = URL(string: urlText) {
                        Button(announcement.button ?? "查看") {
                            manager.dismiss()
                            openURL(url)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accent)
                    }
                    Button("知道了") { manager.dismiss() }
                        .buttonStyle(.plain)
                        .font(Theme.Typography.body.weight(.medium))
                        .foregroundStyle(Theme.accent)
                }
                .padding(Theme.Spacing.largeSection)
                .frame(maxWidth: .infinity)
                .background(.ultraThinMaterial)
                .presentationDetents([.height(340)])
                .onDisappear { manager.dismiss() }
            }
    }
}
