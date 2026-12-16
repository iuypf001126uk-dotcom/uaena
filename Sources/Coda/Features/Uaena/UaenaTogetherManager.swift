import Combine
import Foundation
#if os(iOS)
import UIKit
#endif

// Uaena 独有功能：一起听（插件模式，可开关、可远程关）。
// 中继协议见 ~/workspace/uaena-together-relay/PROTOCOL.md：只同步歌曲标识
// （平台+ID+歌名歌手封面）、队列、播放状态、位置与时间戳；各端用自己账号
// 本地解析播放，不传音频、不传 Cookie、不传登录态。
// 异常隔离：一起听任何失败只影响本页提示，绝不拖核心播放/导航/返回。

// MARK: - 线上模型

struct TogetherWireTrack: Codable, Hashable, Identifiable {
    var platform: String
    var id: String
    var title: String
    var artist: String
    var cover: String?
    var durationSec: Double?
    var album: String?

    var identity: String { "\(platform):\(id)" }
    var coverURL: URL? { cover.flatMap { $0.isEmpty ? nil : URL(string: $0) } }

    init(track: Track) {
        platform = track.provider.rawValue
        id = track.platformSong?.platformHandle ?? String(track.id)
        title = track.name
        artist = track.artistNames
        cover = track.album.picUrl ?? track.platformSong?.coverURL?.absoluteString
        durationSec = track.duration > 0 ? track.duration : nil
        album = track.album.name.isEmpty ? nil : track.album.name
    }

    /// 用本机账号解析同一首歌：按平台句柄重建 ProviderSong 并注册进目录，
    /// 播放走原有解析链路（聚合源/插件），不绕过任何平台规则。
    @MainActor
    func localTrack() -> Track? {
        guard let provider = MusicProvider(rawValue: platform) else { return nil }
        let catalogID = PlatformCatalogStore.identifier(provider: provider, kind: "song", value: id)
        let song: ProviderSong
        switch provider {
        case .netease:
            song = ProviderSong(id: Int(id) ?? catalogID, name: title, artists: artist,
                                album: album ?? "", coverURL: coverURL,
                                duration: durationSec ?? 0, source: .netease)
        case .qq:
            song = ProviderSong(id: catalogID, name: title, artists: artist,
                                album: album ?? "", coverURL: coverURL,
                                duration: durationSec ?? 0, source: .qq, qqMid: id)
        case .kugou:
            song = ProviderSong(id: catalogID, name: title, artists: artist,
                                album: album ?? "", coverURL: coverURL,
                                duration: durationSec ?? 0, source: .kugou, kugouHash: id)
        case .qishui:
            song = ProviderSong(id: catalogID, name: title, artists: artist,
                                album: album ?? "", coverURL: coverURL,
                                duration: durationSec ?? 0, source: .qishui,
                                qishui: QishuiTrackReference(trackID: id))
        case .bodian:
            song = ProviderSong(id: catalogID, name: title, artists: artist,
                                album: album ?? "", coverURL: coverURL,
                                duration: durationSec ?? 0, source: .bodian,
                                bodian: BodianTrackReference(musicID: id))
        default:
            song = ProviderSong(id: catalogID, name: title, artists: artist,
                                album: album ?? "", coverURL: coverURL,
                                duration: durationSec ?? 0, source: provider)
        }
        return try? PlatformCatalogStore.shared.register(song)
    }
}

struct TogetherMember: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var joinedAt: Double?
    var isHost: Bool?
}

struct TogetherRoomState: Codable {
    var track: TogetherWireTrack?
    var queue: [TogetherWireTrack]?
    var queueIndex: Int?
    var playing: Bool?
    var positionSec: Double?
    var updatedAtMs: Double?
    var seq: Int?
    var updatedBy: String?
}

