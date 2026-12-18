import CryptoKit
import Foundation
import SwiftUI
#if os(iOS)
import AVFoundation
import LocalAuthentication
import UIKit
#endif

/// 162 扫码登录其他设备（双向）：接收端生成一次性会话二维码
/// （临时 X25519 公钥 + 会话 id + nonce，2 分钟过期）；发送端扫码、
/// 勾选数据类别、过面容/设备密码后，把白名单数据用接收端公钥
/// 端到端加密（X25519 + HKDF-SHA256 + ChaCha20-Poly1305）后投递到
/// 一起听中继服务器的一次性密文邮箱（取走即删、过期即删、限大小与
/// 频率、不记载荷日志）。服务器只见密文。接收端解密后先显示来源
/// 设备与类别，用户确认才导入；导入前备份本机数据可回滚。
/// 明确排除：日志、证书、设备专属标识（__coda.deviceId）、音频缓存、
/// 下载文件、账号快照缓存。
enum UaenaPairLogin {
    static let baseURL = "https://i.zxcvbnm123.kdns.fr/together"
    static let schemaVersion = 1
    static let sessionTTL: TimeInterval = 120
    static let maxPayloadBytes = 12 * 1024 * 1024

    enum Category: String, CaseIterable, Identifiable {
        case accounts, settings, qupu, background, history
        var id: String { rawValue }
        var title: String {
            switch self {
            case .accounts: return "各平台账号登录状态"
            case .settings: return "设置与插件开关"
            case .qupu: return "曲谱（修改版/改名/收藏/求谱队列/对齐）"
            case .background: return "自定义背景图与参数"
            case .history: return "搜索历史"
            }
        }
    }

    struct Session: Codable {
        var v: Int
        var id: String          // 128-bit 随机，会话邮箱地址
        var nonce: String       // base64，绑定密文防重放
        var publicKey: String   // base64 X25519 公钥
        var device: String
        var expiresAt: Double   // unix 秒
    }

    struct Payload: Codable {
        var schema: Int
        var senderDevice: String
        var sentAt: Double
        var categories: [String]
        var defaults: [String: String]        // key -> plist 数据 base64
        var files: [String: String]           // 白名单相对路径 -> base64
        var keychain: [KeychainItem]
    }

    struct KeychainItem: Codable {
        var service: String
        var account: String
        var data: String // base64
    }

    struct PairedRecord: Codable, Identifiable {
        var id: String { device + "|" + String(Int(date)) }
        var device: String
        var direction: String // sent / received
        var categories: [String]
        var date: Double
    }

    static var deviceName: String {
        #if os(iOS)
        let model = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        return "\(UIDevice.current.name)（\(model)）"
        #else
        return "Mac"
        #endif
    }

    static func qrString(for session: Session) -> String {
        let data = (try? JSONEncoder().encode(session)) ?? Data()
        return "uaena://pair-login/" + data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func parseQR(_ text: String) -> Session? {
        let prefix = "uaena://pair-login/"
        guard text.hasPrefix(prefix) else { return nil }
        var b64 = String(text.dropFirst(prefix.count))
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64),
              let session = try? JSONDecoder().decode(Session.self, from: data),
              session.v == schemaVersion,
              Data(base64Encoded: session.publicKey)?.count == 32,
              session.id.count >= 22 else { return nil }
        return session
    }

    // MARK: - 加密（发送端）/ 解密（接收端）

