//
//  M3UPlaylistTests.swift
//  TingFiTests
//
//  M3U 歌单编解码 + 曲库匹配的防回归测试（纯逻辑，无 DB / 无 UI）。
//
//  覆盖任务口径（2026-12-01 B3）：
//    · 编码：UTF-8、UTF-8 BOM、GB18030 兜底；无法解码报错
//    · 解析：#EXTM3U / #EXTINF / 注释 / 空行 / CRLF、缺 EXTINF、file:// URL
//    · 序列化：#EXTM3U 头、整数秒、LF 换行、无 BOM
//    · 匹配：绝对路径、相对 M3U 目录、仅文件名（同名取第一 + 计数）、
//      标题+歌手归一化 + 时长 ±2s、重复路径去重、未匹配计数
//

import Foundation
import Testing

@testable import TingFi

struct M3UCodecTests {
    // MARK: - 解码

    @Test("UTF-8 原文解析出条目与 EXTINF")
    func decodesUTF8() throws {
        let text = """
        #EXTM3U
        #EXTINF:215,Artist - Song
        /Music/Artist/Album/01 Song.mp3

        """
        let entries = try M3UCodec.decode(data: Data(text.utf8))
        #expect(entries.count == 1)
        #expect(entries[0].durationSeconds == 215)
        #expect(entries[0].title == "Artist - Song")
        #expect(entries[0].location == "/Music/Artist/Album/01 Song.mp3")
    }

    @Test("UTF-8 BOM 不影响 #EXTM3U 头识别")
    func decodesUTF8BOM() throws {
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(Data("#EXTM3U\n/Music/a.mp3\n".utf8))
        let entries = try M3UCodec.decode(data: data)
        #expect(entries.count == 1)
        #expect(entries[0].location == "/Music/a.mp3")
    }

    @Test("GB18030 兜底解码中文路径与标题")
    func decodesGB18030() throws {
        let gbText = "#EXTM3U\n#EXTINF:180,歌手 - 歌曲\n/Music/歌手/歌曲.mp3\n"
        let data = try #require(gbText.data(using: M3UCodec.gb18030Encoding))
        // 先确认这段确实不是合法 UTF-8（否则测的就不是兜底分支）。
        #expect(String(data: data, encoding: .utf8) == nil)
        let entries = try M3UCodec.decode(data: data)
        #expect(entries.count == 1)
        #expect(entries[0].title == "歌手 - 歌曲")
        #expect(entries[0].location == "/Music/歌手/歌曲.mp3")
    }

