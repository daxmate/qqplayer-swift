//
//  SilenceProfileScanner.swift
//  TingFi
//
//  本地音频文件的静音扫描服务：解码 → 分块判定 → 返回可跳过区间。
//
//  本批只做「拿到区间」，不接播放引擎、不改切曲 / seek、不加设置与 UI。
//  消费方式定为切曲时按区间跳过，由后续批次接线。
//
//  口径：
//  - 原生格式（m4a / aac / mp3 / wav / flac 等 AVAssetReader 能解的）走 AVAssetReader；
//  - 解不动或 SFB-only 格式（ogg / opus / dsf / dff）返回 nil ——
//    nil 表示「没扫」，空数组表示「扫了，没有可跳过的静音」；
//  - 必须流式：解码缓冲按固定帧块切分后喂状态机，绝不把整曲样点读进内存；
//  - 取消：Task 取消时尽快退出，且不写缓存。
//

import AVFoundation
import Foundation

/// 解码失败（读到一半发现格式异常 / reader 失败）；上层按「解不动」返回 nil，不缓存部分结果。
enum SilencePCMDecodeError: Error {
    case unreadable
}

/// 解码得到的一块交错 PCM 样点。
struct SilencePCMChunk: Sendable {
    /// 交错样点（帧优先，每帧 channelCount 个样点）。
    let samples: [Float]
    let channelCount: Int
    let sampleRate: Double
}

/// PCM 分块解码器抽象。真实实现走 AVAssetReader；测试可注入合成块，
/// 避免把缓存 / 编排逻辑绑死在音频栈上。
protocol SilencePCMDecoding: Sendable {
    /// 逐块产出样点。不支持的格式直接结束流、不产出任何块。
    func chunks(for url: URL, chunkFrames: Int) -> AsyncThrowingStream<SilencePCMChunk, Error>
}

/// AVAssetReader 实现：请求 Float32 交错 LPCM，逐块读出后按 chunkFrames 切分。
struct AVAssetSilencePCMDecoder: SilencePCMDecoding {
    func chunks(for url: URL, chunkFrames: Int) -> AsyncThrowingStream<SilencePCMChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await Self.decode(url: url, chunkFrames: chunkFrames, continuation: continuation)
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// 实际解码循环。所有「解不动」的分支都以空流结束，由上层解释为 nil。
    private static func decode(
        url: URL,
        chunkFrames: Int,
        continuation: AsyncThrowingStream<SilencePCMChunk, Error>.Continuation
    ) async throws {
        // outputProvider(for:) 是 26.0 起的 API；低版本与歌词对齐保持一致：不做扫描。
        guard #available(iOS 26.0, macOS 26.0, *) else {
            continuation.finish()
            return
        }
        guard chunkFrames > 0 else {
            continuation.finish()
            return
        }

        let asset = AVURLAsset(url: url)
        let audioTrack: AVAssetTrack
        do {
            guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
                continuation.finish()
                return
            }
            audioTrack = track
        } catch {
            continuation.finish()
            return
        }

        // 尽量按源格式请求（采样率 / 声道数），减少重采样带来的额外开销；
        // 读不到 ASBD 时交给 AVAssetReader 决定，块内的 ASBD 仍会再校验。
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        if let descriptions = try? await audioTrack.load(.formatDescriptions),
           let description = descriptions.first,
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
            settings[AVSampleRateKey] = asbd.mSampleRate
            settings[AVNumberOfChannelsKey] = Int(asbd.mChannelsPerFrame)
        }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            continuation.finish()
            return
        }
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: settings)
        // ⚠️ outputProvider(for:) 内部才做 addOutput，必须在 start() 之前取到。
        let provider = reader.outputProvider(for: output)
        do {
            try reader.start()
        } catch {
            continuation.finish()
            return
        }

        while true {
            try Task.checkCancellation()
            let ready = try await provider.next()
            guard let ready else { break }

            var produced: [SilencePCMChunk] = []
            var isSupported = true
            ready.withUnsafeSampleBuffer { sampleBuffer in
                guard let chunks = makeChunks(from: sampleBuffer, maxFrames: chunkFrames) else {
                    isSupported = false
                    return
                }
                produced = chunks
            }
            guard isSupported else {
                continuation.finish(throwing: SilencePCMDecodeError.unreadable)
                return
            }
            for chunk in produced {
                continuation.yield(chunk)
            }
        }

        if reader.status == .failed {
            continuation.finish(throwing: SilencePCMDecodeError.unreadable)
            return
        }
        continuation.finish()
    }

    /// 把一块 CMSampleBuffer（Float32 交错）切成不超过 maxFrames 的块。
    /// 返回 nil 表示格式不符合预期（非 Float32 / 非交错 / 缓冲区异常）。
    private static func makeChunks(
        from sampleBuffer: CMSampleBuffer,
        maxFrames: Int
    ) -> [SilencePCMChunk]? {
        let frameCount = Int(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frameCount > 0,
              let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee else {
            return nil
        }
        let channels = Int(asbd.mChannelsPerFrame)
        let sampleRate = asbd.mSampleRate
        guard channels > 0,
              sampleRate.isFinite,
              sampleRate > 0,
              asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0 else {
            return nil
        }

        var bufferList = AudioBufferList()
        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: &bufferList,
            bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr,
              bufferList.mNumberBuffers == 1,
              let data = bufferList.mBuffers.mData else {
            return nil
        }
        let byteCount = Int(bufferList.mBuffers.mDataByteSize)
        let sampleCount = byteCount / MemoryLayout<Float>.size
        guard sampleCount == frameCount * channels else { return nil }

        let pointer = data.assumingMemoryBound(to: Float.self)
        let samples = UnsafeBufferPointer(start: pointer, count: sampleCount)
        var chunks: [SilencePCMChunk] = []
        chunks.reserveCapacity((frameCount + maxFrames - 1) / maxFrames)
        var frameOffset = 0
        while frameOffset < frameCount {
            let frames = min(maxFrames, frameCount - frameOffset)
            let start = frameOffset * channels
            let end = start + frames * channels
            chunks.append(
                SilencePCMChunk(
                    samples: Array(samples[start ..< end]),
                    channelCount: channels,
                    sampleRate: sampleRate
                )
            )
            frameOffset += frames
        }
        return chunks
    }
}

