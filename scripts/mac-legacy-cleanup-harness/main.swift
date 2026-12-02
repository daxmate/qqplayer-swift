//
//  main.swift — MacLegacyAppCleanupLogic 的 swiftc 断言
//
//  为什么在这里而不是 TingFiTests：仓库没有 macOS 单测 target（TingFiTests 的
//  SDKROOT=iphoneos），`TingFi/Mac/*` 不编 iOS。与 `scripts/mac-view-menu-harness`
//  同策略：swiftc 直编**生产源码**（不复制实现），在 macOS 上真跑断言；
//  CI 由 `scripts/run-legacy-cleanup-tests.sh` 在 macOS job 执行（不起模拟器）。
//

import Foundation

/// `String.localized` 在 App 里由 LocalizationHelper 提供；本 harness 只编纯逻辑
/// 生产源码，不编那份文件，故补同形替身（与 reco-v4-harness/shims.swift 一致）。
extension String {
    var localized: String { self }

    func localized(with arguments: CVarArg...) -> String {
        String(format: self, arguments: arguments)
    }
}

var checks = 0
var failures: [String] = []

func expectTrue(_ condition: Bool, _ message: String) {
    checks += 1
    guard condition else {
        failures.append(message)
        print("  ❌ \(message)")
        return
    }
    print("  ✅ \(message)")
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
    checks += 1
    guard actual == expected else {
        failures.append("\(message)：实际 \(actual)，期望 \(expected)")
        print("  ❌ \(message)：实际 \(actual)，期望 \(expected)")
        return
    }
    print("  ✅ \(message)")
}

enum HarnessError: Error, LocalizedError {
    case simulated

    var errorDescription: String? { "模拟 trash 失败" }
}

func runChecks() -> Int {
    let suiteName = "tingfi.macLegacyCleanup.harness"
    guard let defaults = UserDefaults(suiteName: suiteName) else {
        print("❌ 无法创建 UserDefaults suite \(suiteName)")
        return 1
    }
    defaults.removePersistentDomain(forName: suiteName)

    let fileManager = FileManager.default
    let fakeBundle = URL(fileURLWithPath: "/Applications/TingFi.app", isDirectory: true)
    let logic = MacLegacyAppCleanupLogic(
        fileManager: fileManager,
        defaults: defaults,
        currentBundleURL: fakeBundle,
        currentVersion: "2.3.2"
    )

    print("▶ 候选路径")
    let candidates = MacLegacyAppCleanupLogic.defaultCandidateURLs(fileManager: fileManager)
    expectEqual(candidates.count, 2, "候选路径共 2 个")
    expectEqual(candidates[0].path, "/Applications/QQPlayer.app", "/Applications 下旧版路径")
    let homePath = fileManager.homeDirectoryForCurrentUser.path
    expectTrue(candidates[1].path.hasPrefix(homePath), "~/Applications 路径来自 homeDirectoryForCurrentUser")
    expectTrue(candidates[1].path.hasSuffix("/Applications/QQPlayer.app"), "~/Applications 下旧版路径")

    print("▶ 存在性判定 / 排除当前 bundle")
    let tempRoot = fileManager.temporaryDirectory
        .appendingPathComponent("legacy-cleanup-\(UUID().uuidString)", isDirectory: true)
    let installedURL = tempRoot.appendingPathComponent("QQPlayer.app", isDirectory: true)
    let missingURL = tempRoot.appendingPathComponent("Missing.app", isDirectory: true)
    try? fileManager.createDirectory(at: installedURL, withIntermediateDirectories: true)
    defer { try? fileManager.removeItem(at: tempRoot) }

    let found = logic.installedLegacyApps(candidates: [installedURL, missingURL])
    expectEqual(found.count, 1, "只返回真实存在的候选")
    expectEqual(found.first?.standardizedFileURL.path, installedURL.standardizedFileURL.path, "返回存在的旧版路径")

    let selfLogic = MacLegacyAppCleanupLogic(
        fileManager: fileManager,
        defaults: defaults,
        currentBundleURL: installedURL,
        currentVersion: "2.3.2"
    )
    expectEqual(selfLogic.installedLegacyApps(candidates: [installedURL]).count, 0, "当前正在运行的 bundle 不算旧版")

    print("▶ 同版本只提示一次 / 稍后再说记忆")
    expectTrue(logic.shouldPrompt(installed: found), "首个版本检测到旧版时提示")
    logic.rememberSkip()
    expectEqual(defaults.string(forKey: MacLegacyAppCleanupLogic.skippedVersionKey), "2.3.2", "「稍后再说」记住当前版本")
    expectTrue(!logic.shouldPrompt(installed: found), "同版本不再提示")

    let nextVersion = MacLegacyAppCleanupLogic(
        fileManager: fileManager,
        defaults: defaults,
        currentBundleURL: fakeBundle,
        currentVersion: "2.4.0"
    )
    expectTrue(nextVersion.shouldPrompt(installed: found), "升级版本后重新提示")
    expectTrue(!logic.shouldPrompt(installed: []), "没有旧版时不提示")

    print("▶ 废纸篓动作（成功 / 失败都不崩）")
    let failure = logic.trash(installedURL) { _ in throw HarnessError.simulated }
    switch failure {
    case .success:
        expectTrue(false, "注入失败的 trash 应返回 failure")
    case .failure(let error):
        expectTrue(error.localizedDescription.contains("模拟"), "failure 携带原始错误：\(error.localizedDescription)")
    }
    let success = logic.trash(installedURL) { _ in }
    if case .failure(let error) = success {
        expectTrue(false, "注入成功的 trash 不应失败：\(error)")
    } else {
        expectTrue(true, "注入成功的 trash 返回 success")
    }

    print("")
    if failures.isEmpty {
        print("✅ 全部通过（\(checks) 项断言）")
        return 0
    }
    print("❌ \(failures.count)/\(checks) 项断言失败")
    for failure in failures {
        print("   - \(failure)")
    }
    return 1
}

exit(Int32(runChecks()))
