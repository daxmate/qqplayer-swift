//
//  PlaybackSourceRouteTests.swift
//  TingFiTests
//
//  交叉淡化批 4 · B1b 的纯逻辑单测：
//  ① 路由矩阵（扩展名大小写 / 未知扩展名 / DSD / native 边界与 canHandle 对齐）；
//  ② 位置换算（decoded 目标采样率、seek 偏移、clamp、暂停后位置）；
//  ③ 交叉淡化门禁（decoded 一律不可淡化，其它输入口径不变）。
//

import Foundation
import Testing

@testable import TingFi

@MainActor
struct PlaybackSourceRouteTests {
    // MARK: - 路由矩阵

    @Test("native 扩展名 → nativeFile（大小写不敏感）")
    func nativeExtensionsRouteToNativeFile() {
        for ext in ["wav", "flac", "mp3", "m4a", "aac", "WAV", "Flac", "MP3", "M4a", "AAC"] {
            #expect(PlaybackSourceRoute.route(forPathExtension: ext) == .nativeFile, "\(ext)")
        }
    }

    @Test("DSD 扩展名 → sfbDSD（大小写不敏感）")
    func dsdExtensionsRouteToSFBDSD() {
        for ext in ["dsf", "dff", "DSF", "DfF"] {
            #expect(PlaybackSourceRoute.route(forPathExtension: ext) == .sfbDSD, "\(ext)")
        }
    }

    @Test("其余扩展名（含未知 / 空）→ decodedSFB")
    func otherExtensionsRouteToDecoded() {
        for ext in ["ogg", "opus", "vorbis", "oga", "spx", "mka", "ape", "xyz", ""] {
            #expect(PlaybackSourceRoute.route(forPathExtension: ext) == .decodedSFB, "\(ext)")
        }
    }

    @Test("URL 入口与扩展名入口一致")
    func urlRouteMatchesExtensionRoute() {
        #expect(PlaybackSourceRoute.route(for: URL(fileURLWithPath: "/tmp/a.OGG")) == .decodedSFB)
        #expect(PlaybackSourceRoute.route(for: URL(fileURLWithPath: "/tmp/a.flac")) == .nativeFile)
        #expect(PlaybackSourceRoute.route(for: URL(fileURLWithPath: "/tmp/a.dsf")) == .sfbDSD)
    }

    @Test("路由边界与 SFBAudioEngineManager.canHandle 一致（防清单漂移）")
    func routeBoundaryMatchesCanHandle() {
        // nativeFile ⟺ SFB 不接管；decodedSFB / sfbDSD ⟺ SFB 接管。
        for ext in ["wav", "flac", "mp3", "m4a", "aac"] {
            let url = URL(fileURLWithPath: "/a.\(ext)")
            #expect(PlaybackSourceRoute.route(for: url) == .nativeFile)
            #expect(!SFBAudioEngineManager.canHandle(url: url), "\(ext) 不应由 SFB 接管")
        }
        for ext in ["ogg", "opus", "vorbis", "dsf", "dff", "xyz"] {
            let url = URL(fileURLWithPath: "/a.\(ext)")
            let route = PlaybackSourceRoute.route(for: url)
            #expect(route != .nativeFile, "\(ext) 不应走原生 AVAudioFile")
            #expect(SFBAudioEngineManager.canHandle(url: url), "\(ext) 应由 SFB 解码")
        }
    }
}

@MainActor
struct PlaybackPositionMathTests {
    @Test("44.1k：seek 偏移 + 相对采样 / 采样率")
    func positionUsesSeekOffsetAndSampleRate() {
        let position = PlaybackPositionMath.playbackSeconds(
            seekOffset: 12.5,
            relativeSampleTime: 22_050, // 0.5s @ 44.1k
            sampleRate: 44_100,
            duration: 300
        )
        #expect(abs(position - 13.0) < 0.000_1)
    }

