//
//  PlaybackTransportPlannerTests.swift
//  TingFiTests
//
//  Q7 第一阶段：iOS play() 决策层（PlaybackTransportPlanner）表驱动单测。
//  锁定「快照 → 动作」与旧 play() 的 guard/if 顺序，防止后续重构让分支漂移。
//  实现退化的典型方式（改返回值 / 调换判定顺序 / 去掉长度边界）都会让这里变红。
//

import Foundation
import Testing

@testable import TingFi

struct PlaybackTransportPlannerTests {
    /// 默认快照 = 可正常起播的 native 曲目（44.1kHz / 60s，未暂停）。
    private static func snapshot(
        hasCurrentTrack: Bool = true,
        isColdStartPlayPending: Bool = false,
        usingSFBEngine: Bool = false,
        hasDecodedSource: Bool = false,
        hasAudioFile: Bool = true,
        isLoadingTrack: Bool = false,
        playbackState: PlayerEngine.PlaybackState = .stopped,
        hasRestoredState: Bool = false,
        audioFileFrames: Int64 = 2_646_000,
        sampleRate: Double = 44_100
    ) -> PlaybackTransportPlanner.Snapshot {
        PlaybackTransportPlanner.Snapshot(
            hasCurrentTrack: hasCurrentTrack,
            isColdStartPlayPending: isColdStartPlayPending,
            usingSFBEngine: usingSFBEngine,
            hasDecodedSource: hasDecodedSource,
            hasAudioFile: hasAudioFile,
            isLoadingTrack: isLoadingTrack,
            playbackState: playbackState,
            hasRestoredState: hasRestoredState,
            audioFileFrames: audioFileFrames,
            sampleRate: sampleRate
        )
    }

    /// 24h 边界帧数（采样率 × 3600 × 24）。
    private static func frames(hours: Double, sampleRate: Double) -> Int64 {
        Int64(hours * 3600 * sampleRate)
    }

