import Combine
import Foundation
import Network
import Security
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// 168：局域网浏览器扫码登录。
///
/// 与已有扫码的区别：162 双向扫码是 Uaena 设备之间传账号数据
/// （`UaenaPairLogin`）；本模块是把某平台的官方登录二维码
/// （现有插件 `PlatformQRLogin` 生成，与登录页同一张码）展示到
/// 同一局域网的浏览器里，用手机上的平台 App 扫码确认，确认后
/// 经现有 `MusicAccountManager.addAccount` 保存账号。不改现有
/// 登录流程，只是多一个展示面；接线点见文件末尾说明。
///
/// 安全约束：
/// - 一次性令牌：32 字节随机，URL 路径携带，常量时间比较；
///   第一个访问的局域网设备认领会话，其他 IP 一律 403；
///   登录完成/过期/失败后令牌作废，只保留 15 秒状态查询再关服务。
/// - 5 分钟过期，到期自动停服务并取消二维码轮询。
/// - 只绑局域网：监听器 requiredLocalEndpoint 绑本机局域网 IPv4，
///   且逐连接校验对端是私有/环回/链路本地地址。
/// - 页面与接口永不返回任何凭据；二维码图与状态就是全部内容。
/// - 已知限制：个别平台扫码前要过安全验证（如汽水的 verification
///   视图），浏览器里渲染不了，这类平台会停在等待状态并在状态文案
///   里如实显示，过期自动结束；仍走 App 内登录页。
@MainActor
final class LANQRLoginService: ObservableObject {
    static let shared = LANQRLoginService()
    static let sessionTTL: TimeInterval = 5 * 60

    enum Phase: Equatable {
        case idle
        case starting
        case waiting(url: String, expiresAt: Date)
        case done(nickname: String)
        case failed(String)
        case expired
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var provider: MusicProvider?
    @Published private(set) var statusText = ""

    private var listener: NWListener?
    private var login: PlatformQRLogin?
    private var loginTask: Task<Void, Never>?
    private var expiryTask: Task<Void, Never>?
    private var shutdownTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []
    private var token = ""
    private var claimedPeer: String?
    private var consumed = false
    private var qrPNG: Data?

    private init() {}

    var isRunning: Bool {
        if case .waiting = phase { return true }
        if case .starting = phase { return true }
        return false
    }

