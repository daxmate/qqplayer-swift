//
//  MacLegacyAppCleanup.swift
//  TingFi
//
//  旧版 QQPlayer.app 清理提示（TingFiMac target only，2026-12-01）。
//
//  背景：App 已改名 TingFi（bundle id 不变），老用户机器上可能仍留着旧的
//  /Applications/QQPlayer.app。两个 App 并存不会互相覆盖数据（bundle id / 数据目录
//  各自独立），但误开旧版会让人以为「新版没生效」，也白占磁盘。
//
//  设计要点：
//  - 判定与 UI 分离：`MacLegacyAppCleanupLogic` 是纯逻辑（候选路径 / 存在性 /
//    同版本去重记忆 / 废纸篓动作可注入），由 `scripts/run-legacy-cleanup-tests.sh`
//    swiftc 直编断言；`MacLegacyAppCleanupPresenter` 才是 AppKit 弹窗。
//  - 不阻塞启动：候选路径探测放在 detached 任务，弹窗延后到主窗出现之后
//    （见 TingFiMacApp 的 `.modifier(MacLegacyAppCleanupPrompt())`）。
//  - 同一版本只打扰一次：点「稍后再说」记 `legacyCleanup.skippedVersion`，
//    同版本不再提示；升级版本后会再提示一次。
//

import AppKit
import SwiftUI

// MARK: - 纯逻辑（可直编测试）

struct MacLegacyAppCleanupLogic {
    /// 上一次「稍后再说」记录的版本号（UserDefaults 键）。
    static let skippedVersionKey = "legacyCleanup.skippedVersion"
    /// 旧版 App 名称（改名前的产物名）。
    static let legacyAppName = "QQPlayer.app"

    let fileManager: FileManager
    let defaults: UserDefaults
    let currentBundleURL: URL?
    let currentVersion: String

    init(
        fileManager: FileManager = .default,
        defaults: UserDefaults = .standard,
        currentBundleURL: URL? = Bundle.main.bundleURL,
        currentVersion: String = MacLegacyAppCleanupLogic.bundleVersion()
    ) {
        self.fileManager = fileManager
        self.defaults = defaults
        self.currentBundleURL = currentBundleURL
        self.currentVersion = currentVersion
    }

