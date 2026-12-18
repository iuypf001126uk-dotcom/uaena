import Foundation

/// 168：退出某平台账号后清掉它在本机留下的痕迹。
///
/// 现状核查（2026-12-19）：当前账号退出走 `AccountStore.logout`，已清
/// 凭据、账号快照、`LibraryPlaylistsCache`，并经
/// `PlayerService.resetForMusicAccountChange` 整队清空；非当前账号在
/// `MusicAccountManager.remove` 里只删保存的账号（必要时清会话），
/// 它的待播歌曲、访客开关与聚合资料库都还在，退出后仍会以访客身份
/// 出现在浏览与音源竞速里。本文件补齐这一段，不改 AccountStore /
/// PlayerService，只用它们的公开接口。
///
/// 音源侧现状：`AudioSourceResolver.enabledPlatforms` 取
/// `AggregateMode.browsingProviders`（已启用且已登录，或被用户手动
/// 打开的访客平台）。没登录又没开访客的平台本来就不当音源；缺口是
/// 退出后访客开关残留——下面在该平台无剩余账号时关掉访客并停用，
/// 它随即退出 `browsingProviders`，不再被当音源。重新登录时
/// `MusicAccountManager.addAccount` 会把首个账号的平台重新启用。
@MainActor
enum LogoutCleanup {
    /// UserDefaults 直读开关（设置页接线时用同一键名）；未写过默认开。
    static let enabledKey = "uaena.logoutCleanup.enabled"
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    struct Report: Equatable {
        var provider: MusicProvider
        /// 该平台是否还有别的已保存账号（有则只清被移除账号的资料库缓存）。
        var stillHasAccount: Bool
        var removedUpcomingTracks: Int
        var disabledGuestBrowsing: Bool
        var disabledProvider: Bool
    }

    /// 纯函数版队列清理：从待播列表里挑出属于 `provider` 的行下标
    /// （降序，可直接逐个喂给 `PlayerService.removeUpcoming(at:matching:)`，
    /// 降序保证前面的下标不被后面的移除影响）。当前正在播的那首不在
    /// 待播列表里，不会被打断；它播完后该平台已停用，不会再被当音源。
    nonisolated static func upcomingRemovalIndices(upcoming: [Track], provider: MusicProvider) -> [Int] {
        upcoming.indices.filter { upcoming[$0].provider == provider }.sorted(by: >)
    }

    /// 账号移除成功后调用（调用侧：`MusicAccountsSection` 的移除确认；
    /// 同步移除路径 `MusicAccountManager.removeSynced` 未接线，见报告）。
    @discardableResult
    static func afterAccountRemoved(provider: MusicProvider, userID: String) async -> Report {
        let stillHasAccount = MusicAccountManager.shared.accounts.contains { $0.provider == provider }
        var report = Report(provider: provider, stillHasAccount: stillHasAccount,
                            removedUpcomingTracks: 0, disabledGuestBrowsing: false,
                            disabledProvider: false)
        guard isEnabled else { return report }

        // 被移除账号的资料库缓存（当前账号路径已清过，重复清无害）。
        LibraryPlaylistsCache.shared.clear(provider: provider, userID: userID)

        guard !stillHasAccount else {
            RunLog.info(.account, "退出 \(provider.name) 账号：该平台仍有其他账号，只清该账号缓存")
            return report
        }

        // 待播队列里该平台的歌逐行移除（公开接口，不改 PlayerService）。
        let player = PlayerService.shared
        let upcoming = player.upcomingTracks
        for index in upcomingRemovalIndices(upcoming: upcoming, provider: provider) {
            guard player.upcomingTracks.indices.contains(index),
                  player.upcomingTracks[index].id == upcoming[index].id else { continue }
            player.removeUpcoming(at: index, matching: upcoming[index].id)
            report.removedUpcomingTracks += 1
        }

        // 搜索/音源会话痕迹：失败记忆里该平台的“无此歌”结论随账号一起失效。
        // 搜索历史是全平台共用的一份，不随单个平台退出删除（会误删其他平台的）。
        if let sourceID = AudioSourceID(platform: provider) {
            await AudioSourceFailureMemory.shared.remove(source: sourceID)
        }

        // 关访客 + 停用：聚合资料库被清（setEnabled(false) 内部处理），
        // 且退出 browsingProviders，不再当音源、不再出现在聚合浏览/搜索。
        let aggregate = AggregateMode.shared
        if aggregate.isUsingGuest(provider) {
            aggregate.toggleGuest(provider)
            report.disabledGuestBrowsing = true
        }
        if aggregate.isEnabled(provider) {
            aggregate.setEnabled(false, provider: provider)
            report.disabledProvider = true
        }

        RunLog.info(.account, "退出 \(provider.name) 后清理：待播移除 \(report.removedUpcomingTracks) 首，"
            + "访客浏览\(report.disabledGuestBrowsing ? "已关" : "本就未开")，平台\(report.disabledProvider ? "已停用" : "本就停用")")
        return report
    }
}
