#if os(iOS)
import SwiftUI
import UIKit

/// Uaena Music iOS 更新模块：查 GitHub Release，半透明毛玻璃弹窗，
/// 按钮「下载 IPA / 跳转商店 / 稍后」，不走巨魔自动安装。
/// 自动检查尊重 remote-config 的 update 开关（助理远程可控，默认不强制）。
@MainActor
final class IOSUpdater: NSObject, ObservableObject {
    static let shared = IOSUpdater()

    enum Phase {
        case idle
        case checking
        case upToDate
        case available(ReleaseChecker.Release)
        case downloading(Double)        // 0…1
        case readyToInstall(URL)        // local .ipa
        case failed(String)
    }

    @Published var phase: Phase = .idle
    @Published var showSheet = false
    @Published var forcedUpdate = false
    @Published var forcedReason: String?

    private var downloadTask: URLSessionDownloadTask?
    private var progressContinuation: CheckedContinuation<URL, Error>?
    /// Destination filename for the current download. Set on the main actor in
    /// `download(_:)` before the task starts, then read once from the download
    /// delegate queue — the download is single-flight, so this hand-off is safe.
    nonisolated(unsafe) private var pendingDownloadFilename = "UaenaMusic.ipa"

    /// 更新指向我们自己的 uaena-fusion 仓 Release，不再屏蔽。
    static let upstreamUpdatesDisabled = false

    func check(interactive: Bool) {
        if Self.upstreamUpdatesDisabled {
            guard interactive else { return }
            phase = .upToDate
            showSheet = true
            return
        }
        // Keep a network update sheet from stealing input during transition UI tests.
        if !interactive && ProcessInfo.processInfo.environment["CODA_PLAYER_TRANSITION_DIAGNOSTICS"] == "1" { return }
        phase = .checking
        if interactive { showSheet = true }
        Task {
            let remote = await RemoteUpdateConfig.fetch()
            if !interactive && !remote.isEnabled {
                RunLog.info(.update, "自动检查更新：远程开关已关闭，跳过")
                phase = .idle
                return
            }
            forcedUpdate = remote.isForced
            forcedReason = remote.isForced ? remote.forcedReason : nil
            do {
                let latest = try await ReleaseChecker.latest()
                if ReleaseChecker.isNewer(latest.version, than: ReleaseChecker.currentVersion) {
                    RunLog.info(.update, "\(interactive ? "手动" : "自动")检查更新：发现新版本 \(latest.version)")
                    phase = .available(latest)
                    showSheet = true
                } else {
                    RunLog.info(.update, "\(interactive ? "手动" : "自动")检查更新：已是最新版本 \(ReleaseChecker.currentVersion)")
                    phase = .upToDate
                    if !interactive { showSheet = false }
                }
            } catch {
                RunLog.warning(.update, "检查更新失败：\(RunLog.describe(error))")
                phase = .failed(error.localizedDescription)
            }
        }
    }

