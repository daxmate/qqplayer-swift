//
//  ScanCoalescingPolicy.swift
//  TingFi
//
//  FSEvents 自动重扫的**合并决策**纯逻辑（平台无关，可单测）。
//
//  背景（2026-12-05 内存/CPU 硬化批 B）：FSEvents 去抖窗口只有 2s，一次批量导入
//  （或同步落盘一批文件）会在几秒内连续触发多轮全量扫描；扫描尾部还要跑一轮改名
//  自愈（全库 parseMetadata），背靠背重扫纯属浪费。用户主动入口（侧栏刷新 /
//  文件菜单 / 导入后显式刷新）仍走 `LibraryIndexer.requestScan()` 的原有语义
//  （空闲立即、扫描中排队），**不**受本策略约束。
//
//  规则：
//  - 扫描中 → 只记一个「待补扫」标记，等本轮结束后**延迟 gap** 再起（不背靠背）；
//  - 空闲且从未扫过 / 距上次扫描结束 ≥ gap → 立即起扫；
//  - 否则 → 排一个延迟任务（gap - 已过时间）；到期前重复请求由调用方合并
//    （只保留最早那一个截止时间）。
//
//  时长常量与决策函数分开，便于注入测试；不在这里起任何 Timer/Task。
//

import Foundation

enum ScanCoalescingPolicy {
    /// 自动重扫的最小间隔（= 距上次扫描结束的静默窗）。
    static let minimumGap: TimeInterval = 8

    /// 一次自动重扫请求应采取的即时动作。
    enum Action: Equatable {
        /// 立即开扫。
        case startNow
        /// 延迟指定秒数后开扫（已在排队的任务应被合并，不重复排）。
        case schedule(after: TimeInterval)
        /// 正在扫描：只记待补扫，结束后按 gap 延迟再起。
        case deferUntilIdle
    }

    /// 决策入口（纯函数）。
    /// - Parameters:
    ///   - elapsedSinceLastScanEnd: 距上次扫描结束的秒数；nil = 本进程还没扫过。
    ///   - gap: 最小间隔（秒），默认 `minimumGap`。
    ///   - isIndexing: 当前是否正在扫描。
    static func action(
        elapsedSinceLastScanEnd: TimeInterval?,
        gap: TimeInterval = minimumGap,
        isIndexing: Bool
    ) -> Action {
        if isIndexing {
            return .deferUntilIdle
        }
        guard let elapsed = elapsedSinceLastScanEnd else {
            return .startNow
        }
        if elapsed >= gap {
            return .startNow
        }
        return .schedule(after: gap - max(0, elapsed))
    }
}