    static func encrypt(_ payload: Payload, for session: Session) throws -> Data {
        let plain = try JSONEncoder().encode(payload)
        guard plain.count <= maxPayloadBytes else { throw PairError.tooLarge(plain.count) }
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let receiverPublic = try Curve25519.KeyAgreement.PublicKey(
            rawRepresentation: Data(base64Encoded: session.publicKey) ?? Data())
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: receiverPublic)
        let key = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data(base64Encoded: session.nonce) ?? Data(),
            sharedInfo: Data("uaena-pair-login-v1|\(session.id)".utf8),
            outputByteCount: 32)
        let sealed = try ChaChaPoly.seal(plain, using: key)
        // 线格式：ephemeral 公钥(32) + ChaChaPoly combined(nonce+密文+tag)
        return ephemeral.publicKey.rawRepresentation + sealed.combined
    }

    static func decrypt(_ wire: Data, session: Session,
                        privateKey: Curve25519.KeyAgreement.PrivateKey) throws -> Payload {
        guard wire.count > 32 + 28 else { throw PairError.decryptFailed }
        let ephemeralPublic = try Curve25519.KeyAgreement.PublicKey(
            rawRepresentation: wire.prefix(32))
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: ephemeralPublic)
        let key = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data(base64Encoded: session.nonce) ?? Data(),
            sharedInfo: Data("uaena-pair-login-v1|\(session.id)".utf8),
            outputByteCount: 32)
        let box = try ChaChaPoly.SealedBox(combined: wire.dropFirst(32))
        let plain = try ChaChaPoly.open(box, using: key)
        let payload = try JSONDecoder().decode(Payload.self, from: plain)
        guard payload.schema == schemaVersion else { throw PairError.decryptFailed }
        return payload
    }

    enum PairError: LocalizedError {
        case expired, tooLarge(Int), decryptFailed, network(String), notUaenaCode, authFailed
        var errorDescription: String? {
            switch self {
            case .expired: return "二维码已过期，请在待登录设备上刷新后重新扫码。"
            case .tooLarge(let bytes): return "要传的数据太大（约 \(String(format: "%.1f", Double(bytes) / 1_048_576))MB，超过 12MB 上限），请取消勾选自定义背景图后重试。"
            case .decryptFailed: return "解密失败：数据可能已损坏或被篡改，已拒绝导入。"
            case .network(let message): return "网络失败：\(message)"
            case .notUaenaCode: return "这不是 Uaena 的登录二维码，已拒绝。"
            case .authFailed: return "面容/设备密码验证未通过，已取消发送。"
            }
        }
    }

    // MARK: - 一次性密文邮箱（服务器只转发密文）

    static func upload(sessionID: String, wire: Data) async throws {
        var request = URLRequest(url: URL(string: "\(baseURL)/pair/\(sessionID)")!)
        request.httpMethod = "POST"
        request.httpBody = wire
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 60
        let (_, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard code == 201 else {
            switch code {
            case 413:
                throw PairError.network("数据太大被服务器拒绝（413，约 \(String(format: "%.1f", Double(wire.count) / 1_048_576))MB），请取消勾选自定义背景图后重试。")
            case 409:
                throw PairError.network("这个二维码已被使用，请在待登录设备上刷新二维码后重新扫码。")
            case 404, 410:
                throw PairError.network("二维码已过期，请在待登录设备上刷新后重新扫码。")
            default:
                throw PairError.network("服务器拒绝投递（\(code)），请检查网络后重试。")
            }
        }
    }

    /// 轮询取密文：200 取走即删；404 尚未投递或已过期。
    static func fetch(sessionID: String) async throws -> Data? {
        var request = URLRequest(url: URL(string: "\(baseURL)/pair/\(sessionID)")!)
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { return nil }
        if http.statusCode == 404 { return nil }
        guard http.statusCode == 200 else {
            throw PairError.network("服务器返回 \(http.statusCode)")
        }
        return data
    }

    static func cancel(sessionID: String) {
        var request = URLRequest(url: URL(string: "\(baseURL)/pair/\(sessionID)")!)
        request.httpMethod = "DELETE"
        URLSession.shared.dataTask(with: request).resume()
    }

    // MARK: - 白名单导出

    private static let excludedDefaultPrefixes = [
        "uaena.logUpload.", "uaena.remote.", "uaena.announcement.",
    ]
    private static let excludedDefaultKeys: Set<String> = [
        "uaena.presetCatalogCheckedBuild", "uaena.sourceAutoUpdateLast",
        "uaena.thermalTierChanged", "uaena.glassTransparencyBump.v2",
    ]

    private static func defaultsKeys(for categories: Set<Category>) -> [String] {
        let all = UserDefaults.standard.dictionaryRepresentation().keys
        return all.filter { key in
            if excludedDefaultKeys.contains(key) { return false }
            if excludedDefaultPrefixes.contains(where: { key.hasPrefix($0) }) { return false }
            if categories.contains(.qupu), key.hasPrefix("uaena.qupu.") { return true }
            if categories.contains(.background),
               key.hasPrefix("uaena.bg") { return true }
            if categories.contains(.settings) {
                return key.hasPrefix("settings.") || key.hasPrefix("uaena.")
                    || key.hasPrefix("player.") || key == "music.provider"
                    || key == "onboarding.completed"
            }
            return false
        }.sorted()
    }

    private static func exportDefaults(categories: Set<Category>) -> [String: String] {
        var result: [String: String] = [:]
        for key in defaultsKeys(for: categories) {
            guard let value = UserDefaults.standard.object(forKey: key),
                  let data = try? PropertyListSerialization.data(
                    fromPropertyList: value, format: .binary, options: 0)
            else { continue }
            result[key] = data.base64EncodedString()
        }
        return result
    }

    private static func applicationSupport() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory,
                                 in: .userDomainMask)[0]
    }

    /// 白名单文件：插件账号 storage.json（剔除设备标识）、背景图、搜索历史。
    private static func exportFiles(categories: Set<Category>) -> [String: String] {
        var result: [String: String] = [:]
        let fm = FileManager.default
        if categories.contains(.accounts) {
            let pluginData = CodaPaths.applicationSupport
                .appendingPathComponent("PluginData", isDirectory: true)
            let ids = (try? fm.contentsOfDirectory(atPath: pluginData.path)) ?? []
            for id in ids {
                let file = pluginData.appendingPathComponent("\(id)/storage.json")
                guard let data = try? Data(contentsOf: file),
                      var object = (try? JSONSerialization.jsonObject(with: data))
                        as? [String: Any] else { continue }
                // 设备专属标识不传，对方设备生成自己的。
                object = object.filter { !$0.key.hasPrefix("__coda.") }
                if let cleaned = try? JSONSerialization.data(withJSONObject: object) {
                    result["PluginData/\(id)/storage.json"] = cleaned.base64EncodedString()
                }
                // 164: 插件 cookie 罐同样是登录态的一部分（网页登录等），一并导出。
                let cookies = pluginData.appendingPathComponent("\(id)/cookies.json")
                if let data = try? Data(contentsOf: cookies), !data.isEmpty {
                    result["PluginData/\(id)/cookies.json"] = data.base64EncodedString()
                }
            }
        }
        if categories.contains(.background) {
            let dir = applicationSupport()
                .appendingPathComponent("UaenaBackground", isDirectory: true)
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            where name.hasSuffix(".jpg") {
                if let data = try? Data(contentsOf: dir.appendingPathComponent(name)) {
                    result["UaenaBackground/\(name)"] =
                        compressedBackground(data).base64EncodedString()
                }
            }
        }
        if categories.contains(.history) {
            let file = CodaPaths.applicationSupport
                .appendingPathComponent("search-history.json")
            if let data = try? Data(contentsOf: file) {
                result["search-history.json"] = data.base64EncodedString()
            }
        }
        return result
    }

    /// 163: 背景图原图可能好几 MB，发送前降采样+重压缩
    /// （最长边 1600、JPEG 0.8），小图原样传，避免撑爆载荷上限。
    private static func compressedBackground(_ data: Data) -> Data {
        #if os(iOS)
        guard data.count > 1_500_000, let image = UIImage(data: data) else { return data }
        let maxSide: CGFloat = 1600
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale,
                          height: image.size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: size)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        if let jpeg = resized.jpegData(compressionQuality: 0.8), jpeg.count < data.count {
            return jpeg
        }
        #endif
        return data
    }

    @MainActor
    private static func keychainServices() -> [String] {
        var services = [CodaIdentity.keychainService("music-accounts")]
        for plugin in PluginManager.shared.plugins {
            services.append(CodaIdentity.keychainService("plugin." + plugin.manifest.id))
        }
        return services
    }

    @MainActor
    private static func exportKeychain() -> [KeychainItem] {
        var items: [KeychainItem] = []
        for service in keychainServices() {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecReturnAttributes as String: true,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitAll,
            ]
            var result: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
                  let rows = result as? [[String: Any]] else { continue }
            for row in rows {
                guard let account = row[kSecAttrAccount as String] as? String,
                      let data = row[kSecValueData as String] as? Data else { continue }
                items.append(KeychainItem(service: service, account: account,
                                          data: data.base64EncodedString()))
            }
        }
        return items
    }

    @MainActor
    static func makePayload(categories: Set<Category>) -> Payload {
        // 164: 导出前先把各平台活会话同步进已保存账号列表，避免导出旧登录态。
        if categories.contains(.accounts) {
            MusicAccountManager.shared.syncAllLiveSessions()
        }
        return Payload(
            schema: schemaVersion,
            senderDevice: deviceName,
            sentAt: Date().timeIntervalSince1970,
            categories: categories.map(\.rawValue).sorted(),
            defaults: exportDefaults(categories: categories),
            files: exportFiles(categories: categories),
            keychain: categories.contains(.accounts) ? exportKeychain() : [])
    }

    // MARK: - 导入（备份 -> 覆盖同类 -> 可回滚）

    private static var backupURL: URL {
        CodaPaths.applicationSupport
            .appendingPathComponent("pair-login-backup.json")
    }

    static var hasBackup: Bool {
        FileManager.default.fileExists(atPath: backupURL.path)
    }

    /// 导入前把本机同类数据备份为一份 Payload（文件保护加密存储）。
    @MainActor
    static func backupCurrent(categories: Set<Category>) {
        let payload = makePayload(categories: categories)
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: backupURL,
                            options: [.atomic, .completeFileProtection])
        }
    }

    private static func isWhitelistedFile(_ path: String) -> Bool {
        if path == "search-history.json" { return true }
        let parts = path.split(separator: "/").map(String.init)
        if parts.count == 3, parts[0] == "PluginData",
           parts[2] == "storage.json" || parts[2] == "cookies.json",
           !parts[1].contains("..") { return true }
        if parts.count == 2, parts[0] == "UaenaBackground",
           parts[1].hasSuffix(".jpg"), !parts[1].contains("..") { return true }
        return false
    }

    @MainActor
    static func apply(_ payload: Payload) throws {
        for (key, encoded) in payload.defaults {
            guard let data = Data(base64Encoded: encoded),
                  let value = try? PropertyListSerialization.propertyList(
                    from: data, options: [], format: nil) else { continue }
            UserDefaults.standard.set(value, forKey: key)
        }
        for (path, encoded) in payload.files where isWhitelistedFile(path) {
            guard let data = Data(base64Encoded: encoded) else { continue }
            let base = path.hasPrefix("UaenaBackground/")
                ? applicationSupport() : CodaPaths.applicationSupport
            let target = base.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try data.write(to: target,
                           options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        let allowedServices = Set(keychainServices())
        let accountsService = CodaIdentity.keychainService("music-accounts")
        for item in payload.keychain where allowedServices.contains(item.service) {
            guard var data = Data(base64Encoded: item.data) else { continue }
            // 164: 已保存账号列表合并导入（发送端同 id 覆盖，本机独有保留），
            // 并经 ProviderCredentialDefaults 写入以同步其进程内读缓存；
            // 直写钥匙串会让缓存里的旧值（多为 nil）继续生效，账号看似没登录。
            if item.service == accountsService {
                if item.account == "music.savedAccounts.v1",
                   let imported = try? JSONDecoder().decode([MusicAccount].self, from: data) {
                    let existing = ProviderCredentialDefaults.shared.data(forKey: item.account)
                        .flatMap { try? JSONDecoder().decode([MusicAccount].self, from: $0) } ?? []
                    let importedIDs = Set(imported.map(\.id))
                    let merged = existing.filter { !importedIDs.contains($0.id) } + imported
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.sortedKeys]
                    if let encoded = try? encoder.encode(merged) { data = encoded }
                }
                ProviderCredentialDefaults.shared.set(data, forKey: item.account)
                continue
            }
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: item.service,
                kSecAttrAccount as String: item.account,
            ]
            SecItemDelete(query as CFDictionary)
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] =
                kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    @MainActor
    static func restoreBackup() throws {
        let data = try Data(contentsOf: backupURL)
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        try apply(payload)
    }

    // MARK: - 配对记录（可撤销后续授权；不能远程抹掉对方已拿到的数据）

    private static let recordsKey = "uaena.pairLogin.records"
    private static let revokedKey = "uaena.pairLogin.revokedDevices"

    static var records: [PairedRecord] {
        guard let data = UserDefaults.standard.data(forKey: recordsKey) else { return [] }
        return (try? JSONDecoder().decode([PairedRecord].self, from: data)) ?? []
    }

    static func addRecord(_ record: PairedRecord) {
        var all = records
        all.insert(record, at: 0)
        if let data = try? JSONEncoder().encode(Array(all.prefix(50))) {
            UserDefaults.standard.set(data, forKey: recordsKey)
        }
    }

    static var revokedDevices: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: revokedKey) ?? [])
    }

    static func revoke(device: String) {
        var set = revokedDevices
        set.insert(device)
        UserDefaults.standard.set(Array(set), forKey: revokedKey)
    }

    static func unrevoke(device: String) {
        var set = revokedDevices
        set.remove(device)
        UserDefaults.standard.set(Array(set), forKey: revokedKey)
    }
}

