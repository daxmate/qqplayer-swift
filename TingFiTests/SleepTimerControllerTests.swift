//
//  SleepTimerControllerTests.swift
//  TingFiTests
//
//  睡眠定时（A5）纯逻辑防回归：剩余秒数、淡出曲线、模式编解码、持久化恢复/过期清理、
//  曲终拦截与手动换曲取消。全部注入固定时钟，**不依赖真实 sleep**（ticker 不参与断言）。
//

import Foundation
import Testing

@testable import TingFi

@MainActor
struct SleepTimerControllerTests {
    // MARK: - Fixtures

    final class Recorder {
        var gains: [Double] = []
        var pauseCount = 0
    }

    final class ClockBox {
        var now: Date
        init(_ now: Date) {
            self.now = now
        }
    }

    private struct TestDefaults {
        let name: String
        let defaults: UserDefaults

        init() {
            name = "TingFiTests.SleepTimer.\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: name)!
            defaults.removePersistentDomain(forName: name)
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: name)
        }
    }

    private let storageKey = SleepTimerController.defaultStorageKey

    private func seedRecord(_ record: SleepTimerRecord, in defaults: UserDefaults) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        defaults.set(try! encoder.encode(record), forKey: storageKey)
    }

    private func storedRecord(in defaults: UserDefaults) -> SleepTimerRecord? {
        guard let data = defaults.data(forKey: storageKey) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(SleepTimerRecord.self, from: data)
    }

    // MARK: - 剩余时间

    @Test("剩余秒数：向上取整、到点/过期都为 0")
    func remainingSecondsRounding() {
        let end = Date(timeIntervalSince1970: 10_000)
        #expect(SleepTimerMath.remainingSeconds(until: end, now: end.addingTimeInterval(-59.2)) == 60)
        #expect(SleepTimerMath.remainingSeconds(until: end, now: end.addingTimeInterval(-0.3)) == 1)
        #expect(SleepTimerMath.remainingSeconds(until: end, now: end) == 0)
        #expect(SleepTimerMath.remainingSeconds(until: end, now: end.addingTimeInterval(9)) == 0)
    }

    // MARK: - 淡出曲线

    @Test("淡出增益：0s→1.0，5s→0.0，中点 0.5，越界夹取")
    func fadeGainCurve() {
        #expect(SleepTimerMath.fadeGain(elapsed: 0, duration: 5) == 1)
        #expect(SleepTimerMath.fadeGain(elapsed: 2.5, duration: 5) == 0.5)
        #expect(SleepTimerMath.fadeGain(elapsed: 5, duration: 5) == 0)
        #expect(SleepTimerMath.fadeGain(elapsed: -1, duration: 5) == 1)
        #expect(SleepTimerMath.fadeGain(elapsed: 6, duration: 5) == 0)
        #expect(SleepTimerMath.fadeGain(elapsed: 1, duration: 0) == 0)
    }

    // MARK: - 编解码

    @Test("模式编解码 round-trip；off 不落盘；脏数据回落 nil")
    func modeCodec() {
        let end = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(SleepTimerModeCodec.record(for: .off) == nil)
        #expect(SleepTimerModeCodec.record(for: .endOfTrack) == SleepTimerRecord(kind: .endOfTrack, endDate: nil))

        let countdownRecord = SleepTimerModeCodec.record(for: .countdown(endDate: end))
        #expect(countdownRecord == SleepTimerRecord(kind: .countdown, endDate: end))
        #expect(SleepTimerModeCodec.mode(from: countdownRecord!) == .countdown(endDate: end))
        #expect(SleepTimerModeCodec.mode(from: SleepTimerRecord(kind: .countdown, endDate: nil)) == nil)
    }

    // MARK: - 持久化 / 恢复

    @Test("启动倒计时写入 storage，恢复未过期时续上剩余时间")
    func persistsAndRestoresActiveCountdown() {
        let fixture = TestDefaults()
        defer { fixture.cleanUp() }

        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let box = ClockBox(start)
        let recorder = Recorder()
        let controller = SleepTimerController(
            defaults: fixture.defaults,
            storageKey: storageKey,
            now: { box.now },
            pausePlayback: { recorder.pauseCount += 1 },
            setFadeGain: { recorder.gains.append($0) }
        )

        controller.start(minutes: 10)
        #expect(controller.mode == .countdown(endDate: start.addingTimeInterval(600)))
        #expect(controller.remainingMinutesDisplay == 10)
        #expect(storedRecord(in: fixture.defaults)?.endDate == start.addingTimeInterval(600))

        // 模拟重启：同一 defaults、时钟前进 4 分钟
        box.now = start.addingTimeInterval(240)
        let restored = SleepTimerController(
            defaults: fixture.defaults,
            storageKey: storageKey,
            now: { box.now },
            pausePlayback: { recorder.pauseCount += 1 },
            setFadeGain: { recorder.gains.append($0) }
        )
        #expect(restored.mode == .countdown(endDate: start.addingTimeInterval(600)))
        #expect(restored.remainingSeconds == 360)
        #expect(restored.remainingMinutesDisplay == 6)
        restored.cancel()
    }

    @Test("恢复已过期倒计时：清除 storage、不暂停")
    func restoresExpiredCountdownAsOff() {
        let fixture = TestDefaults()
        defer { fixture.cleanUp() }

        let start = Date(timeIntervalSince1970: 1_700_000_000)
        seedRecord(SleepTimerRecord(kind: .countdown, endDate: start.addingTimeInterval(60)), in: fixture.defaults)
        let box = ClockBox(start.addingTimeInterval(61))
        let recorder = Recorder()

        let controller = SleepTimerController(
            defaults: fixture.defaults,
            storageKey: storageKey,
            now: { box.now },
            pausePlayback: { recorder.pauseCount += 1 },
            setFadeGain: { recorder.gains.append($0) }
        )

        #expect(controller.mode == .off)
        #expect(recorder.pauseCount == 0)
        #expect(fixture.defaults.data(forKey: storageKey) == nil)
    }

    @Test("endOfTrack 不跨重启恢复（重启后清除）")
    func endOfTrackDoesNotSurviveRelaunch() {
        let fixture = TestDefaults()
        defer { fixture.cleanUp() }

        seedRecord(SleepTimerRecord(kind: .endOfTrack, endDate: nil), in: fixture.defaults)
        let controller = SleepTimerController(
            defaults: fixture.defaults,
            storageKey: storageKey,
            now: { Date(timeIntervalSince1970: 1_700_000_000) },
            pausePlayback: {},
            setFadeGain: { _ in }
        )

        #expect(controller.mode == .off)
        #expect(fixture.defaults.data(forKey: storageKey) == nil)
    }

    // MARK: - 倒计时淡出 / 到期

    @Test("最后 5 秒按曲线衰减；到期 pause 后恢复增益并清空状态")
    func countdownFadesAndPauses() {
        let fixture = TestDefaults()
        defer { fixture.cleanUp() }

        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let box = ClockBox(start)
        let recorder = Recorder()
        let controller = SleepTimerController(
            defaults: fixture.defaults,
            storageKey: storageKey,
            now: { box.now },
            pausePlayback: { recorder.pauseCount += 1 },
            setFadeGain: { recorder.gains.append($0) }
        )

        controller.start(minutes: 1)
        #expect(controller.mode == .countdown(endDate: start.addingTimeInterval(60)))

        // 剩余 3 秒（已淡出 2 秒）→ 增益 0.6
        box.now = start.addingTimeInterval(57)
        controller.refresh(at: box.now)
        #expect(recorder.gains.last.map { abs($0 - 0.6) < 0.0001 } == true)
        #expect(controller.remainingSeconds == 3)

        // 到期：先 0 → pause → 恢复 1
        box.now = start.addingTimeInterval(61)
        controller.refresh(at: box.now)
        #expect(recorder.pauseCount == 1)
        #expect(recorder.gains.count >= 2)
        #expect(recorder.gains[recorder.gains.count - 2] == 0)
        #expect(recorder.gains.last == 1)
        #expect(controller.mode == .off)
        #expect(controller.remainingSeconds == 0)
        #expect(fixture.defaults.data(forKey: storageKey) == nil)
    }

    @Test("淡出途中取消：增益还给 1，定时清空")
    func cancelDuringFadeRestoresGain() {
        let fixture = TestDefaults()
        defer { fixture.cleanUp() }

        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let box = ClockBox(start)
        let recorder = Recorder()
        let controller = SleepTimerController(
            defaults: fixture.defaults,
            storageKey: storageKey,
            now: { box.now },
            pausePlayback: { recorder.pauseCount += 1 },
            setFadeGain: { recorder.gains.append($0) }
        )

        controller.start(minutes: 1)
        box.now = start.addingTimeInterval(58)
        controller.refresh(at: box.now)
        #expect(recorder.gains.last.map { abs($0 - 0.4) < 0.0001 } == true)

        controller.cancel()
        #expect(recorder.gains.last == 1)
        #expect(controller.mode == .off)
        #expect(recorder.pauseCount == 0)
    }

    // MARK: - 播完当前曲停

    @Test("曲终拦截：endOfTrack 触发一次后自清；再次调用返回 false")
    func interceptsTrackEndOnce() {
        let fixture = TestDefaults()
        defer { fixture.cleanUp() }

        let controller = SleepTimerController(
            defaults: fixture.defaults,
            storageKey: storageKey,
            now: { Date(timeIntervalSince1970: 1_700_000_000) },
            pausePlayback: {},
            setFadeGain: { _ in }
        )

        controller.startEndOfTrack()
        #expect(controller.isEndOfTrackMode)
        #expect(controller.shouldInterceptTrackEnd())
        #expect(controller.mode == .off)
        #expect(fixture.defaults.data(forKey: storageKey) == nil)
        #expect(controller.shouldInterceptTrackEnd() == false)
    }

    @Test("手动换曲取消 endOfTrack；对倒计时无影响")
    func externalTrackChangeCancelsEndOfTrackOnly() {
        let fixture = TestDefaults()
        defer { fixture.cleanUp() }

        let controller = SleepTimerController(
            defaults: fixture.defaults,
            storageKey: storageKey,
            now: { Date(timeIntervalSince1970: 1_700_000_000) },
            pausePlayback: {},
            setFadeGain: { _ in }
        )

        controller.startEndOfTrack()
        controller.handleExternalTrackChange()
        #expect(controller.mode == .off)

        controller.start(minutes: 30)
        controller.handleExternalTrackChange()
        guard case .countdown = controller.mode else {
            Issue.record("倒计时不应被手动换曲取消")
            return
        }
        controller.cancel()
    }
}
