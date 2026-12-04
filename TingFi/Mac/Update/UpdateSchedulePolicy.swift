//  ⚠️ 2026-12-04 起更新入口由 Sparkle 接管（见 SparkleUpdater.swift），本文件保留待真机验证后移除。
//
//  UpdateSchedulePolicy.swift
//  TingFi
//
//  自动检查的节奏与跳过版本判定（纯逻辑；时间/记录由调用方注入）。
//

import Foundation

struct UpdateSchedulePolicy: Equatable, Sendable {
    /// 自动检查间隔：24 小时。
    var interval: TimeInterval = 24 * 60 * 60
    /// 启动后延迟：约 5s（避开启动期主线程繁忙）。
    var launchDelay: TimeInterval = 5

    /// 距上次检查是否已到间隔（从未检查过 = 到期）。
    func isDue(lastCheckAt: Date?, now: Date) -> Bool {
        guard let lastCheckAt else { return true }
        return now.timeIntervalSince(lastCheckAt) >= interval
    }

    /// 自动检查是否应弹窗：命中「跳过此版本」时不弹（手动检查忽略）。
    func shouldPresent(version: UpdateVersion, skippedVersion: String?) -> Bool {
        guard let skippedVersion, let skipped = UpdateVersion(skippedVersion) else { return true }
        return skipped != version
    }
}