/// 静音扫描服务。
///
/// 选择 actor 而不是 @MainActor：解码是 CPU / IO 密集的同步工作，放在主线程会卡 UI；
/// actor 串行化缓存读写，同时解码循环里的 await 会让出执行权，不阻塞调用方。
actor SilenceProfileScanner {
    /// 进程内共享实例（切曲接线 / 后台预热共用同一份缓存）。
    static let shared = SilenceProfileScanner()

    /// 扫描参数 / 判定口径的版本号。参数或 SilenceScan 语义变化时必须提升，
    /// 否则旧缓存会继续命中。
    static let parameterVersion = "v1"

    /// 每次喂给状态机的最大帧数。
    ///
    /// 依据：44.1 kHz 立体声下一块约 186 ms / 64 KB —— 足够抵消逐块循环开销，
    /// 又小到取消能在几十毫秒内生效，内存峰值与整曲时长无关。
    static let decodeChunkFrames = 8_192

    private let parameters: SilenceScanParameters
    private let cache: SilenceProfileCache
    private let decoder: any SilencePCMDecoding

    init(
        parameters: SilenceScanParameters = .default,
        cacheCapacity: Int = 128,
        decoder: any SilencePCMDecoding = AVAssetSilencePCMDecoder()
    ) {
        self.parameters = parameters
        cache = SilenceProfileCache(capacity: cacheCapacity)
        self.decoder = decoder
    }

    /// 扫描本地文件。
    ///
    /// - Returns: 可跳过的静音区间（按时间升序）；nil 表示格式不支持或解不动，
    ///   空数组表示扫描成功但没有可跳过区间。
    /// - Throws: CancellationError（调用方取消，缓存不写入）。
    func profile(
        for url: URL,
        trackId: String,
        modificationDate: Date?
    ) async throws -> [ClosedRange<TimeInterval>]? {
        try Task.checkCancellation()
        let key = SilenceProfileCacheKey(
            trackId: trackId,
            modificationDate: modificationDate,
            parameterVersion: Self.parameterVersion
        )
        if let cached = await cache.value(for: key) {
            return cached
        }

        var accumulator: SilenceScanAccumulator?
        var expectedChannelCount: Int?
        var expectedSampleRate: Double?
        var didReject = false

        do {
            for try await chunk in decoder.chunks(for: url, chunkFrames: Self.decodeChunkFrames) {
                try Task.checkCancellation()
                if let channelCount = expectedChannelCount, let sampleRate = expectedSampleRate {
                    guard chunk.channelCount == channelCount,
                          chunk.sampleRate == sampleRate else {
                        didReject = true
                        break
                    }
                } else {
                    expectedChannelCount = chunk.channelCount
                    expectedSampleRate = chunk.sampleRate
                    accumulator = SilenceScanAccumulator(
                        sampleRate: chunk.sampleRate,
                        channelCount: chunk.channelCount,
                        parameters: parameters
                    )
                }
                accumulator?.append(chunk.samples)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            return nil
        }

        try Task.checkCancellation()
        guard !didReject, var accumulator else { return nil }
        let ranges = accumulator.finish().map {
            ClosedRange(uncheckedBounds: ($0.lowerBound, $0.upperBound))
        }
        try Task.checkCancellation()
        await cache.insert(ranges, for: key)
        return ranges
    }

    /// 便捷入口：自行读取文件 mtime 后扫描。
    func profile(
        for url: URL,
        trackId: String
    ) async throws -> [ClosedRange<TimeInterval>]? {
        let modificationDate = try? url
            .resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
        return try await profile(for: url, trackId: trackId, modificationDate: modificationDate)
    }

    /// 只查已有缓存（绝不触发扫描）。未命中返回 nil。
    ///
    /// 切曲起播路径用：命中就调整起播点；未命中由调用方后台预热，
    /// 不让整曲解码阻塞起播。
    func cachedProfile(for url: URL, trackId: String) async -> [ClosedRange<TimeInterval>]? {
        let modificationDate = try? url
            .resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
        let key = SilenceProfileCacheKey(
            trackId: trackId,
            modificationDate: modificationDate,
            parameterVersion: Self.parameterVersion
        )
        return await cache.value(for: key)
    }

    /// 当前缓存条目数（诊断 / 测试用）。
    func cachedProfileCount() async -> Int {
        await cache.count()
    }
}
