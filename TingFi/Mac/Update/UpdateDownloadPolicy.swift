//  ⚠️ 2026-12-04 起更新入口由 Sparkle 接管（见 SparkleUpdater.swift），本文件保留待真机验证后移除。
//
//  UpdateDownloadPolicy.swift
//  TingFi
//
//  下载切源判据（纯逻辑，注入时钟/样本，单测不 sleep）。
//  规则（任务包 4.3）：连接失败 / HTTP 非 2xx 由下载器直接判错；
//  本策略只管「速度」这一路：开始 6s 后平均速度低于 80KB/s，或 12s 没有任何数据
//  → 切到镜像从 0 重下，且**只切一次**。
//

import Foundation

struct UpdateDownloadPolicy: Equatable, Sendable {
    /// 速度阈值（字节/秒）。
    var minimumAverageBytesPerSecond: Double = 80 * 1024
    /// 观察窗口：开始多久后开始判速度。
    var speedWindow: TimeInterval = 6
    /// 无数据超时。
    var noDataTimeout: TimeInterval = 12

    enum Action: Equatable, Sendable {
        case continueDownload
        case switchToMirror
    }

    struct Sample: Equatable, Sendable {
        /// 本轮（切源后重新计时）已下载时长。
        let elapsed: TimeInterval
        let averageBytesPerSecond: Double
        let secondsSinceLastData: TimeInterval
    }

    func action(for sample: Sample, hasSwitched: Bool, hasMirror: Bool) -> Action {
        guard !hasSwitched, hasMirror else { return .continueDownload }
        if sample.secondsSinceLastData >= noDataTimeout { return .switchToMirror }
        if sample.elapsed >= speedWindow && sample.averageBytesPerSecond < minimumAverageBytesPerSecond {
            return .switchToMirror
        }
        return .continueDownload
    }
}

/// 下载进度快照（UI 显示用；由下载器在主线程送出）。
struct UpdateDownloadProgress: Equatable, Sendable {
    var bytes: Int64
    var total: Int64
    var bytesPerSecond: Double
}
