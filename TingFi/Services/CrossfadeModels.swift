//
//  CrossfadeModels.swift
//  TingFi
//
//  交叉淡化（crossfade）批 1 的纯逻辑层：包络曲线 / 资格判定 / 计划换算 / 状态机 / 策略。
//
//  口径（2026-12-02 大象拍板，详见 memory/qqplayer/crossfade-recon-2026-12-02.md）：
//  1) 默认关；自动切曲时长可调 1...12s，默认 4s；
//  2) 手动 next/prev 固定 0.4s 短淡化，不做设置项；
//  3) 仅 native 路径、同格式/同采样率/同声道；SFB（ogg/opus/dsd）不支持；
//  4) 单曲循环、睡眠定时「播完当前曲停止」时禁用。
//
//  本文件不接播放引擎、不依赖 AVFoundation / SwiftUI，便于纯单测；
//  PlayerEngine 侧的双 deck 接线在后续批次。
//

import Foundation

// MARK: - 包络曲线

/// 交叉淡化增益曲线。v1 只使用等功率（equalPower），线性仅预留。
enum CrossfadeCurve: String, CaseIterable, Codable, Sendable {
    /// 等功率：cos/sin，中点两侧各约 -3dB，重叠期总响度平稳（推荐并采用）。
    case equalPower
    /// 线性：预留枚举；中点掉 3dB，v1 不采用。
    case linear
}

/// 同一进度下的两端增益。
struct CrossfadeGains: Equatable, Sendable {
    /// 出曲（当前曲）增益，1 → 0。
    let outgoing: Float
    /// 入曲（下一首）增益，0 → 1。
    let incoming: Float
}

/// 交叉淡化包络：把 0...1 的进度换算成两端增益，并负责 dB 表示与 -96dB 下限。
struct CrossfadeEnvelope: Equatable, Sendable {
    /// 静音下限（dB）：低于此值一律按此值表示，避免 log(0) 与 -inf。
    static let silenceDecibels: Float = -96

    let curve: CrossfadeCurve

    init(curve: CrossfadeCurve = .equalPower) {
        self.curve = curve
    }

    /// 进度 p（自动 clamp 到 0...1）对应的两端增益。
    func gains(at progress: Double) -> CrossfadeGains {
        let p = progress.isFinite ? min(1, max(0, progress)) : 0
        switch curve {
        case .equalPower:
            let angle = p * Double.pi / 2
            return CrossfadeGains(outgoing: Float(cos(angle)), incoming: Float(sin(angle)))
        case .linear:
            return CrossfadeGains(outgoing: Float(1 - p), incoming: Float(p))
        }
    }

    func outgoingGain(at progress: Double) -> Float {
        gains(at: progress).outgoing
    }

    func incomingGain(at progress: Double) -> Float {
        gains(at: progress).incoming
    }

    /// 线性增益 → dB，0 或无效值回落 -96dB，且不高于 0dB。
    static func decibels(forGain gain: Float) -> Float {
        guard gain.isFinite, gain > 0 else { return silenceDecibels }
        return max(silenceDecibels, 20 * log10(gain))
    }

    /// dB → 线性增益；输入 clamp 到 [-96, 0]，无效值按静音/满幅处理。
    static func gain(forDecibels decibels: Float) -> Float {
        guard decibels.isFinite else { return decibels < 0 ? 0 : 1 }
        let clamped = min(0, max(silenceDecibels, decibels))
        return Float(pow(10.0, Double(clamped) / 20.0))
    }
}

// MARK: - 资格判定

/// 自动交叉淡化不可用的原因（顺序即判定优先级）。
enum CrossfadeIneligibilityReason: String, CaseIterable, Sendable {
    case disabled
    case nextTrackMissing
    case nextTrackNotNative
    case formatIncompatible
    case sampleRateMismatch
    case channelMismatch
    case singleTrackLoop
    case sleepTimerTrackEnd
    case engineUnavailable
}

/// 资格判定输入（全部为纯值，调用方从队列/引擎状态映射进来）。
struct CrossfadeEligibilityInput: Equatable, Sendable {
    var enabled: Bool = true
    var hasNextTrack: Bool = true
    var nextTrackIsNative: Bool = true
    var formatCompatible: Bool = true
    var sampleRateMatches: Bool = true
    var channelCountMatches: Bool = true
    var isSingleTrackLoop: Bool = false
    var sleepTimerStopsAtTrackEnd: Bool = false
    var engineAvailable: Bool = true
}

/// 资格判定结果。
enum CrossfadeEligibility: Equatable, Sendable {
    case eligible
    case ineligible(CrossfadeIneligibilityReason)

    var isEligible: Bool {
        self == .eligible
    }

    var reason: CrossfadeIneligibilityReason? {
        if case let .ineligible(reason) = self {
            return reason
        }
        return nil
    }