// MARK: - 设置页入口与流程页

struct UaenaPairLoginView: View {
    /// 163: 嵌在「添加音乐平台账号」弹窗里时不重复导航标题。
    var embedded = false
    @State private var mode: Mode?
    @State private var records: [UaenaPairLogin.PairedRecord] = UaenaPairLogin.records
    @State private var revoked: Set<String> = UaenaPairLogin.revokedDevices
    @State private var message: String?

    private enum Mode: Identifiable {
        case receive, send
        var id: String { self == .receive ? "receive" : "send" }
    }

    var body: some View {
        Form {
            Section {
                Button {
                    mode = .receive
                } label: {
                    Label("扫码登录本机", systemImage: "qrcode")
                }
                Button {
                    mode = .send
                } label: {
                    Label("扫一扫登录其他设备", systemImage: "qrcode.viewfinder")
                }
            } footer: {
                Text("待登录设备显示二维码，已登录设备扫码发送。数据端到端加密，服务器只转发密文，取走即删。发送前需面容/设备密码验证，接收端确认后才导入，同类数据以发送端为准覆盖，导入前自动备份本机数据可回滚。")
            }
            if UaenaPairLogin.hasBackup {
                Section {
                    Button("回滚到导入前备份", role: .destructive) {
                        Task { @MainActor in
                            do {
                                try UaenaPairLogin.restoreBackup()
                                message = "已回滚到导入前备份。部分账号状态可能需要重启 App 后生效。"
                            } catch {
                                message = "回滚失败：\(error.localizedDescription)"
                            }
                        }
                    }
                }
            }
            if !records.isEmpty {
                Section {
                    ForEach(records) { record in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(record.device)
                                Text("\(record.direction == "sent" ? "已发送到此设备" : "从此设备导入") · \(Date(timeIntervalSince1970: record.date).formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if revoked.contains(record.device) {
                                Button("恢复授权") {
                                    UaenaPairLogin.unrevoke(device: record.device)
                                    revoked = UaenaPairLogin.revokedDevices
                                }
                                .font(.caption)
                            } else {
                                Button("撤销授权", role: .destructive) {
                                    UaenaPairLogin.revoke(device: record.device)
                                    revoked = UaenaPairLogin.revokedDevices
                                }
                                .font(.caption)
                            }
                        }
                    }
                } header: {
                    Text("已配对设备")
                } footer: {
                    Text("撤销授权只阻止今后向该设备发送/从该设备导入，不能远程抹掉对方已经拿到的数据。")
                }
            }
        }
        .navigationTitle(embedded ? "" : "扫码登录其他设备")
        .sheet(item: $mode) { mode in
            NavigationStack {
                Group {
                    if mode == .receive {
                        UaenaPairReceiveView()
                    } else {
                        UaenaPairSendView()
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { self.mode = nil }
                    }
                }
            }
            .onDisappear {
                records = UaenaPairLogin.records
                revoked = UaenaPairLogin.revokedDevices
            }
        }
        .alert("扫码登录", isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好") { message = nil }
        } message: {
            Text(message ?? "")
        }
    }
}

