//
//  SilenceScanStreamTests.swift
//  TingFiTests
//
//  分块静音扫描（SilenceScanAccumulator）契约用例。
//
//  核心契约：同一份样点，任意分块方式（块大小 1/3/7/64/整段、空块、跨声道残留、
//  随机切分）的结果必须与一次性 SilenceScan.silentRanges 逐元素相等；
//  块边界不得改变输出时间。
//

import Foundation
import Testing
@testable import TingFi

struct SilenceScanStreamTests {
    private let sampleRate = 1000.0

    /// 合成立体声轨道：每个片段给定帧数与左右声道幅值。
    private func makeStereo(
        _ segments: [(frames: Int, left: Float, right: Float)]
    ) -> [Float] {
        var samples: [Float] = []
        for segment in segments {
            for _ in 0 ..< segment.frames {
                samples.append(segment.left)
                samples.append(segment.right)
            }
        }
        return samples
    }

    /// 多段静音 + 立体声 + 结尾未闭合的固定轨道。
    private func makeTrack() -> [Float] {
        makeStereo([
            (500, 0.001, 0.001),   // 0.5 s 静音
            (400, 0.5, 0.25),      // 0.4 s 有声
            (600, 0.0, 0.002),     // 0.6 s 静音
            (300, 0.25, 0.5),      // 0.3 s 有声
            (450, -0.001, 0.001),  // 0.45 s 静音（结尾未闭合）
        ])
    }

    private func chunks(of samples: [Float], size: Int, empties: Bool = false) -> [[Float]] {
        var result: [[Float]] = []
        var index = 0
        while index < samples.count {
            if empties { result.append([]) }
            let end = min(index + size, samples.count)
            result.append(Array(samples[index ..< end]))
            index = end
        }
        return result
    }

    private func streamedRanges(
        _ chunks: [[Float]],
        sampleRate: Double? = nil,
        channelCount: Int = 2,
        parameters: SilenceScanParameters = .default
    ) -> [Range<TimeInterval>] {
        var accumulator = SilenceScanAccumulator(
            sampleRate: sampleRate ?? self.sampleRate,
            channelCount: channelCount,
            parameters: parameters
        )
        for chunk in chunks { accumulator.append(chunk) }
        return accumulator.finish()
    }

    // MARK: - 等价性

    @Test(
        "分块等价：多种块大小与一次性扫描逐元素相等",
        arguments: [1, 2, 3, 5, 7, 64, 4500]
    )
    func streamingMatchesOneShot(chunkSize: Int) {
        let samples = makeTrack()
        let expected = SilenceScan.silentRanges(
            in: samples,
            sampleRate: sampleRate,
            channelCount: 2
        )
        #expect(streamedRanges(chunks(of: samples, size: chunkSize)) == expected)
        #expect(streamedRanges(chunks(of: samples, size: chunkSize, empties: true)) == expected)
    }

    @Test("随机切分：50 种块长组合与一次性扫描等价")
    func randomChunkingsMatchOneShot() {
        var generator = LCG(state: 0x5EED_5EED)
        let samples = makeTrack()
        let expected = SilenceScan.silentRanges(
            in: samples,
            sampleRate: sampleRate,
            channelCount: 2
        )
        for _ in 0 ..< 50 {
            var chunked: [[Float]] = []
            var index = 0
            while index < samples.count {
                let size = Int.random(in: 1 ... 13, using: &generator)
                let end = min(index + size, samples.count)
                chunked.append(Array(samples[index ..< end]))
                index = end
            }
            #expect(streamedRanges(chunked) == expected)
        }
    }

    // MARK: - 跨块边界

    @Test("跨块静音：起止分属不同块仍连续")
    func silenceSpanningChunkBoundary() {
        let samples = makeStereo([
            (120, 0.5, 0.5),
            (800, 0.0, 0.0),
            (120, 0.5, 0.5),
        ])
        // 块边界（第 400 帧）正好切在静音中间。
        let first = Array(samples[0 ..< 400 * 2])
        let second = Array(samples[400 * 2 ..< samples.count])
        let streamed = streamedRanges([first, second])
        let expected = SilenceScan.silentRanges(
            in: samples,
            sampleRate: sampleRate,
            channelCount: 2
        )
        #expect(streamed == expected)
        #expect(streamed.count == 1)
        #expect(abs(streamed[0].lowerBound - 0.17) < 1e-9)
        #expect(abs(streamed[0].upperBound - 0.87) < 1e-9)
    }

