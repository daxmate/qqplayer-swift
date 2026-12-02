//
//  SkipSilenceStartTests.swift
//  TingFiTests
//
//  切曲跳过开头静音（第 4 批）：设置默认值 / 旧数据解码 / 起播位置决策。
//
//  口径：
//  1) 默认关，老设置文件缺 key 解码为 false（不整份解码失败）；
//  2) 起播点落在静音区间 [lower, upper) 内 → 挪到 upper；否则不动；
//  3) 乱序 / 重叠 / 相接区间先归一化，行为确定且一次跳到最终有声处。
//

import Foundation
import Testing
@testable import TingFi

// MARK: - 设置项

struct SkipSilenceSettingsTests {
    @Test("默认关：新用户 / 未改设置不改变现有行为")
    func defaultOff() {
        #expect(DeleteSettings().skipSilenceEnabled == false)
    }

    @Test("旧设置 JSON 缺 key → false，且不整份解码失败")
    func legacySettingsDecodeAsOff() throws {
        let legacy = Data("{}".utf8)
        let settings = try JSONDecoder().decode(DeleteSettings.self, from: legacy)
        #expect(settings.skipSilenceEnabled == false)
    }

    @Test("编解码往返：true 保留")
    func settingsRoundTrip() throws {
        var settings = DeleteSettings()
        settings.skipSilenceEnabled = true
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(DeleteSettings.self, from: data)
        #expect(decoded.skipSilenceEnabled)
    }
}

// MARK: - 起播位置决策

struct SilenceSkipPolicyTests {
    private func range(_ lower: TimeInterval, _ upper: TimeInterval) -> ClosedRange<TimeInterval> {
        lower ... upper
    }

    @Test("nil / 空区间 → 原样返回")
    func noRanges() {
        #expect(SilenceSkipPolicy.adjustedStartPosition(start: 3, ranges: nil) == 3)
        #expect(SilenceSkipPolicy.adjustedStartPosition(start: 3, ranges: []) == 3)
    }

    @Test("起播点落在区间内 → 挪到区间终点")
    func insideRange() {
        #expect(SilenceSkipPolicy.adjustedStartPosition(start: 0, ranges: [range(0, 4.2)]) == 4.2)
        #expect(SilenceSkipPolicy.adjustedStartPosition(start: 2, ranges: [range(0, 4.2)]) == 4.2)
        #expect(SilenceSkipPolicy.adjustedStartPosition(start: 4.19, ranges: [range(0, 4.2)]) == 4.2)
    }

    @Test("区间终点 / 区间外 → 不动（半开区间，终点即有声处）")
    func outsideOrAtUpperBound() {
        #expect(SilenceSkipPolicy.adjustedStartPosition(start: 4.2, ranges: [range(0, 4.2)]) == 4.2)
        #expect(SilenceSkipPolicy.adjustedStartPosition(start: 5, ranges: [range(0, 4.2)]) == 5)
        #expect(SilenceSkipPolicy.adjustedStartPosition(start: 0, ranges: [range(2, 3)]) == 0)
    }

    @Test("乱序 + 重叠 + 相接 → 归一化后一次跳到最终有声处")
    func unsortedOverlappingTouching() {
        let ranges = [range(5, 6), range(0, 2), range(2, 3.5), range(1.5, 4)]
        // 归一化：[0, 4] + [5, 6]（4 与 5 之间有声，不能合并）
        #expect(SilenceSkipPolicy.adjustedStartPosition(start: 0, ranges: ranges) == 4)
        // 起播 4.5 不在任何区间；起播 5 落在 [5,6] → 6
        #expect(SilenceSkipPolicy.adjustedStartPosition(start: 4.5, ranges: ranges) == 4.5)
        #expect(SilenceSkipPolicy.adjustedStartPosition(start: 5, ranges: ranges) == 6)
    }

    @Test("相接区间合并：从 0 连续静音 0–2、2–4 → 一次跳到 4")
    func touchingRangesMerge() {
        #expect(SilenceSkipPolicy.adjustedStartPosition(start: 0, ranges: [range(2, 4), range(0, 2)]) == 4)
    }

    @Test("负下界裁到 0；零长度区间丢弃")
    func sanitizeNegativeAndEmpty() {
        #expect(SilenceSkipPolicy.adjustedStartPosition(start: 0, ranges: [range(-3, 1.5)]) == 1.5)
        #expect(SilenceSkipPolicy.adjustedStartPosition(start: 0, ranges: [range(0, 0)]) == 0)
    }

    @Test("归一化结果：升序、非重叠、非空")
    func normalizedRangesShape() {
        let normalized = SilenceSkipPolicy.normalizedRanges([
            range(8, 9), range(0, 3), range(1, 2), range(-1, 0.5), range(5, 5),
        ])
        #expect(normalized == [range(0, 3), range(8, 9)])
    }

    @Test("多段静音：只跳到当前所在区间的终点，不连环吞掉中间有声段")
    func multipleSilenceSegments() {
        let ranges = [range(0, 1), range(3, 4)]
        #expect(SilenceSkipPolicy.adjustedStartPosition(start: 0, ranges: ranges) == 1)
        #expect(SilenceSkipPolicy.adjustedStartPosition(start: 3.2, ranges: ranges) == 4)
        #expect(SilenceSkipPolicy.adjustedStartPosition(start: 2, ranges: ranges) == 2)
    }
}
