//
//  SyncSmartSnapshotPlanTests.swift
//  TingFiTests
//
//  P1b-2（2026-12-03）：智能源「整组勾选 = 快照」纯逻辑回归：
//  - 对端分页聚合：逐页拼接 + 去非法 / 去重 / 升序
//  - 空结果 → `.empty`（不写入选择集）
//  - 取消勾选 → `.remove`（不取数）
//  - 有内容 → `.write(paths:)`
//  - 代际令牌：方向切换 / 关面板后旧结果不写入
//
//  仅覆盖能与 UI / 网络解耦的部分；真实分页与帧互斥由 CI 上的
//  MacSyncContentModel 行为验证（本地禁起模拟器）。
//

import Foundation
import Testing

@testable import TingFi

struct SyncSmartSnapshotPlanTests {
    @Test("分页聚合：多页拼接后去非法 / 去重 / 升序")
    func aggregatesPages() {
        let pages = [
            ["Album/b.flac", "Album/a.flac"],
            ["Album/a.flac", "../escape.flac", "", "Album/c.flac"],
        ]
        #expect(
            SyncSmartSnapshotPlan.relativePaths(fromPagePaths: pages)
                == ["Album/a.flac", "Album/b.flac", "Album/c.flac"]
        )
    }

    @Test("空结果 → .empty（调用方不得写入快照）")
    func emptyPagesProduceEmptyPlan() {
        #expect(SyncSmartSnapshotPlan.decide(isSelected: false, pagePaths: []) == .empty)
        #expect(SyncSmartSnapshotPlan.decide(isSelected: false, pagePaths: [["../x.flac"]]) == .empty)
        #expect(SyncSmartSnapshotPlan.decide(isSelected: false, pagePaths: [[""]]) == .empty)
    }

    @Test("取消勾选 → .remove，且不需要分页结果")
    func deselectRemoves() {
        #expect(SyncSmartSnapshotPlan.decide(isSelected: true, pagePaths: []) == .remove)
        #expect(
            SyncSmartSnapshotPlan.decide(isSelected: true, pagePaths: [["Album/a.flac"]])
                == .remove
        )
    }

    @Test("有内容 → .write（路径已归一）")
    func writesNormalizedPaths() {
        let plan = SyncSmartSnapshotPlan.decide(
            isSelected: false,
            pagePaths: [["Album/b.flac", "Album/a.flac", "Album/b.flac"]]
        )
        #expect(plan == .write(paths: ["Album/a.flac", "Album/b.flac"]))
    }

    @Test("代际令牌：同代写入，换代丢弃（方向切换 / 关面板）")
    func generationGuard() {
        let token = SyncSmartSnapshotToken(generation: 3)
        #expect(token.isCurrent(3))
        #expect(!token.isCurrent(4))
        #expect(!token.isCurrent(2))
    }
}