    @Test("块小于一帧：样点跨多次 append 拼帧")
    func chunksSmallerThanOneFrame() {
        let samples = makeStereo([
            (200, 0.5, 0.5),
            (700, 0.0, 0.0),
        ])
        let expected = SilenceScan.silentRanges(
            in: samples,
            sampleRate: sampleRate,
            channelCount: 2
        )
        #expect(streamedRanges(chunks(of: samples, size: 1)) == expected)
        #expect(expected.count == 1)
    }

    @Test("跨声道残留：奇数块长在立体声下仍逐帧对齐")
    func stereoResidueAcrossChunks() {
        let samples = makeStereo([
            (300, 0.5, 0.0),
            (500, 0.0, 0.0),
            (300, 0.0, 0.5),
        ])
        let expected = SilenceScan.silentRanges(
            in: samples,
            sampleRate: sampleRate,
            channelCount: 2
        )
        let chunked = chunks(of: samples, size: 3)
        // 3 样点一块在双声道下必然留下 1 个残留样点给下一块。
        #expect(chunked.dropLast().allSatisfy { $0.count == 3 })
        #expect(streamedRanges(chunked) == expected)
    }

    @Test("空块与零长度块：不改变结果")
    func emptyAndZeroLengthChunks() {
        let samples = makeTrack()
        let expected = SilenceScan.silentRanges(
            in: samples,
            sampleRate: sampleRate,
            channelCount: 2
        )
        #expect(streamedRanges([[], [], samples, []]) == expected)
        #expect(streamedRanges([Array(samples[0 ..< 0]), samples]) == expected)
        #expect(streamedRanges([]) == [])
    }

    @Test("末尾未闭合：finish 补齐到轨道末尾且可重复调用")
    func finishClosesTrailingSilence() {
        let samples = makeStereo([
            (200, 0.5, 0.5),
            (500, 0.0, 0.0),
        ])
        var accumulator = SilenceScanAccumulator(sampleRate: sampleRate, channelCount: 2)
        for chunk in chunks(of: samples, size: 7) {
            accumulator.append(chunk)
        }
        let ranges = accumulator.finish()
        #expect(ranges.count == 1)
        #expect(abs(ranges[0].lowerBound - 0.25) < 1e-9)
        #expect(abs(ranges[0].upperBound - 0.65) < 1e-9)

        // 重复 finish 结果不变；finish 后的 append 不再生效。
        #expect(accumulator.finish() == ranges)
        accumulator.append([Float](repeating: 0, count: 2_000))
        #expect(accumulator.finish() == ranges)
    }

    // MARK: - 非法输入

    @Test("非法参数：忽略样点并返回空数组", arguments: [
        (0.0, 1, SilenceScanParameters()),
        (-1000.0, 1, SilenceScanParameters()),
        (Double.nan, 1, SilenceScanParameters()),
        (1000.0, 0, SilenceScanParameters()),
        (1000.0, 1, SilenceScanParameters(thresholdDBFS: .nan)),
        (1000.0, 1, SilenceScanParameters(minimumDuration: -1)),
        (1000.0, 1, SilenceScanParameters(minimumDuration: .infinity)),
        (1000.0, 1, SilenceScanParameters(edgeMargin: -0.1)),
        (1000.0, 1, SilenceScanParameters(edgeMargin: .nan)),
    ])
    func invalidParametersYieldEmpty(
        sampleRate: Double,
        channelCount: Int,
        parameters: SilenceScanParameters
    ) {
        var accumulator = SilenceScanAccumulator(
            sampleRate: sampleRate,
            channelCount: channelCount,
            parameters: parameters
        )
        accumulator.append([Float](repeating: 0, count: 2_000))
        #expect(accumulator.finish().isEmpty)
    }

    @Test("NaN 块：任一声道非有限即按有声切断静音")
    func nonFiniteSamplesAreLoud() {
        let samples = makeStereo([
            (500, 0.0, 0.0),
            (10, .nan, 0.0),
            (500, 0.0, 0.0),
        ])
        let expected = SilenceScan.silentRanges(
            in: samples,
            sampleRate: sampleRate,
            channelCount: 2
        )
        #expect(expected.count == 2)
        #expect(streamedRanges(chunks(of: samples, size: 7)) == expected)
    }
}

/// 固定种子的 LCG，保证随机切分用例可复现。
private struct LCG: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state
    }
}
