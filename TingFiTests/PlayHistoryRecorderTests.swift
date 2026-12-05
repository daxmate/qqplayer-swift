//
//  PlayHistoryRecorderTests.swift
//  TingFiTests
//
//  「播放时长」记账回归：暂停间隔一律不计入时长，包括暂停期间切歌 / 停止的结算路径。
//  用假时钟驱动（不 sleep），断言直接读 play_history.play_duration_ms。
//
//  夹具同 PlayHistoryCleanupTests：DatabaseQueue() → DatabaseManager(dbWriter:) →
//  createTables()，跑真实生产代码路径。
//

import Foundation
import GRDB
import Testing

@testable import TingFi

@MainActor
struct PlayHistoryRecorderPauseAccountingTests {
    /// 假时钟：测试直接推进时间，不依赖真实 sleep。
    private final class FakeClock {
        var now: Date

        init(_ start: Date) {
            now = start
        }

        func advance(_ seconds: TimeInterval) {
            now = now.addingTimeInterval(seconds)
        }
    }

    // MARK: - Fixture

    private static func makeRecorder() throws -> (PlayHistoryRecorder, DatabaseQueue, FakeClock) {
        let dbQueue = try DatabaseQueue()
        let manager = DatabaseManager(dbWriter: dbQueue)
        try manager.createTables()
        let clock = FakeClock(Date(timeIntervalSince1970: 1_700_000_000))
        let recorder = PlayHistoryRecorder(database: manager, now: { clock.now })
        return (recorder, dbQueue, clock)
    }

    private func makeTrack(_ stableId: String) -> Track {
        Track(stableId: stableId, title: stableId, path: "/m/\(stableId).flac")
    }

    private func durationMs(_ dbQueue: DatabaseQueue, stableId: String) throws -> Int64 {
        try dbQueue.read { db in
            try Int64.fetchOne(
                db,
                sql: "SELECT play_duration_ms FROM play_history WHERE track_stable_id = ? ORDER BY id DESC LIMIT 1",
                arguments: [stableId]
            ) ?? -1
        }
    }

    // MARK: - 用例

    @Test("暂停 → 切歌：暂停 1h 不计入上一首，新歌从 0 开始")
    func pauseThenSwitchExcludesPauseInterval() throws {
        let (recorder, dbQueue, clock) = try Self.makeRecorder()
        let a = makeTrack("a")
        recorder.playbackBegan(track: a, at: 0)
        clock.advance(60)
        recorder.playbackPaused(track: a, at: 60)
        #expect(recorder.isSessionPaused)

        // 暂停状态下闲置 1 小时再切歌：旧逻辑会把这一段记到 a（≈3660s）。
        clock.advance(3_600)
        recorder.playbackEnded(track: a, at: 60)
        recorder.playbackBegan(track: makeTrack("b"), at: 0)
        clock.advance(10)
        recorder.playbackEnded(track: makeTrack("b"), at: 10)

        let recordedA = try durationMs(dbQueue, stableId: "a")
        let recordedB = try durationMs(dbQueue, stableId: "b")
        #expect(abs(recordedA - 60_000) <= 50)
        #expect(abs(recordedB - 10_000) <= 50)
    }

    @Test("暂停 → 停止：暂停 1h 不计入时长")
    func pauseThenStopExcludesPauseInterval() throws {
        let (recorder, dbQueue, clock) = try Self.makeRecorder()
        let a = makeTrack("a")
        recorder.playbackBegan(track: a, at: 0)
        clock.advance(60)
        recorder.playbackPaused(track: a, at: 60)
        clock.advance(3_600)
        recorder.playbackEnded(track: a, at: 60)

        #expect(recorder.activeSessionTrackStableId == nil)
        #expect(!recorder.isSessionPaused)
        let recorded = try durationMs(dbQueue, stableId: "a")
        #expect(abs(recorded - 60_000) <= 50)
    }

    @Test("暂停 → 恢复 → 切歌：只累计两段播放时间（60s + 30s）")
    func pauseResumeThenSwitchCountsOnlyPlayingSegments() throws {
        let (recorder, dbQueue, clock) = try Self.makeRecorder()
        let a = makeTrack("a")
        recorder.playbackBegan(track: a, at: 0)
        clock.advance(60)
        recorder.playbackPaused(track: a, at: 60)
        clock.advance(3_600)

        // 同曲恢复：重置检查点、清暂停态。
        recorder.playbackBegan(track: a, at: 60)
        #expect(!recorder.isSessionPaused)
        clock.advance(30)
        recorder.playbackEnded(track: a, at: 90)

        let recorded = try durationMs(dbQueue, stableId: "a")
        #expect(abs(recorded - 90_000) <= 50)
    }

    @Test("自然播完：只记实际播放时长")
    func naturalEndRecordsActualDuration() throws {
        let (recorder, dbQueue, clock) = try Self.makeRecorder()
        let a = makeTrack("a")
        recorder.playbackBegan(track: a, at: 0)
        clock.advance(200)
        recorder.playbackEnded(track: a, at: 200)

        #expect(recorder.activeSessionTrackStableId == nil)
        let recorded = try durationMs(dbQueue, stableId: "a")
        #expect(abs(recorded - 200_000) <= 50)
    }

    @Test("两轮暂停/恢复 + 重复 pause：不重复累计，只记三段播放时间")
    func repeatedPauseDoesNotDoubleCount() throws {
        let (recorder, dbQueue, clock) = try Self.makeRecorder()
        let a = makeTrack("a")
        recorder.playbackBegan(track: a, at: 0)
        clock.advance(30)
        recorder.playbackPaused(track: a, at: 30)

        // 暂停态下再来一次 pause：不得重复累计。
        clock.advance(5)
        recorder.playbackPaused(track: a, at: 30)
        clock.advance(5)

        recorder.playbackBegan(track: a, at: 30)
        clock.advance(40)
        recorder.playbackPaused(track: a, at: 70)
        clock.advance(5)
        recorder.playbackBegan(track: a, at: 70)
        clock.advance(20)
        recorder.playbackEnded(track: a, at: 90)

        let recorded = try durationMs(dbQueue, stableId: "a")
        #expect(abs(recorded - 90_000) <= 50)
    }
}
