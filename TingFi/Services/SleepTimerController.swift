//
//  SleepTimerController.swift
//  TingFi
//
//  睡眠定时（A5）的**唯一事实源**：模式、剩余时间、持久化、淡出与「播完当前曲停」。
//  双端共用（iOS 控制条 / macOS 播放区都只读这一个对象，2026-12 从视图层收上）。
//
//  边界：
//    - 不碰播放引擎公开语义：只调用注入的 `pausePlayback` / `setFadeGain` 两个闭包；
//      曲终拦截与手动换曲通知由组合根把 `PlayerEngine` 的挂点接到 `shouldInterceptTrackEnd()`
//      / `handleExternalTrackChange()`（见 AppCoordinator.init）。
//    - 倒计时 = 单一 Task + Date 比较（不每秒新建 Timer，避免漂移）；后台回前台后按
//      endDate 重算，剩余时间仍正确。
//    - 淡出只缩放「播放增益」：macOS 为 mainMixerNode.outputVolume × volumeModel，
//      iOS 为 mainMixerNode.outputVolume（系统音量不参与）；用户音量模型本身不被改写。
//
//  target: 双端（TingFi / TingFiMac），只用 Foundation + Observation。
//

import Foundation
import Observation

/// 睡眠定时模式。`.off` = 未激活。
enum SleepTimerMode: Equatable {
    case off
    case countdown(endDate: Date)
    case endOfTrack
}

/// 持久化记录（UserDefaults 里存 JSON，日期以 Unix 秒编码）。
struct SleepTimerRecord: Codable, Equatable {
    enum Kind: String, Codable {
        case countdown
        case endOfTrack
    }

    var kind: Kind
    var endDate: Date?
}

/// 模式 ⇄ 记录的**唯一编解码**（单测锁定 round-trip 与脏数据回落）。
enum SleepTimerModeCodec {
    static func record(for mode: SleepTimerMode) -> SleepTimerRecord? {
        switch mode {
        case .off:
            return nil
        case let .countdown(endDate):
            return SleepTimerRecord(kind: .countdown, endDate: endDate)
        case .endOfTrack:
            return SleepTimerRecord(kind: .endOfTrack, endDate: nil)
        }
    }

    static func mode(from record: SleepTimerRecord) -> SleepTimerMode? {
        switch record.kind {
        case .countdown:
            guard let endDate = record.endDate else { return nil }
            return .countdown(endDate: endDate)
        case .endOfTrack:
            return .endOfTrack
        }
    }
}

/// 倒计时剩余秒数（向上取整、不为负）与淡出增益曲线的**唯一算术实现**（单测直接引用）。
enum SleepTimerMath {
    /// 剩余整秒（UI 显示口径：不足 1 秒按 0）。
    static func remainingSeconds(until endDate: Date, now: Date) -> Int {
        max(0, Int(endDate.timeIntervalSince(now).rounded(.up)))
    }

    /// 淡出增益：elapsed=0 → 1.0，elapsed=duration → 0.0，中间线性；越界夹取。
    static func fadeGain(elapsed: TimeInterval, duration: TimeInterval) -> Double {
        guard duration > 0 else { return 0 }
        let progress = min(max(elapsed / duration, 0), 1)
        return 1 - progress
    }
}

@MainActor
@Observable
final class SleepTimerController {
    nonisolated static let defaultStorageKey = "sleep_timer_state_v1"
    /// 淡出时长（秒）：倒计时最后 5 秒线性衰减到 0。
    nonisolated static let fadeDuration: TimeInterval = 5

    private(set) var mode: SleepTimerMode = .off
    /// UI 显示用剩余整秒（只在整数秒变化时赋值，避免 10 Hz 重绘）。
    private(set) var remainingSeconds: Int = 0

    private let defaults: UserDefaults
    private let storageKey: String
    private let now: @MainActor () -> Date
    private let tickInterval: Duration
    private let fadeDuration: TimeInterval
    private let pausePlayback: @MainActor () -> Void
    private let setFadeGain: @MainActor (Double) -> Void
    /// 睡眠定时真正结束（倒计时到期 / 播完当前曲停）后的通知钩子（B11；组合根接线）。
    private let onSleepTimerEnded: (@MainActor () -> Void)?

