//
//  DecodedTrackSourceTests.swift
//  TingFiTests
//
//  交叉淡化批 4 · B1a：DecodedTrackSource 的帧数 / 位置 / seek 边界 / 格式转换 /
//  缓冲上限 / 完成回调 / 解码失败。用假 `PCMDecoding`，不依赖真实音频文件。
//

import AVFoundation
import SFBAudioEngine
@testable import TingFi
import XCTest

final class DecodedTrackSourceTests: XCTestCase {
    // MARK: - 测试替身

    /// 跨 actor 共享的计数盒（解码源接管 fake 之后，测试只能通过它观察调用）。
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: Int] = [:]

        func bump(_ key: String) {
            lock.lock()
            storage[key, default: 0] += 1
            lock.unlock()
        }

        func value(_ key: String) -> Int {
            lock.lock()
            defer { lock.unlock() }
            return storage[key] ?? 0
        }
    }

    private enum FakeError: Error {
        case boom
        case seekOutOfRange
        case notPCM
    }

    /// 假 `PCMDecoding`：按请求帧数产出一段斜坡信号，可配置总长、失败时机。
    private final class FakePCMDecoder: PCMDecoding {
        enum FailMode {
            case never
            case immediately
            case afterFrames(AVAudioFramePosition)
        }

        private let format: AVAudioFormat
        private let totalFrames: AVAudioFramePosition
        private let failMode: FailMode
        private let counter: Counter
        private var currentFrame: AVAudioFramePosition = 0

        init(
            sampleRate: Double = 44_100,
            channels: AVAudioChannelCount = 1,
            totalFrames: AVAudioFramePosition,
            failMode: FailMode = .never,
            counter: Counter = Counter()
        ) {
            self.format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels)!
            self.totalFrames = totalFrames
            self.failMode = failMode
            self.counter = counter
        }

        // MARK: PCMDecoding / AudioDecoding

        var inputSource: InputSource { fatalError("测试不使用 inputSource") }
        var sourceFormat: AVAudioFormat { format }
        var processingFormat: AVAudioFormat { format }
        var decodingIsLossless: Bool { false }
        var properties: [AudioDecodingPropertiesKey: Any] { [:] }
        var isOpen: Bool { true }
        var supportsSeeking: Bool { true }
        var position: AVAudioFramePosition { currentFrame }
        var length: AVAudioFramePosition { totalFrames }

        func open() throws {}
        func close() throws {}

        func decode(into buffer: AVAudioBuffer) throws {
            guard let pcm = buffer as? AVAudioPCMBuffer else { throw FakeError.notPCM }
            try decode(into: pcm, length: pcm.frameCapacity)
        }

        func decode(into buffer: AVAudioPCMBuffer, length frameLength: AVAudioFrameCount) throws {
            counter.bump("decode")
            switch failMode {
            case .immediately:
                throw FakeError.boom
            case .afterFrames(let threshold) where currentFrame >= threshold:
                throw FakeError.boom
            case .never, .afterFrames:
                break
            }

            let remaining = totalFrames - currentFrame
            guard remaining > 0 else {
                buffer.frameLength = 0
                return
            }

            let frames = min(AVAudioFrameCount(remaining), min(frameLength, buffer.frameCapacity))
            guard frames > 0 else {
                buffer.frameLength = 0
                return
            }

            if let data = buffer.floatChannelData {
                for channel in 0 ..< Int(buffer.format.channelCount) {
                    for index in 0 ..< Int(frames) {
                        data[channel][index] = Float((currentFrame + AVAudioFramePosition(index)) % 1_000) / 1_000
                    }
                }
            }
            buffer.frameLength = frames
            currentFrame += AVAudioFramePosition(frames)
        }

        func seek(to frame: AVAudioFramePosition) throws {
            counter.bump("seek")
            guard frame >= 0, frame <= totalFrames else { throw FakeError.seekOutOfRange }
            currentFrame = frame
        }
    }

    // MARK: - 辅助

    private func targetFormat(sampleRate: Double = 44_100, channels: AVAudioChannelCount = 1) -> AVAudioFormat {
        AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels)!
    }

    private func drain(_ source: DecodedTrackSource) async throws -> [AVAudioPCMBuffer] {
        var buffers: [AVAudioPCMBuffer] = []
        while let decoded = try await source.nextBuffer() {
            buffers.append(decoded.buffer)
        }
        return buffers
    }

    private func totalFrames(_ buffers: [AVAudioPCMBuffer]) -> AVAudioFramePosition {
        buffers.reduce(0) { $0 + AVAudioFramePosition($1.frameLength) }
    }

    // MARK: - 用例

    func testDecodesAllFramesWithSameFormat() async throws {
        let counter = Counter()
        let decoder = FakePCMDecoder(totalFrames: 44_100, counter: counter)
        let format = targetFormat()
        let source = try DecodedTrackSource(decoder: decoder, targetFormat: format)
        await source.setOnFinished { counter.bump("finished") }
        try await source.prefetch()

        let buffers = try await drain(source)
        let framesDecoded = await source.framesDecoded
        let duration = await source.durationSeconds
        let position = await source.positionSeconds
        let finished = await source.isFinished
        XCTAssertEqual(totalFrames(buffers), 44_100)
        XCTAssertEqual(framesDecoded, 44_100)
        XCTAssertEqual(duration, 1.0, accuracy: 0.000_1)
        XCTAssertEqual(position, 1.0, accuracy: 0.000_1)
        XCTAssertTrue(finished)
        XCTAssertEqual(counter.value("finished"), 1)
        XCTAssertTrue(buffers.allSatisfy { $0.format == format })

        // 末尾之后再读仍返回 nil，完成回调不重复。
        let extra = try await source.nextBuffer()
        XCTAssertNil(extra)
        XCTAssertEqual(counter.value("finished"), 1)
    }

    func testConvertsSourceSampleRateToTargetFormat() async throws {
        let counter = Counter()
        let decoder = FakePCMDecoder(sampleRate: 44_100, totalFrames: 44_100, counter: counter)
        let format = targetFormat(sampleRate: 48_000)
        let source = try DecodedTrackSource(decoder: decoder, targetFormat: format)

        let buffers = try await drain(source)
        let frames = totalFrames(buffers)
        XCTAssertTrue(buffers.allSatisfy { $0.format.sampleRate == 48_000 })
        XCTAssertTrue(buffers.allSatisfy { $0.format.channelCount == 1 })
        // 1 秒 44.1k → 约 48k 帧（含转换器边界误差，允许 1%）。
        let position = await source.positionSeconds
        XCTAssertEqual(Double(frames), 48_000, accuracy: 480)
        XCTAssertEqual(position, 1.0, accuracy: 0.02)
    }

    func testSeekClampsOutOfBoundsAndResetsPosition() async throws {
        let counter = Counter()
        let decoder = FakePCMDecoder(totalFrames: 441_000, counter: counter) // 10 秒
        let format = targetFormat()
        let source = try DecodedTrackSource(decoder: decoder, targetFormat: format)

        try await source.seek(to: -5)
        let atStart = await source.positionSeconds
        XCTAssertEqual(atStart, 0, accuracy: 0.000_1)

        try await source.seek(to: 5)
        let atFive = await source.positionSeconds
        XCTAssertEqual(atFive, 5, accuracy: 0.000_1)
        let chunk = try await source.nextBuffer()
        XCTAssertNotNil(chunk)

        // 超出时长 → 收敛到末尾附近（seek 到 length 本身会被解码器拒绝），读完即 EOF。
        try await source.seek(to: 1_000)
        let atEnd = await source.positionSeconds
        XCTAssertEqual(atEnd, 10, accuracy: 0.001)
        _ = try await drain(source)
        let finished = await source.isFinished
        XCTAssertTrue(finished)
    }

    func testPrefetchRespectsBufferLimit() async throws {
        let counter = Counter()
        let decoder = FakePCMDecoder(totalFrames: 44_100, counter: counter)
        let format = targetFormat()
        let configuration = DecodedTrackSource.Configuration(chunkFrames: 1_024, maxBufferedSeconds: 0.02)
        let source = try DecodedTrackSource(
            decoder: decoder,
            targetFormat: format,
            configuration: configuration
        )

        try await source.prefetch()
        let limit = AVAudioFramePosition((0.02 * 44_100).rounded(.up))
        let buffered = await source.bufferedFrameCount
        XCTAssertGreaterThan(buffered, 0)
        XCTAssertLessThanOrEqual(buffered, max(limit, 1_024))

        // 再预取不会突破上限，也不会重复消费。
        try await source.prefetch()
        let rebuffered = await source.bufferedFrameCount
        XCTAssertEqual(rebuffered, buffered)

        let buffers = try await drain(source)
        XCTAssertEqual(totalFrames(buffers), 44_100)
        XCTAssertTrue(buffers.allSatisfy { $0.frameLength <= 1_024 })
    }

    func testDecodeFailureSurfacesAndDoesNotSpin() async throws {
        let counter = Counter()
        let decoder = FakePCMDecoder(totalFrames: 44_100, failMode: .immediately, counter: counter)
        let source = try DecodedTrackSource(decoder: decoder, targetFormat: targetFormat())

        do {
            _ = try await source.nextBuffer()
            XCTFail("应当抛出解码失败")
        } catch let error as DecodedTrackSource.SourceError {
            guard case .decodeFailed = error else {
                return XCTFail("期望 decodeFailed，实际 \(error)")
            }
        }

        // 终止错误被记忆：后续读取继续抛，且不会再次调用解码器（不静默空转）。
        do {
            _ = try await source.nextBuffer()
            XCTFail("应当继续抛出终止错误")
        } catch let error as DecodedTrackSource.SourceError {
            guard case .decodeFailed = error else {
                return XCTFail("期望 decodeFailed，实际 \(error)")
            }
        }
        let finished = await source.isFinished
        XCTAssertEqual(counter.value("decode"), 1)
        XCTAssertFalse(finished)
    }

    func testOnFinishedFiresOncePerSeekEpoch() async throws {
        let counter = Counter()
        let decoder = FakePCMDecoder(totalFrames: 11_025, counter: counter) // 0.25 秒
        let source = try DecodedTrackSource(decoder: decoder, targetFormat: targetFormat())
        await source.setOnFinished { counter.bump("finished") }

        _ = try await drain(source)
        XCTAssertEqual(counter.value("finished"), 1)

        try await source.seek(to: 0)
        _ = try await drain(source)
        XCTAssertEqual(counter.value("finished"), 2)
    }

    func testRejectsNonFloatTargetFormat() throws {
        let int16 = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 44_100,
            channels: 1,
            interleaved: false
        )!
        XCTAssertThrowsError(
            try DecodedTrackSource(decoder: FakePCMDecoder(totalFrames: 1_024), targetFormat: int16)
        ) { error in
            guard case DecodedTrackSource.SourceError.unsupportedTargetFormat = error else {
                return XCTFail("期望 unsupportedTargetFormat，实际 \(error)")
            }
        }
    }
}

