//
//  ScanCoalescingPolicyTests.swift
//  TingFiTests
//
//  FSEvents 自动重扫的合并决策（2026-12-05 内存硬化批 B）防回归测试。
//
//  背景：FSEvents 去抖只有 2s，批量导入/同步会在几秒内连续触发多轮全量扫描，
//  扫描尾部还有改名自愈（全库 parseMetadata）——背靠背重扫纯浪费。
//  硬化后：自动触发走 requestScanCoalesced()，按「距上次扫描结束 ≥8s」合并；
//  用户主动入口 requestScan() 语义不变（立即/排队）。
//
//  本文件只测纯决策函数（不依赖 Timer/Task）；调度接线由
//  LibraryIndexer.requestScanCoalesced() 按该函数分支执行。
//

import Foundation
import Testing

@testable import TingFi

struct ScanCoalescingPolicyTests {
    @Test("从未扫过且空闲 → 立即开扫")
    func firstScanStartsNow() {
        #expect(
            ScanCoalescingPolicy.action(elapsedSinceLastScanEnd: nil, isIndexing: false) == .startNow
        )
    }

    @Test("空闲且距上次扫描结束 ≥8s → 立即开扫")
    func idleBeyondGapStartsNow() {
        #expect(
            ScanCoalescingPolicy.action(elapsedSinceLastScanEnd: 8, isIndexing: false) == .startNow
        )
        #expect(
            ScanCoalescingPolicy.action(elapsedSinceLastScanEnd: 30, isIndexing: false) == .startNow
        )
    }

    @Test("空闲但距上次扫描结束不足 8s → 延迟到满间隔")
    func idleWithinGapSchedules() {
        #expect(
            ScanCoalescingPolicy.action(elapsedSinceLastScanEnd: 3, isIndexing: false)
                == .schedule(after: 5)
        )
        #expect(
            ScanCoalescingPolicy.action(elapsedSinceLastScanEnd: 0, isIndexing: false)
                == .schedule(after: 8)
        )
    }

    @Test("扫描中 → 只记待补扫（不排队立即重扫、不背靠背）")
    func indexingDefers() {
        #expect(
            ScanCoalescingPolicy.action(elapsedSinceLastScanEnd: nil, isIndexing: true) == .deferUntilIdle
        )
        #expect(
            ScanCoalescingPolicy.action(elapsedSinceLastScanEnd: 100, isIndexing: true) == .deferUntilIdle
        )
    }

    @Test("时钟回拨（负 elapsed）不会给出超长延迟")
    func negativeElapsedClamped() {
        #expect(
            ScanCoalescingPolicy.action(elapsedSinceLastScanEnd: -5, isIndexing: false)
                == .schedule(after: ScanCoalescingPolicy.minimumGap)
        )
    }

    @Test("间隔常量 = 8s（改小会让自动重扫重新贴脸）")
    func minimumGapPinned() {
        #expect(ScanCoalescingPolicy.minimumGap == 8)
    }

    @Test("requestScanCoalesced 在空闲首次请求时立即起扫；markScanEnded 记录结束时刻")
    @MainActor
    func indexerWiringFirstRequestStartsScan() {
        let indexer = LibraryIndexer()
        #expect(indexer.lastScanEndedAt == nil)

        indexer.requestScanCoalesced()
        #expect(indexer.isIndexing)

        // 立即收掉：本用例只验证接线（起扫 + 结束时刻），不真跑扫描
        indexer.stop()
        #expect(indexer.lastScanEndedAt != nil)
        #expect(!indexer.isIndexing)
    }

    @Test("扫描中自动请求只记待补扫位")
    @MainActor
    func indexerWiringRecordsPendingWhileIndexing() {
        let indexer = LibraryIndexer()
        indexer.requestScanCoalesced()
        #expect(indexer.isIndexing)

        indexer.requestScanCoalesced()
        #expect(indexer.pendingCoalescedRescan)

        indexer.stop()
        // stop = 用户终止：待补扫位一并作废（不再自动拉起）
        #expect(!indexer.pendingCoalescedRescan)
        #expect(!indexer.isIndexing)
    }
}
