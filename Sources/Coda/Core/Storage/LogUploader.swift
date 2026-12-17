import CryptoKit
import Foundation
#if os(iOS)
import UIKit
#endif

/// 运行日志上报后台（用户 2026-12-13 要求：助理能随时看到 App 日志）。
///
/// 通道：ntfy.sh 免费主题（$0、无账号）。主题名公开，但每块日志都用
/// 助理的 X25519 公钥加密（临时密钥 + HKDF + ChaChaPoly），只有助理
/// 本机的私钥能解；旁人看到的只是密文，伪造的块解不开会被丢弃。
/// 日志本身已脱敏（RunLog 不记 Cookie/令牌/搜索词），上报前再过一遍
/// 敏感模式过滤。设置 › 运行日志里有开关，默认开；远程配置也可关。
@MainActor
public final class LogUploader {
    public static let shared = LogUploader()

    private static let topic = "uaena-music-log-7f3a"
    private static let publicKeyBase64 = "vuHz/o0jEeQMiuWudku2GBX4Ei5gjAoswXfuMdN9rWA="
    private static let enabledKey = "uaena.logUpload.enabled"
    private static let offsetKey = "uaena.logUpload.offset"
    private static let chunkBytes = 2400          // 加密+base64 后仍低于 ntfy 4KB 上限
    private static let maxBytesPerUpload = 8 * 1024   // 0.6.32: 32KB≈14块易撞ntfy限流后整批失败，降8KB

    private var timer: Timer?
    private var uploading = false
    private var cooldownUntil: Date?   // 0.6.32: 失败冷却2分钟（0.6.33 由10分钟缩短，日志断半天太久）
    /// 153：后台定时上报降频（每分钟→5 分钟）；进后台/退非活跃/
    /// 回前台/远程指令的即时上报不受影响，崩前日志照常送出。
    private var lastUploadAt: Date?
    /// 远程配置可覆盖开关；nil 表示听本机设置。
    var remoteEnabled: Bool?

    var isEnabled: Bool {
        remoteEnabled ?? (UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true)
    }

    func setEnabled(_ value: Bool) {
        UserDefaults.standard.set(value, forKey: Self.enabledKey)
    }