private struct TogetherEnvelope: Decodable {
    var type: String
    var room: String?
    var you: TogetherMember?
    var hostId: String?
    var members: [TogetherMember]?
    var state: TogetherRoomState?
    var action: String?
    var origin: String?
    var event: String?
    var memberId: String?
    var clientTs: Double?
    var serverTs: Double?
    var code: String?
    var by: String?
}

// MARK: - 管理器

@MainActor
final class UaenaTogetherManager: ObservableObject {
    static let shared = UaenaTogetherManager()

    enum Phase: Equatable {
        case idle            // 未进房
        case connecting      // 建房/加入中
        case inRoom          // 已进房
        case reconnecting    // 断线重连中
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var roomCode: String?
    @Published private(set) var members: [TogetherMember] = []
    @Published private(set) var hostId: String?
    @Published private(set) var myId: String?
    @Published private(set) var roomState: TogetherRoomState?
    @Published private(set) var statusText: String?
    /// 远程开关：remote-config together.enabled=false 时入口隐藏、已进房断开。
    @Published private(set) var remoteEnabled = true
    @Published private(set) var baseURL = UaenaTogetherManager.defaultBaseURL

    static let defaultBaseURL = "https://i.zxcvbnm123.kdns.fr/together"

    var isHost: Bool { myId != nil && myId == hostId }
    var inRoom: Bool { phase == .inRoom || phase == .reconnecting }

    private var socket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var nickname = "Uaena"
    private var clockOffsetMs: Double = 0
    private var bestRoundTripMs: Double = .greatestFiniteMagnitude
    private var lastAppliedSeq = -1
    /// 应用远程状态期间抑制本地回声广播。
    private var applyingRemoteUntil = Date.distantPast
    private var cancellables: Set<AnyCancellable> = []
    private var lastBroadcastTrackIdentity: String?
    private var lastBroadcastPlaying: Bool?
    private var driftCheckTask: Task<Void, Never>?
    private var wantConnected = false
    /// 重连状态机：同一时刻只有一个重连任务，次数只在进房成功后清零，
    /// 失败不再重置计数（146 的 bug：每次失败都重启任务，永远是第 1 次）。
    private var reconnectAttempt = 0
    private var socketGeneration = 0
    private var failedGeneration = -1
    private var sendFailureLoggedGeneration = -1
    private var lastMessageAt = Date.distantPast

    private init() {
        observeLocalPlayer()
        observeForeground()
    }