    /// 下载 IPA 到 Documents，再弹分享面板交给签名工具。
    func download(_ release: ReleaseChecker.Release) {
        guard let ipaURL = release.ipaURL else {
            openReleasePage(release)
            return
        }
        pendingDownloadFilename = "UaenaMusic-\(release.version).ipa"
        phase = .downloading(0)
        Task {
            do {
                let localURL = try await downloadIPA(from: ipaURL)
                phase = .readyToInstall(localURL)
                share(localURL)
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func openReleasePage(_ release: ReleaseChecker.Release) {
        UIApplication.shared.open(release.url)
    }

    // MARK: - Download

    private func downloadIPA(from url: URL) async throws -> URL {
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        return try await withCheckedThrowingContinuation { continuation in
            progressContinuation = continuation
            let task = session.downloadTask(with: url)
            downloadTask = task
            task.resume()
        }
    }

    /// Present the system share sheet for the downloaded IPA. This offers both
    /// "Save to Files" and "Copy to <app>" for any installed signing tool
    /// (全能签 / ESign / AltStore / Sideloadly …) that registers as an `.ipa`
    /// document handler — the direct import path requested in #50. Re-invokable
    /// from the "导入到签名工具" button in the sheet.
    func share(_ url: URL) {
        guard let scene = UIApplication.shared.connectedScenes
            .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
              let root = scene.keyWindow?.rootViewController else { return }
        // Present on top of whatever is frontmost (the update sheet is itself a
        // presented controller).
        var presenter = root
        while let next = presenter.presentedViewController { presenter = next }
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        // iPad requires a popover anchor.
        if let pop = activity.popoverPresentationController {
            pop.sourceView = presenter.view
            pop.sourceRect = CGRect(x: presenter.view.bounds.midX,
                                    y: presenter.view.bounds.midY, width: 0, height: 0)
            pop.permittedArrowDirections = []
        }
        presenter.present(activity, animated: true)
    }
}

extension IOSUpdater: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        Task { @MainActor in
            if case .downloading = self.phase { self.phase = .downloading(fraction) }
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        // Move into Documents before the temp download is reaped.
        let dir = (try? FileManager.default.url(for: .documentDirectory,
                                                in: .userDomainMask,
                                                appropriateFor: nil,
                                                create: true))
            ?? FileManager.default.temporaryDirectory
        let dest = dir.appendingPathComponent(pendingDownloadFilename)
        try? FileManager.default.removeItem(at: dest)
        let moved = (try? { try FileManager.default.moveItem(at: location, to: dest); return true }()) ?? false
        let result = moved ? dest : location
        Task { @MainActor in
            self.progressContinuation?.resume(returning: result)
            self.progressContinuation = nil
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                                didCompleteWithError error: Error?) {
        guard let error else { return }
        Task { @MainActor in
            self.progressContinuation?.resume(throwing: error)
            self.progressContinuation = nil
        }
    }
}

// MARK: - UI

struct IOSUpdaterSheet: View {
    @StateObject private var updater = IOSUpdater.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 22) {
            switch updater.phase {
            case .checking:
                ProgressView()
                Text("正在检查更新…").foregroundStyle(.secondary)

            case .upToDate:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 44)).foregroundStyle(.green)
                Text("已是最新版本").font(Theme.Typography.cardTitle)
                doneButton

            case .available(let release):
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 44)).foregroundStyle(Color(red: 0.97, green: 0.14, blue: 0))
                VStack(spacing: Theme.Spacing.tight) {
                    Text("发现新版本 \(release.version)").font(Theme.Typography.cardTitle)
                    Text("当前版本 \(ReleaseChecker.currentVersion)")
                        .font(Theme.Typography.caption).foregroundStyle(.secondary)
                    if updater.forcedUpdate, let reason = updater.forcedReason {
                        Text("必须更新：\(reason)")
                            .font(Theme.Typography.caption.weight(.semibold))
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }
                }
                primaryButton("下载 IPA") { updater.download(release) }
                Button("跳转商店") { updater.openReleasePage(release) }
                    .buttonStyle(.plain)
                    .font(Theme.Typography.body.weight(.medium))
                    .foregroundStyle(Color(red: 0.97, green: 0.14, blue: 0))
                if !updater.forcedUpdate { laterButton }

            case .downloading(let progress):
                ProgressRing(progress: progress)
                Text("正在下载 \(Int(progress * 100))%")
                    .font(Theme.Typography.cardTitle).monospacedDigit()

            case .readyToInstall(let url):
                Image(systemName: "square.and.arrow.down.fill")
                    .font(.system(size: 40)).foregroundStyle(Theme.accent)
                Text("下载完成").font(Theme.Typography.cardTitle)
                Text("已保存到「文件」App。用下方按钮直接导入签名工具，或在「文件」里手动打开。")
                    .font(Theme.Typography.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                primaryButton("导入到签名工具") { updater.share(url) }
                doneButton

            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 40)).foregroundStyle(.orange)
                Text(message).font(Theme.Typography.secondary)
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                if updater.forcedUpdate {
                    primaryButton("重试") { updater.check(interactive: true) }
                } else {
                    doneButton
                }

            case .idle:
                EmptyView()
            }
        }
        .padding(Theme.Spacing.largeSection)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial)
        .presentationDetents([.height(360)])
        .interactiveDismissDisabled(updater.forcedUpdate)
    }

    private func primaryButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Theme.Typography.body.weight(.semibold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, Theme.Spacing.control)
                .background(Color(red: 0.97, green: 0.14, blue: 0), in: Capsule())
        }
        .buttonStyle(.pressable)
    }

    private var laterButton: some View {
        Button("稍后") {
            IOSUpdater.shared.showSheet = false
            dismiss()
        }
        .buttonStyle(.plain).font(Theme.Typography.secondary).foregroundStyle(.secondary)
    }

    private var doneButton: some View {
        Button("完成") { dismiss() }.buttonStyle(.pressable)
    }
}

/// Circular download-progress ring.
struct ProgressRing: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle()
                .stroke(.primary.opacity(0.12), lineWidth: 8)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Theme.accentGradient,
                        style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut(duration: 0.2), value: progress)
            Text("\(Int(progress * 100))")
                .font(Theme.Typography.sectionTitle.bold())
                .monospacedDigit()
        }
        .frame(width: 96, height: 96)
    }
}
#endif
