//
//  LyricsManagerCacheTests.swift
//  TingFiTests
//
//  审计 🔵-5 回归：LyricsManager 内存歌词缓存上限（LRU）。
//
//  修复前 `cache` 是无上限字典（`getLyrics` 每次命中都写入），长会话只增不减；
//  本用例在修复前必红：写入 limit+5 条后 `cache.count` = limit+5（断言 `<= limit` 失败），
//  且 `cacheLyrics(_:for:)` 这个唯一写入入口本身也是修复新增的。
//

import Foundation
import Testing

@testable import TingFi
@Suite(.serialized)
struct LyricsManagerCacheTests {
    private func lyrics(_ text: String) -> Lyrics {
        Lyrics(plainLyrics: text, syncedLyrics: [], isInstrumental: false, source: .lrclib)
    }

    @Test("内存缓存超过上限时淘汰最久未使用的条目")
    func evictsOldestBeyondLimit() async {
        let manager = LyricsManager.shared
        let limit = LyricsManager.memoryCacheLimit
        let overflow = 5

        for index in 0 ..< (limit + overflow) {
            await manager.cacheLyrics(lyrics("l\(index)"), for: "cap-test-\(index)")
        }

        let count = await manager.cache.count
        #expect(count <= limit)
        // 最早写入的被淘汰；最近写入的仍在
        #expect(await manager.cache["cap-test-0"] == nil)
        #expect(await manager.cache["cap-test-\(limit + overflow - 1)"] != nil)
    }

    @Test("重写已有键会刷新其 LRU 位置（不被误淘汰）")
    func rewriteRefreshesRecency() async {
        let manager = LyricsManager.shared
        let limit = LyricsManager.memoryCacheLimit

        for index in 0 ..< limit {
            await manager.cacheLyrics(lyrics("l\(index)"), for: "lru-test-\(index)")
        }
        // 重写最早写入的键 = 标记为最近使用
        await manager.cacheLyrics(lyrics("touched"), for: "lru-test-0")
        // 再写一条触发一次淘汰：应淘汰 lru-test-1（次久未用），保留刚触摸过的 lru-test-0
        await manager.cacheLyrics(lyrics("extra"), for: "lru-test-extra")

        #expect(await manager.cache["lru-test-0"] != nil)
        #expect(await manager.cache["lru-test-1"] == nil)
    }

    @Test("clearMemoryCache 只丢内存，不动磁盘缓存入口")
    func clearMemoryCacheDropsMemoryOnly() async {
        let manager = LyricsManager.shared
        await manager.cacheLyrics(lyrics("x"), for: "clear-test")
        #expect(await manager.cache["clear-test"] != nil)

        await manager.clearMemoryCache()

        #expect(await manager.cache.isEmpty)
    }

    // MARK: - aligned 过期校验（P0-4）

    @Test("getLyrics：aligned 与当前歌词文本不一致 → 丢弃旧 aligned，返回新歌词")
    func staleAlignedIsDropped() async throws {
        let dirs = try makeDirs()
        defer { dirs.restore() }
        let stableId = "aligned-stale-\(UUID().uuidString)"
        let track = makeTrack(stableId: stableId)
        let oldText = ["旧歌词第一句", "旧歌词第二句"]
        let newText = ["新歌词第一句", "新歌词第二句"]

        try writeAligned(oldText, timestamps: [111, 112], stableId: stableId)
        await LyricsManager.shared.saveLyricsToDisk(
            lyrics: makeLyrics(newText, timestamps: [1, 2]),
            trackId: stableId
        )
        await LyricsManager.shared.invalidateLyrics(forStableId: stableId)

        let fetched = await LyricsManager.shared.getLyrics(for: track)
        let result = try #require(fetched)

        #expect(result.syncedLyrics.map(\.text) == newText)
        #expect(abs((result.syncedLyrics[0].timestamp ?? -1) - 1) < 0.001)
        #expect(try AlignedLyricsStore.shared.read(forStableId: stableId) == nil)
    }

    @Test("getLyrics：aligned 与当前歌词同文 → 仍优先返回 aligned（legacy hash=nil）")
    func sameTextAlignedStaysPreferred() async throws {
        let dirs = try makeDirs()
        defer { dirs.restore() }
        let stableId = "aligned-same-\(UUID().uuidString)"
        let track = makeTrack(stableId: stableId)
        let text = ["同一句歌词", "再一句歌词"]

        try writeAligned(text, timestamps: [111, 112], stableId: stableId)
        await LyricsManager.shared.saveLyricsToDisk(
            lyrics: makeLyrics(text, timestamps: [1, 2]),
            trackId: stableId
        )
        await LyricsManager.shared.invalidateLyrics(forStableId: stableId)

        let fetched = await LyricsManager.shared.getLyrics(for: track)
        let result = try #require(fetched)

        #expect(result.syncedLyrics.map(\.text) == text)
        #expect(abs((result.syncedLyrics[0].timestamp ?? -1) - 111) < 0.001)
        #expect(try AlignedLyricsStore.shared.read(forStableId: stableId) != nil)
    }

    // MARK: - 测试夹具

    private func makeLyrics(_ texts: [String], timestamps: [TimeInterval]) -> Lyrics {
        Lyrics(
            plainLyrics: texts.joined(separator: "\n"),
            syncedLyrics: texts.enumerated().map { offset, text in
                LyricsLine(timestamp: timestamps[offset], text: text, translation: nil, roman: nil)
            },
            isInstrumental: false,
            source: .lrclib
        )
    }

    /// 写 aligned 产物（不设源文本指纹 = 模拟旧版本遗留的 aligned）。
    private func writeAligned(_ texts: [String], timestamps: [TimeInterval], stableId: String) throws {
        try AlignedLyricsStore.shared.write(
            makeLyrics(texts, timestamps: timestamps),
            forStableId: stableId
        )
    }

    private func makeTrack(stableId: String) -> Track {
        Track(
            id: nil,
            stableId: stableId,
            albumId: nil,
            artistId: nil,
            title: "对齐缓存测试",
            genre: nil,
            trackNo: nil,
            discNo: nil,
            durationMs: 20_000,
            sampleRate: nil,
            bitDepth: nil,
            channels: nil,
            path: "/nonexistent/\(stableId).flac",
            fileSize: nil,
            modificationDate: nil,
            contentHash: nil,
            replaygainTrackGain: nil,
            replaygainAlbumGain: nil,
            replaygainTrackPeak: nil,
            replaygainAlbumPeak: nil
        )
    }

    /// 注入临时目录（不污染 App 沙盒），返回恢复闭包。
    private func makeDirs() throws -> (root: URL, restore: () -> Void) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyrics-aligned-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("cache", isDirectory: true),
            withIntermediateDirectories: true
        )
        let oldManual = LyricsManager.manualLyricsDirectoryOverride
        let oldCache = LyricsManager.lyricsCacheDirectoryOverride
        let oldAligned = AlignedLyricsStore.directoryOverride
        LyricsManager.manualLyricsDirectoryOverride = root.appendingPathComponent("manual", isDirectory: true)
        LyricsManager.lyricsCacheDirectoryOverride = root.appendingPathComponent("cache", isDirectory: true)
        AlignedLyricsStore.directoryOverride = root.appendingPathComponent("aligned", isDirectory: true)
        return (root, {
            LyricsManager.manualLyricsDirectoryOverride = oldManual
            LyricsManager.lyricsCacheDirectoryOverride = oldCache
            AlignedLyricsStore.directoryOverride = oldAligned
            try? FileManager.default.removeItem(at: root)
        })
    }
}
