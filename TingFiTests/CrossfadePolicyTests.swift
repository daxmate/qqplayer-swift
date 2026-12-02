//
//  CrossfadePolicyTests.swift
//  TingFiTests
//
//  交叉淡化策略（批 1）：设置默认值 / 旧 JSON 解码 / clamp 边界 /
//  eligibility 全分支 / 手动 0.4s / 睡眠定时与单曲循环禁用。
//

import Foundation
import Testing
@testable import TingFi

struct CrossfadePolicyTests {
    @Test("默认值：关闭 + 4 秒")
    func defaults() {
        let settings = DeleteSettings()
        #expect(settings.crossfadeEnabled == false)
        #expect(settings.crossfadeSeconds == 4)
        #expect(CrossfadePolicy.defaultEnabled == false)
        #expect(CrossfadePolicy.defaultSeconds == 4)
    }

    @Test("旧设置 JSON 缺 key → 默认关 / 4 秒，且不整份解码失败")
    func legacyJSONDefaults() throws {
        let legacy = Data("{}".utf8)
        let settings = try JSONDecoder().decode(DeleteSettings.self, from: legacy)
        #expect(settings.crossfadeEnabled == false)
        #expect(settings.crossfadeSeconds == 4)
    }

    @Test("只存了开关、缺时长 → 时长回落 4 秒")
    func partialJSONDefaultsDuration() throws {
        let json = Data(#"{"crossfadeEnabled":true}"#.utf8)
        let settings = try JSONDecoder().decode(DeleteSettings.self, from: json)
        #expect(settings.crossfadeEnabled == true)
        #expect(settings.crossfadeSeconds == 4)
    }

    @Test("旧数据里的越界时长：解码即 clamp 到 1...12")
    func decodeClampsStoredSeconds() throws {
        let high = try JSONDecoder().decode(
            DeleteSettings.self,
            from: Data(#"{"crossfadeSeconds":99}"#.utf8)
        )
        #expect(high.crossfadeSeconds == 12)

        let low = try JSONDecoder().decode(
            DeleteSettings.self,
            from: Data(#"{"crossfadeSeconds":0.2}"#.utf8)
        )
        #expect(low.crossfadeSeconds == 1)
    }

    @Test("clamp 边界：1 与 12 保持不变，越界夹紧，NaN 回落 4")
    func clampBoundaries() {
        #expect(CrossfadePolicy.clamp(1) == 1)
        #expect(CrossfadePolicy.clamp(12) == 12)
        #expect(CrossfadePolicy.clamp(0.5) == 1)
        #expect(CrossfadePolicy.clamp(99) == 12)
        #expect(CrossfadePolicy.clamp(.nan) == 4)
        #expect(CrossfadePolicy.durationOptions == [1, 2, 3, 4, 5, 6, 8, 10, 12])
    }

    @Test("eligibility：全部满足 → eligible")
    func eligible() {
        let result = CrossfadeEligibility.evaluate(CrossfadeEligibilityInput())
        #expect(result == .eligible)
        #expect(result.isEligible)
        #expect(result.reason == nil)
    }

    @Test("eligibility：每个不满足条件返回对应原因")
    func ineligibleBranches() {
        var input = CrossfadeEligibilityInput()
        input.enabled = false
        expectReason(.disabled, input)

        input = CrossfadeEligibilityInput()
        input.hasNextTrack = false
        expectReason(.nextTrackMissing, input)

        input = CrossfadeEligibilityInput()
        input.nextTrackIsNative = false
        expectReason(.nextTrackNotNative, input)

        input = CrossfadeEligibilityInput()
        input.formatCompatible = false
        expectReason(.formatIncompatible, input)

        input = CrossfadeEligibilityInput()
        input.sampleRateMatches = false
        expectReason(.sampleRateMismatch, input)

        input = CrossfadeEligibilityInput()
        input.channelCountMatches = false
        expectReason(.channelMismatch, input)

        input = CrossfadeEligibilityInput()
        input.isSingleTrackLoop = true
        expectReason(.singleTrackLoop, input)

        input = CrossfadeEligibilityInput()
        input.sleepTimerStopsAtTrackEnd = true
        expectReason(.sleepTimerTrackEnd, input)

        input = CrossfadeEligibilityInput()
        input.engineAvailable = false
        expectReason(.engineUnavailable, input)
    }

    private func expectReason(
        _ reason: CrossfadeIneligibilityReason,
        _ input: CrossfadeEligibilityInput
    ) {
        let result = CrossfadeEligibility.evaluate(input)
        #expect(result == .ineligible(reason))
        #expect(result.isEligible == false)
        #expect(result.reason == reason)
    }

    @Test("eligibility 优先级：disabled 先于其它原因")
    func eligibilityPrecedence() {
        var input = CrossfadeEligibilityInput()
        input.enabled = false
        input.hasNextTrack = false
        input.engineAvailable = false
        #expect(CrossfadeEligibility.evaluate(input).reason == .disabled)
    }

    @Test("手动 next/prev 固定 0.4s，不读设置")
    func manualFadeIsFixed() {
        #expect(CrossfadePolicy.manualFadeSeconds == 0.4)
        #expect(CrossfadePolicy.manualFade(remainingSeconds: 30).actualFadeSeconds == 0.4)
        #expect(CrossfadePolicy.manualFade(remainingSeconds: 0.2).actualFadeSeconds == 0.2)
    }

    @Test("自动淡化：取配置与剩余时长的较小值，并 clamp 配置")
    func automaticFadeUsesMinimum() {
        let full = CrossfadePolicy.automaticFadeSeconds(
            configuredSeconds: 4,
            remainingSeconds: 30,
            isSingleTrackLoop: false,
            sleepTimerStopsAtTrackEnd: false
        )
        #expect(full == 4)

        let short = CrossfadePolicy.automaticFadeSeconds(
            configuredSeconds: 10,
            remainingSeconds: 2,
            isSingleTrackLoop: false,
            sleepTimerStopsAtTrackEnd: false
        )
        #expect(short == 2)

        let clamped = CrossfadePolicy.automaticFadeSeconds(
            configuredSeconds: 99,
            remainingSeconds: 30,
            isSingleTrackLoop: false,
            sleepTimerStopsAtTrackEnd: false
        )
        #expect(clamped == 12)
    }

    @Test("睡眠定时「播完当前曲停止」→ 禁用自动淡化")
    func sleepTimerDisables() {
        #expect(
            CrossfadePolicy.automaticFadeSeconds(
                configuredSeconds: 4,
                remainingSeconds: 30,
                isSingleTrackLoop: false,
                sleepTimerStopsAtTrackEnd: true
            ) == nil
        )
        #expect(
            CrossfadePolicy.isAutomaticTransitionAllowed(
                isSingleTrackLoop: false,
                sleepTimerStopsAtTrackEnd: true
            ) == false
        )
    }

    @Test("单曲循环 → 禁用自动淡化")
    func singleTrackLoopDisables() {
        #expect(
            CrossfadePolicy.automaticFadeSeconds(
                configuredSeconds: 4,
                remainingSeconds: 30,
                isSingleTrackLoop: true,
                sleepTimerStopsAtTrackEnd: false
            ) == nil
        )
        #expect(
            CrossfadePolicy.isAutomaticTransitionAllowed(
                isSingleTrackLoop: true,
                sleepTimerStopsAtTrackEnd: false
            ) == false
        )
    }

    @Test("计划：触发阈值 = 实际时长 + 0.25s，commit 进度 50%")
    func planThresholds() {
        let plan = CrossfadePlan(configuredSeconds: 4, remainingSeconds: 30)
        #expect(plan.actualFadeSeconds == 4)
        #expect(plan.triggerThresholdSeconds == 4.25)
        #expect(CrossfadePlan.commitProgress == 0.5)
    }

    @Test("计划换算：48kHz 下起点 / commit 帧 / 进度")
    func planFrames() {
        let plan = CrossfadePlan(configuredSeconds: 4, remainingSeconds: 30)
        let rate = 48_000.0
        let total = Int64(rate * 60)

        #expect(plan.fadeFrameCount(sampleRate: rate) == 192_000)
        #expect(plan.fadeStartFrame(totalFrames: total, sampleRate: rate) == total - 192_000)
        #expect(plan.commitFrame(totalFrames: total, sampleRate: rate) == total - 96_000)
        #expect(abs(plan.progress(atFrame: total - 96_000, totalFrames: total, sampleRate: rate) - 0.5) < 1e-9)
        #expect(plan.progress(atFrame: 0, totalFrames: total, sampleRate: rate) == 0)
        #expect(plan.progress(atFrame: total, totalFrames: total, sampleRate: rate) == 1)
    }
}
