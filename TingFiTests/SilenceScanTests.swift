//
//  SilenceScanTests.swift
//  TingFiTests
//
//  静音扫描核（SilenceScan）语义回归用例。
//
//  契约：
//  1) 全静音 / 全有声 / 单段 / 多段切分正确；
//  2) 阈值按闭区间判定，恰好在阈值上的样点算静音；
//  3) 原始静音短于最小时长丢弃，恰好等于则保留；
//  4) 两侧余量向内收缩，收缩后为空的区间丢弃；
//  5) 多声道按各帧峰值最大值判定；
//  6) 输出升序、互不重叠，非法输入返回空数组。
//

import Foundation
import Testing
@testable import TingFi

struct SilenceScanTests {
    private let sampleRate = 1000.0

    private func makeSamples(
        _ segments: [(duration: TimeInterval, amplitude: Float)],
        sampleRate: Double? = nil
    ) -> (samples: [Float], sampleRate: Double) {
        let rate = sampleRate ?? self.sampleRate
        var samples: [Float] = []
        for segment in segments {
            let frames = Int((segment.duration * rate).rounded())
            samples.append(contentsOf: repeatElement(segment.amplitude, count: frames))
        }
        return (samples, rate)
    }

    @Test("默认参数：-40 dBFS / 0.35 s / 0.05 s")
    func defaultParameters() {
        let parameters = SilenceScanParameters.default
        #expect(parameters.thresholdDBFS == -40)
        #expect(parameters.minimumDuration == 0.35)
        #expect(parameters.edgeMargin == 0.05)
        #expect(abs(parameters.amplitudeThreshold - 0.01) < 1e-7)
    }

    @Test("全静音：返回整段（按余量向内收缩）")
    func allSilentReturnsWholeTrack() {
        let (samples, rate) = makeSamples([(2.0, 0)])
        let ranges = SilenceScan.silentRanges(in: samples, sampleRate: rate)
        #expect(ranges.count == 1)
        #expect(abs(ranges[0].lowerBound - 0.05) < 1e-9)
        #expect(abs(ranges[0].upperBound - 1.95) < 1e-9)
    }

    @Test("全有声：不返回任何区间")
    func allSoundReturnsEmpty() {
        let (samples, rate) = makeSamples([(1.0, 0.5)])
        #expect(SilenceScan.silentRanges(in: samples, sampleRate: rate).isEmpty)
    }

    @Test("单段静音：起止时间准确")
    func singleSilenceInMiddle() {
        let (samples, rate) = makeSamples([(0.5, 0.5), (1.0, 0), (0.5, 0.5)])
        let ranges = SilenceScan.silentRanges(in: samples, sampleRate: rate)
        #expect(ranges.count == 1)
        #expect(abs(ranges[0].lowerBound - 0.55) < 1e-9)
        #expect(abs(ranges[0].upperBound - 1.45) < 1e-9)
    }

    @Test("多段静音：升序且互不重叠")
    func multipleSilencesAscendingAndDisjoint() {
        let (samples, rate) = makeSamples([
            (0.5, 0.5), (0.5, 0), (0.5, 0.5), (0.6, 0), (0.5, 0.5),
        ])
        let ranges = SilenceScan.silentRanges(in: samples, sampleRate: rate)
        #expect(ranges.count == 2)
        #expect(abs(ranges[0].lowerBound - 0.55) < 1e-9)
        #expect(abs(ranges[0].upperBound - 0.95) < 1e-9)
        #expect(abs(ranges[1].lowerBound - 1.55) < 1e-9)
        #expect(abs(ranges[1].upperBound - 2.05) < 1e-9)
        #expect(ranges[0].upperBound <= ranges[1].lowerBound)
    }

    @Test("阈值边界：恰好等于阈值的样点算静音")
    func samplesExactlyAtThresholdAreSilent() {
        let parameters = SilenceScanParameters.default
        let (samples, rate) = makeSamples([
            (0.5, 0.5),
            (0.5, parameters.amplitudeThreshold),
            (0.5, 0.5),
        ])
        let ranges = SilenceScan.silentRanges(in: samples, sampleRate: rate, parameters: parameters)
        #expect(ranges.count == 1)
        #expect(abs(ranges[0].lowerBound - 0.55) < 1e-9)
        #expect(abs(ranges[0].upperBound - 0.95) < 1e-9)
    }

    @Test("阈值边界：略高于阈值算有声")
    func sampleJustAboveThresholdIsLoud() {
        let parameters = SilenceScanParameters.default
        let justAbove = nextafterf(parameters.amplitudeThreshold, .infinity)
        let (samples, rate) = makeSamples([(1.0, justAbove)])
        #expect(SilenceScan.silentRanges(in: samples, sampleRate: rate, parameters: parameters).isEmpty)
    }

    @Test("短于最小时长的静音不返回")
    func silenceShorterThanMinimumIsDropped() {
        let (samples, rate) = makeSamples([(0.5, 0.5), (0.3, 0), (0.5, 0.5)])
        #expect(SilenceScan.silentRanges(in: samples, sampleRate: rate).isEmpty)
    }

