//
//  SyncRetryBackoff.swift
//  TingFi
//
//  局域网同步的重试退避（纯逻辑，无 IO；可注入抖动 = 单测直接断言序列）。
//
//  背景（2026-12-05 sync-mem）：同步失败后一分钟内会反复重连 / 重发清单请求
//  （实测 12:39–12:41 两分钟内多次 kind=run 失败、manifest 请求每 3s 一发），
//  既刷日志也给失败中的链路持续加压。改成指数退避 + 抖动：
//    1s → 2s → 4s → 8s → … → 上限 60s（每次 ±jitterRatio 抖动，防多端同步同拍）。
//  抖动只影响「等多久」，不影响尝试次数上限与总窗口——那几个仍由调用方（例如
//  SyncPullRetryPolicy / 清单总超时）决定。
//

import Foundation

/// 指数退避 + 抖动（纯值；不持有时钟，调度由调用方做）。
struct SyncRetryBackoff: Equatable, Sendable {
    /// 第 1 次失败后的基础等待（秒）。
    var initialDelay: TimeInterval
    /// 每次失败后的增长倍数（通常 2 = 翻倍）。
    var multiplier: Double
    /// 基础等待的上限（秒）；抖动后再 clamp 到 [0, maximumDelay]。
    var maximumDelay: TimeInterval
    /// 抖动幅度（0…1）：实际延迟 = base × (1 + jitterRatio × (2u − 1))，u ∈ [0, 1]。
    /// 0 = 不抖动（测试/确定性场景），0.2 = ±20%。
    var jitterRatio: Double

    /// 生产默认：1s / 2s / 4s / 8s / 16s / 32s / 60s（封顶），±20% 抖动。
    static let standard = SyncRetryBackoff(
        initialDelay: 1,
        multiplier: 2,
        maximumDelay: 60,
        jitterRatio: 0.2
    )

    init(
        initialDelay: TimeInterval = 1,
        multiplier: Double = 2,
        maximumDelay: TimeInterval = 60,
        jitterRatio: Double = 0.2
    ) {
        self.initialDelay = initialDelay
        self.multiplier = multiplier
        self.maximumDelay = maximumDelay
        self.jitterRatio = jitterRatio
    }

    /// 第 attempt 次（1-based）失败后的基础等待（不含抖动）；attempt < 1 → nil。
    func baseDelay(afterAttempt attempt: Int) -> TimeInterval? {
        guard attempt >= 1, initialDelay >= 0, multiplier > 0, maximumDelay >= 0 else {
            return nil
        }
        let raw = initialDelay * pow(multiplier, Double(attempt - 1))
        guard raw.isFinite else { return maximumDelay }
        return min(raw, maximumDelay)
    }

    /// 第 attempt 次失败后的等待（含抖动）。
    /// - Parameter jitterUnit: [0, 1] 的确定性抖动样本（0 = 最小，0.5 = 无偏移，1 = 最大）。
    ///   生产走无参版本（系统随机）；测试传固定值即可断言精确序列。
    func delay(afterAttempt attempt: Int, jitterUnit: Double) -> TimeInterval? {
        guard let base = baseDelay(afterAttempt: attempt) else { return nil }
        let unit = min(max(jitterUnit, 0), 1)
        let ratio = min(max(jitterRatio, 0), 1)
        let jittered = base * (1 + ratio * (2 * unit - 1))
        return min(max(jittered, 0), maximumDelay)
    }

    /// 生产入口：抖动样本取系统随机数（[0,1)）。
    func delay(afterAttempt attempt: Int) -> TimeInterval? {
        delay(afterAttempt: attempt, jitterUnit: Double.random(in: 0 ..< 1))
    }
}