// MARK: - 解码调度流水线（B1a 复审修复）

/// 用假调度器验证 `DecodedSchedulePipeline` 的补排时机：
/// 预灌 2 块、每次播完立刻补排、停止 / 代次失效不补排、队列深度恒定。
final class DecodedSchedulePipelineTests: XCTestCase {
    /// 假 playerNode 队列：只记「已排未播」块数，由测试决定何时播完。
    private final class FakeScheduler {
        private(set) var queuedCount = 0
        private(set) var maxQueuedCount = 0

        func schedule() {
            queuedCount += 1
            maxQueuedCount = max(maxQueuedCount, queuedCount)
        }

        func playBackOne() {
            XCTAssertGreaterThan(queuedCount, 0, "队列为空时不应触发播放完成")
            queuedCount -= 1
        }
    }

    /// 按真实 pump 主循环驱动状态机（补排 → 补解），便于对时序下断言。
    private final class Driver {
        var pipeline = DecodedSchedulePipeline()
        let scheduler = FakeScheduler()
        private var remainingChunks: Int
        private(set) var isFinished = false

        init(remainingChunks: Int) {
            self.remainingChunks = remainingChunks
        }

        /// 对应 `DecodedPlaybackPump.run()` 的一轮：先排待命块，再补解下一块；
        /// 两边交替直到状态稳定（`shouldStartFetch` 为假时也要把待命块补排出去）。
        func fill() {
            var progressed = true
            while progressed {
                progressed = false
                while pipeline.shouldSchedulePrefetched {
                    pipeline.commitPrefetch()
                    scheduler.schedule()
                    progressed = true
                }
                while pipeline.shouldStartFetch {
                    pipeline.beginFetch()
                    if remainingChunks > 0 {
                        remainingChunks -= 1
                        pipeline.finishFetch(hasBuffer: true)
                    } else {
                        pipeline.finishFetch(hasBuffer: false)
                    }
                    progressed = true
                }
            }
            if pipeline.canFinishNaturally {
                isFinished = true
            }
        }

