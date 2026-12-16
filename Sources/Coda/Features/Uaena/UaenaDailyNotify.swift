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
public final class UaenaDailyNotify: NSObject, ObservableObject {
    public static let shared = UaenaDailyNotify()

    enum Mode: String { case off, fixedIU, random }
    /// 三选项：固定 IU / 随机 / 关闭。默认关闭，用户自己在设置里开。
    @Published var mode: Mode {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey)
            if mode == .off { cancelAll() } else { requestAndSchedule() }
        }
    }
    var enabled: Bool { mode != .off }
    /// 自定义时间段（分钟数，0..<1440）：段内每天不定时随机推送一次。
    @Published var startMinutes: Int {
        didSet {
            UserDefaults.standard.set(startMinutes, forKey: Self.startKey)
            if enabled { schedule() }
        }
    }
    @Published var endMinutes: Int {
        didSet {
            UserDefaults.standard.set(endMinutes, forKey: Self.endKey)
            if enabled { schedule() }
        }
    }

    private static let modeKey = "uaena.dailyNotify.mode"
    private static let startKey = "uaena.dailyNotify.startMinutes"
    private static let endKey = "uaena.dailyNotify.endMinutes"
    private static let randomDayKey = "uaena.dailyNotify.randomDay"
    private static let randomOffsetKey = "uaena.dailyNotify.randomOffset"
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
        mode = Mode(rawValue: UserDefaults.standard.string(forKey: Self.modeKey) ?? "") ?? .off
        startMinutes = UserDefaults.standard.object(forKey: Self.startKey) as? Int ?? 9 * 60
        endMinutes = UserDefaults.standard.object(forKey: Self.endKey) as? Int ?? 21 * 60
        super.init()
    }

    /// App 启动时调用：记录常听、装通知点击处理、已开启则刷新排期。不请求权限。
    public func start() {
        #if os(iOS)
        UNUserNotificationCenter.current().delegate = self
        #endif
        cancellable = PlayerService.shared.$currentTrack
            .compactMap { $0 }
            .removeDuplicates { $0.id == $1.id && $0.name == $1.name }
            .sink { [weak self] track in self?.record(track) }
        if enabled { schedule() }
        Task { @MainActor in await CustomSourceStore.shared.autoUpdateIfDue() }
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
        if mode == .fixedIU {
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

    /// 灵活文案：歌词句 / 多种句式随机，不固定「今日推荐」模板。
    private func flexibleCopy(title: String, artist: String, lyricLine: String?) -> (String, String) {
        let who = artist.isEmpty ? "Uaena" : artist
        var options: [(String, String)] = [
            ("\(title)", "\(who) 的歌在等你连线"),
            ("分你一半", "\(who) · \(title)，点开一起听"),
            ("\(who) 来电", "正在呼叫你听《\(title)》"),
            ("耳机分你一只", "\(who) 的《\(title)》"),
            ("这首想让你听", "\(who) · \(title)"),
            ("\(title)", "今天的心情是 \(who) 给的"),
            ("循环预定", "\(who) 的《\(title)》值得单曲循环"),
            ("夜晚电台", "\(who) 为你点播《\(title)》"),
        ]
        if let lyricLine, !lyricLine.isEmpty {
            options.append(("「\(lyricLine)」", "\(who) · \(title)"))
            options.append(("\(title)", "「\(lyricLine)」— \(who)"))
        }
        let day = Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0
        return options[abs(day * 31 + title.count) % options.count]
    }

    private func cachedLyricLine(for track: Track?) async -> String? {
        guard let track else { return nil }
        guard let stored = await OfflineMetadataStore.shared.lyrics(trackID: track.id, scope: DownloadManager.scope),
              let raw = stored.response?.lrc?.lyric else { return nil }
        let lines = raw.split(whereSeparator: \.isNewline).map { line -> String in
            var s = String(line)
            while let close = s.firstIndex(of: "]"), s.hasPrefix("[") { s = String(s[s.index(after: close)...]) }
            return s.trimmingCharacters(in: .whitespaces)
        }.filter { $0.count >= 4 && $0.count <= 40 && !$0.contains("作词") && !$0.contains("作曲") }
        guard !lines.isEmpty else { return nil }
        let day = Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0
        return lines[abs(day) % lines.count]
    }

    func schedule() {
        #if os(iOS)
        Task { @MainActor in await self.scheduleAsync() }
        #endif
    }

    private func scheduleAsync() async {
        #if os(iOS)
        let pick = pickForTomorrow()
        let content = UNMutableNotificationContent()
        let copy = flexibleCopy(title: pick.title, artist: pick.artist,
                                lyricLine: await cachedLyricLine(for: pick.track))
        content.title = copy.0
        content.body = copy.1
        // 封面缩略图附件
        if let pic = pick.track?.album.picUrl, let url = URL(string: pic),
           let (data, _) = try? await URLSession.shared.data(from: url), !data.isEmpty {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("uaena-daily-cover.jpg")
            if (try? data.write(to: file)) != nil,
               let attachment = try? UNNotificationAttachment(identifier: "cover", url: file, options: nil) {
                content.attachments = [attachment]
            }
        }
        content.sound = .default
        var info: [String: Any] = ["uaenaDaily": true, "title": pick.title, "artist": pick.artist]
        if let track = pick.track, let data = try? JSONEncoder().encode(track) {
            info["track"] = data.base64EncodedString()
        }
        content.userInfo = info
        let fire = nextRandomFireDate()
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        let request = UNNotificationRequest(identifier: Self.requestID, content: content, trigger: trigger)
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.requestID])
        try? await center.add(request)
        #endif
    }

    /// 段内随机时刻：同一天固定（持久化），跨天重抽；今天时刻已过则排明天。
    private func nextRandomFireDate(now: Date = Date()) -> Date {
        let cal = Calendar.current
        let lo = min(startMinutes, endMinutes), hi = max(startMinutes, endMinutes)
        let span = max(hi - lo, 1)
        func fire(on day: Date) -> Date {
            let dayOrdinal = cal.ordinality(of: .day, in: .era, for: day) ?? 0
            var offset: Int
            if UserDefaults.standard.integer(forKey: Self.randomDayKey) == dayOrdinal,
               let saved = UserDefaults.standard.object(forKey: Self.randomOffsetKey) as? Int,
               saved >= 0, saved < span {
                offset = saved
            } else {
                offset = Int.random(in: 0..<span)
                UserDefaults.standard.set(dayOrdinal, forKey: Self.randomDayKey)
                UserDefaults.standard.set(offset, forKey: Self.randomOffsetKey)
            }
            let minuteOfDay = lo + offset
            return cal.date(bySettingHour: minuteOfDay / 60, minute: minuteOfDay % 60, second: 0, of: day) ?? day
        }
        let today = fire(on: now)
        if today > now { return today }
        let tomorrow = cal.date(byAdding: .day, value: 1, to: now) ?? now
        return fire(on: tomorrow)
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
    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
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

    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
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
                Picker("每日推荐歌曲通知", selection: $notify.mode) {
                    Text("固定 IU").tag(UaenaDailyNotify.Mode.fixedIU)
                    Text("随机").tag(UaenaDailyNotify.Mode.random)
                    Text("关闭").tag(UaenaDailyNotify.Mode.off)
                }
                if notify.mode != .off {
                    DatePicker("开始时间", selection: startBinding, displayedComponents: .hourAndMinute)
                    DatePicker("结束时间", selection: endBinding, displayedComponents: .hourAndMinute)
                }
            } footer: {
                Text("每天在时间段内不定时随机推送一次。固定 IU 只推 IU（常听 IU 优先，其次 IU 热门）；随机从常听和 IU 热门里一起抽。点通知直接播放。")
            }
        }
        .pageFormStyle()
        .navigationTitle("每日推荐")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var startBinding: Binding<Date> { minutesBinding(\.startMinutes) }
    private var endBinding: Binding<Date> { minutesBinding(\.endMinutes) }
    private func minutesBinding(_ keyPath: ReferenceWritableKeyPath<UaenaDailyNotify, Int>) -> Binding<Date> {
        Binding(
            get: {
                let m = notify[keyPath: keyPath]
                return Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                notify[keyPath: keyPath] = (c.hour ?? 9) * 60 + (c.minute ?? 0)
            }
        )
    }
}