    /// 开始一轮：生成该平台的官方二维码并在局域网展示。
    /// 返回要在浏览器打开的地址（也发布在 `phase` 里）。
    func start(provider: MusicProvider) {
        stop()
        self.provider = provider
        phase = .starting
        statusText = String(localized: "正在获取二维码…")
        consumed = false
        claimedPeer = nil
        qrPNG = nil
        token = Self.makeToken()

        guard let login = provider.platform.makeQRLogin() else {
            phase = .failed(String(localized: "\(provider.name) 不支持扫码登录"))
            return
        }
        self.login = login
        login.$image
            .sink { [weak self] image in
                Task { @MainActor in self?.qrPNG = image.flatMap(Self.pngData) }
            }
            .store(in: &cancellables)
        login.$status
            .sink { [weak self] status in
                Task { @MainActor in self?.statusText = status }
            }
            .store(in: &cancellables)

        guard let localIP = FoliaCastServer.resolveLocalIPv4Address(),
              let address = IPv4Address(localIP) else {
            phase = .failed(String(localized: "没有可用的局域网地址，请连接 Wi-Fi 后重试"))
            cleanupLogin()
            return
        }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        // 只绑局域网地址，不监听其他接口。
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(address), port: .any)
        do {
            let listener = try NWListener(using: parameters)
            self.listener = listener
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self, self.listener === listener else { return }
                    switch state {
                    case .ready:
                        let port = listener.port?.rawValue ?? 0
                        let url = "http://\(localIP):\(port)/login/\(self.token)"
                        self.phase = .waiting(url: url, expiresAt: Date().addingTimeInterval(Self.sessionTTL))
                        self.beginLogin(provider: provider, login: login)
                        self.beginExpiry()
                        RunLog.info(.account, "局域网扫码登录已开启（\(provider.name)，5 分钟过期）")
                    case .failed(let error):
                        self.phase = .failed(String(localized: "局域网服务启动失败：\(error.localizedDescription)"))
                        self.cleanupLogin()
                    default:
                        break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.handle(connection) }
            }
            listener.start(queue: .main)
        } catch {
            phase = .failed(String(localized: "局域网服务启动失败：\(error.localizedDescription)"))
            cleanupLogin()
        }
    }

    func stop() {
        expiryTask?.cancel(); expiryTask = nil
        shutdownTask?.cancel(); shutdownTask = nil
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        cleanupLogin()
        token = ""
        claimedPeer = nil
        if isRunning { phase = .idle }
    }

    // MARK: - 登录轮询

    private func beginLogin(provider: MusicProvider, login: PlatformQRLogin) {
        loginTask = Task { [weak self] in
            do {
                guard let confirmed = try await login.run() else {
                    // 二维码过期/被平台拒绝，status 里已有说明。
                    self?.finish(.failed(login.status))
                    return
                }
                let account = try await MusicAccountManager.shared.addAccount(
                    provider: provider, credentials: confirmed.credentials, nickname: confirmed.nickname)
                self?.finish(.done(nickname: account.nickname))
            } catch is CancellationError {
                // 主动停止/过期取消，不改 phase。
            } catch {
                self?.finish(.failed(error.localizedDescription))
            }
        }
    }

    private func beginExpiry() {
        expiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.sessionTTL))
            guard !Task.isCancelled, let self, self.isRunning else { return }
            self.finish(.expired)
        }
    }

    /// 终局：令牌作废，只留 15 秒让浏览器读到最终状态，然后关服务。
    private func finish(_ phase: Phase) {
        guard isRunning else { return }
        self.phase = phase
        consumed = true
        expiryTask?.cancel(); expiryTask = nil
        cleanupLogin()
        shutdownTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled else { return }
            self?.stop()
            self?.phase = phase
        }
        RunLog.info(.account, "局域网扫码登录结束：\(phase)")
    }

    private func cleanupLogin() {
        loginTask?.cancel(); loginTask = nil
        login?.cancel()
        login = nil
        cancellables.removeAll()
    }

    // MARK: - HTTP

    private func handle(_ connection: NWConnection) {
        let peer = Self.peerAddress(of: connection)
        guard let peer, Self.isPrivateAddress(peer) else {
            connection.cancel()
            return
        }
        connection.start(queue: .main)
        receive(connection, peer: peer, buffer: Data())
    }

    private func receive(_ connection: NWConnection, peer: String, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                if error != nil { connection.cancel(); return }
                var next = buffer
                if let data { next.append(data) }
                if next.range(of: Data("\r\n\r\n".utf8)) != nil || next.count >= 16_384 || isComplete {
                    self.route(String(decoding: next, as: UTF8.self), peer: peer, connection: connection)
                } else {
                    self.receive(connection, peer: peer, buffer: next)
                }
            }
        }
    }

    private func route(_ raw: String, peer: String, connection: NWConnection) {
        let firstLine = raw.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET" else {
            return respond(connection, status: "405 Method Not Allowed", type: "text/plain; charset=utf-8", body: Data())
        }
        let target = String(parts[1])
        let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
        let query = target.split(separator: "?", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
        let presented = path.hasPrefix("/login/")
            ? String(path.dropFirst("/login/".count))
            : query.split(separator: "&").first { $0.hasPrefix("token=") }.map { String($0.dropFirst("token=".count)) } ?? ""

        guard !token.isEmpty, Self.constantTimeEqual(presented, token) else {
            return respond(connection, status: "403 Forbidden", type: "text/plain; charset=utf-8", body: Data())
        }
        // 一次性认领：第一个设备之后，其他 IP 不再放行。
        if let claimedPeer, claimedPeer != peer {
            return respond(connection, status: "403 Forbidden", type: "text/plain; charset=utf-8", body: Data())
        }
        claimedPeer = peer

        if path.hasPrefix("/login/") {
            guard !consumed else {
                return respond(connection, status: "410 Gone", type: "text/plain; charset=utf-8", body: Data())
            }
            return respond(connection, status: "200 OK", type: "text/html; charset=utf-8", body: Data(pageHTML().utf8))
        }
        switch path {
        case "/qr.png":
            guard !consumed, let qrPNG else {
                return respond(connection, status: "404 Not Found", type: "text/plain; charset=utf-8", body: Data())
            }
            respond(connection, status: "200 OK", type: "image/png", body: qrPNG)
        case "/status":
            respond(connection, status: "200 OK", type: "application/json; charset=utf-8", body: statusJSON())
        default:
            respond(connection, status: "404 Not Found", type: "text/plain; charset=utf-8", body: Data())
        }
    }

    private func respond(_ connection: NWConnection, status: String, type: String, body: Data) {
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n"
            + "Cache-Control: no-store\r\nConnection: close\r\n"
            + "Content-Security-Policy: default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src 'self'\r\n"
            + "X-Content-Type-Options: nosniff\r\n\r\n"
        var payload = Data(head.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in connection.cancel() })
    }

    private func statusJSON() -> Data {
        let state: String
        switch phase {
        case .done: state = "done"
        case .failed: state = "failed"
        case .expired: state = "expired"
        default: state = "waiting"
        }
        let object: [String: Any] = ["state": state, "status": statusText, "hasQR": qrPNG != nil]
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
    }

    private func pageHTML() -> String {
        let name = Self.escapeHTML(provider?.name ?? "")
        let prompt = Self.escapeHTML(login?.prompt ?? "")
        return """
        <!doctype html><html lang="zh-Hans"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(name) 扫码登录</title>
        <style>body{font-family:-apple-system,sans-serif;text-align:center;padding:32px 16px;background:#111;color:#f5f5f7}
        img{width:min(72vw,320px);height:auto;background:#fff;border-radius:16px;padding:12px}
        #status{margin-top:16px;font-size:17px}.hint{color:#a1a1a6;font-size:14px}</style></head>
        <body><h2>\(name) 扫码登录</h2><p class="hint">\(prompt)</p>
        <img id="qr" alt="登录二维码">
        <div id="status">正在获取二维码…</div>
        <p class="hint">链接 5 分钟内有效，只能在一台设备上打开。</p>
        <script>
        const token = location.pathname.split('/').pop();
        async function poll() {
          try {
            const r = await fetch('/status?token=' + token, {cache:'no-store'});
            const s = await r.json();
            document.getElementById('status').textContent =
              s.state === 'done' ? '登录成功，可以关闭此页' :
              s.state === 'expired' ? '链接已过期，请在 App 里重新开启' :
              s.state === 'failed' ? ('登录失败：' + s.status) : s.status;
            if (s.hasQR && s.state === 'waiting') {
              document.getElementById('qr').src = '/qr.png?token=' + token + '&t=' + Date.now();
            }
            if (s.state === 'waiting') setTimeout(poll, 2000);
          } catch (e) { setTimeout(poll, 3000); }
        }
        poll();
        </script></body></html>
        """
    }

    // MARK: - 工具

    private static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in x.indices { diff |= x[i] ^ y[i] }
        return diff == 0
    }

    private static func peerAddress(of connection: NWConnection) -> String? {
        guard case .hostPort(let host, _) = connection.endpoint else { return nil }
        switch host {
        case .ipv4(let address): return address.rawValue.map(String.init).joined(separator: ".")
        case .ipv6(let address):
            // IPv4-mapped IPv6（::ffff:a.b.c.d）按内嵌 IPv4 判定。
            let bytes = [UInt8](address.rawValue)
            guard bytes.count == 16, bytes[..<10].allSatisfy({ $0 == 0 }),
                  bytes[10] == 0xff, bytes[11] == 0xff else { return nil }
            return bytes[12...].map(String.init).joined(separator: ".")
        default: return nil
        }
    }

    /// 私有 / 环回 / 链路本地地址才算局域网。
    static func isPrivateAddress(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4 else { return false }
        switch (parts[0], parts[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        default: return false
        }
    }

    private static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func pngData(_ image: PlatformImage) -> Data? {
        #if os(iOS)
        return image.pngData()
        #else
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
        #endif
    }
}

// 接线点（168 未接 UI，避免改现有登录流程）：
// - 入口：在 MusicAccountsSection / PlatformLoginSheet 加「局域网浏览器
//   扫码」按钮，调用 LANQRLoginService.shared.start(provider:) 并展示
//   phase 里的 URL（可再用 PlatformQRLogin.qrImage 把 URL 做成二维码
//   给浏览器设备扫）；离开页面调用 stop()。
// - Info.plist 的 NSLocalNetworkUsageDescription 现文案只提投屏，
//   接线时补一句扫码登录用途，否则本地网络权限弹窗说明不完整。
