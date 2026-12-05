//
//  MacLegacyCleanupTests.swift
//  TingFiMacTests
//
//  迁移自 scripts/run-legacy-cleanup-tests.sh（14 项断言）：旧版 QQPlayer.app
//  候选路径 / 存在性 / 同版本去重 / 废纸篓失败分支。生产逻辑来自
//  TingFi/Mac/MacLegacyAppCleanup.swift（不复制实现）。
//

import Foundation
import XCTest

private enum HarnessError: Error, LocalizedError {
    case simulated

    var errorDescription: String? { "模拟 trash 失败" }
}

final class MacLegacyCleanupTests: XCTestCase {
    func testCandidatePaths() {
        let fileManager = FileManager.default
        let candidates = MacLegacyAppCleanupLogic.defaultCandidateURLs(fileManager: fileManager)

        XCTAssertEqual(candidates.count, 2, "候选路径共 2 个")
        XCTAssertEqual(candidates[0].path, "/Applications/QQPlayer.app", "/Applications 下旧版路径")
        let homePath = fileManager.homeDirectoryForCurrentUser.path
        XCTAssertTrue(candidates[1].path.hasPrefix(homePath), "~/Applications 路径来自 homeDirectoryForCurrentUser")
        XCTAssertTrue(candidates[1].path.hasSuffix("/Applications/QQPlayer.app"), "~/Applications 下旧版路径")
    }

    func testInstalledLegacyAppsExcludesCurrentBundle() throws {
        let fileManager = FileManager.default
        let defaults = MacTestSupport.freshDefaults("legacy-cleanup-exists")
        let fakeBundle = URL(fileURLWithPath: "/Applications/TingFi.app", isDirectory: true)
        let logic = MacLegacyAppCleanupLogic(
            fileManager: fileManager,
            defaults: defaults,
            currentBundleURL: fakeBundle,
            currentVersion: "2.3.2"
        )

        let tempRoot = fileManager.temporaryDirectory
            .appendingPathComponent("legacy-cleanup-\(UUID().uuidString)", isDirectory: true)
        let installedURL = tempRoot.appendingPathComponent("QQPlayer.app", isDirectory: true)
        let missingURL = tempRoot.appendingPathComponent("Missing.app", isDirectory: true)
        try fileManager.createDirectory(at: installedURL, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: tempRoot) }

        let found = logic.installedLegacyApps(candidates: [installedURL, missingURL])
        XCTAssertEqual(found.count, 1, "只返回真实存在的候选")
        XCTAssertEqual(found.first?.standardizedFileURL.path, installedURL.standardizedFileURL.path, "返回存在的旧版路径")

        let selfLogic = MacLegacyAppCleanupLogic(
            fileManager: fileManager,
            defaults: defaults,
            currentBundleURL: installedURL,
            currentVersion: "2.3.2"
        )
        XCTAssertEqual(selfLogic.installedLegacyApps(candidates: [installedURL]).count, 0, "当前正在运行的 bundle 不算旧版")
    }

    func testPromptOncePerVersion() {
        let fileManager = FileManager.default
        let defaults = MacTestSupport.freshDefaults("legacy-cleanup-prompt")
        let fakeBundle = URL(fileURLWithPath: "/Applications/TingFi.app", isDirectory: true)
        let logic = MacLegacyAppCleanupLogic(
            fileManager: fileManager,
            defaults: defaults,
            currentBundleURL: fakeBundle,
            currentVersion: "2.3.2"
        )
        let installed = [URL(fileURLWithPath: "/Applications/QQPlayer.app", isDirectory: true)]

        XCTAssertTrue(logic.shouldPrompt(installed: installed), "首个版本检测到旧版时提示")
        logic.rememberSkip()
        XCTAssertEqual(defaults.string(forKey: MacLegacyAppCleanupLogic.skippedVersionKey), "2.3.2", "「稍后再说」记住当前版本")
        XCTAssertFalse(logic.shouldPrompt(installed: installed), "同版本不再提示")

        let nextVersion = MacLegacyAppCleanupLogic(
            fileManager: fileManager,
            defaults: defaults,
            currentBundleURL: fakeBundle,
            currentVersion: "2.4.0"
        )
        XCTAssertTrue(nextVersion.shouldPrompt(installed: installed), "升级版本后重新提示")
        XCTAssertFalse(logic.shouldPrompt(installed: []), "没有旧版时不提示")
    }

    func testTrashSuccessAndFailureBranches() {
        let fileManager = FileManager.default
        let defaults = MacTestSupport.freshDefaults("legacy-cleanup-trash")
        let logic = MacLegacyAppCleanupLogic(
            fileManager: fileManager,
            defaults: defaults,
            currentBundleURL: URL(fileURLWithPath: "/Applications/TingFi.app", isDirectory: true),
            currentVersion: "2.3.2"
        )
        let target = URL(fileURLWithPath: "/Applications/QQPlayer.app", isDirectory: true)

        let failure = logic.trash(target) { _ in throw HarnessError.simulated }
        switch failure {
        case .success:
            XCTFail("注入失败的 trash 应返回 failure")
        case let .failure(error):
            XCTAssertTrue(error.localizedDescription.contains("模拟"), "failure 携带原始错误：\(error.localizedDescription)")
        }

        let success = logic.trash(target) { _ in }
        if case let .failure(error) = success {
            XCTFail("注入成功的 trash 不应失败：\(error)")
        } else {
            XCTAssertTrue(true, "注入成功的 trash 返回 success")
        }
    }
}