    @Test("表驱动：每个快照映射到唯一动作（覆盖全部 10 个 TransportAction）")
    func planTable() {
        let cases: [(String, PlaybackTransportPlanner.Snapshot, TransportAction)] = [
            // 1. 无曲目 → 冷启动装配/恢复；已在途 → 静默拒绝
            (
                "无曲目：补冷启动与状态恢复",
                Self.snapshot(hasCurrentTrack: false, hasAudioFile: false, audioFileFrames: 0, sampleRate: 0),
                .ensureColdStartAndRestore
            ),
            (
                "无曲目且冷启动在途：不重复装配",
                Self.snapshot(hasCurrentTrack: false, isColdStartPlayPending: true, hasAudioFile: false, audioFileFrames: 0, sampleRate: 0),
                .rejectNoTrack
            ),
            // 2. SFB 优先于一切后续判定（旧代码的 if 在最前）
            (
                "SFB 接管：即使 audioFile 为空也先走 SFB",
                Self.snapshot(usingSFBEngine: true, hasAudioFile: false, playbackState: .paused),
                .playViaSFB
            ),
            (
                "SFB 接管：解码源同时存在仍先走 SFB",
                Self.snapshot(usingSFBEngine: true, hasDecodedSource: true, hasAudioFile: false),
                .playViaSFB
            ),
            // 3. 解码路由要求 decodedSource != nil 且 audioFile == nil
            (
                "解码源 + 无 audioFile：走解码起播",
                Self.snapshot(hasDecodedSource: true, hasAudioFile: false, audioFileFrames: 0, sampleRate: 0),
                .playDecoded
            ),
            (
                "解码源 + 有 audioFile：仍走 native（旧代码 condition 要求 audioFile == nil）",
                Self.snapshot(hasDecodedSource: true, hasAudioFile: true),
                .startFresh
            ),
            // 4. audioFile 为空但已有曲目：重载/恢复（早于 loading guard 与暂停判定）
            (
                "audioFile 为空 + 已恢复过状态：保位重载",
                Self.snapshot(hasAudioFile: false, playbackState: .playing, hasRestoredState: true),
                .reloadThenPlayPreservingPosition
            ),
            (
                "audioFile 为空 + 未恢复过状态：首次恢复后重播",
                Self.snapshot(hasAudioFile: false, hasRestoredState: false),
                .reloadThenPlayPreservingPosition
            ),
            (
                "audioFile 为空 + 暂停态：仍先重载（重载分支在暂停判定之前）",
                Self.snapshot(hasAudioFile: false, playbackState: .paused, hasRestoredState: true),
                .reloadThenPlayPreservingPosition
            ),
            // 5. loading guard
            (
                "audioFile 为空 + 加载中：rejectLoading",
                Self.snapshot(hasAudioFile: false, isLoadingTrack: true),
                .rejectLoading
            ),
            (
                "playbackState == .loading：rejectLoading",
                Self.snapshot(playbackState: .loading),
                .rejectLoading
            ),
            (
                "isLoadingTrack == true：rejectLoading",
                Self.snapshot(isLoadingTrack: true),
                .rejectLoading
            ),
            // 6. 暂停恢复 vs 从头/续点起播
            (
                "暂停态 + audioFile：重新排段恢复",
                Self.snapshot(playbackState: .paused),
                .resumeFromPause
            ),
            (
                "stopped + audioFile：起播",
                Self.snapshot(playbackState: .stopped),
                .startFresh
            ),
            (
                "playing + audioFile：仍按起播路径（旧代码只特判 paused）",
                Self.snapshot(playbackState: .playing),
                .startFresh
            ),
            // 7. 长度边界
            (
                "帧数 0：非法长度",
                Self.snapshot(audioFileFrames: 0),
                .rejectInvalidFileLength
            ),
            (
                "帧数为负：非法长度",
                Self.snapshot(audioFileFrames: -1),
                .rejectInvalidFileLength
            ),
            (
                "1 帧：合法（长度 > 0）",
                Self.snapshot(audioFileFrames: 1),
                .startFresh
            ),
            (
                "恰好 24.0h（44.1k）：合法（旧守卫是 <= 24.0）",
                Self.snapshot(audioFileFrames: Self.frames(hours: 24, sampleRate: 44_100)),
                .startFresh
            ),
            (
                "24.0h 多 1 帧：非法",
                Self.snapshot(audioFileFrames: Self.frames(hours: 24, sampleRate: 44_100) + 1),
                .rejectInvalidFileLength
            ),
            (
                "恰好 24.0h（96k）：合法（按采样率换算，与固定帧上限不同）",
                Self.snapshot(audioFileFrames: Self.frames(hours: 24, sampleRate: 96_000), sampleRate: 96_000),
                .startFresh
            ),
            (
                "采样率为 0：时长视为无穷 → 非法",
                Self.snapshot(audioFileFrames: 44_100, sampleRate: 0),
                .rejectInvalidFileLength
            ),
        ]

        for (name, snapshot, expected) in cases {
            #expect(PlaybackTransportPlanner.plan(snapshot) == expected, "\(name)")
        }
    }

    @Test("判定顺序：无曲目优先于 SFB，SFB 优先于解码")
    func planOrdering() {
        let noTrackBeatsSFB = Self.snapshot(hasCurrentTrack: false, usingSFBEngine: true, hasAudioFile: false, audioFileFrames: 0, sampleRate: 0)
        #expect(PlaybackTransportPlanner.plan(noTrackBeatsSFB) == .ensureColdStartAndRestore)

        let sfbBeatsDecoded = Self.snapshot(usingSFBEngine: true, hasDecodedSource: true, hasAudioFile: false)
        #expect(PlaybackTransportPlanner.plan(sfbBeatsDecoded) == .playViaSFB)

        let decodedBeatsReload = Self.snapshot(hasDecodedSource: true, hasAudioFile: false, hasRestoredState: true)
        #expect(PlaybackTransportPlanner.plan(decodedBeatsReload) == .playDecoded)
    }

    @Test("24h 边界按采样率换算：96k 的 24h 帧数远大于 44.1k，两者都合法")
    func lengthBoundaryScalesWithSampleRate() {
        let frames44 = Self.frames(hours: 24, sampleRate: 44_100)
        let frames96 = Self.frames(hours: 24, sampleRate: 96_000)
        #expect(frames96 > frames44)
        #expect(PlaybackTransportPlanner.plan(Self.snapshot(audioFileFrames: frames44, sampleRate: 44_100)) == .startFresh)
        #expect(PlaybackTransportPlanner.plan(Self.snapshot(audioFileFrames: frames96, sampleRate: 96_000)) == .startFresh)
        // 同样的帧数换成 96k 只有 11h，注入 44.1k 时已超 24h —— 证明换算真的用了 sampleRate。
        #expect(PlaybackTransportPlanner.plan(Self.snapshot(audioFileFrames: frames96, sampleRate: 44_100)) == .rejectInvalidFileLength)
    }
}