/// 接收端：生成二维码，轮询密文邮箱，解密后确认导入。
private struct UaenaPairReceiveView: View {
    @State private var session: UaenaPairLogin.Session?
    @State private var privateKey: Curve25519.KeyAgreement.PrivateKey?
    @State private var qrImage: PlatformImage?
    @State private var secondsLeft = Int(UaenaPairLogin.sessionTTL)
    @State private var status = "用已登录的另一台设备扫码"
    @State private var incoming: UaenaPairLogin.Payload?
    @State private var resultLines: [String] = []
    @State private var pollTask: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if !resultLines.isEmpty {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(Theme.accent)
                    Text("导入完成").font(.headline)
                    ForEach(resultLines, id: \.self) { line in
                        Text(line).font(.subheadline).foregroundStyle(.secondary)
                    }
                } else if let incoming {
                    Text("收到来自「\(incoming.senderDevice)」的数据").font(.headline)
                    ForEach(incoming.categories, id: \.self) { raw in
                        Label(UaenaPairLogin.Category(rawValue: raw)?.title ?? raw,
                              systemImage: "checkmark.circle")
                            .font(.subheadline)
                    }
                    Text("确认后导入，同类数据以对方为准覆盖；导入前会自动备份本机数据，可在设置里回滚。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("确认导入") { confirmImport(incoming) }
                        .buttonStyle(.borderedProminent)
                    Button("拒绝", role: .destructive) {
                        self.incoming = nil
                        status = "已拒绝，本次数据已丢弃。"
                        restart()
                    }
                } else {
                    if let qrImage {
                        Image(platformImage: qrImage)
                            .resizable()
                            .interpolation(.none)
                            .frame(width: 240, height: 240)
                            .padding(12)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                    }
                    Text(status).font(.subheadline).foregroundStyle(.secondary)
                    Text("二维码 \(secondsLeft) 秒后过期，过期自动刷新")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("刷新二维码") { restart() }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("扫码登录本机")
        .onAppear { restart() }
        .onDisappear {
            pollTask?.cancel()
            if let session { UaenaPairLogin.cancel(sessionID: session.id) }
        }
    }

    private func restart() {
        pollTask?.cancel()
        let key = Curve25519.KeyAgreement.PrivateKey()
        let id = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let nonce = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        let newSession = UaenaPairLogin.Session(
            v: UaenaPairLogin.schemaVersion, id: id,
            nonce: nonce.base64EncodedString(),
            publicKey: key.publicKey.rawRepresentation.base64EncodedString(),
            device: UaenaPairLogin.deviceName,
            expiresAt: Date().timeIntervalSince1970 + UaenaPairLogin.sessionTTL)
        privateKey = key
        session = newSession
        secondsLeft = Int(UaenaPairLogin.sessionTTL)
        status = "用已登录的另一台设备扫码"
        qrImage = FoliaCastServer.makeQRCodeImage(
            from: UaenaPairLogin.qrString(for: newSession), scale: 8)
        pollTask = Task { await poll(newSession, key: key) }
    }

    private func poll(_ session: UaenaPairLogin.Session,
                      key: Curve25519.KeyAgreement.PrivateKey) async {
        while !Task.isCancelled {
            let left = Int(session.expiresAt - Date().timeIntervalSince1970)
            await MainActor.run { secondsLeft = max(left, 0) }
            if left <= 0 {
                await MainActor.run { restart() }
                return
            }
            do {
                if let wire = try await UaenaPairLogin.fetch(sessionID: session.id) {
                    let payload = try UaenaPairLogin.decrypt(
                        wire, session: session, privateKey: key)
                    await MainActor.run {
                        if UaenaPairLogin.revokedDevices.contains(payload.senderDevice) {
                            status = "已拒绝：该设备已被撤销授权。"
                            restart()
                        } else {
                            incoming = payload
                        }
                    }
                    return
                }
            } catch let error as UaenaPairLogin.PairError {
                await MainActor.run { status = error.localizedDescription }
                return
            } catch {
                // 网络抖动继续轮询，到期自动刷新。
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }

    private func confirmImport(_ payload: UaenaPairLogin.Payload) {
        Task { @MainActor in
            let categories = Set(payload.categories.compactMap {
                UaenaPairLogin.Category(rawValue: $0)
            })
            UaenaPairLogin.backupCurrent(categories: categories)
            do {
                try UaenaPairLogin.apply(payload)
            } catch {
                status = "导入失败，已保留备份可回滚：\(error.localizedDescription)"
                incoming = nil
                return
            }
            UaenaPairLogin.addRecord(.init(
                device: payload.senderDevice, direction: "received",
                categories: payload.categories,
                date: Date().timeIntervalSince1970))
            // 164: 先刷新已保存账号列表（163 根因：内存里还是导入前的旧列表），
            // 再重启插件并等其注册完成，恢复各平台会话后逐平台核实，不假装全部成功。
            MusicAccountManager.shared.reloadSavedAccounts()
            for plugin in PluginManager.shared.plugins {
                await PluginManager.shared.restart(plugin.manifest.id)?.value
            }
            MusicAccountManager.shared.restoreInactiveSessions()
            await AccountStore.shared.bootstrap()
            await AggregateMode.shared.refresh(force: true)
            var lines: [String] = []
            for provider in MusicProvider.allCases {
                let saved = MusicAccountManager.shared.accounts.contains { $0.provider == provider }
                let live = MusicAccountManager.shared.liveUserID(of: provider) != nil
                    || AccountStore.shared.isLoggedIn(on: provider)
                let state = live ? "登录状态有效"
                    : saved ? "账号已导入但会话失效，需重新登录"
                    : "未导入到账号，未登录"
                lines.append("\(provider.name)：\(state)")
                RunLog.info(.account, "扫码导入后 \(provider.name)：\(state)")
            }
            lines.append("其余数据已导入；如个别设置未即时生效，重启 App 后查看。")
            resultLines = lines
            incoming = nil
        }
    }
}

/// 发送端：扫码 -> 勾选类别 -> 面容/设备密码 -> 加密投递。
private struct UaenaPairSendView: View {
    @State private var session: UaenaPairLogin.Session?
    @State private var selected: Set<UaenaPairLogin.Category> =
        Set(UaenaPairLogin.Category.allCases)
    @State private var status: String?
    @State private var sending = false
    @State private var manualCode = ""

    var body: some View {
        Form {
            if let session {
                Section {
                    Label(session.device, systemImage: "iphone.gen3")
                    Text("确认这是你自己的设备，再选择要发送的数据。")
                        .font(.caption).foregroundStyle(.secondary)
                } header: {
                    Text("目标设备")
                }
                Section {
                    ForEach(UaenaPairLogin.Category.allCases) { category in
                        Toggle(category.title, isOn: Binding(
                            get: { selected.contains(category) },
                            set: { on in
                                if on { selected.insert(category) }
                                else { selected.remove(category) }
                            }))
                    }
                } header: {
                    Text("发送数据（默认全选）")
                } footer: {
                    Text("不发送日志、证书、设备标识和音频缓存。发送前需面容/设备密码验证。")
                }
                Section {
                    Button(sending ? "发送中…" : "验证并发送") { send(session) }
                        .disabled(sending || selected.isEmpty)
                    Button("重新扫码") { self.session = nil }
                }
            } else {
                #if os(iOS)
                Section {
                    UaenaQRScannerView { text in handleScanned(text) }
                        .frame(height: 320)
                        .listRowInsets(EdgeInsets())
                } footer: {
                    Text("对准待登录设备上的 Uaena 二维码。扫到非 Uaena 码会明确拒绝。")
                }
                #endif
                Section {
                    TextField("或粘贴配对码（uaena://pair-login/…）", text: $manualCode)
                        .autocorrectionDisabled()
                    Button("使用配对码") { handleScanned(manualCode) }
                        .disabled(manualCode.isEmpty)
                }
            }
            if let status {
                Section { Text(status).font(.subheadline) }
            }
        }
        .navigationTitle("扫一扫登录其他设备")
    }

    private func handleScanned(_ text: String) {
        guard let parsed = UaenaPairLogin.parseQR(
            text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            status = UaenaPairLogin.PairError.notUaenaCode.localizedDescription
            return
        }
        if parsed.expiresAt < Date().timeIntervalSince1970 {
            status = UaenaPairLogin.PairError.expired.localizedDescription
            return
        }
        if UaenaPairLogin.revokedDevices.contains(parsed.device) {
            status = "该设备已被撤销授权，先在已配对设备里恢复授权再发送。"
            return
        }
        status = nil
        session = parsed
    }

    private func send(_ session: UaenaPairLogin.Session) {
        sending = true
        Task { @MainActor in
            defer { sending = false }
            if session.expiresAt < Date().timeIntervalSince1970 {
                status = UaenaPairLogin.PairError.expired.localizedDescription
                return
            }
            guard await authenticate() else {
                status = UaenaPairLogin.PairError.authFailed.localizedDescription
                return
            }
            do {
                let payload = UaenaPairLogin.makePayload(categories: selected)
                let wire = try UaenaPairLogin.encrypt(payload, for: session)
                try await UaenaPairLogin.upload(sessionID: session.id, wire: wire)
                UaenaPairLogin.addRecord(.init(
                    device: session.device, direction: "sent",
                    categories: selected.map(\.rawValue).sorted(),
                    date: Date().timeIntervalSince1970))
                status = "已发送，请在「\(session.device)」上确认导入。"
                self.session = nil
            } catch {
                status = error.localizedDescription
            }
        }
    }

    private func authenticate() async -> Bool {
        #if os(iOS)
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(
            .deviceOwnerAuthentication, error: &error) else { return false }
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "验证是你本人在发送登录数据到其他设备"
            ) { success, _ in continuation.resume(returning: success) }
        }
        #else
        return false
        #endif
    }
}

#if os(iOS)
/// 相机扫码（AVFoundation），只认二维码。
private struct UaenaQRScannerView: UIViewControllerRepresentable {
    let onScan: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        let controller = ScannerController()
        controller.onScan = onScan
        return controller
    }