    /// 当前 App 的营销版本号（Info.plist 的 CFBundleShortVersionString）。
    static func bundleVersion(bundle: Bundle = .main) -> String {
        (bundle.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0"
    }

    /// 候选路径：/Applications 与 ~/Applications。
    /// 用 `homeDirectoryForCurrentUser` 推导，不硬编码 /Users/。
    static func defaultCandidateURLs(fileManager: FileManager = .default) -> [URL] {
        [
            URL(fileURLWithPath: "/Applications", isDirectory: true)
                .appendingPathComponent(legacyAppName, isDirectory: true),
            fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications", isDirectory: true)
                .appendingPathComponent(legacyAppName, isDirectory: true),
        ]
    }

    /// 该路径是否就是当前正在运行的 bundle（避免把新版自己当成旧版）。
    func isCurrentBundle(_ url: URL) -> Bool {
        guard let currentBundleURL else { return false }
        let lhs = url.standardizedFileURL.resolvingSymlinksInPath().path
        let rhs = currentBundleURL.standardizedFileURL.resolvingSymlinksInPath().path
        return lhs == rhs
    }

    /// 真实存在、且不是当前 bundle 的旧版 App（去重）。
    func installedLegacyApps(candidates: [URL]? = nil) -> [URL] {
        let list = candidates ?? Self.defaultCandidateURLs(fileManager: fileManager)
        var seen = Set<String>()
        return list.filter { url in
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  isDirectory.boolValue
            else { return false }
            guard !isCurrentBundle(url) else { return false }
            return seen.insert(url.standardizedFileURL.path).inserted
        }
    }

    /// 是否该弹提示：有旧版，且本版本还没被「稍后再说」过。
    func shouldPrompt(installed: [URL]) -> Bool {
        guard !installed.isEmpty else { return false }
        return defaults.string(forKey: Self.skippedVersionKey) != currentVersion
    }

    /// 记下「稍后再说」的版本，同版本不再提示。
    func rememberSkip(version: String? = nil) {
        defaults.set(version ?? currentVersion, forKey: Self.skippedVersionKey)
    }

    /// 移到废纸篓。失败不静默：返回 Result 由调用方给出用户可见反馈。
    /// `move` 可注入，便于测试失败分支。
    func trash(_ url: URL, using move: ((URL) throws -> Void)? = nil) -> Result<Void, Error> {
        do {
            let action = move ?? { target in
                try FileManager.default.trashItem(at: target, resultingItemURL: nil)
            }
            try action(url)
            return .success(())
        } catch {
            return .failure(error)
        }
    }
}

// MARK: - AppKit 弹窗（延后到主窗出现后）

@MainActor
enum MacLegacyAppCleanupPresenter {
    /// 启动后调用：先等主窗稳定，再在后台探测候选路径，最后弹窗。
    static func handleLaunch(delayNanoseconds: UInt64 = 2_000_000_000) async {
        try? await Task.sleep(nanoseconds: delayNanoseconds)

        let logic = MacLegacyAppCleanupLogic()
        // 只把 Sendable 值带进后台：存在性探测是文件 IO，不在主线程做。
        let candidates = MacLegacyAppCleanupLogic.defaultCandidateURLs()
        let bundleURL = logic.currentBundleURL
        let installed = await Task.detached(priority: .utility) {
            MacLegacyAppCleanupLogic(currentBundleURL: bundleURL)
                .installedLegacyApps(candidates: candidates)
        }.value

        guard logic.shouldPrompt(installed: installed) else { return }
        presentAlert(for: installed, logic: logic)
    }

    private static func presentAlert(for installed: [URL], logic: MacLegacyAppCleanupLogic) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "mac_legacy_detected_title".localized
        alert.informativeText = """
        本 App 已改名为 TingFi（功能与数据不变）。检测到机器上仍保留旧版 TingFi，        两个 App 会同时存在：
        \(installed.map(\.path).joined(separator: "\n"))

        建议删除旧版，避免误开旧版或重复占用磁盘空间。删除只是移到废纸篓，可随时恢复。
        """
        alert.addButton(withTitle: "mac_legacy_move_to_trash".localized)
        alert.addButton(withTitle: "mac_legacy_later".localized)

        guard alert.runModal() == .alertFirstButtonReturn else {
            logic.rememberSkip()
            return
        }

        var failures: [(URL, Error)] = []
        for app in installed {
            if case .failure(let error) = logic.trash(app) {
                failures.append((app, error))
            }
        }

        if failures.isEmpty {
            let done = NSAlert()
            done.alertStyle = .informational
            done.messageText = "mac_legacy_moved_title".localized
            done.informativeText = "mac_legacy_moved_info".localized
            done.addButton(withTitle: "mac_legacy_ok".localized)
            done.runModal()
        } else {
            let detail = failures
                .map { "\($0.0.path)：\($0.1.localizedDescription)" }
                .joined(separator: "\n")
            let failed = NSAlert()
            failed.alertStyle = .warning
            failed.messageText = "mac_legacy_delete_failed_title".localized
            failed.informativeText = """
            以下旧版 App 未能移到废纸篓，请手动删除：
            \(detail)
            """
            failed.addButton(withTitle: "mac_legacy_ok".localized)
            failed.runModal()
        }
    }
}

// MARK: - 接入主窗

/// 主窗内容挂上 `.modifier(MacLegacyAppCleanupPrompt())` 即可在窗口出现后检查一次。
struct MacLegacyAppCleanupPrompt: ViewModifier {
    func body(content: Content) -> some View {
        content.task {
            await MacLegacyAppCleanupPresenter.handleLaunch()
        }
    }
}
