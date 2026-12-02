//
//  SilenceScanAccumulator.swift
//  TingFi
//
//  分块静音扫描状态机（纯逻辑，不依赖音频硬件 / 播放引擎）。
//
//  背景：整曲 PCM 立体声 1 小时约 1.4 GB，不能整段塞进数组；解码端只能分块喂样点。
//  静音段可能横跨块边界，因此本状态机需要跨块保存两样东西：
//  - 当前静音起点的「绝对帧号」；
//  - 凑不满一帧的尾部残留样点（下一块开头继续拼帧）。
//
//  口径与一次性扫描（SilenceScan.silentRanges）完全一致：
//  - 输入为交错多声道 Float32 样点，满幅 1.0 记 0 dBFS；
//  - 每一帧取各声道峰值的最大值判定，任一 >= 阈值即视为有声；
//  - 阈值判定为闭区间（峰值 == 阈值算静音）；
//  - 原始静音时长 >= minimumDuration 才返回，随后两侧各向内收缩 edgeMargin；
//  - 收缩后为空、或原始静音不足最小时长的区间被丢弃；
//  - 输出按时间升序、互不重叠。
//

import Foundation

/// 增量（分块）静音扫描器。
///
/// 用法：反复 `append` 解码出的交错样点，全部喂完后调用 `finish()` 取结果。
/// 任意块大小均可（包括小于一帧、切在静音中间、跨声道边界），块边界不影响输出；
/// 输出时间基于**已喂入的总帧数**的绝对时间。
///
/// 参数非法（采样率非有限或 <= 0、声道数 < 1、阈值/最小时长/余量非有限或为负）时
/// 与一次性扫描一致：忽略全部样点，`finish()` 返回空数组。
struct SilenceScanAccumulator {
    private let isValid: Bool
    private let channelCount: Int
    private let parameters: SilenceScanParameters
    private let threshold: Float
    private let secondsPerFrame: Double

    /// 不足一帧的尾部残留，长度始终小于 channelCount。
    private var pendingSamples: [Float] = []
    /// 已消费的完整帧数，即下一帧的绝对帧号。
    private var processedFrames = 0
    /// 当前静音段的起始绝对帧号；nil 表示当前不在静音段内。
    private var silentStartFrame: Int?
    private var ranges: [Range<TimeInterval>] = []
    private var isFinished = false

    init(
        sampleRate: Double,
        channelCount: Int = 1,
        parameters: SilenceScanParameters = .default
    ) {
        let valid = sampleRate.isFinite && sampleRate > 0
            && channelCount >= 1
            && parameters.thresholdDBFS.isFinite
            && parameters.minimumDuration.isFinite && parameters.minimumDuration >= 0
            && parameters.edgeMargin.isFinite && parameters.edgeMargin >= 0
        self.isValid = valid
        self.channelCount = channelCount
        self.parameters = parameters
        self.threshold = parameters.amplitudeThreshold
        self.secondsPerFrame = valid ? 1 / sampleRate : 0
    }

    /// 喂入一块交错样点。可任意次调用，块大小不受限制；空块是安全的空操作。
    mutating func append(_ samples: [Float]) {
        guard isValid, !isFinished, !samples.isEmpty else { return }

        var index = 0

        // 先把上一块残留的不足一帧样点拼成完整帧（块小于一帧时跨多次 append 累积）。
        if !pendingSamples.isEmpty {
            while pendingSamples.count < channelCount, index < samples.count {
                pendingSamples.append(samples[index])
                index += 1
            }
            if pendingSamples.count == channelCount {
                consumeFrame(isSilent: peak(of: pendingSamples, startingAt: 0) <= threshold)
                pendingSamples.removeAll(keepingCapacity: true)
            }
        }

        // 完整帧直接从输入块判定，不复制样点。
        while index + channelCount <= samples.count {
            consumeFrame(isSilent: peak(of: samples, startingAt: index) <= threshold)
            index += channelCount
        }

        // 尾部残留留到下一块拼帧。
        if index < samples.count {
            pendingSamples.append(contentsOf: samples[index...])
        }
    }

    /// 结束扫描：补齐末尾未闭合的静音区间并返回结果。
    ///
    /// 尾部凑不满一帧的残留样点按一次性扫描口径忽略。可重复调用，结果不变；
    /// 调用后 `append` 不再生效。
    mutating func finish() -> [Range<TimeInterval>] {
        guard isValid else { return [] }
        guard !isFinished else { return ranges }
        if let start = silentStartFrame {
            appendSilence(from: start, to: processedFrames)
            silentStartFrame = nil
        }
        pendingSamples.removeAll()
        isFinished = true
        return ranges
    }

    // MARK: - 帧判定与区间产出

    /// 取一帧内各声道绝对峰值的最大值；任一样点非有限（NaN / ∞）按「有声」处理。
    private func peak(of samples: [Float], startingAt offset: Int) -> Float {
        var peak: Float = 0
        for channel in 0 ..< channelCount {
            let sample = samples[offset + channel]
            guard sample.isFinite else { return .infinity }
            peak = max(peak, abs(sample))
        }
        return peak
    }

    /// 消费一帧：维护静音段起点，遇到有声帧时闭合当前静音段。
    private mutating func consumeFrame(isSilent: Bool) {
        if isSilent {
            if silentStartFrame == nil { silentStartFrame = processedFrames }
        } else if let start = silentStartFrame {
            appendSilence(from: start, to: processedFrames)
            silentStartFrame = nil
        }
        processedFrames += 1
    }

    /// 按既有口径裁剪静音段：最小时长按原始静音计时，两侧余量向内收缩。
    private mutating func appendSilence(from start: Int, to end: Int) {
        guard let range = SilenceScan.trimmedRange(
            from: start,
            to: end,
            secondsPerFrame: secondsPerFrame,
            parameters: parameters
        ) else { return }
        ranges.append(range)
    }
}
