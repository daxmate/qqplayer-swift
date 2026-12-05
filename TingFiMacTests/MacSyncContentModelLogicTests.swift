//
//  MacSyncContentModelLogicTests.swift
//  TingFiMacTests
//
//  MacSyncContentModel 的**纯决策层**（表驱动 + 边界）：方向 → 内容源、分页拼接、
//  搜索提交、对端错误归一，以及模型对这些唯一入口的接线契约。
//
//  为什么测这些类型：MacSyncContentModel 本体是 @MainActor ObservableObject，构造即
//  需要 SyncHostCenter / DatabaseManager / 两个内容提供者（IO 图）。它把判断委托给
//  SyncUIDirectionContent.swift 的纯类型（同仓纪律：判断不许散在 View / model 里）,
//  模型只执行与发布。这里锁的是那份唯一实现本身。
//
//  范围说明（如实）：生产 SyncUIState.swift / SyncCollectionSelection.swift 会拖入
//  DB / 传输依赖闭包，本 target 不编译它们；它们只以 MacTestStubs.swift 的
//  compile-only 形状参与编译，断言不落在这些桩上。
//

import XCTest

final class MacSyncContentModelLogicTests: XCTestCase {
    // MARK: - 方向 → 内容源（switchDirection 的唯一映射）

    func testDirectionToContentSourceTable() {
        let table: [(SyncTransferDirection?, SyncUIContentSource)] = [
            (nil, .none),
            (.upload, .local),
            (.download, .peer),
        ]
        for (direction, expected) in table {
            XCTAssertEqual(
                SyncUIContentSourceResolver.source(for: direction),
                expected,
                "方向 \(String(describing: direction)) → 内容源"
            )
        }
    }

    func testOnlyDownloadRequiresPeer() {
        XCTAssertFalse(SyncUIContentSourceResolver.requiresPeer(for: nil), "未选方向不要求连接")
        XCTAssertFalse(SyncUIContentSourceResolver.requiresPeer(for: .upload), "上传不需要对端")
        XCTAssertTrue(SyncUIContentSourceResolver.requiresPeer(for: .download), "下载必须连对端")
    }

    // MARK: - 分页拼接（reloadTracks / loadMoreTracks 的唯一入口）

    func testContentPager() {
        let a = SyncUITrackOption(relativePath: "a.m4a", title: "A", artistName: nil, fileSize: nil)
        let b = SyncUITrackOption(relativePath: "b.m4a", title: "B", artistName: "X", fileSize: 10)
        let a2 = SyncUITrackOption(relativePath: "a.m4a", title: "A2", artistName: nil, fileSize: nil)
        XCTAssertEqual(
            SyncUIContentPager.merge(existing: [a], page: [b, a2], reset: false),
            [a, b],
            "追加：按 relativePath 去重、先到者优先"
        )
        XCTAssertEqual(
            SyncUIContentPager.merge(existing: [a], page: [b], reset: true),
            [b],
            "reset：替换而不是追加"
        )
        XCTAssertEqual(SyncUIContentPager.nextOffset(loadedCount: 37), 37, "下一页起点 = 已加载条数")
        XCTAssertEqual(SyncUIContentPager.nextOffset(loadedCount: -3), 0, "负数按 0（防御脏值）")
    }

    // MARK: - 搜索提交（applySearch 的唯一语义）

    func testSearchGate() {
        var gate = SyncUISearchGate()
        XCTAssertFalse(gate.stage("   "), "空白归一后与已生效相同 → 不重启计时")
        XCTAssertTrue(gate.stage("  hello  "), "有新输入 → 重启计时")
        XCTAssertTrue(gate.commit(), "去抖到期提交：查询真的变了 → 需要从第一页重新加载")
        XCTAssertEqual(gate.appliedQuery, "hello", "提交后生效查询是归一值")
        XCTAssertFalse(gate.commit(), "已提交过 → 不再重复加载")
        XCTAssertFalse(gate.stage("hello"), "输入与已生效相同 → 不需要重启")
        gate.reset()
        XCTAssertEqual(gate.appliedQuery, "", "reset 清空生效查询")
        XCTAssertTrue(gate.stage("x"), "reset 后任何输入都需要重新计时")
    }

    func testSearchGateTruncatesToProtocolLimit() {
        let long = String(repeating: "a", count: SyncUISearchGate.maxQueryLength + 20)
        XCTAssertEqual(
            SyncUISearchGate.normalize(long).count,
            SyncUISearchGate.maxQueryLength,
            "归一截断到协议上限（不另起一套长度）"
        )
    }

    // MARK: - 对端错误归一（contentFailure / 提示键的唯一来源）

    func testPeerContentErrorMapping() {
        let table: [(SyncPeerLibraryClient.ClientError, SyncUIPeerContentError)] = [
            (.sessionNotReady, .sessionNotReady),
            (.timeout, .timeout),
            (.cancelled, .cancelled),
            (.sessionClosed, .sessionClosed),
            (.sendFailed("x"), .sendFailed("x")),
        ]
        for (clientError, expected) in table {
            XCTAssertEqual(SyncUIPeerContentError.from(clientError), expected, "错误归一：\(clientError)")
        }
        XCTAssertEqual(SyncUIPeerContentError.from(NSError(domain: "x", code: 1)), .other, "非客户端错误 → other")
        XCTAssertFalse(SyncUIPeerContentError.cancelled.isUserVisibleFailure, "用户主动取消不展示为失败")
        XCTAssertTrue(SyncUIPeerContentError.timeout.isUserVisibleFailure, "超时是用户可见失败")
        XCTAssertEqual(SyncUIPeerContentError.notConnected.messageKey, "sync_peer_error_not_connected", "未连接提示键")
    }

    // MARK: - 接线契约（模型只走这些唯一入口）

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    func testModelUsesSingleDecisionEntries() throws {
        let path = repoRoot.appendingPathComponent("TingFi/Mac/MacSyncContentModel.swift").path
        let source = try String(contentsOfFile: path, encoding: .utf8)
        let smartPath = repoRoot.appendingPathComponent("TingFi/Mac/MacSyncContentModel+SmartSnapshot.swift").path
        let smartSource = try String(contentsOfFile: smartPath, encoding: .utf8)

        XCTAssertTrue(
            source.contains("SyncUIContentSourceResolver.source(for: direction)"),
            "switchDirection 必须走方向 → 内容源唯一入口"
        )
        XCTAssertTrue(
            source.contains("SyncUIContentPager.merge("),
            "分页拼接必须走唯一入口（不自己拼数组）"
        )
        XCTAssertTrue(
            source.contains("searchGate.stage(trackQuery)") && source.contains("searchGate.commit()"),
            "applySearch 必须走搜索闸门唯一入口"
        )
        XCTAssertTrue(
            smartSource.contains("SyncSmartSnapshotPlan.decide("),
            "智能源勾选必须走快照决策唯一入口（+SmartSnapshot 扩展）"
        )
        XCTAssertTrue(
            source.contains("resetContentState()") && source.contains("clearSelection(persist: true)"),
            "切方向必须重置内容态并清空选择集（跨方向标识空间不同）"
        )
    }
}
