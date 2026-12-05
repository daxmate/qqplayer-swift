//
//  LibraryIndexer+Coalescing.swift
//  TingFi
//
//  FSEvents 自动重扫的**合并调度**（2026-12-05 内存/CPU 硬化批 B）。
//
//  决策纯逻辑在 `ScanCoalescingPolicy`（可单测，不碰 Timer）；本文件只做接线：
//  状态位（`lastScanEndedAt` / `pendingCoalescedRescan` / `coalescedRescanTask`，
//  三个 stored property 必须留在主文件）+ 至多一个延迟任务。
//
//  为什么单独成文件：`LibraryIndexer.swift` 已到结构预算的 600 行上限
//  （`StructuralBudgetContractTests` 棘轮），调度接线分片出去、行为零变化。
//
//  用户主动入口 `requestScan()` 语义不变（立即 / 排队）；自动触发走
//  `requestScanCoalesced()`：扫描中只记一个待补扫位，结束后延迟最小间隔再起。
//

import Foundation

extension LibraryIndexer {
    /// 自动触发（FSEvents 曲库变更）专用入口：按 `ScanCoalescingPolicy` 合并连续请求。
    /// 空闲且距上次扫描结束不足最小间隔 → 延迟；扫描中 → 记待补扫，结束后延迟再起。
    /// 用户主动刷新请用 `requestScan()`（不延迟）。
    func requestScanCoalesced() {
        let elapsed = lastScanEndedAt.map { Date().timeIntervalSince($0) }
        switch ScanCoalescingPolicy.action(
            elapsedSinceLastScanEnd: elapsed,
            isIndexing: isIndexing
        ) {
        case .startNow:
            pendingCoalescedRescan = false
            cancelCoalescedRescan()
            start()
        case let .schedule(delay):
            scheduleCoalescedRescan(after: delay)
        case .deferUntilIdle:
            pendingCoalescedRescan = true
        }
    }

    /// 排一个自动重扫延迟任务；已有任务则合并（保留最早截止时间，不重置计时）。
    /// 分片：跨文件可见（原 private）
    func scheduleCoalescedRescan(after delay: TimeInterval) {
        guard coalescedRescanTask == nil else { return }
        coalescedRescanTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.fireCoalescedRescan()
        }
    }

    /// 延迟任务到期：又开扫了（用户触发）→ 退回待补扫位，结束后仍按间隔再起。
    /// 分片：跨文件可见（原 private）
    func fireCoalescedRescan() {
        coalescedRescanTask = nil
        guard !isIndexing else {
            pendingCoalescedRescan = true
            return
        }
        start()
    }

    /// 分片：跨文件可见（原 private）
    func cancelCoalescedRescan() {
        coalescedRescanTask?.cancel()
        coalescedRescanTask = nil
    }
}