        func playBackOne() {
            scheduler.playBackOne()
            pipeline.didPlayBack()
            fill()
        }
    }

    func testPrefillsTwoBuffersAndKeepsOneDecodedAhead() {
        let driver = Driver(remainingChunks: 10)
        driver.fill()

        XCTAssertEqual(driver.scheduler.queuedCount, 2, "首次调用应预灌 2 块")
        XCTAssertEqual(driver.pipeline.scheduledCount, 2)
        XCTAssertEqual(driver.pipeline.prefetchedCount, 1, "另外预解 1 块待命，供下一次播完立即补排")
    }

    func testRefillsImmediatelyAfterSinglePlayback() {
        let driver = Driver(remainingChunks: 10)
        driver.fill()

        driver.playBackOne()

        XCTAssertEqual(driver.scheduler.queuedCount, 2, "收到 1 次播完通知后应立刻补排，不等下一块播完")
        XCTAssertEqual(driver.pipeline.scheduledCount, 2)
        XCTAssertEqual(driver.pipeline.prefetchedCount, 1)
    }

    func testQueueDepthStaysAtTargetWhilePlaying() {
        let driver = Driver(remainingChunks: 50)
        driver.fill()

        for _ in 0 ..< 30 {
            driver.playBackOne()
            if !driver.isFinished {
                XCTAssertEqual(driver.scheduler.queuedCount, 2, "播放期间队列深度应恒定在配置值")
            }
        }

        XCTAssertLessThanOrEqual(driver.scheduler.maxQueuedCount, 2, "队列深度不得超过目标值")
    }