    func updateUIViewController(_ controller: ScannerController, context: Context) {
        controller.onScan = onScan
    }

    final class ScannerController: UIViewController,
        AVCaptureMetadataOutputObjectsDelegate {
        var onScan: ((String) -> Void)?
        private let session = AVCaptureSession()
        private var delivered = false
        private var previewLayer: AVCaptureVideoPreviewLayer?
        private var scanBox: UIView?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                start()
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                    DispatchQueue.main.async {
                        if granted { self?.start() } else { self?.showDenied() }
                    }
                }
            default:
                showDenied()
            }
        }

        private func showDenied() {
            let label = UILabel()
            label.text = "相机权限未开启：到系统设置里允许 Uaena 使用相机，或在下方粘贴配对码。"
            label.textColor = .white
            label.numberOfLines = 0
            label.textAlignment = .center
            label.frame = view.bounds.insetBy(dx: 24, dy: 24)
            label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(label)
        }

        private func start() {
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else { showDenied(); return }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.videoGravity = .resizeAspectFill
            preview.frame = view.bounds
            previewLayer = preview
            view.layer.addSublayer(preview)
            // 扫码框
            let box = UIView()
            box.layer.borderColor = UIColor.white.cgColor
            box.layer.borderWidth = 2
            box.layer.cornerRadius = 16
            let side = min(view.bounds.width, view.bounds.height) * 0.62
            box.frame = CGRect(x: (view.bounds.width - side) / 2,
                               y: (view.bounds.height - side) / 2,
                               width: side, height: side)
            box.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin,
                                    .flexibleTopMargin, .flexibleBottomMargin]
            scanBox = box
            view.addSubview(box)
            DispatchQueue.global(qos: .userInitiated).async { [session] in
                session.startRunning()
            }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            previewLayer?.frame = view.bounds
            if let box = scanBox {
                let side = min(view.bounds.width, view.bounds.height) * 0.62
                box.frame = CGRect(x: (view.bounds.width - side) / 2,
                                   y: (view.bounds.height - side) / 2,
                                   width: side, height: side)
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            DispatchQueue.global(qos: .userInitiated).async { [session] in
                session.stopRunning()
            }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput,
                            didOutput metadataObjects: [AVMetadataObject],
                            from connection: AVCaptureConnection) {
            guard !delivered,
                  let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let value = object.stringValue else { return }
            delivered = true
            onScan?(value)
        }
    }
}
#endif