    public func start() {
        guard timer == nil else { return }
        _Concurrency.Task { await upload(reason: "启动") }
        let timer = Timer(timeInterval: 60, repeats: true) { _ in
            DispatchQueue.main.async { LogUploader.shared.kick(reason: "定时") }
        }
        timer.tolerance = 15
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        #if os(iOS)
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.async { LogUploader.shared.kick(reason: "进后台") }
        }
        // 崩前最后一刻也尽量把日志送出去：退到非活跃就上报，
        // 不等 60 秒定时（今晚闪退日志未上报后台的教训）。
        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.async { LogUploader.shared.kick(reason: "退非活跃") }
        }
        // 0.6.32: 回前台主动上报（此前只靠定时/进后台，日志断了半天）。
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.async { LogUploader.shared.kick(reason: "回前台") }
        }
        #endif
    }

    func kick(reason: String) {
        #if os(iOS)
        // 退非活跃/进后台触发的上报要有后台任务保活，否则系统
        // 立刻挂起、请求被杀、冷却后日志一直断。
        var taskID: UIBackgroundTaskIdentifier = .invalid
        taskID = UIApplication.shared.beginBackgroundTask(withName: "uaena-log-upload") {
            if taskID != .invalid { UIApplication.shared.endBackgroundTask(taskID); taskID = .invalid }
        }
        _Concurrency.Task {
            await upload(reason: reason)
            if taskID != .invalid { UIApplication.shared.endBackgroundTask(taskID); taskID = .invalid }
        }
        #else
        _Concurrency.Task { await upload(reason: reason) }
        #endif
    }

    /// 上报自上次以来的新日志；force 时连同最近一段一起重发（远程指令用）。
    func upload(reason: String, force: Bool = false) async {
        guard isEnabled || force, !uploading else { return }
        if !force, let cooldownUntil, Date() < cooldownUntil { return }
        #if os(iOS)
        if !force, reason == "定时",
           UIApplication.shared.applicationState == .background,
           let lastUploadAt, Date().timeIntervalSince(lastUploadAt) < 300 {
            return
        }
        #endif
        uploading = true
        defer { uploading = false }
        guard let data = try? Data(contentsOf: RunLog.fileURL), !data.isEmpty else { return }
        var offset = UserDefaults.standard.integer(forKey: Self.offsetKey)
        if force { offset = max(0, data.count - Self.maxBytesPerUpload) }
        if offset > data.count { offset = 0 }   // 日志被裁剪/清空过
        var slice = data.subdata(in: offset..<data.count)
        var sliceStart = offset
        if slice.count > Self.maxBytesPerUpload {
            slice = slice.suffix(Self.maxBytesPerUpload)
            sliceStart = data.count - slice.count
            if let newline = slice.firstIndex(of: UInt8(ascii: "\n")) {
                sliceStart += slice.distance(from: slice.startIndex, to: slice.index(after: newline))
                slice = slice[slice.index(after: newline)...]
            }
        }
        guard !slice.isEmpty else { return }
        let text = Self.sanitize(String(decoding: slice, as: UTF8.self))
        let header = "UaenaLog v1 \(AppAboutInfo().version)(\(AppAboutInfo().build)) \(reason) \(ISO8601DateFormatter().string(from: Date()))\n"
        let payload = Data((header + text).utf8)
        var sent = 0
        var index = 0
        let total = (payload.count + Self.chunkBytes - 1) / Self.chunkBytes
        while index < total {
            let chunk = payload.subdata(in: index * Self.chunkBytes..<min(payload.count, (index + 1) * Self.chunkBytes))
            guard let sealed = Self.seal(chunk) else { cooldownUntil = Date().addingTimeInterval(120); return }
            var request = URLRequest(url: URL(string: "https://ntfy.sh/\(Self.topic)")!)
            request.httpMethod = "POST"
            request.timeoutInterval = 20
            request.setValue("UaenaLog \(index + 1)/\(total)", forHTTPHeaderField: "Title")
            request.httpBody = Data(sealed.base64EncodedString().utf8)
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { cooldownUntil = Date().addingTimeInterval(120); return }
            } catch { cooldownUntil = Date().addingTimeInterval(120); return }   // 冷却2分钟再试，已发块 offset 已推进不重发
            sent += chunk.count
            index += 1
            // 0.6.33 逐块推进 offset：中途失败/被系统挂起时已发块
            // 不重发、不整批卡死（此前 offset 只在全批成功后推进，
            // 一块失败整批每轮重撞，日志断半天）。
            let headerBytes = payload.count - text.utf8.count
            let sentSlice = max(0, min(slice.count, sent - headerBytes))
            UserDefaults.standard.set(sliceStart + sentSlice, forKey: Self.offsetKey)
        }
        cooldownUntil = nil
        lastUploadAt = Date()
        UserDefaults.standard.set(data.count, forKey: Self.offsetKey)
        RunLog.info(.app, "运行日志已上报后台（\(reason)，\(sent) 字节，\(total) 块）")
    }

    /// 敏感模式兜底过滤：疑似 Cookie/令牌/密码/手机号的值打码。
    static func sanitize(_ text: String) -> String {
        var result = text
        let patterns = [
            #"(?i)(cookie|token|password|passwd|secret|sessionid|authorization)\s*[:=]\s*[^\s,;]+"#,
            #"\b1[3-9]\d{9}\b"#,
        ]
        for pattern in patterns {
            result = result.replacingOccurrences(
                of: pattern, with: "$1=***", options: .regularExpression)
        }
        return result
    }

    /// 临时 X25519 密钥协商 + HKDF-SHA256 + ChaChaPoly。
    /// 格式：临时公钥(32) || nonce(12) || 密文+tag。
    static func seal(_ plaintext: Data) -> Data? {
        guard let publicData = Data(base64Encoded: publicKeyBase64),
              let recipient = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicData)
        else { return nil }
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        guard let shared = try? ephemeral.sharedSecretFromKeyAgreement(with: recipient) else { return nil }
        let key = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: Data("uaena-log-v1".utf8),
            sharedInfo: ephemeral.publicKey.rawRepresentation, outputByteCount: 32)
        guard let sealed = try? ChaChaPoly.seal(plaintext, using: key) else { return nil }
        return ephemeral.publicKey.rawRepresentation + sealed.combined
    }
}
