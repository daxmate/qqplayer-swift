//
//  DecodedTrackSource.swift
//  TingFi
//
//  交叉淡化批 4 · B1a：把 `PCMDecoding` 的解码输出统一成引擎目标格式的有界缓冲源。
//
//  为什么存在：方案 B 要把 ogg / opus / vorbis 从 SFBAudioEngine 播放栈迁到原生
//  AVAudioEngine 双 deck。原生链所有节点用同一个 `AVAudioFormat` 连接，因此迁移的第
//  一步是「把任意解码器产出的 PCM 转成该格式、按块喂给 playerNode」。
//
//  ⚠️ B1a 只新增能力，**不参与路由**：ogg/opus/vorbis 仍走 SFBAudioEngine 播放，
//  现有听感与行为必须零变化。淡化资格/状态机留给 B2，真实接线留给 B1b。
//

import AVFoundation
import Foundation
import SFBAudioEngine

/// 解码源：按块从 `PCMDecoding` 取 PCM，用 `AVAudioConverter` 统一到引擎目标格式。
///
/// - 有界缓冲：`prefetch()` 只会预取到 `maxBufferedSeconds` 上限，不会把整首歌读进内存。
/// - 位置语义：`positionSeconds` 是**已交付**（被取走）的输出帧对应的时间，不是解码头位置。
/// - 失败语义：解码/转换/seek 失败都会抛出 `SourceError`，并记忆为终止错误，后续读取继续抛，
///   不会静默空转。
actor DecodedTrackSource {
    /// 可上抛的明确错误（不静默空转）。
    enum SourceError: LocalizedError, Equatable {
        case invalidConfiguration(String)
        case unsupportedSourceFormat(String)
        case unsupportedTargetFormat(String)
        case converterUnavailable(from: String, to: String)
        case decodeFailed(String)
        case conversionFailed(String)
        case seekFailed(String)

        var errorDescription: String? {
            switch self {
            case .invalidConfiguration(let detail):
                return "DecodedTrackSource 配置无效：\(detail)"
            case .unsupportedSourceFormat(let detail):
                return "解码器输出格式不可用：\(detail)"
            case .unsupportedTargetFormat(let detail):
                return "引擎目标格式不可用：\(detail)"
            case .converterUnavailable(let from, let to):
                return "无法创建 AVAudioConverter：\(from) → \(to)"
            case .decodeFailed(let detail):
                return "解码失败：\(detail)"
            case .conversionFailed(let detail):
                return "格式转换失败：\(detail)"
            case .seekFailed(let detail):
                return "seek 失败：\(detail)"
            }
        }
    }

    /// 缓冲参数。默认按 48 kHz 约 3 秒上限。
    struct Configuration: Sendable, Equatable {
        /// 每次向解码器请求的源帧数。
        var chunkFrames: AVAudioFrameCount
        /// 预取缓冲上限（秒，按目标采样率折算成帧）。
        var maxBufferedSeconds: Double

        static let `default` = Configuration(chunkFrames: 4096, maxBufferedSeconds: 3.0)

        init(chunkFrames: AVAudioFrameCount = 4096, maxBufferedSeconds: Double = 3.0) {
            self.chunkFrames = chunkFrames
            self.maxBufferedSeconds = maxBufferedSeconds
        }
    }

    /// 输出缓冲的所有权转移盒。
    ///
    /// `AVAudioPCMBuffer` 不是 `Sendable`；但这里的所有权语义是**独占转移**：
    /// 缓冲一旦交付（从队列取出或直接解码产出），源就再也不会读写它。放进盒子只为让
    /// Swift 6 允许跨隔离域转移，盒子内部不共享、不长期保留。
    struct DecodedBuffer: @unchecked Sendable {
        let buffer: AVAudioPCMBuffer
    }

    private enum ProducedChunk {
        /// 一块可交付的输出缓冲。
        case buffer(AVAudioPCMBuffer)
        /// 解码器已到文件末尾。
        case endOfStream
        /// 输入有数据，但转换器本次没有产出（重采样预热），需要继续喂。
        case producedNothing
    }

    // MARK: - 不变配置

    private let decoder: any PCMDecoding
    private let sourceFormat: AVAudioFormat
    private let targetFormat: AVAudioFormat
    private let converter: AVAudioConverter?
    private let chunkFrames: AVAudioFrameCount
    private let maxBufferedFrames: AVAudioFramePosition

    // MARK: - 可变状态（actor 隔离）

    private var bufferedBuffers: [AVAudioPCMBuffer] = []
    private var bufferedFrames: AVAudioFramePosition = 0
    private var decodedFrames: AVAudioFramePosition = 0
    private var deliveredFrames: AVAudioFramePosition = 0
    private var seekBaseSeconds: TimeInterval = 0
    private var finished = false
    private var sourceExhausted = false
    private var sourceExhaustedFlushed = false
    private var terminalError: SourceError?

    /// 到达文件末尾时回调（在 actor 执行线上调用，保证每个 seek 世代最多一次）。
    private(set) var onFinished: (@Sendable () -> Void)?

    /// 设置完成回调（跨隔离域写入必须走方法）。
    func setOnFinished(_ handler: (@Sendable () -> Void)?) {
        onFinished = handler
    }

    // MARK: - 初始化

    /// - Parameters:
    ///   - decoder: 已打开的 `PCMDecoding`；所有权转移给本 actor。
    ///   - targetFormat: 引擎音频图使用的格式（采样率 / 声道 / 浮点由转换器统一）。
    ///   - configuration: 分块大小与缓冲上限。
    init(
        decoder: sending any PCMDecoding,
        targetFormat: AVAudioFormat,
        configuration: Configuration = .default
    ) throws {
        guard configuration.chunkFrames > 0 else {
            throw SourceError.invalidConfiguration("chunkFrames 必须大于 0")
        }
        guard configuration.maxBufferedSeconds > 0, configuration.maxBufferedSeconds.isFinite else {
            throw SourceError.invalidConfiguration("maxBufferedSeconds 必须是有限正数")
        }

        let sourceFormat = decoder.processingFormat
        guard sourceFormat.sampleRate > 0, sourceFormat.channelCount > 0 else {
            throw SourceError.unsupportedSourceFormat(
                "sampleRate=\(sourceFormat.sampleRate), channels=\(sourceFormat.channelCount)"
            )
        }
        guard targetFormat.sampleRate > 0, targetFormat.channelCount > 0 else {
            throw SourceError.unsupportedTargetFormat(
                "sampleRate=\(targetFormat.sampleRate), channels=\(targetFormat.channelCount)"
            )
        }
        guard targetFormat.commonFormat == .pcmFormatFloat32 else {
            throw SourceError.unsupportedTargetFormat(
                "引擎链要求 float32，实际为 \(targetFormat.commonFormat.rawValue)"
            )
        }

        let converter: AVAudioConverter?
        if sourceFormat == targetFormat {
            converter = nil
        } else {
            guard let made = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
                throw SourceError.converterUnavailable(
                    from: Self.describe(sourceFormat),
                    to: Self.describe(targetFormat)
                )
            }
            converter = made
        }

        let framesLimit = AVAudioFramePosition(
            (configuration.maxBufferedSeconds * targetFormat.sampleRate).rounded(.up)
        )

        self.decoder = decoder
        self.sourceFormat = sourceFormat
        self.targetFormat = targetFormat
        self.converter = converter
        self.chunkFrames = configuration.chunkFrames
        self.maxBufferedFrames = max(framesLimit, AVAudioFramePosition(configuration.chunkFrames))
    }

    // MARK: - 可观测状态

    /// 已解码（并转换为目标格式）的累计输出帧数；seek 后从 0 重新计数。
    var framesDecoded: AVAudioFramePosition { decodedFrames }

    /// 当前已预取但尚未交付的输出帧数。
    var bufferedFrameCount: AVAudioFramePosition { bufferedFrames }

    /// 已交付帧对应的播放时间（秒）。
    var positionSeconds: TimeInterval {
        seekBaseSeconds + Double(deliveredFrames) / targetFormat.sampleRate
    }

    /// 音频总时长（秒）；长度未知时为 0。
    var durationSeconds: TimeInterval {
        let length = decoder.length
        guard length > 0, sourceFormat.sampleRate > 0 else { return 0 }
        return Double(length) / sourceFormat.sampleRate
    }

    /// 是否已到文件末尾（当前 seek 世代）。
    var isFinished: Bool { finished }

    // MARK: - 读取

    /// 取出下一块输出缓冲；到末尾返回 `nil` 并触发一次 `onFinished`。
    func nextBuffer() throws -> DecodedBuffer? {
        if let terminalError { throw terminalError }
        if !bufferedBuffers.isEmpty {
            return try dequeueBuffered()
        }

        while true {
            switch try produceNextChunk() {
            case .buffer(let produced):
                decodedFrames += AVAudioFramePosition(produced.frameLength)
                deliveredFrames += AVAudioFramePosition(produced.frameLength)
                return DecodedBuffer(buffer: produced)
            case .endOfStream:
                markFinished()
                return nil
            case .producedNothing:
                continue
            }
        }
    }

    /// 预取到缓冲上限（或文件末尾）。重复调用幂等。
    func prefetch() throws {
        if let terminalError { throw terminalError }
        while bufferedFrames < maxBufferedFrames, !finished {
            switch try produceNextChunk() {
            case .buffer(let produced):
                decodedFrames += AVAudioFramePosition(produced.frameLength)
                bufferedBuffers.append(produced)
                bufferedFrames += AVAudioFramePosition(produced.frameLength)
            case .endOfStream:
                markFinished()
                return
            case .producedNothing:
                continue
            }
        }
    }

    /// 跳到指定秒数（边界自动收敛到 `[0, duration]`）。清空缓冲并重置交付位置。
    func seek(to seconds: TimeInterval) throws {
        guard seconds.isFinite else {
            throw SourceError.seekFailed("目标时间不是有限数")
        }

        let duration = durationSeconds
        var clamped = max(0, seconds)
        if duration > 0 {
            clamped = min(clamped, duration)
        }

        let sourceRate = sourceFormat.sampleRate
        var targetFrame = AVAudioFramePosition((clamped * sourceRate).rounded())
        // 允许 seek 到末尾：解码器通常拒绝「length」本身，收敛到最后一帧。
        let length = decoder.length
        if length > 0 {
            targetFrame = min(targetFrame, length - 1)
        }
        targetFrame = max(0, targetFrame)

        do {
            try decoder.seek(to: targetFrame)
        } catch {
            throw record(.seekFailed(error.localizedDescription))
        }

        converter?.reset()
        bufferedBuffers.removeAll(keepingCapacity: true)
        bufferedFrames = 0
        decodedFrames = 0
        deliveredFrames = 0
        seekBaseSeconds = Double(targetFrame) / sourceRate
        finished = false
        sourceExhausted = false
        sourceExhaustedFlushed = false
        terminalError = nil
    }

    // MARK: - 内部

    private func dequeueBuffered() throws -> DecodedBuffer {
        let stored = bufferedBuffers.removeFirst()
        let frames = AVAudioFramePosition(stored.frameLength)
        bufferedFrames = max(0, bufferedFrames - frames)
        deliveredFrames += frames
        return DecodedBuffer(buffer: stored)
    }

    private func produceNextChunk() throws -> ProducedChunk {
        if sourceExhausted { return .endOfStream }

        guard let sourceBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: chunkFrames) else {
            throw record(.decodeFailed("无法分配 \(chunkFrames) 帧的源缓冲"))
        }

        do {
            try decoder.decode(into: sourceBuffer, length: chunkFrames)
        } catch {
            throw record(.decodeFailed(error.localizedDescription))
        }

        guard sourceBuffer.frameLength > 0 else {
            sourceExhausted = true
            // 重采样转换器内部可能还压着尾巴，冲刷一次再判 EOF。
            if let tail = try flushConverter(), tail.frameLength > 0 {
                return .buffer(tail)
            }
            return .endOfStream
        }

        guard let converted = try convertToTargetFormat(sourceBuffer) else {
            return .producedNothing
        }
        guard converted.frameLength > 0 else { return .producedNothing }
        return .buffer(converted)
    }

    /// 把一块源格式缓冲转换为目标格式；格式一致时直接返回输入。
    /// 返回 `nil` 表示转换器本次没有产出（需要继续喂输入）。
    private func convertToTargetFormat(_ input: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer? {
        guard let converter else { return input }

        let ratio = targetFormat.sampleRate / sourceFormat.sampleRate
        let estimated = (Double(input.frameLength) * ratio).rounded(.up)
        let capacity = AVAudioFrameCount(max(estimated, 1))
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            throw record(.conversionFailed("无法分配目标格式缓冲（\(capacity) 帧）"))
        }

        var conversionError: NSError?
        var suppliedInput = false
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            if suppliedInput {
                inputStatus.pointee = .noDataNow
                return nil
            }
            suppliedInput = true
            inputStatus.pointee = .haveData
            return input
        }

        if let conversionError {
            throw record(.conversionFailed(conversionError.localizedDescription))
        }

        switch status {
        case .haveData, .inputRanDry, .endOfStream:
            return output.frameLength > 0 ? output : nil
        case .error:
            throw record(.conversionFailed("转换器返回错误状态"))
        @unknown default:
            throw record(.conversionFailed("未知的转换状态 \(status.rawValue)"))
        }
    }

    /// 冲刷转换器内部的残余帧（只在解码器 EOF 后调用一次）。
    private func flushConverter() throws -> AVAudioPCMBuffer? {
        guard let converter, !sourceExhaustedFlushed else { return nil }
        sourceExhaustedFlushed = true

        let ratio = targetFormat.sampleRate / sourceFormat.sampleRate
        let capacity = AVAudioFrameCount(max(Double(chunkFrames) * ratio, 64).rounded(.up))
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            throw record(.conversionFailed("无法分配冲刷缓冲（\(capacity) 帧）"))
        }

        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            inputStatus.pointee = .endOfStream
            return nil
        }

        if let conversionError {
            throw record(.conversionFailed(conversionError.localizedDescription))
        }

        switch status {
        case .haveData, .inputRanDry, .endOfStream:
            return output.frameLength > 0 ? output : nil
        case .error:
            throw record(.conversionFailed("转换器冲刷返回错误状态"))
        @unknown default:
            throw record(.conversionFailed("未知的冲刷状态 \(status.rawValue)"))
        }
    }

    private func markFinished() {
        guard !finished else { return }
        finished = true
        onFinished?()
    }

    @discardableResult
    private func record(_ error: SourceError) -> SourceError {
        terminalError = error
        return error
    }

    private static func describe(_ format: AVAudioFormat) -> String {
        "\(format.sampleRate)Hz/\(format.channelCount)ch/\(format.commonFormat.rawValue)"
    }
}
