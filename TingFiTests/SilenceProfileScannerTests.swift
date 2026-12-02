//
//  SilenceProfileScannerTests.swift
//  TingFiTests
//
//  静音扫描服务契约用例：缓存键 / 失效 / 淘汰 / 并发、扫描编排、取消、真实 WAV 解码。
//

import Foundation
import Testing
@testable import TingFi

// MARK: - 测试替身

private actor DecodeCounter {
    private var value = 0

    func increment() {
        value += 1
    }

    func count() -> Int {
        value
    }
}

/// 可控解码器：按预设块产出，可加延迟 / 模拟失败，不碰 AVFoundation。
private struct FakeSilenceDecoder: SilencePCMDecoding {
    let chunks: [SilencePCMChunk]
    let delay: Duration?
    let counter: DecodeCounter

    init(
        chunks: [SilencePCMChunk],
        delay: Duration? = nil,
        counter: DecodeCounter = DecodeCounter()
    ) {
        self.chunks = chunks
        self.delay = delay
        self.counter = counter
    }

    func chunks(for url: URL, chunkFrames: Int) -> AsyncThrowingStream<SilencePCMChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                await counter.increment()
                do {
                    for chunk in chunks {
                        if let delay {
                            try await Task.sleep(for: delay)
                        }
                        continuation.yield(chunk)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: - 测试数据

private enum SilenceProfileTestData {
    static let sampleRate = 1_000.0
    static let channelCount = 2
    static let parameters = SilenceScanParameters.default
    static let url = URL(fileURLWithPath: "/tmp/silence-profile-test.wav")
    static let date = Date(timeIntervalSince1970: 1_700_000_000)

    /// 按片段生成交错立体声样点。
    static func samples(_ segments: [(frames: Int, amplitude: Float)]) -> [Float] {
        var output: [Float] = []
        for segment in segments {
            for _ in 0 ..< segment.frames {
                output.append(segment.amplitude)
                output.append(segment.amplitude)
            }
        }
        return output
    }

    /// 把交错样点按固定帧数切块。
    static func chunks(
        _ segments: [(frames: Int, amplitude: Float)],
        framesPerChunk: Int = 100
    ) -> [SilencePCMChunk] {
        let all = samples(segments)
        let frameCount = all.count / channelCount
        var result: [SilencePCMChunk] = []
        var offset = 0
        while offset < frameCount {
            let frames = min(framesPerChunk, frameCount - offset)
            let start = offset * channelCount
            let end = start + frames * channelCount
            result.append(
                SilencePCMChunk(
                    samples: Array(all[start ..< end]),
                    channelCount: channelCount,
                    sampleRate: sampleRate
                )
            )
            offset += frames
        }
        return result
    }

    static func expectedRanges(_ segments: [(frames: Int, amplitude: Float)]) -> [ClosedRange<TimeInterval>] {
        SilenceScan
            .silentRanges(
                in: samples(segments),
                sampleRate: sampleRate,
                channelCount: channelCount,
                parameters: parameters
            )
            .map { ClosedRange(uncheckedBounds: ($0.lowerBound, $0.upperBound)) }
    }
}

// MARK: - 缓存

struct SilenceProfileCacheTests {
    private func key(
        _ trackId: String,
        _ date: Date? = SilenceProfileTestData.date,
        version: String = "v1"
    ) -> SilenceProfileCacheKey {
        SilenceProfileCacheKey(
            trackId: trackId,
            modificationDate: date,
            parameterVersion: version
        )
    }

    @Test("缓存：写入后命中，且条目数正确")
    func hit() async {
        let cache = SilenceProfileCache(capacity: 4)
        let ranges: [ClosedRange<TimeInterval>] = [0.5 ... 1.5, 3.0 ... 4.0]
        await cache.insert(ranges, for: key("a"))

        let hit = await cache.value(for: key("a"))
        let count = await cache.count()
        #expect(hit == ranges)
        #expect(count == 1)
    }

    @Test("缓存：mtime 变化后旧键不再命中")
    func mtimeInvalidation() async {
        let cache = SilenceProfileCache(capacity: 4)
        let oldDate = SilenceProfileTestData.date
        let newDate = oldDate.addingTimeInterval(1)
        await cache.insert([0 ... 1], for: key("a", oldDate))

        let oldHit = await cache.value(for: key("a", oldDate))
        let newHit = await cache.value(for: key("a", newDate))
        #expect(oldHit != nil)
        #expect(newHit == nil)
    }

    @Test("缓存：参数版本变化后旧键不再命中")
    func parameterVersionInvalidation() async {
        let cache = SilenceProfileCache(capacity: 4)
        await cache.insert([0 ... 1], for: key("a", version: "v1"))

        let oldHit = await cache.value(for: key("a", version: "v1"))
        let newHit = await cache.value(for: key("a", version: "v2"))
        #expect(oldHit != nil)
        #expect(newHit == nil)
    }

    @Test("缓存：超容量按最久未用淘汰")
    func lruEviction() async {
        let cache = SilenceProfileCache(capacity: 2)
        await cache.insert([0 ... 1], for: key("a"))
        await cache.insert([1 ... 2], for: key("b"))
        _ = await cache.value(for: key("a")) // a 变成最近使用
        await cache.insert([2 ... 3], for: key("c"))

        let evicted = await cache.value(for: key("b"))
        let keptA = await cache.value(for: key("a"))
        let keptC = await cache.value(for: key("c"))
        #expect(evicted == nil)
        #expect(keptA == [0 ... 1])
        #expect(keptC == [2 ... 3])
    }

    @Test("缓存：并发写入不超容量且值可读")
    func concurrentInserts() async {
        let cache = SilenceProfileCache(capacity: 8)
        await withTaskGroup(of: Void.self) { group in
            for index in 0 ..< 64 {
                group.addTask {
                    let key = SilenceProfileCacheKey(
                        trackId: "track-\(index)",
                        modificationDate: SilenceProfileTestData.date,
                        parameterVersion: "v1"
                    )
                    await cache.insert([Double(index) ... Double(index + 1)], for: key)
                }
            }
        }

        let count = await cache.count()
        #expect(count == 8)
        for index in 0 ..< 64 {
            let key = SilenceProfileCacheKey(
                trackId: "track-\(index)",
                modificationDate: SilenceProfileTestData.date,
                parameterVersion: "v1"
            )
            let value = await cache.value(for: key)
            if let value {
                #expect(value == [Double(index) ... Double(index + 1)])
            }
        }
    }
}

// MARK: - 扫描编排

struct SilenceProfileScannerTests {
    @Test("扫描：分块结果与一次性扫描一致")
    func matchesOneShot() async throws {
        let segments: [(frames: Int, amplitude: Float)] = [
            (120, 0.5),
            (800, 0.0),
            (120, 0.5),
        ]
        let scanner = SilenceProfileScanner(
            decoder: FakeSilenceDecoder(chunks: SilenceProfileTestData.chunks(segments))
        )

        let result = try await scanner.profile(
            for: SilenceProfileTestData.url,
            trackId: "t",
            modificationDate: SilenceProfileTestData.date
        )
        #expect(result == SilenceProfileTestData.expectedRanges(segments))
    }

    @Test("扫描：同一 trackId + mtime 只解码一次")
    func cacheHitSkipsDecode() async throws {
        let segments: [(frames: Int, amplitude: Float)] = [(100, 0.0), (100, 0.5)]
        let counter = DecodeCounter()
        let scanner = SilenceProfileScanner(
            decoder: FakeSilenceDecoder(
                chunks: SilenceProfileTestData.chunks(segments),
                counter: counter
            )
        )

        _ = try await scanner.profile(
            for: SilenceProfileTestData.url,
            trackId: "t",
            modificationDate: SilenceProfileTestData.date
        )
        _ = try await scanner.profile(
            for: SilenceProfileTestData.url,
            trackId: "t",
            modificationDate: SilenceProfileTestData.date
        )

        let decodeCount = await counter.count()
        #expect(decodeCount == 1)
    }

    @Test("扫描：mtime 变化后重新解码")
    func mtimeChangeRescans() async throws {
        let segments: [(frames: Int, amplitude: Float)] = [(100, 0.0), (100, 0.5)]
        let counter = DecodeCounter()
        let scanner = SilenceProfileScanner(
            decoder: FakeSilenceDecoder(
                chunks: SilenceProfileTestData.chunks(segments),
                counter: counter
            )
        )

        _ = try await scanner.profile(
            for: SilenceProfileTestData.url,
            trackId: "t",
            modificationDate: SilenceProfileTestData.date
        )
        _ = try await scanner.profile(
            for: SilenceProfileTestData.url,
            trackId: "t",
            modificationDate: SilenceProfileTestData.date.addingTimeInterval(5)
        )

        let decodeCount = await counter.count()
        #expect(decodeCount == 2)
    }

    @Test("扫描：解不动返回 nil，且不写缓存")
    func unsupportedReturnsNil() async throws {
        let counter = DecodeCounter()
        let scanner = SilenceProfileScanner(
            decoder: FakeSilenceDecoder(chunks: [], counter: counter)
        )

        let first = try await scanner.profile(
            for: SilenceProfileTestData.url,
            trackId: "t",
            modificationDate: SilenceProfileTestData.date
        )
        let second = try await scanner.profile(
            for: SilenceProfileTestData.url,
            trackId: "t",
            modificationDate: SilenceProfileTestData.date
        )
        let decodeCount = await counter.count()

        #expect(first == nil)
        #expect(second == nil)
        #expect(decodeCount == 2)
    }

    @Test("扫描：没有静音时返回空数组并缓存")
    func silentFreeReturnsEmptyAndCaches() async throws {
        let segments: [(frames: Int, amplitude: Float)] = [(400, 0.5)]
        let counter = DecodeCounter()
        let scanner = SilenceProfileScanner(
            decoder: FakeSilenceDecoder(
                chunks: SilenceProfileTestData.chunks(segments),
                counter: counter
            )
        )

        let first = try await scanner.profile(
            for: SilenceProfileTestData.url,
            trackId: "t",
            modificationDate: SilenceProfileTestData.date
        )
        let second = try await scanner.profile(
            for: SilenceProfileTestData.url,
            trackId: "t",
            modificationDate: SilenceProfileTestData.date
        )
        let decodeCount = await counter.count()

        #expect(first == [])
        #expect(second == [])
        #expect(decodeCount == 1)
    }

    @Test("扫描：声道 / 采样率中途变化视为解不动")
    func inconsistentChunksReturnNil() async throws {
        let chunks = [
            SilencePCMChunk(samples: [0, 0], channelCount: 2, sampleRate: 1_000),
            SilencePCMChunk(samples: [0], channelCount: 1, sampleRate: 1_000),
        ]
        let scanner = SilenceProfileScanner(decoder: FakeSilenceDecoder(chunks: chunks))

        let result = try await scanner.profile(
            for: SilenceProfileTestData.url,
            trackId: "t",
            modificationDate: SilenceProfileTestData.date
        )
        #expect(result == nil)
    }

    @Test("扫描：取消后抛 CancellationError 且不写缓存")
    func cancellationDoesNotCache() async throws {
        let segments: [(frames: Int, amplitude: Float)] = [(100, 0.0), (100, 0.5)]
        let counter = DecodeCounter()
        let scanner = SilenceProfileScanner(
            decoder: FakeSilenceDecoder(
                chunks: SilenceProfileTestData.chunks(segments),
                delay: .milliseconds(5),
                counter: counter
            )
        )

        let task = Task {
            try await scanner.profile(
                for: SilenceProfileTestData.url,
                trackId: "t",
                modificationDate: SilenceProfileTestData.date
            )
        }
        task.cancel()

        var cancelled = false
        do {
            _ = try await task.value
        } catch is CancellationError {
            cancelled = true
        } catch {
            Issue.record("取消应抛 CancellationError，实际：(error)")
        }
        let cached = await scanner.cachedProfileCount()
        #expect(cancelled)
        #expect(cached == 0)
    }
}

// MARK: - 真实 WAV 解码

struct SilenceProfileDecodingTests {
    @Test("解码：真实 WAV 的静音区间")
    func realWAV() async throws {
        guard #available(iOS 26.0, macOS 26.0, *) else { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("silence-profile-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try makeWAV(at: url, sampleRate: 16_000, segments: [
            (frames: 16_000, amplitude: 0.0),
            (frames: 8_000, amplitude: 0.5),
            (frames: 16_000, amplitude: 0.0),
        ])

        let scanner = SilenceProfileScanner()
        let ranges = try await scanner.profile(
            for: url,
            trackId: "wav",
            modificationDate: Date()
        )
        let unwrapped = try #require(ranges)
        #expect(unwrapped.count == 2)
        #expect(abs(unwrapped[0].lowerBound - 0.05) < 0.02)
        #expect(abs(unwrapped[0].upperBound - 0.95) < 0.02)
        #expect(abs(unwrapped[1].lowerBound - 1.55) < 0.02)
        #expect(abs(unwrapped[1].upperBound - 2.45) < 0.02)
    }

    /// 生成 16-bit 单声道 WAV；振幅 0 为静音，0.5 为 440 Hz 正弦波。
    private func makeWAV(
        at url: URL,
        sampleRate: Int,
        segments: [(frames: Int, amplitude: Double)]
    ) throws {
        var samples: [Int16] = []
        var frameIndex = 0
        for segment in segments {
            for _ in 0 ..< segment.frames {
                let phase = 2.0 * Double.pi * 440.0 * Double(frameIndex) / Double(sampleRate)
                samples.append(Int16(sin(phase) * segment.amplitude * Double(Int16.max)))
                frameIndex += 1
            }
        }

        var data = Data()
        func append(_ string: String) {
            data.append(contentsOf: Array(string.utf8))
        }
        func append32(_ value: UInt32) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        func append16(_ value: UInt16) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }

        let payloadBytes = UInt32(samples.count * 2)
        append("RIFF")
        append32(36 + payloadBytes)
        append("WAVE")
        append("fmt ")
        append32(16)
        append16(1)
        append16(1)
        append32(UInt32(sampleRate))
        append32(UInt32(sampleRate * 2))
        append16(2)
        append16(16)
        append("data")
        append32(payloadBytes)
        for sample in samples {
            append16(UInt16(bitPattern: sample))
        }
        try data.write(to: url)
    }
}
