//
//  SilenceScan.swift
//  TingFi
//
//  PCM 静音区间扫描（纯逻辑，不依赖音频硬件 / 播放引擎）。
//
//  背景：跳过静音需要先把一段 PCM 样点切成「有声 / 静音」，再决定跳过哪几段。
//  本文件只做这一层可测的纯计算；接引擎、缓存与 UI 在后续批次。
//
//  口径：
//  - 输入为交错多声道 Float32 样点，满幅 1.0 记 0 dBFS；
//  - 每一帧取各声道峰值的最大值判定，任一 >= 阈值即视为有声；
//  - 阈值判定为闭区间（峰值 == 阈值算静音），避免浮点边界两侧行为不一致；
//  - 原始静音时长 >= minimumDuration 才返回，随后两侧各向内收缩 edgeMargin；
//  - 收缩后为空、或原始静音不足最小时长的区间被丢弃；
//  - 输出按时间升序、互不重叠。
//

import Foundation

/// 静音扫描参数（默认值集中在此，后续接设置模型时直接复用）。
struct SilenceScanParameters: Equatable, Sendable {
    /// 静音阈值（dBFS）。峰值低于或等于该值视为静音。
    var thresholdDBFS: Float
    /// 可跳过静音的最小时长（秒）。原始静音短于该值不返回。
    var minimumDuration: TimeInterval
    /// 静音区间两侧保留的余量（秒）。区间向内收缩，避免切掉声音的起音 / 尾音。
    var edgeMargin: TimeInterval

    init(
        thresholdDBFS: Float = -40,
        minimumDuration: TimeInterval = 0.35,
        edgeMargin: TimeInterval = 0.05
    ) {
        self.thresholdDBFS = thresholdDBFS
        self.minimumDuration = minimumDuration
        self.edgeMargin = edgeMargin
    }

    /// 参数默认值：-40 dBFS / 0.35 s / 0.05 s。
    static let `default` = SilenceScanParameters()

    /// 阈值对应的线性幅值（0 dBFS = 1.0）。
    var amplitudeThreshold: Float {
        powf(10, thresholdDBFS / 20)
    }
}

/// 纯函数静音扫描器：无 I/O、无单例、无 MainActor 依赖。
enum SilenceScan {
    /// 扫描 PCM 样点里的静音区间（秒，相对样点起点）。
    ///
    /// - Parameters:
    ///   - samples: 交错多声道 Float32 样点；尾部凑不满一帧的样点忽略。
    ///   - sampleRate: 采样率（Hz），必须 > 0。
    ///   - channelCount: 声道数，必须 >= 1。
    ///   - parameters: 阈值 / 最小时长 / 余量。
    /// - Returns: 升序、互不重叠的静音区间；输入非法时返回空数组。
    static func silentRanges(
        in samples: [Float],
        sampleRate: Double,
        channelCount: Int = 1,
        parameters: SilenceScanParameters = .default
    ) -> [Range<TimeInterval>] {
        guard sampleRate.isFinite, sampleRate > 0,
              channelCount >= 1,
              parameters.thresholdDBFS.isFinite,
              parameters.minimumDuration.isFinite, parameters.minimumDuration >= 0,
              parameters.edgeMargin.isFinite, parameters.edgeMargin >= 0,
              samples.count >= channelCount
        else { return [] }

        let threshold = parameters.amplitudeThreshold
        let frameCount = samples.count / channelCount
        let secondsPerFrame = 1 / sampleRate
        var ranges: [Range<TimeInterval>] = []
        var silentStart: Int?

        func framePeak(_ frame: Int) -> Float {
            let base = frame * channelCount
            var peak: Float = 0
            for channel in 0 ..< channelCount {
                let sample = samples[base + channel]
                // NaN / 无穷按「有声」处理，宁可少跳也不要误切。
                guard sample.isFinite else { return .infinity }
                peak = max(peak, abs(sample))
            }
            return peak
        }

        func appendSilence(from start: Int, to end: Int) {
            let startTime = Double(start) * secondsPerFrame
            let endTime = Double(end) * secondsPerFrame
            guard endTime - startTime >= parameters.minimumDuration else { return }
            let trimmedStart = startTime + parameters.edgeMargin
            let trimmedEnd = endTime - parameters.edgeMargin
            guard trimmedStart < trimmedEnd else { return }
            ranges.append(trimmedStart ..< trimmedEnd)
        }

        for frame in 0 ..< frameCount {
            if framePeak(frame) <= threshold {
                if silentStart == nil { silentStart = frame }
            } else if let start = silentStart {
                appendSilence(from: start, to: frame)
                silentStart = nil
            }
        }
        if let start = silentStart {
            appendSilence(from: start, to: frameCount)
        }
        return ranges
    }
}
