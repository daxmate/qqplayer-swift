//
//  SyncDataLastRunStore.swift
//  TingFi
//
//  2026-12-04：App 级「最近一次数据同步结果」（自动轮与手动轮**共用**）。
//
//  背景（用户 2026-12-04 14:47 反馈，日志实证）：连接后自动轮实际跑了
//  （`MacDataSyncAutoRunner: 自动同步收尾（发送=3 应用=13 …）`），但面板随后显示
//  「还没有同步过播放数据。」——自动轮把报告只写进日志就 `finish()` 丢弃了；而面板
//  每次打开都是新的 `MacSyncDataViewModel`（`report` 从空开始）。用户看到的「刚同步完」
//  与「从没同步过」互相矛盾。
//
//  本 store = 进程内唯一「最近结果」：谁跑完谁写（自动轮 / 手动轮同一口径），面板重建
//  后仍能显示这一次的结果。
//  ⚠️ 只活在**进程内**（不持久化）：重启后由下一轮同步重新填充——本批只要求进程内正确，
//  跨启动的「上次同步」不在范围（见任务包 §4.H）。
//
//  展示口径（`SyncDataDisplayReport.resolve`）：正在跑 = 用本 VM 的实时报告（进度用）；
//  否则一律以本 store 为准（已完成的一律看最新一次结果），store 空才回退到本 VM。
//

import Foundation

/// 最近一次「同步数据」的**进程内**结果（App 级单例；自动轮与手动轮共用）。
@MainActor
final class SyncDataLastRunStore {
    static let shared = SyncDataLastRunStore()

    /// 最近一次**已收尾**的报告（nil = 本进程还没跑过）。
    private(set) var report: SyncDataSyncReport?
    /// 该报告的收尾时刻（nil = 还没有结果）。
    private(set) var finishedAt: Date?

    private init() {}

    /// 记录一次结果。**只接受已收尾的报告**（`isFinished`）——进行中的半成品不得覆盖
    /// 上一次结果；最新一次已收尾结果覆盖旧值。
    func record(_ report: SyncDataSyncReport, at date: Date = Date()) {
        guard report.isFinished else { return }
        self.report = report
        finishedAt = date
    }

    /// 清空（会话重置 / 测试夹具）。
    func reset() {
        report = nil
        finishedAt = nil
    }
}

/// 面板该展示哪份报告的**唯一判定**（纯逻辑、零 IO、可单测）。
enum SyncDataDisplayReport {
    /// - Parameters:
    ///   - own: 本视图模型手上的实时报告。
    ///   - isRunning: 本视图模型这一轮是否在跑。
    ///   - stored: `SyncDataLastRunStore` 的最近结果（nil = 本进程还没跑过）。
    /// - Returns: 正在跑 → `own`（进度用）；否则 → `stored ?? own`
    ///   （已完成的一律以最新一次结果为准，自动轮 / 手动轮同一口径）。
    static func resolve(
        own: SyncDataSyncReport,
        isRunning: Bool,
        stored: SyncDataSyncReport?
    ) -> SyncDataSyncReport {
        if isRunning { return own }
        return stored ?? own
    }
}