    /// 回前台探活：iOS 后台会杀掉 WebSocket（146 真机：后台 32 秒回前台
    /// 连接已 abort）。发 ping，2.5 秒没收到任何消息就主动重连同一房间。
    private func observeForeground() {
        #if os(iOS)
        NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.probeConnectionOnForeground() }
            }
            .store(in: &cancellables)
        #endif
    }

    private func probeConnectionOnForeground() {
        guard wantConnected, phase == .inRoom else { return }
        let probeStart = Date()
        sendPing()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard let self, self.wantConnected, self.phase == .inRoom,
                  self.lastMessageAt < probeStart else { return }
            RunLog.warning(.app, "一起听回前台探活无响应，主动重连")
            self.socket?.cancel(with: .goingAway, reason: nil)
            self.scheduleReconnect()
        }
    }

    // MARK: 远程配置

    func applyRemoteConfig(enabled: Bool?, baseUrl: String?) {
        if let baseUrl, !baseUrl.isEmpty, URL(string: baseUrl) != nil {
            baseURL = baseUrl.hasSuffix("/") ? String(baseUrl.dropLast()) : baseUrl
        }
        if let enabled, enabled != remoteEnabled {
            remoteEnabled = enabled
            if !enabled, inRoom {
                leaveRoom(reason: "一起听已被远程关闭")
            }
        }
    }

    // MARK: 建房 / 加入 / 离开

    func createRoom(nickname: String) {
        guard phase == .idle else { return }
        self.nickname = Self.cleanNickname(nickname)
        phase = .connecting
        statusText = "正在建房…"
        RunLog.info(.app, "一起听建房请求发送")
        Task { [weak self] in
            guard let self else { return }
            do {
                guard let roomsURL = URL(string: "\(self.baseURL)/rooms") else {
                    throw URLError(.badURL)
                }
                var request = URLRequest(url: roomsURL)
                request.httpMethod = "POST"
                request.timeoutInterval = 12
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 201,
                      let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let code = object["code"] as? String, !code.isEmpty
                else { throw URLError(.badServerResponse) }
                RunLog.info(.app, "一起听建房响应成功，房间 \(code.uppercased())，开始连接")
                self.connect(code: code.uppercased())
            } catch {
                self.phase = .idle
                self.statusText = "建房失败，连不上一起听中继，稍后再试"
                RunLog.warning(.app, "一起听建房失败：\(error.localizedDescription)")
            }
        }
    }

    func joinRoom(code rawCode: String, nickname: String) {
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard phase == .idle, code.count == 6 else {
            statusText = "房间码是 6 位字母数字，检查一下再加入"
            return
        }
        self.nickname = Self.cleanNickname(nickname)
        phase = .connecting
        statusText = "正在加入房间 \(code)…"
        RunLog.info(.app, "一起听加入请求，房间 \(code)")
        connect(code: code)
    }

    func leaveRoom(reason: String? = nil) {
        wantConnected = false
        // 先把 leave 发出去再断开：服务端收到主动 leave 才立即解散房间，
        // 非主动断线则保留房间 30 分钟供重连。立即 cancel 会把 leave 吞掉。
        if let socket {
            send(["type": "leave"])
            Task { [socket] in
                try? await Task.sleep(nanoseconds: 350_000_000)
                socket.cancel(with: .goingAway, reason: nil)
            }
        }
        teardownSocket(cancelSocket: false)
        phase = .idle
        roomCode = nil
        members = []
        hostId = nil
        myId = nil
        roomState = nil
        lastAppliedSeq = -1
        lastBroadcastTrackIdentity = nil
        lastBroadcastPlaying = nil
        statusText = reason
        RunLog.info(.app, "一起听离开房间\(reason.map { "：\($0)" } ?? "")")
    }

    func dissolveRoom() {
        guard isHost else { return }
        send(["type": "dissolve"])
    }

    private func connect(code: String) {
        wantConnected = true
        roomCode = code
        let wsBase = baseURL.replacingOccurrences(of: "https://", with: "wss://")
            .replacingOccurrences(of: "http://", with: "ws://")
        var components = URLComponents(string: "\(wsBase)/rooms/\(code)/ws")
        components?.queryItems = [URLQueryItem(name: "name", value: nickname)]
        guard let url = components?.url else {
            phase = .idle
            statusText = "一起听地址不对，稍后再试"
            return
        }
        RunLog.info(.app, "一起听 WebSocket 连接中，房间 \(code)")
        let task = URLSession.shared.webSocketTask(with: url)
        socket = task
        socketGeneration += 1
        task.resume()
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in await self?.receiveLoop(task: task) }
        // 心跳/漂移检查等 welcome 到达再启动，避免握手失败时 ping 刷屏发送失败。
    }

    private func teardownSocket(cancelSocket: Bool = true) {
        receiveTask?.cancel(); receiveTask = nil
        heartbeatTask?.cancel(); heartbeatTask = nil
        reconnectTask?.cancel(); reconnectTask = nil
        reconnectAttempt = 0
        driftCheckTask?.cancel(); driftCheckTask = nil
        if cancelSocket { socket?.cancel(with: .goingAway, reason: nil) }
        socket = nil
    }

    private func scheduleReconnect() {
        guard wantConnected, let code = roomCode, phase != .idle else { return }
        // 已有重连任务在跑就不再重启：146 每次失败都取消旧任务重开，
        // 次数永远显示第 1 次且无限循环。
        guard reconnectTask == nil else { return }
        phase = .reconnecting
        statusText = "连接断了，正在重连…"
        reconnectTask = Task { [weak self] in
            while let self, self.wantConnected, self.reconnectAttempt < 10 {
                self.reconnectAttempt += 1
                let attempt = self.reconnectAttempt
                let backoff = min(Double(attempt), 5.0) * 1.2
                try? await Task.sleep(nanoseconds: UInt64(backoff * 1_000_000_000))
                guard !Task.isCancelled, self.wantConnected else { return }
                RunLog.info(.app, "一起听重连第 \(attempt) 次（房间 \(code)）")
                self.statusText = "连接断了，正在重连（第 \(attempt) 次）…"
                let generationBefore = self.socketGeneration
                self.connect(code: code)
                // 等 welcome（phase 变 inRoom 并清掉本任务）或这次连接失败，
                // 最多等 6 秒；失败由本循环继续下一次，不另起任务。
                for _ in 0..<24 {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    if Task.isCancelled || !self.wantConnected { return }
                    if self.phase == .inRoom { return }
                    if self.failedGeneration > generationBefore { break }
                }
                if self.phase == .inRoom { return }
                self.socket?.cancel(with: .goingAway, reason: nil)
            }
            guard let self, self.wantConnected else { return }
            self.reconnectTask = nil
            self.leaveRoom(reason: "重连不上，房间可能已解散，重新建房或加入")
        }
    }

    // MARK: 收发

    private func receiveLoop(task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                let text: String?
                switch message {
                case .string(let value): text = value
                case .data(let data): text = String(data: data, encoding: .utf8)
                @unknown default: text = nil
                }
                if let text, let data = text.data(using: .utf8) {
                    if let envelope = try? JSONDecoder().decode(TogetherEnvelope.self, from: data) {
                        handle(envelope)
                    } else {
                        RunLog.warning(.app, "一起听消息解码失败，已忽略（\(data.count) 字节）")
                    }
                }
            } catch {
                guard !Task.isCancelled, socket === task else { return }
                failedGeneration = socketGeneration
                RunLog.warning(.app, "一起听连接断开：\(error.localizedDescription)")
                if phase == .connecting {
                    phase = .idle
                    roomCode = nil
                    statusText = "加入失败，房间不存在或已满，检查房间码"
                    wantConnected = false
                    teardownSocket()
                } else if phase == .reconnecting {
                    // 重连循环自己继续下一次，不在这里另起任务重置计数。
                } else if wantConnected {
                    scheduleReconnect()
                }
                return
            }
        }
    }

    private func send(_ object: [String: Any]) {
        // 重连期间控制消息直接丢弃（重连成功后 welcome 全量状态对齐），
        // 避免对死连接反复发送刷屏；leave 例外。
        if phase == .reconnecting, (object["type"] as? String) != "leave" { return }
        guard let socket,
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return }
        let generation = socketGeneration
        socket.send(.string(text)) { [weak self] error in
            guard let error else { return }
            Task { @MainActor [weak self] in
                guard let self, self.sendFailureLoggedGeneration != generation else { return }
                self.sendFailureLoggedGeneration = generation
                RunLog.warning(.app, "一起听发送失败：\(error.localizedDescription)")
            }
        }
    }

    private func sendControl(_ action: String, extra: [String: Any] = [:]) {
        guard inRoom else { return }
        var object: [String: Any] = ["type": "control", "action": action]
        for (key, value) in extra { object[key] = value }
        send(object)
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            // 连上先连发对时，之后每 25 秒心跳顺便刷新时钟偏差。
            for _ in 0..<4 {
                guard !Task.isCancelled, let self else { return }
                self.sendPing()
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                guard !Task.isCancelled, let self else { return }
                self.sendPing()
            }
        }
    }

    private func sendPing() {
        send(["type": "ping", "clientTs": Date().timeIntervalSince1970 * 1000])
    }

    // MARK: 消息处理

    private func handle(_ envelope: TogetherEnvelope) {
        lastMessageAt = Date()
        switch envelope.type {
        case "welcome":
            myId = envelope.you?.id
            hostId = envelope.hostId
            members = envelope.members ?? []
            roomCode = envelope.room ?? roomCode
            phase = .inRoom
            reconnectTask?.cancel()
            reconnectTask = nil
            reconnectAttempt = 0
            startHeartbeat()
            startDriftCheck()
            statusText = isHost ? "房间已建好，把房间码发给对方" : "已加入房间，一起听"
            bestRoundTripMs = .greatestFiniteMagnitude
            RunLog.info(.app, "一起听 welcome 到达，房间 \(roomCode ?? "?")，成员 \(members.count)，房主=\(isHost)，带状态=\(envelope.state != nil)")
            RunLog.info(.app, "一起听进房 \(roomCode ?? "?")，成员 \(members.count)，房主=\(isHost)")
            if let state = envelope.state { applyRemoteState(state, origin: nil, force: true) }
            RunLog.info(.app, "一起听进房后处理完成")
        case "state":
            if let state = envelope.state {
                applyRemoteState(state, origin: envelope.origin, force: false)
            }
        case "presence":
            RunLog.info(.app, "一起听成员变化 event=\(envelope.event ?? "?")，成员 \(envelope.members?.count ?? members.count)")
            members = envelope.members ?? members
            hostId = envelope.hostId ?? hostId
            if envelope.event == "host_changed" {
                statusText = isHost ? "房主已移交给你" : "房主已变更"
                RunLog.info(.app, "一起听房主移交，新房主=\(hostId ?? "?")")
            } else if envelope.event == "join" {
                statusText = "有人加入了房间"
            } else if envelope.event == "leave" {
                statusText = "有人离开了房间"
            }
        case "pong":
            if let clientTs = envelope.clientTs, let serverTs = envelope.serverTs {
                let nowMs = Date().timeIntervalSince1970 * 1000
                let roundTrip = nowMs - clientTs
                if roundTrip >= 0, roundTrip < bestRoundTripMs {
                    bestRoundTripMs = roundTrip
                    clockOffsetMs = serverTs - (clientTs + nowMs) / 2
                }
            }
        case "dissolved":
            leaveRoom(reason: "房主已解散房间")
        case "error":
            RunLog.warning(.app, "一起听中继报错：\(envelope.code ?? "unknown")")
            if envelope.code == "room_full" {
                statusText = "房间满了（最多 8 人）"
            }
        default:
            break
        }
    }

    // MARK: 远程状态 -> 本地播放

    private func targetPosition(of state: TogetherRoomState) -> Double {
        let base = state.positionSec ?? 0
        guard state.playing == true, let updatedAtMs = state.updatedAtMs else { return base }
        let serverNowMs = Date().timeIntervalSince1970 * 1000 + clockOffsetMs
        return max(0, base + (serverNowMs - updatedAtMs) / 1000)
    }

    private func applyRemoteState(_ state: TogetherRoomState, origin: String?, force: Bool) {
        let isOwnEcho = origin != nil && origin == myId
        RunLog.info(.app, "一起听应用远程状态 seq=\(state.seq ?? -1) force=\(force) 歌=\(state.track?.title ?? "无") playing=\(state.playing ?? false) 来源=\(isOwnEcho ? "自己" : "对方")")
        roomState = state
        if let seq = state.seq {
            guard force || seq > lastAppliedSeq else { return }
            lastAppliedSeq = seq
        }
        // 自己发出的控制回声：本地已先行执行（切歌/暂停/seek 都先行），
        // 同一首歌只更新房间状态、不重复 seek。151 修：此前无条件 return，
        // 下一首/点队列只发控制靠回声切歌，结果本地永远不切、房间状态
        // 独自往前走，悬浮窗显示的歌与实际播放对不上。现在本地先行切，
        // 回声与本地不一致时兜底切过去；但比最近一次广播更旧的回声
        // （快速连切时迟到的）不许把新歌覆盖回去。
        if isOwnEcho, !force {
            let localIdentity = PlayerService.shared.currentTrack.map { TogetherWireTrack(track: $0).identity }
            guard let wire = state.track, wire.identity != localIdentity else { return }
            if let last = lastBroadcastTrackIdentity, last != wire.identity { return }
        }

        applyingRemoteUntil = Date().addingTimeInterval(2.5)
        let player = PlayerService.shared
        let target = targetPosition(of: state)

        if let wire = state.track {
            let currentIdentity = player.currentTrack.map { TogetherWireTrack(track: $0).identity }
            if currentIdentity != wire.identity {
                let queueWires = (state.queue?.isEmpty == false) ? (state.queue ?? [wire]) : [wire]
                let localQueue = queueWires.compactMap { $0.localTrack() }
                if let start = localQueue.first(where: { TogetherWireTrack(track: $0).identity == wire.identity })
                    ?? wire.localTrack() {
                    let tracks = localQueue.isEmpty ? [start] : localQueue
                    player.play(tracks: tracks, source: .none, startAt: start)
                    RunLog.info(.app, "一起听切歌：\(wire.title)（\(wire.platform)）")
                    if target > 1.5 {
                        // 等解析起播后对齐位置；失败也不影响房间状态。
                        Task { [weak self] in
                            try? await Task.sleep(nanoseconds: 1_200_000_000)
                            guard let self, self.inRoom else { return }
                            self.alignPosition(to: self.roomState.map { self.targetPosition(of: $0) } ?? target)
                        }
                    }
                } else {
                    statusText = "这首歌本机解析不了（\(wire.title)），房间状态不受影响"
                    RunLog.warning(.app, "一起听本地解析失败：\(wire.platform):\(wire.id) \(wire.title)")
                    return
                }
            } else {
                alignPosition(to: target)
            }
        }

        if state.playing == true, !player.isPlaying, player.currentTrack != nil {
            player.togglePlayPause()
        } else if state.playing == false, player.isPlaying {
            player.pause()
        }
        lastBroadcastPlaying = state.playing
        if let wire = state.track { lastBroadcastTrackIdentity = wire.identity }
    }

    private func alignPosition(to target: Double) {
        let player = PlayerService.shared
        guard player.currentTrack != nil, target.isFinite else { return }
        let drift = abs(player.progress - target)
        if drift > 1.0 {
            applyingRemoteUntil = Date().addingTimeInterval(2.5)
            player.seek(to: target)
        }
    }

    /// 播放中周期查漂移，超 1.2 秒拉回（目标同步误差 <500ms 的兜底）。
    private func startDriftCheck() {
        driftCheckTask?.cancel()
        driftCheckTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled, let self, self.phase == .inRoom,
                      let state = self.roomState, state.playing == true,
                      PlayerService.shared.isPlaying,
                      // 只校准同一首歌：房间状态与本地不一致时绝不 seek
                      // 本地正在播的歌（151 前会把进度反复拽回开头）。
                      let wire = state.track,
                      PlayerService.shared.currentTrack.map({ TogetherWireTrack(track: $0).identity }) == wire.identity
                else { continue }
                let target = self.targetPosition(of: state)
                if abs(PlayerService.shared.progress - target) > 1.2 {
                    self.alignPosition(to: target)
                }
            }
        }
    }

    // MARK: 本地操作 -> 广播

    private func observeLocalPlayer() {
        let player = PlayerService.shared
        player.$currentTrack
            .dropFirst()
            .sink { [weak self] track in
                guard let self, self.phase == .inRoom, let track,
                      Date() > self.applyingRemoteUntil else { return }
                let wire = TogetherWireTrack(track: track)
                guard wire.identity != self.lastBroadcastTrackIdentity else { return }
                self.lastBroadcastTrackIdentity = wire.identity
                // 延后一小步再广播：$currentTrack 触发时 progress 还没
                // 更新成新歌的（恢复播放 resumeAt=113 时旧代码写死
                // positionSec=0，漂移校准把进度拽回 1 秒）。等 progress
                // 落定后带真实位置/播放状态发；期间又切歌则放弃旧广播。
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    guard let self, self.phase == .inRoom,
                          player.currentTrack.map({ TogetherWireTrack(track: $0).identity }) == wire.identity,
                          Date() > self.applyingRemoteUntil else { return }
                    self.lastBroadcastPlaying = player.isPlaying
                    let queue = Array(player.activeQueue.prefix(200)).map { TogetherWireTrack(track: $0) }
                    self.sendControl("set_track", extra: [
                        "track": Self.jsonObject(wire),
                        "queue": queue.map { Self.jsonObject($0) },
                        "positionSec": player.progress,
                        "playing": player.isPlaying,
                    ])
                    RunLog.info(.app, "一起听广播切歌：\(wire.title) at=\(Int(player.progress))")
                }
            }
            .store(in: &cancellables)

        player.$isPlaying
            .dropFirst()
            .sink { [weak self] playing in
                guard let self, self.phase == .inRoom,
                      Date() > self.applyingRemoteUntil,
                      self.lastBroadcastPlaying != playing,
                      player.currentTrack != nil else { return }
                self.lastBroadcastPlaying = playing
                self.sendControl(playing ? "play" : "pause",
                                 extra: ["positionSec": player.progress])
                RunLog.info(.app, "一起听广播\(playing ? "播放" : "暂停") at=\(Int(player.progress))")
            }
            .store(in: &cancellables)
    }

    // MARK: 页面操作（双方都可）

    func togglePlayPause() {
        let player = PlayerService.shared
        guard inRoom, player.currentTrack != nil else {
            if inRoom { statusText = "先点一首歌，大家一起听" }
            return
        }
        // 本地先行，观察器广播；回声由 origin 识别不重复执行。
        player.togglePlayPause()
    }

    /// 本地先行切到房间队列的某一首，再广播控制；回声回来时本地已是
    /// 这首，不再靠回声切歌（151 修悬浮窗与实际播放对不上）。
    /// 本地解析不了时仍发控制，对方照常切，房间状态不受影响。
    private func playQueueLocally(index: Int) {
        guard let queue = roomState?.queue, queue.indices.contains(index) else { return }
        let wire = queue[index]
        lastBroadcastTrackIdentity = wire.identity
        lastBroadcastPlaying = true
        applyingRemoteUntil = Date().addingTimeInterval(2.5)
        let localQueue = queue.compactMap { $0.localTrack() }
        if let start = localQueue.first(where: { TogetherWireTrack(track: $0).identity == wire.identity })
            ?? wire.localTrack() {
            PlayerService.shared.play(tracks: localQueue.isEmpty ? [start] : localQueue,
                                      source: .none, startAt: start)
            RunLog.info(.app, "一起听本地切歌：\(wire.title)（队列第 \(index + 1) 首）")
        } else {
            RunLog.warning(.app, "一起听本地解析失败：\(wire.platform):\(wire.id) \(wire.title)")
        }
    }

    /// 当前歌在房间队列中的位置（以本地实际播放为准，找不到用房间索引）。
    private var currentQueueIndex: Int {
        if let queue = roomState?.queue,
           let local = PlayerService.shared.currentTrack {
            let identity = TogetherWireTrack(track: local).identity
            if let idx = queue.firstIndex(where: { $0.identity == identity }) { return idx }
        }
        return roomState?.queueIndex ?? -1
    }

    func next() {
        guard inRoom else { return }
        let queue = roomState?.queue ?? []
        let idx = currentQueueIndex + 1
        if queue.indices.contains(idx) {
            playQueueLocally(index: idx)
        } else if queue.isEmpty {
            // 房间还没队列（本地在播未同步）：直接切本地下一首，
            // 观察器会把新歌广播给全房。
            PlayerService.shared.next()
            return
        }
        sendControl("next")
    }

    func previous() {
        guard inRoom else { return }
        let queue = roomState?.queue ?? []
        let idx = currentQueueIndex - 1
        if queue.indices.contains(idx) {
            playQueueLocally(index: idx)
        } else if queue.isEmpty {
            PlayerService.shared.previous()
            return
        }
        sendControl("prev")
    }

    func seek(to seconds: Double) {
        guard inRoom else { return }
        applyingRemoteUntil = Date().addingTimeInterval(2.5)
        PlayerService.shared.seek(to: seconds)
        sendControl("seek", extra: ["positionSec": seconds])
    }

    /// 点歌：加进队列尾（下一首自动接）；队列为空则直接播放。
    func enqueue(_ track: Track, playNow: Bool) {
        guard inRoom else { return }
        let wire = TogetherWireTrack(track: track)
        var queue = roomState?.queue ?? []
        if playNow || queue.isEmpty || roomState?.track == nil {
            if !queue.contains(where: { $0.identity == wire.identity }) {
                queue.append(wire)
            }
            // 本地先行立即播，不等回声（回声只更新房间状态）。
            lastBroadcastTrackIdentity = wire.identity
            lastBroadcastPlaying = true
            applyingRemoteUntil = Date().addingTimeInterval(2.5)
            let localQueue = queue.compactMap { $0.localTrack() }
            let start = localQueue.first(where: { TogetherWireTrack(track: $0).identity == wire.identity }) ?? track
            PlayerService.shared.play(tracks: localQueue.isEmpty ? [start] : localQueue,
                                      source: .none, startAt: start)
            sendControl("set_track", extra: [
                "track": Self.jsonObject(wire),
                "queue": queue.map { Self.jsonObject($0) },
                "positionSec": 0,
                "playing": true,
            ])
            statusText = "已点歌：\(wire.title)"
        } else {
            queue.append(wire)
            sendControl("set_queue", extra: [
                "queue": Array(queue.prefix(200)).map { Self.jsonObject($0) },
            ])
            statusText = "已加入队列：\(wire.title)"
        }
        RunLog.info(.app, "一起听点歌\(playNow ? "（立即播）" : "（进队列）")：\(wire.title)")
    }

    func selectQueueIndex(_ index: Int) {
        guard inRoom else { return }
        playQueueLocally(index: index)
        sendControl("select", extra: ["queueIndex": index])
    }

    /// 把当前播放同步给全房（建房后一键带上正在听的歌）。
    func syncCurrentToRoom() {
        let player = PlayerService.shared
        guard inRoom, let track = player.currentTrack else {
            statusText = "当前没在播放，先选一首歌"
            return
        }
        let wire = TogetherWireTrack(track: track)
        let queue = Array(player.activeQueue.prefix(200)).map { TogetherWireTrack(track: $0) }
        applyingRemoteUntil = Date().addingTimeInterval(2.5)
        lastBroadcastTrackIdentity = wire.identity
        lastBroadcastPlaying = player.isPlaying
        sendControl("set_track", extra: [
            "track": Self.jsonObject(wire),
            "queue": (queue.isEmpty ? [wire] : queue).map { Self.jsonObject($0) },
            "positionSec": player.progress,
            "playing": player.isPlaying,
        ])
        statusText = "已把当前歌曲同步到房间"
    }

    var shareText: String? {
        guard let roomCode else { return nil }
        return "来 Uaena Music 一起听，房间码 \(roomCode)（打开 App 点悬浮「一起听」输入房间码加入）"
    }

    private static func cleanNickname(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Uaena" : String(trimmed.prefix(16))
    }

    private static func jsonObject(_ wire: TogetherWireTrack) -> [String: Any] {
        var object: [String: Any] = [
            "platform": wire.platform,
            "id": wire.id,
            "title": wire.title,
            "artist": wire.artist,
        ]
        if let cover = wire.cover { object["cover"] = cover }
        if let durationSec = wire.durationSec { object["durationSec"] = durationSec }
        if let album = wire.album { object["album"] = album }
        return object
    }
}