    func testStopPreventsRefill() {
        let driver = Driver(remainingChunks: 10)
        driver.fill()
        driver.pipeline.stop()

        driver.playBackOne()

        XCTAssertEqual(driver.scheduler.queuedCount, 1, "停止 / 代次失效后不应补排")
        XCTAssertFalse(driver.pipeline.shouldStartFetch)
        XCTAssertFalse(driver.pipeline.shouldSchedulePrefetched)
    }

    func testFetchFailureStopsPipeline() {
        var pipeline = DecodedSchedulePipeline()
        pipeline.beginFetch()
        pipeline.failFetch()

        XCTAssertTrue(pipeline.isStopped)
        XCTAssertFalse(pipeline.shouldStartFetch)
        XCTAssertFalse(pipeline.canFinishNaturally)
    }

    func testPlaysWholeTrackAndFinishesNaturally() {
        let driver = Driver(remainingChunks: 12)
        driver.fill()

        var playbacks = 0
        while !driver.isFinished, playbacks < 100 {
            XCTAssertGreaterThan(driver.scheduler.queuedCount, 0, "播放期间队列不应空")
            driver.playBackOne()
            playbacks += 1

            // 源未耗尽时，每播完一块都必须立即补排回目标深度。
            if !driver.isFinished, !driver.pipeline.reachedEnd {
                XCTAssertEqual(driver.scheduler.queuedCount, 2, "播完一块后队列深度应立刻回到 2")
            }
        }

        XCTAssertTrue(driver.isFinished, "源播完且队列排空后应正常结束")
        XCTAssertEqual(driver.scheduler.queuedCount, 0)
        XCTAssertEqual(playbacks, 12, "每一块都应恰好播放一次")
    }
}