    @Test("无法解码的字节抛 unreadableText")
    func undecodableDataThrows() {
        // 0xFF 0xFE 在 UTF-8 与 GB18030 下都不是合法起始序列。
        let data = Data([0xFF, 0xFE, 0xFF, 0xFE])
        #expect(throws: M3UCodec.DecodingError.unreadableText) {
            _ = try M3UCodec.decode(data: data)
        }
    }

    // MARK: - 解析边界

    @Test("缺 EXTINF 的路径行也能解析（时长为空）")
    func parsesEntryWithoutEXTINF() {
        let entries = M3UCodec.parse(text: "#EXTM3U\n/Music/a.mp3\n")
        #expect(entries.count == 1)
        #expect(entries[0].durationSeconds == nil)
        #expect(entries[0].title == nil)
    }

    @Test("注释 / 空行忽略，#EXTINF 与下一条路径配对")
    func ignoresCommentsAndBlankLines() {
        let text = """
        #EXTM3U
        # comment
        #EXTINF:-1,Unknown - Track

        #PLAYLIST:Other
        /Music/b.mp3
        """
        let entries = M3UCodec.parse(text: text)
        #expect(entries.count == 1)
        #expect(entries[0].durationSeconds == -1)
        #expect(entries[0].title == "Unknown - Track")
        #expect(entries[0].location == "/Music/b.mp3")
    }

    @Test("CRLF 换行与 LF 等价")
    func parsesCRLF() {
        let entries = M3UCodec.parse(text: "#EXTM3U\r\n#EXTINF:10,A - B\r\n/Music/c.mp3\r\n")
        #expect(entries.count == 1)
        #expect(entries[0].durationSeconds == 10)
        #expect(entries[0].location == "/Music/c.mp3")
    }

    @Test("空文件 / 只有头 → 空结果，不崩")
    func emptyInputYieldsNoEntries() {
        #expect(M3UCodec.parse(text: "").isEmpty)
        #expect(M3UCodec.parse(text: "#EXTM3U\n").isEmpty)
        #expect(M3UCodec.parse(text: "\n\n#EXTM3U\n\n").isEmpty)
    }

    @Test("标题里的逗号不被截断（只按第一个逗号切时长）")
    func keepsCommasInTitle() {
        let entries = M3UCodec.parse(text: "#EXTINF:60,Rock, Pop - Song\n/Music/d.mp3\n")
        #expect(entries[0].durationSeconds == 60)
        #expect(entries[0].title == "Rock, Pop - Song")
    }

    // MARK: - 序列化

    @Test("序列化：头 + 整数秒 + 无 BOM + \n 换行")
    func encodesExpectedText() {
        let text = M3UCodec.encode(entries: [
            M3UEntry(durationSeconds: 215, title: "Artist - Song", location: "Artist/Album/01 Song.mp3"),
            M3UEntry(durationSeconds: nil, title: "No Duration", location: "/abs/e.mp3"),
        ])
        #expect(text == "#EXTM3U\n#EXTINF:215,Artist - Song\nArtist/Album/01 Song.mp3\n#EXTINF:-1,No Duration\n/abs/e.mp3\n")
        #expect(!text.hasPrefix("\u{FEFF}"))
    }

    @Test("编码 → 解析往返保持条目")
    func roundTrip() throws {
        let original = [
            M3UEntry(durationSeconds: 1, title: "A - B", location: "rel/c.mp3"),
            M3UEntry(durationSeconds: nil, title: nil, location: "/abs/d.mp3"),
        ]
        let decoded = try M3UCodec.decode(data: Data(M3UCodec.encode(entries: original).utf8))
        #expect(decoded.count == 2)
        #expect(decoded[0].durationSeconds == 1)
        #expect(decoded[0].title == "A - B")
        #expect(decoded[0].location == "rel/c.mp3")
        // 缺省时长序列化成 -1，解析回来是 -1（信息损失已记录在口径里）。
        #expect(decoded[1].durationSeconds == -1)
    }

    @Test("空歌单序列化只有头")
    func encodesEmptyPlaylist() {
        #expect(M3UCodec.encode(entries: []) == "#EXTM3U\n")
    }
}

struct M3UTrackMatcherTests {
    private let tracks: [M3UMatchTrack] = [
        M3UMatchTrack(
            stableId: "s1", absolutePath: "/Music/Artist/Album/01 One.mp3",
            fileName: "01 One.mp3", title: "One", artist: "Artist", durationSeconds: 200
        ),
        M3UMatchTrack(
            stableId: "s2", absolutePath: "/Music/Other/02 Two.mp3",
            fileName: "02 Two.mp3", title: "Two", artist: "Other Artist", durationSeconds: 150
        ),
        M3UMatchTrack(
            stableId: "s3", absolutePath: "/Music/Dup/03 Three.mp3",
            fileName: "03 Three.mp3", title: "Three", artist: "A", durationSeconds: 90
        ),
        M3UMatchTrack(
            stableId: "s4", absolutePath: "/Music/Dup2/03 Three.mp3",
            fileName: "03 Three.mp3", title: "Three (Live)", artist: "A", durationSeconds: 91
        ),
    ]

    @Test("绝对路径精确匹配（standardized）")
    func matchesAbsolutePath() {
        let entries = [M3UEntry(durationSeconds: nil, title: nil, location: "/Music/Artist/Album/01 One.mp3")]
        let outcome = M3UTrackMatcher.match(entries: entries, tracks: tracks, m3uDirectory: nil)
        #expect(outcome.matchedStableIds == ["s1"])
        #expect(outcome.unmatchedCount == 0)
        #expect(outcome.duplicateCount == 0)
    }

