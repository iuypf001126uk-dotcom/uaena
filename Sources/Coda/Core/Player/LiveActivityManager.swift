import Foundation
#if os(iOS) && canImport(ActivityKit)
import ActivityKit
#endif

/// 168：灵动岛 / 锁屏 Live Activity 的 Core 侧管理器。
///
/// 为什么这一版只写管理器、不加扩展 target（defer 原因，2026-12-19 核查）：
/// - `ios/project.yml` 只有 CodaIOS 一个 app target（+ 两个测试 target），
///   仓库里没有任何 WidgetKit/ActivityKit 代码，Info.plist 也没有
///   `NSSupportsLiveActivities`。
/// - CI（`.github/workflows/ios-test-ipa.yml`）直接 build 现成的
///   `ios/CodaIOS.xcworkspace`，不跑 xcodegen；只改 project.yml 不生效，
///   必须同时手改 `project.pbxproj` 加 app-extension target、Embed
///   Foundation Extensions 构建阶段与扩展的 Info.plist。
/// - 双包名构建：iPad 包用 `CODA_BUNDLE_IDENTIFIER=app.uaena.music.ipad`
///   覆盖，扩展包名必须写成 `$(CODA_BUNDLE_IDENTIFIER).liveactivity`
///   才能跟随；写死任一包名都会让另一包的扩展与主 App 不匹配被系统拒装。
/// - 未签名 IPA（`CODE_SIGNING_ALLOWED=NO`）下 appex 能编出来，但用户
///   重签名安装时扩展要单独签名，签名工具对 appex 的处理不一致，
///   有装不上/闪退风险；168 不拿双端交付去赌。
/// 扩展落地时要做的：project.yml + pbxproj 加 `UaenaLiveActivity`
/// app-extension target（包名如上、deployment 16.0、只 iPhone 族也可），
/// 扩展与本文件共用下面 `UaenaNowPlayingAttributes` 的定义（同一份源文件
/// 编进两个 target，或把该结构体抽到共享文件），Info.plist 加
/// `NSSupportsLiveActivities=true`，扩展里用 DynamicIsland 展示
/// 歌名/歌手/封面（coverURLString，扩展内 AsyncImage；无 App Group
/// entitlement 前不要指望共享容器文件）/进度（startedAt + duration
/// 做 timerInterval 进度条，暂停时用 elapsed 静态值）。
/// 然后把 `enabledKey` 默认改开（或设置页接开关），并在
/// `NowPlayingManager.updateMetadata/updateElapsed/clear` 三处调用
/// 本管理器的 `update(_:)` / `end()`（接线点，168 未接，避免无扩展时
/// 白跑；管理器本身在无扩展/未授权/开关关时全部 no-op，不会崩）。
///
/// 设置键（UserDefaults 直读）：`uaena.liveActivity.enabled`，默认关。
@MainActor
final class LiveActivityManager {
    static let shared = LiveActivityManager()
    static let enabledKey = "uaena.liveActivity.enabled"

    /// 喂给管理器的当前播放快照，与 PlayerService 解耦，接线时组装。
    struct Snapshot: Equatable {
        var trackID: Int
        var title: String
        var artist: String
        var coverURLString: String?
        var duration: TimeInterval
        var elapsed: TimeInterval
        var isPlaying: Bool
    }

    private init() {}

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

    /// 系统侧是否允许（用户在设置里关掉 Live Activity 时为 false）。
    var isSupported: Bool {
        #if os(iOS) && canImport(ActivityKit)
        if #available(iOS 16.1, *) { return ActivityAuthorizationInfo().areActivitiesEnabled }
        return false
        #else
        return false
        #endif
    }

    #if os(iOS) && canImport(ActivityKit)
    // Activity 类型 iOS 16.1 才有、部署目标 16.0，存 Any 避开可用性标注，
    // 取用处都在 #available(iOS 16.1, *) 守卫内强转。
    private var activityBox: Any?
    private var lastSnapshot: Snapshot?
    private var lastSentAt: Date?
    #endif

