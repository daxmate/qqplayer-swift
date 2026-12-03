//
//  LyricAlignmentServiceTests.swift
//  TingFiTests
//
//  编排层：注入假引擎 + 临时目录 store，验证落库/报告/取消路径，以及语言判定纯函数。
//

import Foundation
import Testing

@testable import TingFi
struct LyricAlignmentServiceTests {
    // MARK: - 假引擎

    private struct FakeLyricsSpeechEngine: LyricsSpeechEngine {
        let tokens: [AsrToken]
        let failure: LyricAlignmentError?
        let throwsCancellation: Bool

        init(
            tokens: [AsrToken] = [],
            failure: LyricAlignmentError? = nil,
            throwsCancellation: Bool = false
        ) {
            self.tokens = tokens
            self.failure = failure
            self.throwsCancellation = throwsCancellation
        }

        func transcribe(
            fileURL: URL,
            locale: Locale,
            progress: @escaping @Sendable (Double) -> Void
        ) async throws -> [AsrToken] {
            progress(1)
            if throwsCancellation {
                throw CancellationError()
            }
            if let failure {
                throw failure
            }
            return tokens
        }
    }

    // MARK: - 夹具

    private struct Fixture {
        let directory: URL
        let audioURL: URL
        let store: AlignedLyricsStore
        let track: Track

        init(stableId: String = "lyrics-align-test") throws {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("lyrics-align-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            audioURL = directory.appendingPathComponent("audio.mp3")
            try Data().write(to: audioURL)
            store = AlignedLyricsStore(directory: directory.appendingPathComponent("aligned", isDirectory: true))
            track = Track(
                id: nil,
                stableId: stableId,
                albumId: nil,
                artistId: nil,
                title: "对齐测试",
                genre: nil,
                trackNo: nil,
                discNo: nil,
                durationMs: 20_000,
                sampleRate: nil,
                bitDepth: nil,
                channels: nil,
                path: audioURL.path,
                fileSize: nil,
                modificationDate: nil,
                contentHash: nil,
                replaygainTrackGain: nil,
                replaygainAlbumGain: nil,
                replaygainTrackPeak: nil,
                replaygainAlbumPeak: nil
            )
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private struct FixtureStore: AlignedLyricsWriting {
        let store: AlignedLyricsStore
        func write(_ lyrics: Lyrics, forStableId stableId: String) throws {
            try store.write(lyrics, forStableId: stableId)
        }
    }

    private func makeService(
        fixture: Fixture,
        tokens: [AsrToken] = [],
        failure: LyricAlignmentError? = nil,
        throwsCancellation: Bool = false
    ) -> LyricAlignmentService {
        let engine = FakeLyricsSpeechEngine(
            tokens: tokens,
            failure: failure,
            throwsCancellation: throwsCancellation
        )
        return LyricAlignmentService(
            engineFactory: { _ in engine },
            store: FixtureStore(store: fixture.store)
        )
    }

    private func plainLyrics(_ text: String) -> Lyrics {
        Lyrics(plainLyrics: text, syncedLyrics: [], isInstrumental: false, source: .lrclib)
    }

    // MARK: - 用例

    @Test("对齐结果写进 aligned 库、可读回，时间戳来自 ASR")
    func writesAlignedLyrics() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let service = makeService(
            fixture: fixture,
            tokens: [
                AsrToken(text: "第一句", start: 0, end: 1.5),
                AsrToken(text: "第二句", start: 1.5, end: 3),
                AsrToken(text: "第三句", start: 3, end: 4.5),
                AsrToken(text: "第四句", start: 4.5, end: 6),
            ]
        )
        let lyrics = plainLyrics("第一句\n第二句\n第三句\n第四句")

        let report = try await service.align(track: fixture.track, currentLyrics: lyrics)

        #expect(report.lineCount == 4)
        #expect(report.matchedCount == 4)
        #expect(report.didWrite)
        #expect(report.localeIdentifier == "zh")

        let stored = try fixture.store.read(forStableId: fixture.track.stableId)
        let aligned = try #require(stored)
        #expect(aligned.syncedLyrics.count == 4)
        #expect(abs((aligned.syncedLyrics[0].timestamp ?? -1) - 0) < 0.02)
        #expect(abs((aligned.syncedLyrics[1].timestamp ?? -1) - 1.5) < 0.02)
        #expect(aligned.syncedLyrics[0].text == "第一句")
        // 原文不动，只补 syncedLyrics。
        #expect(aligned.plainLyrics == lyrics.plainLyrics)
    }

    @Test("已有 synced 歌词：文本/翻译/罗马音原样保留，只换时间")
    func preservesLineMetadata() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let service = makeService(
            fixture: fixture,
            tokens: [
                AsrToken(text: "ありがとう", start: 1, end: 3),
                AsrToken(text: "さようなら", start: 3, end: 5),
                AsrToken(text: "おやすみ", start: 5, end: 7),
            ]
        )
        let lyrics = Lyrics(
            plainLyrics: "",
            syncedLyrics: [
                LyricsLine(timestamp: 0.5, text: "ありがとう", translation: "谢谢", roman: "arigatou"),
                LyricsLine(timestamp: 2.5, text: "さようなら", translation: nil, roman: "sayounara"),
                LyricsLine(timestamp: 4.5, text: "おやすみ", translation: nil, roman: nil),
            ],
            isInstrumental: false,
            source: .netease
        )

        let report = try await service.align(track: fixture.track, currentLyrics: lyrics)

        #expect(report.matchedCount == 3)
        #expect(report.localeIdentifier == "ja")
        let stored = try #require(try fixture.store.read(forStableId: fixture.track.stableId))
        #expect(stored.syncedLyrics.count == 3)
        #expect(abs((stored.syncedLyrics[0].timestamp ?? -1) - 1) < 0.02)
        #expect(stored.syncedLyrics[0].text == "ありがとう")
        #expect(stored.syncedLyrics[0].translation == "谢谢")
        #expect(stored.syncedLyrics[0].roman == "arigatou")
        #expect(stored.source == .netease)
    }