    /// 按固定优先级返回第一个不满足的条件；全部满足才 eligible。
    static func evaluate(_ input: CrossfadeEligibilityInput) -> CrossfadeEligibility {
        if !input.enabled { return .ineligible(.disabled) }
        if !input.hasNextTrack { return .ineligible(.nextTrackMissing) }
        if !input.nextTrackIsNative { return .ineligible(.nextTrackNotNative) }
        if !input.formatCompatible { return .ineligible(.formatIncompatible) }
        if !input.sampleRateMatches { return .ineligible(.sampleRateMismatch) }
        if !input.channelCountMatches { return .ineligible(.channelMismatch) }
        if input.isSingleTrackLoop { return .ineligible(.singleTrackLoop) }
        if input.sleepTimerStopsAtTrackEnd { return .ineligible(.sleepTimerTrackEnd) }
        if !input.engineAvailable { return .ineligible(.engineUnavailable) }
        return .eligible
    }
}

// MARK: - 解码路由门禁（批 4 · B1b）

/// 解码路由的交叉淡化门禁（纯函数，可单测；两端共享）。
///
/// B1b 只接线、不改淡化资格语义：decoded 曲目**一律不淡化**，也不预排 gapless
/// （两件事都要等 B2 把解码源纳入淡化状态机）。这里不新增
/// `CrossfadeIneligibilityReason`，复用既有 `engineUnavailable`
/// —— 对淡化机制而言，解码曲目本来就没有可排的 `AVAudioFile` 引擎图。
enum DecodedCrossfadeGate {
    static func evaluate(
        isDecodedSource: Bool,
        input: CrossfadeEligibilityInput
    ) -> CrossfadeEligibility {
        if isDecodedSource { return .ineligible(.engineUnavailable) }
        return CrossfadeEligibility.evaluate(input)
    }
}

// MARK: - 计划换算

/// 一次交叉淡化的时长与采样帧换算。
///
/// - 实际时长 = min(配置时长, 触发时剩余时长)；
/// - 触发阈值 = 实际时长 + 0.25s（提前量，给预加载留缓冲）；
/// - commit 固定在淡化进度的 50%。
struct CrossfadePlan: Equatable, Sendable {
    /// 触发提前量（秒）。
    static let triggerLeadSeconds: Double = 0.25
    /// commit 进度（0...1）。
    static let commitProgress: Double = 0.5

    let configuredSeconds: Double
    let remainingSeconds: Double

    init(configuredSeconds: Double, remainingSeconds: Double) {
        self.configuredSeconds = configuredSeconds.isFinite ? max(0, configuredSeconds) : 0
        self.remainingSeconds = remainingSeconds.isFinite ? max(0, remainingSeconds) : 0
    }

    /// 实际淡化时长：配置与剩余取小。
    var actualFadeSeconds: Double {
        min(configuredSeconds, remainingSeconds)
    }

    /// 触发阈值（秒），从曲尾倒数。
    var triggerThresholdSeconds: Double {
        actualFadeSeconds + Self.triggerLeadSeconds
    }

    /// 淡化持续帧数。
    func fadeFrameCount(sampleRate: Double) -> Int64 {
        guard sampleRate.isFinite, sampleRate > 0 else { return 0 }
        return Int64((actualFadeSeconds * sampleRate).rounded())
    }

    /// 淡化起点帧（不足 0 时取 0）。
    func fadeStartFrame(totalFrames: Int64, sampleRate: Double) -> Int64 {
        max(0, max(0, totalFrames) - fadeFrameCount(sampleRate: sampleRate))
    }

    /// 触发帧：曲尾倒数 triggerThresholdSeconds。
    func triggerFrame(totalFrames: Int64, sampleRate: Double) -> Int64 {
        let total = max(0, totalFrames)
        guard sampleRate.isFinite, sampleRate > 0 else { return total }
        let leadFrames = Int64((triggerThresholdSeconds * sampleRate).rounded())
        return max(0, total - leadFrames)
    }

    /// commit 帧：淡化起点 + 淡化帧数 × 50%。
    func commitFrame(totalFrames: Int64, sampleRate: Double) -> Int64 {
        let total = max(0, totalFrames)
        let start = fadeStartFrame(totalFrames: total, sampleRate: sampleRate)
        let progressFrames = Int64((Double(fadeFrameCount(sampleRate: sampleRate)) * Self.commitProgress).rounded())
        return min(total, start + progressFrames)
    }

    /// 任意帧对应的淡化进度（clamp 0...1）。
    func progress(atFrame frame: Int64, totalFrames: Int64, sampleRate: Double) -> Double {
        let frames = fadeFrameCount(sampleRate: sampleRate)
        guard frames > 0 else { return 0 }
        let start = fadeStartFrame(totalFrames: totalFrames, sampleRate: sampleRate)
        let value = Double(max(0, frame - start)) / Double(frames)
        return min(1, max(0, value))
    }
}

