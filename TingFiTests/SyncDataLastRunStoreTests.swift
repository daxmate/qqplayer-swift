//
//  SyncDataLastRunStoreTests.swift
//  TingFiTests
//
//  2026-12-04：App 级「最近一次数据同步结果」（`SyncDataLastRunStore`）与
//  面板展示来源判定（`SyncDataDisplayReport.resolve`）的口径。
//
//  为什么单测：用户 14:47 的事故是「自动轮实际跑完，面板却回到『还没有同步过播放数据』」
//  ——这是用户可见行为，必须由测试锁住：只记已收尾、最新覆盖、面板 / 底栏读同一份。
//

import Foundation
import Testing

@testable import TingFi

@Suite(.serialized)
struct SyncDataLastRunStoreTests {
    /// 造一份报告；`applied` 用来区分「哪一份」。
    private func makeReport(finished: Bool, applied: Int = 0) -> SyncDataSyncReport {
        var report = SyncDataSyncReport()
        report.tally.accumulate(.applied, entity: .favorite, count: applied)
        report.isFinished = finished
        return report
    }

    @MainActor
    @Test("只接受已收尾：未收尾的半成品被拒，且不覆盖已记下的结果")
    func rejectsUnfinishedReport() {
        let store = SyncDataLastRunStore.shared
        store.reset()
        defer { store.reset() }

        store.record(makeReport(finished: true, applied: 1))
        #expect(store.report?.appliedEntries == 1)
        #expect(store.finishedAt != nil)

        store.record(makeReport(finished: false, applied: 9))
        #expect(store.report?.appliedEntries == 1, "未收尾的报告不得覆盖上一次结果")
    }

    @MainActor
    @Test("最新一次已收尾结果覆盖旧值，finishedAt 同步更新")
    func latestFinishedWinsAndStampUpdates() {
        let store = SyncDataLastRunStore.shared
        store.reset()
        defer { store.reset() }
        let first = Date(timeIntervalSince1970: 1_000)
        let second = Date(timeIntervalSince1970: 2_000)

        store.record(makeReport(finished: true, applied: 3), at: first)
        #expect(store.finishedAt == first)

        store.record(makeReport(finished: true, applied: 13), at: second)
        #expect(store.report?.appliedEntries == 13)
        #expect(store.finishedAt == second)
    }

    @MainActor
    @Test("reset：结果与收尾时刻一起清空")
    func resetClearsBoth() {
        let store = SyncDataLastRunStore.shared
        store.reset()
        defer { store.reset() }

        store.record(makeReport(finished: true, applied: 5))
        #expect(store.report != nil)
        #expect(store.finishedAt != nil)

        store.reset()
        #expect(store.report == nil)
        #expect(store.finishedAt == nil)
    }

    @Test("展示来源：正在跑 → 本 VM 的实时报告（进度用）")
    func runningUsesOwn() {
        let display = SyncDataDisplayReport.resolve(
            own: makeReport(finished: false, applied: 1),
            isRunning: true,
            stored: makeReport(finished: true, applied: 13)
        )
        #expect(display.appliedEntries == 1)
    }

    @Test("展示来源：空闲 → 一律以 store 为准（自动轮 / 手动轮同一口径）")
    func idleUsesStored() {
        let display = SyncDataDisplayReport.resolve(
            own: SyncDataSyncReport(),
            isRunning: false,
            stored: makeReport(finished: true, applied: 13)
        )
        #expect(display.appliedEntries == 13, "自动轮的最近结果必须能回到面板")
    }

    @Test("展示来源：空闲且 store 为空 → 回退本 VM 报告")
    func idleWithoutStoredFallsBackToOwn() {
        let display = SyncDataDisplayReport.resolve(
            own: makeReport(finished: true, applied: 2),
            isRunning: false,
            stored: nil
        )
        #expect(display.appliedEntries == 2)
    }
}