    @Test("相对路径先相对 M3U 目录解析")
    func matchesRelativePath() {
        let entries = [M3UEntry(durationSeconds: nil, title: nil, location: "Artist/Album/01 One.mp3")]
        let outcome = M3UTrackMatcher.match(
            entries: entries,
            tracks: tracks,
            m3uDirectory: URL(fileURLWithPath: "/Music")
        )
        #expect(outcome.matchedStableIds == ["s1"])
    }

    @Test("file:// URL 解析成路径后匹配")
    func matchesFileURL() {
        let entries = [M3UEntry(durationSeconds: nil, title: nil, location: "file:///Music/Other/02%20Two.mp3")]
        let outcome = M3UTrackMatcher.match(entries: entries, tracks: tracks, m3uDirectory: nil)
        #expect(outcome.matchedStableIds == ["s2"])
    }

    @Test("仅文件名匹配；同名多首取第一并计数")
    func matchesFileNameAndCountsAmbiguity() {
        let entries = [M3UEntry(durationSeconds: nil, title: nil, location: "elsewhere/03 Three.mp3")]
        let outcome = M3UTrackMatcher.match(entries: entries, tracks: tracks, m3uDirectory: nil)
        #expect(outcome.matchedStableIds == ["s3"])
        #expect(outcome.ambiguousFileNameCount == 1)
    }

    @Test("标题+歌手归一化匹配，时长 ±2s 才接受")
    func matchesTitleArtistWithDurationTolerance() {
        let ok = [M3UEntry(durationSeconds: 151, title: "  other   artist - TWO ", location: "missing/x.mp3")]
        #expect(M3UTrackMatcher.match(entries: ok, tracks: tracks, m3uDirectory: nil).matchedStableIds == ["s2"])

        let tooFar = [M3UEntry(durationSeconds: 160, title: "Other Artist - Two", location: "missing/x.mp3")]
        #expect(M3UTrackMatcher.match(entries: tooFar, tracks: tracks, m3uDirectory: nil).matchedStableIds.isEmpty)
    }

    @Test("重复路径去重，且同一曲目多次命中只收一次")
    func deduplicatesPathsAndTracks() {
        let entries = [
            M3UEntry(durationSeconds: nil, title: nil, location: "/Music/Artist/Album/01 One.mp3"),
            M3UEntry(durationSeconds: nil, title: nil, location: "/Music/Artist/Album/01 One.mp3"),
            // 不同路径，但文件名命中同一首 → 计入重复。
            M3UEntry(durationSeconds: nil, title: nil, location: "other/01 One.mp3"),
        ]
        let outcome = M3UTrackMatcher.match(entries: entries, tracks: tracks, m3uDirectory: nil)
        #expect(outcome.matchedStableIds == ["s1"])
        #expect(outcome.duplicateCount == 2)
        #expect(outcome.unmatchedCount == 0)
    }

    @Test("全部未匹配：命中为空、未匹配 = 条目数")
    func allUnmatched() {
        let entries = [
            M3UEntry(durationSeconds: 10, title: "Nobody - Nothing", location: "/Music/none.mp3"),
            M3UEntry(durationSeconds: nil, title: nil, location: "rel/none2.mp3"),
        ]
        let outcome = M3UTrackMatcher.match(entries: entries, tracks: tracks, m3uDirectory: nil)
        #expect(outcome.matchedStableIds.isEmpty)
        #expect(outcome.unmatchedCount == 2)
    }

    @Test("总数 = 命中 + 未匹配 + 跳过（摘要计数自洽）")
    func countsAddUp() {
        let entries = [
            M3UEntry(durationSeconds: nil, title: nil, location: "/Music/Artist/Album/01 One.mp3"),
            M3UEntry(durationSeconds: nil, title: nil, location: "/Music/Artist/Album/01 One.mp3"),
            M3UEntry(durationSeconds: nil, title: nil, location: "/Music/none.mp3"),
        ]
        let outcome = M3UTrackMatcher.match(entries: entries, tracks: tracks, m3uDirectory: nil)
        #expect(outcome.totalEntries == outcome.matchedCount + outcome.unmatchedCount + outcome.duplicateCount)
    }
}