    @Test("引擎取消 → 抛 cancelled，且不写库")
    func cancellationPropagates() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let service = makeService(fixture: fixture, throwsCancellation: true)

        await #expect(throws: LyricAlignmentError.cancelled) {
            _ = try await service.align(
                track: fixture.track,
                currentLyrics: plainLyrics("第一句")
            )
        }
        let storedAfterCancel: Lyrics? = try? fixture.store.read(forStableId: fixture.track.stableId)
        #expect(storedAfterCancel == nil)
    }

    @Test("没有歌词行 → 抛 lyricsEmpty")
    func emptyLyrics() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let service = makeService(fixture: fixture, tokens: [AsrToken(text: "x", start: 0, end: 1)])
        let lyrics = Lyrics(plainLyrics: "\n  \n", syncedLyrics: [], isInstrumental: true, source: .none)

        await #expect(throws: LyricAlignmentError.lyricsEmpty) {
            _ = try await service.align(track: fixture.track, currentLyrics: lyrics)
        }
    }

    @Test("按书写系统判定识别语言（纯函数）")
    func detectsLanguage() {
        #expect(LyricAlignmentLanguageDetector.detectLanguageCode(in: "君の名は", systemLanguageCode: "en") == "ja")
        #expect(LyricAlignmentLanguageDetector.detectLanguageCode(in: "사랑해", systemLanguageCode: "en") == "ko")
        #expect(LyricAlignmentLanguageDetector.detectLanguageCode(in: "月亮代表我的心", systemLanguageCode: "en") == "zh")
        #expect(LyricAlignmentLanguageDetector.detectLanguageCode(in: "hello world", systemLanguageCode: "zh") == "en")
        #expect(LyricAlignmentLanguageDetector.detectLanguageCode(in: "♪♪", systemLanguageCode: "fr") == "fr")
    }

    // MARK: - P0-1 过滤非歌词行

    @Test("过滤空行/credits：不参与对齐与覆盖率，原时间戳保留且索引不错位")
    func filtersNonLyricLinesAndKeepsIndexes() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let service = makeService(
            fixture: fixture,
            tokens: [
                AsrToken(text: "第一句歌词", start: 10, end: 12),
                AsrToken(text: "第二句歌词", start: 12, end: 14),
                AsrToken(text: "第三句歌词", start: 14, end: 16),
            ]
        )
        let lyrics = Lyrics(
            plainLyrics: "",
            syncedLyrics: [
                LyricsLine(timestamp: 0.5, text: "作词: 张三", translation: nil, roman: nil),
                LyricsLine(timestamp: 0.8, text: "   ", translation: nil, roman: nil),
                LyricsLine(timestamp: 10, text: "第一句歌词", translation: nil, roman: nil),
                LyricsLine(timestamp: 12, text: "第二句歌词", translation: nil, roman: nil),
                LyricsLine(timestamp: 14, text: "第三句歌词", translation: nil, roman: nil),
            ],
            isInstrumental: false,
            source: .netease
        )

        let report = try await service.align(track: fixture.track, currentLyrics: lyrics)

        #expect(report.didWrite)
        #expect(report.lineCount == 3)
        let stored = try #require(try fixture.store.read(forStableId: fixture.track.stableId))
        #expect(stored.syncedLyrics.count == 5)
        // 被过滤行不参与对齐，但文本与时间戳原样保留。
        #expect(stored.syncedLyrics[0].text == "作词: 张三")
        #expect(stored.syncedLyrics[0].timestamp == 0.5)
        #expect(stored.syncedLyrics[1].timestamp == 0.8)
        // 正文行按原下标写回，不错位。
        #expect(abs((stored.syncedLyrics[2].timestamp ?? -1) - 10) < 0.05)
        #expect(abs((stored.syncedLyrics[3].timestamp ?? -1) - 12) < 0.05)
        #expect(abs((stored.syncedLyrics[4].timestamp ?? -1) - 14) < 0.05)
        #expect(stored.alignedSourceTextHash == LyricAlignmentService.sourceTextHash(of: lyrics))
    }

    // MARK: - P0-2 质量门

    @Test("质量门：coverage 0.5 不写库，didWrite=false 且有告警")
    func qualityGateRejectsLowCoverage() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let service = makeService(
            fixture: fixture,
            tokens: [
                AsrToken(text: "甲乙丙丁戊己庚辛壬癸", start: 0, end: 2),
                AsrToken(text: "子丑寅卯辰巳午未申酉", start: 2, end: 4),
                AsrToken(text: "天地玄黄宇宙洪荒日月", start: 4, end: 6),
            ]
        )
        let lyrics = syncedLyrics([
            "甲乙丙丁戊己庚辛壬癸",
            "子丑寅卯辰巳午未申酉",
            "天地玄黄宇宙洪荒日月",
            "金木水火土风雨雷电冰",
            "春夏秋冬东南西北中上",
            "江河湖海山石田土草木",
        ])

        let report = try await service.align(track: fixture.track, currentLyrics: lyrics)

        #expect(!report.didWrite)
        #expect(abs(report.coverage - 0.5) < 0.0001)
        #expect(report.warnings.contains { $0.contains("质量门") })
        #expect(try fixture.store.read(forStableId: fixture.track.stableId) == nil)
    }

    @Test("质量门：命中行不足（<3）即使覆盖率 100% 也不写库")
    func qualityGateRejectsTooFewAnchors() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let service = makeService(
            fixture: fixture,
            tokens: [
                AsrToken(text: "第一句歌词", start: 0, end: 2),
                AsrToken(text: "第二句歌词", start: 2, end: 4),
            ]
        )
        let lyrics = syncedLyrics(["第一句歌词", "第二句歌词"])

        let report = try await service.align(track: fixture.track, currentLyrics: lyrics)

        #expect(report.coverage >= 0.99)
        #expect(report.matchedCount == 2)
        #expect(!report.didWrite)
        #expect(try fixture.store.read(forStableId: fixture.track.stableId) == nil)
    }

    // MARK: - P0-4 源文本指纹

    @Test("aligned 绑定源文本指纹：相同沿用、不同失效、旧产物兼容")
    func alignedSourceTextHashBindsVersion() {
        let source = syncedLyrics(["第一句歌词", "第二句歌词"])
        let unchanged = syncedLyrics(["第一句歌词", "第二句歌词"])
        let changed = syncedLyrics(["完全不同的歌词", "第二句歌词"])

        let aligned = Lyrics(
            plainLyrics: source.plainLyrics,
            syncedLyrics: unchanged.syncedLyrics,
            isInstrumental: false,
            source: .netease,
            alignedSourceTextHash: LyricAlignmentService.sourceTextHash(of: source)
        )

        #expect(!LyricAlignmentService.isStaleAligned(aligned, for: source))
        #expect(LyricAlignmentService.isStaleAligned(aligned, for: changed))

        let legacy = Lyrics(
            plainLyrics: source.plainLyrics,
            syncedLyrics: unchanged.syncedLyrics,
            isInstrumental: false,
            source: .netease
        )
        #expect(legacy.alignedSourceTextHash == nil)
        // 旧产物：同文 → 仍有效；异文 → 判 stale（a280 场景）。
        #expect(!LyricAlignmentService.isStaleAligned(legacy, for: source))
        let legacyChanged = Lyrics(
            plainLyrics: changed.plainLyrics,
            syncedLyrics: changed.syncedLyrics,
            isInstrumental: false,
            source: .netease
        )
        #expect(LyricAlignmentService.isStaleAligned(legacyChanged, for: source))
    }

    private func syncedLyrics(_ texts: [String]) -> Lyrics {
        Lyrics(
            plainLyrics: texts.joined(separator: "\n"),
            syncedLyrics: texts.enumerated().map { offset, text in
                LyricsLine(timestamp: Double(offset) * 2, text: text, translation: nil, roman: nil)
            },
            isInstrumental: false,
            source: .lrclib
        )
    }
}