    /// 切歌/播放暂停/进度跳变时调用；同一首歌的每秒进度回调会被节流，
    /// 扩展侧靠 startedAt 自己走进度条，不需要每秒推送。
    func update(_ snapshot: Snapshot) {
        #if os(iOS) && canImport(ActivityKit)
        guard isEnabled, isSupported, #available(iOS 16.1, *) else { return }
        let now = Date()
        if let last = lastSnapshot, let sentAt = lastSentAt,
           last.trackID == snapshot.trackID, last.isPlaying == snapshot.isPlaying,
           last.title == snapshot.title, last.artist == snapshot.artist {
            // 同歌同状态：只有进度与按时间推算的偏差超 2 秒（拖动/卡顿恢复）才重发。
            let projected = last.elapsed + (last.isPlaying ? now.timeIntervalSince(sentAt) : 0)
            guard abs(projected - snapshot.elapsed) > 2 else { return }
        }
        let state = UaenaNowPlayingAttributes.ContentState(
            title: snapshot.title,
            artist: snapshot.artist,
            coverURLString: snapshot.coverURLString,
            duration: max(snapshot.duration, 0),
            elapsed: min(max(snapshot.elapsed, 0), max(snapshot.duration, 0)),
            isPlaying: snapshot.isPlaying,
            startedAt: snapshot.isPlaying ? now.addingTimeInterval(-snapshot.elapsed) : nil,
            updatedAt: now
        )
        lastSnapshot = snapshot
        lastSentAt = now
        if let activity = activityBox as? Activity<UaenaNowPlayingAttributes> {
            Task { await Self.push(state, to: activity) }
        } else {
            do {
                activityBox = try Self.request(state: state)
            } catch {
                // 无扩展 target / 未授权时 request 会抛错：静默降级，不影响播放。
                RunLog.info(.app, "Live Activity 启动失败（无扩展或未授权）：\(error.localizedDescription)")
            }
        }
        #endif
    }

    /// 停止播放/清空队列时调用。
    func end() {
        #if os(iOS) && canImport(ActivityKit)
        lastSnapshot = nil
        lastSentAt = nil
        guard #available(iOS 16.1, *),
              let activity = activityBox as? Activity<UaenaNowPlayingAttributes> else { return }
        activityBox = nil
        Task { await Self.finish(activity) }
        #endif
    }

    #if os(iOS) && canImport(ActivityKit)
    @available(iOS 16.1, *)
    private static func request(state: UaenaNowPlayingAttributes.ContentState) throws -> Activity<UaenaNowPlayingAttributes> {
        let attributes = UaenaNowPlayingAttributes()
        if #available(iOS 16.2, *) {
            return try Activity.request(
                attributes: attributes,
                content: ActivityContent(state: state, staleDate: state.updatedAt.addingTimeInterval(60 * 60)),
                pushType: nil
            )
        }
        return try Activity.request(attributes: attributes, contentState: state, pushType: nil)
    }

    @available(iOS 16.1, *)
    private static func push(_ state: UaenaNowPlayingAttributes.ContentState,
                             to activity: Activity<UaenaNowPlayingAttributes>) async {
        if #available(iOS 16.2, *) {
            await activity.update(ActivityContent(state: state, staleDate: state.updatedAt.addingTimeInterval(60 * 60)))
        } else {
            await activity.update(using: state)
        }
    }

    @available(iOS 16.1, *)
    private static func finish(_ activity: Activity<UaenaNowPlayingAttributes>) async {
        if #available(iOS 16.2, *) {
            await activity.end(nil, dismissalPolicy: .immediate)
        } else {
            await activity.end(dismissalPolicy: .immediate)
        }
    }
    #endif
}

#if os(iOS) && canImport(ActivityKit)
/// 与未来扩展 target 共用的属性定义（见文件头说明）。
/// ContentState 有 4KB 上限：只放文字与封面 URL，不放图片数据。
@available(iOS 16.1, *)
struct UaenaNowPlayingAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var artist: String
        var coverURLString: String?
        var duration: TimeInterval
        var elapsed: TimeInterval
        var isPlaying: Bool
        /// 播放中时 = updatedAt - elapsed，扩展侧据此做自走进度；
        /// 暂停时为 nil，扩展显示 elapsed 静态进度。
        var startedAt: Date?
        var updatedAt: Date
    }
}
#endif