    @Test("decoded 用引擎目标采样率作分母（48k）")
    func positionUsesDecodedTargetSampleRate() {
        let position = PlaybackPositionMath.playbackSeconds(
            seekOffset: 0,
            relativeSampleTime: 48_000, // 1s @ 48k
            sampleRate: 48_000,
            duration: 300
        )
        #expect(abs(position - 1.0) < 0.000_1)
    }

    @Test("超过时长按 duration clamp")
    func positionClampsToDuration() {
        let position = PlaybackPositionMath.playbackSeconds(
            seekOffset: 10,
            relativeSampleTime: 44_100 * 1_000,
            sampleRate: 44_100,
            duration: 12
        )
        #expect(position == 12)
    }

    @Test("相对采样为负按 0 处理（不会倒退回 seek 前）")
    func negativeRelativeSampleTimeClampsToOffset() {
        let position = PlaybackPositionMath.playbackSeconds(
            seekOffset: 5,
            relativeSampleTime: -44_100,
            sampleRate: 44_100,
            duration: 60
        )
        #expect(position == 5)
    }

    @Test("暂停后位置 = 已保存的 seek 偏移（相对采样归零）")
    func pausedPositionIsStoredOffset() {
        let position = PlaybackPositionMath.playbackSeconds(
            seekOffset: 42.25,
            relativeSampleTime: 0,
            sampleRate: 44_100,
            duration: 180
        )
        #expect(position == 42.25)
    }

    @Test("非法采样率回落到 clamp 后的偏移，不产生 NaN / inf")
    func invalidSampleRateFallsBackToOffset() {
        for rate in [0, -44_100, .nan, .infinity] {
            let position = PlaybackPositionMath.playbackSeconds(
                seekOffset: 7,
                relativeSampleTime: 1_000,
                sampleRate: rate,
                duration: 60
            )
            #expect(position == 7, "\(rate)")
        }
    }

    @Test("clamp 边界：负数归零、NaN 归零、时长为 0 归零")
    func clampBoundaries() {
        #expect(PlaybackPositionMath.clamp(-1, duration: 10) == 0)
        #expect(PlaybackPositionMath.clamp(5, duration: 10) == 5)
        #expect(PlaybackPositionMath.clamp(11, duration: 10) == 10)
        #expect(PlaybackPositionMath.clamp(.nan, duration: 10) == 0)
        #expect(PlaybackPositionMath.clamp(5, duration: 0) == 0)
    }
}

@MainActor
struct DecodedCrossfadeGateTests {
    private var eligibleInput: CrossfadeEligibilityInput {
        CrossfadeEligibilityInput(
            enabled: true,
            hasNextTrack: true,
            nextTrackIsNative: true,
            formatCompatible: true,
            sampleRateMatches: true,
            channelCountMatches: true,
            isSingleTrackLoop: false,
            sleepTimerStopsAtTrackEnd: false,
            engineAvailable: true
        )
    }

    @Test("decoded 状态下任何输入都不可淡化")
    func decodedIsAlwaysIneligible() {
        #expect(
            DecodedCrossfadeGate.evaluate(isDecodedSource: true, input: eligibleInput)
                == .ineligible(.engineUnavailable)
        )
        var disabled = eligibleInput
        disabled.enabled = false
        #expect(
            DecodedCrossfadeGate.evaluate(isDecodedSource: true, input: disabled)
                == .ineligible(.engineUnavailable)
        )
    }

    @Test("非 decoded 时口径与 CrossfadeEligibility.evaluate 完全一致")
    func nonDecodedDelegatesToDefaultEvaluation() {
        #expect(DecodedCrossfadeGate.evaluate(isDecodedSource: false, input: eligibleInput) == .eligible)
        var disabled = eligibleInput
        disabled.enabled = false
        #expect(
            DecodedCrossfadeGate.evaluate(isDecodedSource: false, input: disabled)
                == CrossfadeEligibility.evaluate(disabled)
        )
    }
}