// MARK: - 状态机

/// 双 deck 标识：A 沿用既有 `playerNode`，B 为批 2 新增的第二个 `AVAudioPlayerNode`。
/// commit 后 `activeDeck` 变为 B；下一次淡化时 A 作为入曲 deck，二者交替。
enum CrossfadeDeck: String, Equatable, Sendable {
    case a
    case b
}

/// 交叉淡化阶段：idle → preloading → armed → fading → committed → idle。
enum CrossfadePhase: String, Equatable, Sendable {
    case idle
    case preloading
    case armed
    case fading
    case committed
}

/// 状态机事件。
enum CrossfadeEvent: Equatable, Sendable {
    case play
    case ready
    case trigger
    case tick
    case commit
    case cancel
    case pause
    case seek
    case trackChange
    case interruption
}

/// 纯状态机：只负责 phase 迁移，不参与音频图。
///
/// 幂等约定：
/// - 重复 tick / commit 不改变 phase；
/// - cancel / trackChange / interruption / seek 后迟到的 ready / trigger / commit 不会复活；
/// - pause 在 fading 时回到 armed（增益应已恢复），预加载/已就绪阶段保持不变。
struct CrossfadeStateMachine: Equatable, Sendable {
    private(set) var phase: CrossfadePhase = .idle

    /// 应用事件；返回 phase 是否发生变化（便于幂等断言）。
    @discardableResult
    mutating func handle(_ event: CrossfadeEvent) -> Bool {
        let next = Self.nextPhase(from: phase, event: event)
        guard next != phase else { return false }
        phase = next
        return true
    }

    mutating func reset() {
        phase = .idle
    }

    static func nextPhase(from phase: CrossfadePhase, event: CrossfadeEvent) -> CrossfadePhase {
        switch event {
        case .play:
            switch phase {
            case .idle, .committed: return .preloading
            default: return phase
            }
        case .ready:
            return phase == .preloading ? .armed : phase
        case .trigger:
            return phase == .armed ? .fading : phase
        case .tick:
            return phase
        case .commit:
            return phase == .fading ? .committed : phase
        case .pause:
            return phase == .fading ? .armed : phase
        case .cancel, .trackChange, .interruption:
            return .idle
        case .seek:
            return .idle
        }
    }
}

// MARK: - 策略

/// 交叉淡化的对外策略常量与设置归一化（设置/UI/后续引擎共用）。
enum CrossfadePolicy {
    /// 默认关闭（老用户升级行为不变）。
    static let defaultEnabled = false
    /// 默认时长（秒）。
    static let defaultSeconds: Double = 4
    /// 可调下限（秒）。
    static let minimumSeconds: Double = 1
    /// 可调上限（秒）。
    static let maximumSeconds: Double = 12
    /// 手动 next/prev 的固定短淡化（秒），不做设置项。
    static let manualFadeSeconds: Double = 0.4
    /// 设置页可选时长（秒）。
    static let durationOptions: [Double] = [1, 2, 3, 4, 5, 6, 8, 10, 12]
    /// v1 唯一采用的包络。
    static let envelope = CrossfadeEnvelope(curve: .equalPower)

    /// 秒数 clamp 到 1...12；非有限值回落默认 4。
    static func clamp(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return defaultSeconds }
        return min(maximumSeconds, max(minimumSeconds, seconds))
    }

    /// 自动切曲是否允许淡化（单曲循环 / 睡眠定时播完停止时禁用）。
    static func isAutomaticTransitionAllowed(
        isSingleTrackLoop: Bool,
        sleepTimerStopsAtTrackEnd: Bool
    ) -> Bool {
        !isSingleTrackLoop && !sleepTimerStopsAtTrackEnd
    }

    /// 自动切曲的实际淡化秒数；不允许时返回 nil。
    static func automaticFadeSeconds(
        configuredSeconds: Double,
        remainingSeconds: Double,
        isSingleTrackLoop: Bool,
        sleepTimerStopsAtTrackEnd: Bool
    ) -> Double? {
        guard isAutomaticTransitionAllowed(
            isSingleTrackLoop: isSingleTrackLoop,
            sleepTimerStopsAtTrackEnd: sleepTimerStopsAtTrackEnd
        ) else { return nil }
        let plan = CrossfadePlan(
            configuredSeconds: clamp(configuredSeconds),
            remainingSeconds: remainingSeconds
        )
        return plan.actualFadeSeconds > 0 ? plan.actualFadeSeconds : nil
    }

    /// 手动 next/prev 的固定短淡化计划（不受设置开关影响）。
    static func manualFade(remainingSeconds: Double) -> CrossfadePlan {
        CrossfadePlan(configuredSeconds: manualFadeSeconds, remainingSeconds: remainingSeconds)
    }
}