    @Test("恰好等于最小时长的静音保留")
    func silenceExactlyMinimumIsReturned() {
        let (samples, rate) = makeSamples([(0.5, 0.5), (0.35, 0), (0.5, 0.5)])
        let ranges = SilenceScan.silentRanges(in: samples, sampleRate: rate)
        #expect(ranges.count == 1)
        #expect(abs(ranges[0].lowerBound - 0.55) < 1e-9)
        #expect(abs(ranges[0].upperBound - 0.8) < 1e-9)
    }

    @Test("立体声：按各帧最响声道判定")
    func stereoUsesLoudestChannelPerFrame() {
        // 0.5s 双声道有声 → 0.5s 左静右响（仍算有声）→ 0.5s 双声道静音。
        var samples: [Float] = []
        for frame in 0 ..< 1500 {
            switch frame {
            case ..<500:
                samples.append(contentsOf: [0.5, 0.5])
            case ..<1000:
                samples.append(contentsOf: [0, 0.5])
            default:
                samples.append(contentsOf: [0, 0])
            }
        }
        let ranges = SilenceScan.silentRanges(
            in: samples,
            sampleRate: sampleRate,
            channelCount: 2
        )
        #expect(ranges.count == 1)
        #expect(abs(ranges[0].lowerBound - 1.05) < 1e-9)
        #expect(abs(ranges[0].upperBound - 1.45) < 1e-9)
    }

    @Test("余量：两侧各向内收缩")
    func edgeMarginTrimsBothEnds() {
        let (samples, rate) = makeSamples([(0.5, 0.5), (1.0, 0), (0.5, 0.5)])
        let parameters = SilenceScanParameters(edgeMargin: 0.2)
        let ranges = SilenceScan.silentRanges(in: samples, sampleRate: rate, parameters: parameters)
        #expect(ranges.count == 1)
        #expect(abs(ranges[0].lowerBound - 0.7) < 1e-9)
        #expect(abs(ranges[0].upperBound - 1.3) < 1e-9)
    }

    @Test("余量：零余量保留完整静音")
    func zeroEdgeMarginKeepsFullSilence() {
        let (samples, rate) = makeSamples([(0.5, 0.5), (1.0, 0), (0.5, 0.5)])
        let parameters = SilenceScanParameters(edgeMargin: 0)
        let ranges = SilenceScan.silentRanges(in: samples, sampleRate: rate, parameters: parameters)
        #expect(ranges.count == 1)
        #expect(abs(ranges[0].lowerBound - 0.5) < 1e-9)
        #expect(abs(ranges[0].upperBound - 1.5) < 1e-9)
    }

    @Test("余量：大于静音一半时区间被丢弃")
    func oversizedEdgeMarginDropsRange() {
        let (samples, rate) = makeSamples([(0.5, 0.5), (0.4, 0), (0.5, 0.5)])
        let parameters = SilenceScanParameters(edgeMargin: 0.3)
        #expect(SilenceScan.silentRanges(in: samples, sampleRate: rate, parameters: parameters).isEmpty)
    }

    @Test("首尾静音：按轨道边界截断后收缩")
    func leadingAndTrailingSilenceAreTrimmed() {
        let (samples, rate) = makeSamples([(0.5, 0), (1.0, 0.5), (0.5, 0)])
        let ranges = SilenceScan.silentRanges(in: samples, sampleRate: rate)
        #expect(ranges.count == 2)
        #expect(abs(ranges[0].lowerBound - 0.05) < 1e-9)
        #expect(abs(ranges[0].upperBound - 0.45) < 1e-9)
        #expect(abs(ranges[1].lowerBound - 1.55) < 1e-9)
        #expect(abs(ranges[1].upperBound - 1.95) < 1e-9)
    }

    @Test("非有限样点按有声处理，不误判静音")
    func nonFiniteSamplesAreTreatedAsLoud() {
        var samples = [Float](repeating: 0, count: 1000)
        samples[550] = .nan
        let ranges = SilenceScan.silentRanges(in: samples, sampleRate: sampleRate)
        #expect(ranges.count == 2)
        #expect(abs(ranges[0].lowerBound - 0.05) < 1e-9)
        #expect(abs(ranges[0].upperBound - 0.5) < 1e-9)
        #expect(abs(ranges[1].lowerBound - 0.601) < 1e-9)
        #expect(abs(ranges[1].upperBound - 0.95) < 1e-9)
    }

    @Test("尾部不足一帧的样点忽略")
    func partialTrailingFrameIsIgnored() {
        var samples = [Float](repeating: 0, count: 2000)
        samples.append(0.5)
        let ranges = SilenceScan.silentRanges(in: samples, sampleRate: sampleRate, channelCount: 2)
        #expect(ranges.count == 1)
        #expect(abs(ranges[0].lowerBound - 0.05) < 1e-9)
        #expect(abs(ranges[0].upperBound - 0.95) < 1e-9)
    }

    @Test("非法输入返回空数组", arguments: [
        (0.0, 1, [Float](repeating: 0, count: 100)),
        (-1000.0, 1, [Float](repeating: 0, count: 100)),
        (1000.0, 0, [Float](repeating: 0, count: 100)),
        (1000.0, 1, [Float]()),
    ])
    func invalidInputReturnsEmpty(sampleRate: Double, channelCount: Int, samples: [Float]) {
        #expect(
            SilenceScan.silentRanges(
                in: samples,
                sampleRate: sampleRate,
                channelCount: channelCount
            ).isEmpty
        )
    }
}