    private var ticker: Task<Void, Never>?

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = SleepTimerController.defaultStorageKey,
        now: @escaping @MainActor () -> Date = { Date() },
        tickInterval: Duration = .milliseconds(100),
        fadeDuration: TimeInterval = SleepTimerController.fadeDuration,
        pausePlayback: @escaping @MainActor () -> Void,
        setFadeGain: @escaping @MainActor (Double) -> Void,
        onSleepTimerEnded: (@MainActor () -> Void)? = nil
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.now = now
        self.tickInterval = tickInterval
        self.fadeDuration = fadeDuration
        self.pausePlayback = pausePlayback
        self.setFadeGain = setFadeGain
        self.onSleepTimerEnded = onSleepTimerEnded
        restore()
    }

    // MARK: - 对外状态

    var isActive: Bool {
        mode != .off
    }

    /// 倒计时激活时的剩余分钟（向上取整，最小 1）；`.endOfTrack` / `.off` 为 nil。
    var remainingMinutesDisplay: Int? {
        guard case .countdown = mode else { return nil }
        return max(1, Int(ceil(Double(remainingSeconds) / 60)))
    }

    var isEndOfTrackMode: Bool {
        mode == .endOfTrack
    }

    /// 倒计时结束时刻（UI 判活/图标用）；其他模式为 nil。
    var countdownEndDate: Date? {
        guard case let .countdown(endDate) = mode else { return nil }
        return endDate
    }

    // MARK: - 操作

    func start(minutes: Int) {
        guard minutes > 0 else { return }
        cancelTicker()
        let endDate = now().addingTimeInterval(TimeInterval(minutes) * 60)
        mode = .countdown(endDate: endDate)
        remainingSeconds = SleepTimerMath.remainingSeconds(until: endDate, now: now())
        persist()
        startTicker()
        AppLog.info(.general, "🌙 睡眠定时启动：\(minutes) 分钟（到 \(endDate)）")
    }

    func startEndOfTrack() {
        cancelTicker()
        mode = .endOfTrack
        remainingSeconds = 0
        persist()
        AppLog.info(.general, "🌙 睡眠定时启动：播完当前曲停")
    }

    func cancel() {
        let wasActive = mode != .off
        cancelTicker()
        if wasActive {
            // 取消可能发生在淡出途中：确保把增益还给用户原音量。
            setFadeGain(1)
        }
        mode = .off
        remainingSeconds = 0
        persist()
        if wasActive {
            AppLog.info(.general, "🌙 睡眠定时已取消")
        }
    }

    // MARK: - 引擎挂点

    /// 曲终拦截（`PlayerEngine.handleTrackEnd` 在推进队列**之前**调用）：
    /// 返回 true 表示本次不自动续播，引擎负责停在曲尾并进入暂停态。
    func shouldInterceptTrackEnd() -> Bool {
        guard mode == .endOfTrack else { return false }
        mode = .off
        persist()
        AppLog.info(.general, "🌙 睡眠定时：当前曲已播完，停止续播")
        onSleepTimerEnded?()
        return true
    }

    /// 用户/外部发起的换曲（下一首 / 上一首 / 点播某曲）→ 「播完当前曲停」按口径取消。
    func handleExternalTrackChange() {
        guard mode == .endOfTrack else { return }
        mode = .off
        persist()
        AppLog.info(.general, "🌙 睡眠定时：用户手动换曲，取消「播完当前曲停」")
    }

    // MARK: - 时钟

    /// 单次求值（ticker 与单测共用；单测注入固定日期，不依赖真实 sleep）。
    func refresh(at date: Date) {
        guard case let .countdown(endDate) = mode else { return }

        let remaining = endDate.timeIntervalSince(date)
        let displaySeconds = SleepTimerMath.remainingSeconds(until: endDate, now: date)
        if displaySeconds != remainingSeconds {
            remainingSeconds = displaySeconds
        }

        if remaining <= 0 {
            finishCountdown()
            return
        }

        let fadeElapsed = fadeDuration - remaining
        if fadeElapsed >= 0 {
            // 用户在这 5 秒内调音量时：增益按「当前用户音量 × 曲线」在下一 tick 重算
            // （macOS 的 volumeModel 始终是基准），不会把用户改动吃成永久值。
            setFadeGain(SleepTimerMath.fadeGain(elapsed: fadeElapsed, duration: fadeDuration))
        }
    }

    private func finishCountdown() {
        cancelTicker()
        // 先收到 0 再 pause，随后立即还原增益（pause 后无声，还原不会造成回声）。
        setFadeGain(0)
        pausePlayback()
        setFadeGain(1)
        mode = .off
        remainingSeconds = 0
        persist()
        AppLog.info(.general, "🌙 睡眠定时到期：已淡出并暂停")
        onSleepTimerEnded?()
    }

    private func startTicker() {
        cancelTicker()
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let interval = self.nextTickInterval()
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                self.refresh(at: self.now())
            }
        }
    }

    private func cancelTicker() {
        ticker?.cancel()
        ticker = nil
    }

    /// 远离淡出窗口时 1 秒一跳（省电），进入最后 5 秒按 `tickInterval` 平滑衰减。
    private func nextTickInterval() -> Duration {
        guard case let .countdown(endDate) = mode else { return .seconds(60) }
        let remaining = endDate.timeIntervalSince(now())
        return remaining > fadeDuration ? .seconds(1) : tickInterval
    }

    // MARK: - 持久化

    private func persist() {
        guard let record = SleepTimerModeCodec.record(for: mode) else {
            defaults.removeObject(forKey: storageKey)
            return
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(record) else {
            defaults.removeObject(forKey: storageKey)
            return
        }
        defaults.set(data, forKey: storageKey)
    }

    /// 启动恢复：countdown 未到期 → 续挂 ticker；已过期 → 清除（不自动暂停：启动时本来没播放）。
    /// `.endOfTrack` 不跨重启恢复（重启后没有「当前曲」，恢复会让下一次曲终意外停播）。
    private func restore() {
        guard let data = defaults.data(forKey: storageKey) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let record = try? decoder.decode(SleepTimerRecord.self, from: data),
              let restored = SleepTimerModeCodec.mode(from: record) else {
            defaults.removeObject(forKey: storageKey)
            return
        }

        switch restored {
        case .off:
            defaults.removeObject(forKey: storageKey)
        case let .countdown(endDate):
            let current = now()
            guard endDate > current else {
                defaults.removeObject(forKey: storageKey)
                AppLog.info(.general, "🌙 睡眠定时：上次的倒计时已过期，清除")
                return
            }
            mode = restored
            remainingSeconds = SleepTimerMath.remainingSeconds(until: endDate, now: current)
            startTicker()
            AppLog.info(.general, "🌙 睡眠定时恢复：剩余 \(remainingSeconds) 秒")
        case .endOfTrack:
            mode = .off
            defaults.removeObject(forKey: storageKey)
        }
    }
}
