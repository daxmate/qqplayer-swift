//  ⚠️ 2026-12-04 起更新入口由 Sparkle 接管（见 SparkleUpdater.swift），本文件保留待真机验证后移除。
//
//  MacUpdateController.swift
//  TingFi
//  TingFiMac target only.
//
//  更新功能的唯一状态机（App 级对象，App 场景根注入）：
//    检查（GitHub 优先 + 站点兜底）→ 有新版本 → 用户点下载（进度/切源）
//    → SHA-256 + Gatekeeper 校验 → 打开 DMG（只到打开安装包，不自动替换 App）。
//
//  窗口关闭不取消下载：状态归本对象，窗口只做投影（重新打开继续显示进度）。
//

import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class MacUpdateController {
    static let shared = MacUpdateController()

    // MARK: - 状态

    enum VerifyStage: Equatable {
        case checksum
        case signature
    }

    enum FailureReason: Equatable {
        case check
        case download
        case checksum
        case signature
        case missingAsset
    }

    struct Failure: Equatable {
        let reason: FailureReason
        /// 技术细节（日志/次要说明；主文案按 reason 本地化）。
        let detail: String
        /// 失败时仍保留发布信息，便于「重试 / 打开发布页」。
        let release: UpdateRelease?
    }

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate(UpdateVersion)
        case available(UpdateRelease)
        case downloading(UpdateRelease)
        case verifying(UpdateRelease, VerifyStage)
        case ready(UpdateRelease, URL)
        case failed(Failure)
    }

    private(set) var phase: Phase = .idle
    private(set) var progress = UpdateDownloadProgress(bytes: 0, total: 0, bytesPerSecond: 0)

    @ObservationIgnored private let client: UpdateFeedClient
    @ObservationIgnored private let preferences: UpdatePreferences
    @ObservationIgnored private var downloader: MacUpdateDownloader?
    @ObservationIgnored private var automaticCheckStarted = false

    init(client: UpdateFeedClient = UpdateFeedClient(), preferences: UpdatePreferences = UpdatePreferences()) {
        self.client = client
        self.preferences = preferences
    }

    // MARK: - 版本

    /// 当前 App 版本（CFBundleShortVersionString；读不到时返回 nil，检查直接报错）。
    var currentVersion: UpdateVersion? {
        let raw = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        return UpdateVersion(raw)
    }

    var currentVersionString: String {
        currentVersion?.displayString ?? "-"
    }

    private var isBusy: Bool {
        switch phase {
        case .downloading, .verifying:
            return true
        case .idle, .checking, .upToDate, .available, .ready, .failed:
            return false
        }
    }

    // MARK: - 入口：手动 / 自动

    /// 关于页按钮与 App 菜单共用入口：先开窗（立刻显示「正在检查」），再查。
    func checkManually() {
        presentWindow()
        guard !isBusy else { return }
        Task { await performCheck(manual: true) }
    }

    /// 启动后静默检查：延迟约 5s；距上次成功检查不足 24h 时直接跳过。
    func scheduleAutomaticCheckIfNeeded(now: Date = Date()) {
        guard !automaticCheckStarted else { return }
        automaticCheckStarted = true
        let policy = UpdateSchedulePolicy()
        guard policy.isDue(lastCheckAt: preferences.lastCheckAt, now: now) else {
            AppLog.info(.general, "update auto check skipped: last check within 24h")
            return
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(policy.launchDelay * 1_000_000_000))
            guard let self else { return }
            await self.performCheck(manual: false)
        }
    }

    // MARK: - 检查

    private func performCheck(manual: Bool) async {
        guard !isBusy else { return }
        guard let currentVersion else {
            phase = .failed(Failure(reason: .check, detail: "missing CFBundleShortVersionString", release: nil))
            return
        }
        phase = .checking
        AppLog.info(.general, "update check start manual=\(manual) current=\(currentVersion.displayString)")
        MacUpdateCache.removeExpiredDownloads()

        let result = await client.check(currentVersion: currentVersion, architecture: .current)
        preferences.markChecked()

        switch result {
        case .upToDate(let version):
            AppLog.info(.general, "✅ update check up-to-date current=\(version.displayString)")
            phase = manual ? .upToDate(version) : .idle
        case .available(let release):
            let primary = release.githubAsset == nil ? "site" : "github"
            let mirror = release.mirrorAsset == nil ? "none" : "site"
            AppLog.info(
                .general,
                "ℹ️ update check available version=\(release.version.displayString) primary=\(primary) mirror=\(mirror)"
            )
            let policy = UpdateSchedulePolicy()
            if !manual && !policy.shouldPresent(version: release.version, skippedVersion: preferences.skippedVersion) {
                AppLog.info(.general, "update auto check suppressed: version \(release.version.displayString) skipped")
                phase = .idle
                return
            }
            phase = .available(release)
            if !manual { presentWindow() }
        case .failed(let failure):
            AppLog.warn(.general, "⚠️ update check failed reason=\(failure.reason.rawValue) detail=\(failure.detail)")
            phase = manual
                ? .failed(Failure(reason: .check, detail: failure.detail, release: nil))
                : .idle
        }
    }

    // MARK: - 下载

    func download() {
        guard case .available(let release) = phase else { return }
        startDownload(release)
    }

    private func startDownload(_ release: UpdateRelease) {
        guard let asset = release.primaryAsset else {
            phase = .failed(Failure(reason: .missingAsset, detail: "no asset", release: release))
            return
        }
        let destination = MacUpdateCache.fileURL(version: release.version, architecture: .current)
        phase = .downloading(release)
        progress = UpdateDownloadProgress(bytes: 0, total: asset.byteCount ?? 0, bytesPerSecond: 0)
        AppLog.info(
            .general,
            "update download start version=\(release.version.displayString) source=\(release.githubAsset == nil ? "site" : "github")"
        )
        let downloader = MacUpdateDownloader(
            primary: asset,
            mirror: release.mirrorAsset,
            destination: destination,
            progress: { [weak self] snapshot in
                self?.progress = snapshot
            },
            completion: { [weak self] result in
                self?.handleDownload(result, release: release)
            }
        )
        self.downloader = downloader
        downloader.start()
    }

    func cancelDownload() {
        guard case .downloading(let release) = phase else { return }
        AppLog.info(.general, "update download cancelled by user")
        phase = .available(release)
        // 释放由完成回调统一延后处理（避免在下载器的 finish 栈上析构它）。
        downloader?.cancel()
    }

    private func handleDownload(
        _ result: Result<MacUpdateDownloadResult, MacUpdateDownloadFailure>,
        release: UpdateRelease
    ) {
        // 下载器回调发生在它自己的 finish 栈里：延后一拍释放，避免在回调栈上析构。
        Task { @MainActor [weak self] in
            self?.downloader = nil
        }
        switch result {
        case .failure(.cancelled):
            phase = .available(release)
        case .failure(let failure):
            AppLog.error(.general, "❌ update download failed detail=\(failure)")
            phase = .failed(Failure(reason: .download, detail: String(describing: failure), release: release))
        case .success(let download):
            verify(download.fileURL, asset: download.asset, release: release)
        }
    }

    // MARK: - 校验

    private func verify(_ fileURL: URL, asset: UpdateAsset, release: UpdateRelease) {
        let expected = asset.sha256
        phase = .verifying(release, .checksum)
        Task { [weak self] in
            let digest = await Task.detached(priority: .userInitiated) {
                (try? UpdateSHA256.hexDigest(ofFileAt: fileURL)) ?? ""
            }.value
            guard let self else { return }
            guard digest == expected else {
                AppLog.error(.general, "❌ update checksum mismatch expected=\(expected) actual=\(digest)")
                try? FileManager.default.removeItem(at: fileURL)
                self.phase = .failed(
                    Failure(reason: .checksum, detail: "expected=\(expected) actual=\(digest)", release: release)
                )
                return
            }
            AppLog.info(.general, "✅ update checksum ok")
            self.phase = .verifying(release, .signature)
            let verdict = await MacUpdateVerifier.verifyGatekeeper(dmgURL: fileURL)
            guard verdict.ok else {
                AppLog.warn(.general, "⚠️ update signature check failed detail=\(verdict.detail)")
                self.phase = .failed(
                    Failure(reason: .signature, detail: verdict.detail, release: release)
                )
                return
            }
            AppLog.info(.general, "✅ update signature ok")
            self.phase = .ready(release, fileURL)
        }
    }

    // MARK: - 窗内动作

    func dismiss() {
        MacUpdateWindowController.shared.dismiss()
    }

    func skipVersion() {
        guard case .available(let release) = phase else { return }
        preferences.skip(version: release.version)
        AppLog.info(.general, "update skip version=\(release.version.displayString)")
        phase = .idle
        dismiss()
    }

    func retry() {
        guard case .failed(let failure) = phase else {
            checkManually()
            return
        }
        if let release = failure.release {
            startDownload(release)
        } else {
            checkManually()
        }
    }

    func openInstaller() {
        guard case .ready(_, let url) = phase else { return }
        AppLog.info(.general, "update open installer")
        MacUpdateVerifier.openInstaller(url)
        // 打开安装包后退出：把新版拖进「应用程序」覆盖旧版时，旧版不能在运行。
        // 延迟 1.2 秒留给 DiskImageMounter 挂载，随后在主线程正常退出。
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            AppLog.info(.general, "update quit for install")
            NSApp.terminate(nil)
        }
    }

    func revealInstaller() {
        guard case .ready(_, let url) = phase else { return }
        MacUpdateVerifier.revealInFinder(url)
    }

    func openReleasePage() {
        if case .failed(let failure) = phase, let url = failure.release?.releasePageURL {
            MacUpdateVerifier.openURL(url)
            return
        }
        if let url = URL(string: "https://www.daxmate.cn/products/tingfi") {
            MacUpdateVerifier.openURL(url)
        }
    }

    private func presentWindow() {
        MacUpdateWindowController.shared.present()
    }
}
