import Foundation
import SwiftUI
import Combine
#if os(iOS)
import UserNotifications
#endif

/// 每日推荐歌曲通知（Uaena 模块）：每天一次本地通知，主推 IU。
/// 推荐池：用户常听里 IU 的歌优先，其次常听其他歌，再次 IU 热门歌单标题池。
/// 点通知进 App 并播放对应歌曲（池内歌直接播，标题池歌搜索后播首个结果）。
/// 权限只在用户在设置里打开开关时请求，不打扰首启。
@MainActor
final class UaenaDailyNotify: NSObject, ObservableObject {
    static let shared = UaenaDailyNotify()

    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            if enabled { requestAndSchedule() } else { cancelAll() }
        }
    }
    @Published var hour: Int {
        didSet {
            UserDefaults.standard.set(hour, forKey: Self.hourKey)
            if enabled { schedule() }
        }
    }
    /// true=固定 IU（只推 IU，默认）；false=随机（全库随机）。
    @Published var fixedIU: Bool {
        didSet {
            UserDefaults.standard.set(fixedIU, forKey: Self.fixedIUKey)
            if enabled { schedule() }
        }
    }
    @Published var minute: Int {
        didSet {
            UserDefaults.standard.set(minute, forKey: Self.minuteKey)
            if enabled { schedule() }
        }
    }

    private static let enabledKey = "uaena.dailyNotify.enabled"
    private static let hourKey = "uaena.dailyNotify.hour"
    private static let minuteKey = "uaena.dailyNotify.minute"
    private static let fixedIUKey = "uaena.dailyNotify.fixedIU"
    private static let poolKey = "uaena.dailyNotify.pool"
    private static let requestID = "uaena.daily.recommend"

    /// IU 热门/代表作标题池（无常听记录时的兜底，点开搜索播放）。
    static let iuTitles = [
        "Love wins all", "Celebrity", "eight", "Blueming", "밤편지",
        "Palette", "봄 사랑 벚꽃 말고", "금요일에 만나요", "너의 의미", "사랑이 지나가면",
        "스물셋", "삐삐", "Love poem", "라일락", "Coin",
        "Holssi", "Shopper", "Strawberry moon", "겨울잠", "마음",
        "이름에게", "Dear Name", "무릎", "소격동", "분홍신",
        "좋은 날", "너랑 나", "하루 끝", "미리 메리 크리스마스", "첫 이별 그날 밤",
    ]

    private var cancellable: AnyCancellable?

    override init() {
        enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        let h = UserDefaults.standard.object(forKey: Self.hourKey) as? Int
        let m = UserDefaults.standard.object(forKey: Self.minuteKey) as? Int
        hour = h ?? 9
        minute = m ?? 0
        fixedIU = UserDefaults.standard.object(forKey: Self.fixedIUKey) as? Bool ?? true
        super.init()
    }

    /// App 启动时调用：记录常听、装通知点击处理、已开启则刷新排期。不请求权限。
    func start() {
        #if os(iOS)
        UNUserNotificationCenter.current().delegate = self
        #endif
        cancellable = PlayerService.shared.$currentTrack
            .compactMap { $0 }
            .removeDuplicates { $0.id == $1.id && $0.name == $1.name }
            .sink { [weak self] track in self?.record(track) }
        if enabled { schedule() }
    }

    // MARK: - 常听池

    private func record(_ track: Track) {
        guard track.directURL == nil else { return } // 相声不进推荐池
        var pool = loadPool()
        pool.removeAll { $0.id == track.id && $0.name == track.name }
        pool.insert(track, at: 0)
        if pool.count > 60 { pool = Array(pool.prefix(60)) }
        if let data = try? JSONEncoder().encode(pool) {
            UserDefaults.standard.set(data, forKey: Self.poolKey)
        }
        if enabled { schedule() } // 池更新后刷新明日推荐
    }

    private func loadPool() -> [Track] {
        guard let data = UserDefaults.standard.data(forKey: Self.poolKey),
              let pool = try? JSONDecoder().decode([Track].self, from: data) else { return [] }
        return pool
    }

    private static func isIU(_ track: Track) -> Bool {
        track.artistNames.contains("IU") || track.artistNames.contains("李知恩") || track.artistNames.contains("아이유")
    }

    /// 按日期种子挑一首：常听 IU > IU 标题池与常听其他混合（IU 为主）。
    private func pickForTomorrow() -> (title: String, artist: String, track: Track?) {
        let pool = loadPool()
        let iuPool = pool.filter(Self.isIU)
        let day = Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0
        if fixedIU {
            // 固定 IU：只推 IU。常听 IU 优先，其次 IU 热门标题池。
            if !iuPool.isEmpty {
                let t = iuPool[day % iuPool.count]
                return (t.name, t.artistNames.isEmpty ? "IU" : t.artistNames, t)
            }
            let title = Self.iuTitles[day % Self.iuTitles.count]
            return (title, "IU", nil)
        }
        // 随机：全库随机（常听池 + IU 标题池一起抽）。
        let total = pool.count + Self.iuTitles.count
        let idx = day % total
        if idx < pool.count {
            let t = pool[idx]
            return (t.name, t.artistNames, t)
        }
        return (Self.iuTitles[idx - pool.count], "IU", nil)
    }

    // MARK: - 排期

    private func requestAndSchedule() {
        #if os(iOS)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] granted, _ in
            Task { @MainActor in
                if granted { self?.schedule() }
            }
        }
        #endif
    }

    private func cancelAll() {
        #if os(iOS)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.requestID])
        #endif
    }

    func schedule() {
        #if os(iOS)
        let pick = pickForTomorrow()
        let content = UNMutableNotificationContent()
        content.title = "今日推荐 · \(pick.title)"
        content.body = pick.artist.isEmpty ? "点开听听这首歌" : "\(pick.artist) — 点开播放"
        content.sound = .default
        var info: [String: Any] = ["uaenaDaily": true, "title": pick.title, "artist": pick.artist]
        if let track = pick.track, let data = try? JSONEncoder().encode(track) {
            info["track"] = data.base64EncodedString()
        }
        content.userInfo = info
        var comps = DateComponents()
        comps.hour = hour
        comps.minute = minute
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
        let request = UNNotificationRequest(identifier: Self.requestID, content: content, trigger: trigger)
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.requestID])
        center.add(request)
        #endif
    }

    // MARK: - 点击播放

    fileprivate func handleTap(userInfo: [AnyHashable: Any]) {
        if let b64 = userInfo["track"] as? String,
           let data = Data(base64Encoded: b64),
           let track = try? JSONDecoder().decode(Track.self, from: data) {
            PlayerService.shared.play(tracks: [track], source: .daily)
            return
        }
        let title = userInfo["title"] as? String ?? ""
        let artist = userInfo["artist"] as? String ?? "IU"
        guard !title.isEmpty else { return }
        Task {
            if let page = try? await MusicLibrary.search("\(artist) \(title)", type: .songs, limit: 10),
               let songs = page.songs, !songs.isEmpty {
                let iu = songs.first { Self.isIU($0) } ?? songs[0]
                PlayerService.shared.play(tracks: songs, source: .daily, startAt: iu)
            }
        }
    }
}

#if os(iOS)
extension UaenaDailyNotify: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        Task { @MainActor in
            if info["uaenaDaily"] as? Bool == true {
                UaenaDailyNotify.shared.handleTap(userInfo: info)
            }
            completionHandler()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
#endif

/// 设置页：每日推荐通知开关与时间。
struct UaenaDailyNotifySettingsView: View {
    @ObservedObject private var notify = UaenaDailyNotify.shared

    var body: some View {
        Form {
            Section {
                Toggle("每日推荐歌曲通知", isOn: $notify.enabled)
                if notify.enabled {
                    Picker("推荐模式", selection: $notify.fixedIU) {
                        Text("固定 IU").tag(true)
                        Text("随机").tag(false)
                    }
                    DatePicker("提醒时间", selection: timeBinding, displayedComponents: .hourAndMinute)
                }
            } footer: {
                Text("每天一次。固定 IU 只推 IU（常听 IU 优先，其次 IU 热门）；随机从常听和 IU 热门里一起抽。点通知直接播放。")
            }
        }
        .navigationTitle("每日推荐")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var timeBinding: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: notify.hour, minute: notify.minute, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                notify.hour = c.hour ?? 9
                notify.minute = c.minute ?? 0
            }
        )
    }
}
