//
//  DuplicateDetectorTests.swift
//  TingFiTests
//
//  「查找重复歌曲」纯逻辑测试（2026-12-01 B4 批，无 DB / 无 UI）：
//    · 精确重复（contentHash 非空且相等）
//    · 疑似重复（标题 + 歌手归一化相等，时长差 ≤ 1.5s）
//    · 哈希缺失 / 标题同但歌手不同 / 时长差边界
//    · 并查集传递合并（exact + likely 混在同一条链上）
//    · 单曲组不输出、排序（可回收空间 → 曲目数）
//    · 可回收空间、keeper 选择
//

import Foundation
import Testing

@testable import TingFi

struct DuplicateDetectorTests {
    // MARK: - 构造

    private func candidate(
        _ stableId: String,
        title: String = "Song",
        artist: String = "Artist",
        album: String? = "Album",
        path: String? = nil,
        durationMs: Int? = 200_000,
        fileSize: Int64? = 10_000_000,
        hash: String? = nil
    ) -> DuplicateCandidate {
        DuplicateCandidate(
            stableId: stableId,
            title: title,
            artistName: artist,
            albumTitle: album,
            path: path ?? "/library/\(stableId).flac",
            durationMs: durationMs,
            fileSize: fileSize,
            contentHash: hash
        )
    }

    // MARK: - 精确重复

    @Test("内容哈希相同（非空）→ 精确重复，标题不同也算")
    func exactHashGroups() {
        let groups = DuplicateDetector.groups(from: [
            candidate("a", title: "Song", hash: "abc"),
            candidate("b", title: "Song (Copy)", hash: "abc"),
            candidate("c", title: "Other", hash: "xyz"),
        ])

        #expect(groups.count == 1)
        #expect(groups[0].kind == .exact)
        #expect(Set(groups[0].tracks.map(\.stableId)) == ["a", "b"])
    }

    @Test("哈希为空串 / 空白视为未指纹，不产生精确重复")
    func blankHashIsNotExact() {
        let groups = DuplicateDetector.groups(from: [
            candidate("a", title: "Song", artist: "Artist", hash: "   "),
            candidate("b", title: "Completely Different", artist: "Someone", hash: ""),
        ])

        #expect(groups.isEmpty)
    }

    // MARK: - 疑似重复

    @Test("标题 + 歌手归一化（大小写 / 连续空白 / 首尾空白）→ 疑似重复")
    func likelyNormalizesText() {
        let groups = DuplicateDetector.groups(from: [
            candidate("a", title: "  Hello   World ", artist: "The  Artist"),
            candidate("b", title: "hello world", artist: "the artist"),
        ])

        #expect(groups.count == 1)
        #expect(groups[0].kind == .likely)
        #expect(groups[0].tracks.count == 2)
    }

    @Test("标题相同但歌手不同 → 不合并")
    func sameTitleDifferentArtist() {
        let groups = DuplicateDetector.groups(from: [
            candidate("a", title: "Song", artist: "Artist One"),
            candidate("b", title: "Song", artist: "Artist Two"),
        ])

        #expect(groups.isEmpty)
    }

    @Test("时长差 1500ms 边界内合并，1501ms 不合并")
    func durationToleranceBoundary() {
        let within = DuplicateDetector.groups(from: [
            candidate("a", durationMs: 200_000),
            candidate("b", durationMs: 201_500),
        ])
        #expect(within.count == 1)

        let outside = DuplicateDetector.groups(from: [
            candidate("a", durationMs: 200_000),
            candidate("b", durationMs: 201_501),
        ])
        #expect(outside.isEmpty)
    }

    @Test("任一侧时长未知 → 不做疑似重复判定")
    func unknownDurationDoesNotMerge() {
        let groups = DuplicateDetector.groups(from: [
            candidate("a", durationMs: nil),
            candidate("b", durationMs: 200_000),
        ])

        #expect(groups.isEmpty)
    }

    // MARK: - 并查集合并

    @Test("exact 与 likely 传递合并为一个组，组 kind = exact")
    func mergesAcrossEvidenceKinds() {
        let groups = DuplicateDetector.groups(from: [
            // a、b：哈希相同（exact 证据）
            candidate("a", title: "Song", hash: "same"),
            candidate("b", title: "Song (Alt)", hash: "same"),
            // b、c：标题/歌手/时长接近（likely 关系），把 c 拉进同一组
            candidate("c", title: "song", durationMs: 200_100),
            candidate("d", title: "Unrelated", hash: "other"),
        ])

        #expect(groups.count == 1)
        #expect(groups[0].kind == .exact)
        #expect(Set(groups[0].tracks.map(\.stableId)) == ["a", "b", "c"])
    }

    @Test("组内没有 exact 证据 → kind = likely")
    func kindLikelyWithoutHashEvidence() {
        let groups = DuplicateDetector.groups(from: [
            candidate("a", hash: nil),
            candidate("b", hash: nil),
        ])

        #expect(groups.count == 1)
        #expect(groups[0].kind == .likely)
    }

    @Test("单曲组不输出")
    func singleTrackGroupSkipped() {
        let groups = DuplicateDetector.groups(from: [
            candidate("a", title: "Only One", hash: "unique"),
        ])

        #expect(groups.isEmpty)
    }

    // MARK: - 可回收空间 / keeper / 排序

    @Test("可回收空间 = 组内已知大小之和 - 最大文件")
    func reclaimableBytesCalculation() {
        let groups = DuplicateDetector.groups(from: [
            candidate("a", fileSize: 10_000_000, hash: "h"),
            candidate("b", fileSize: 6_000_000, hash: "h"),
            candidate("c", fileSize: 4_000_000, hash: "h"),
        ])

        #expect(groups.count == 1)
        #expect(groups[0].reclaimableBytes == 10_000_000)
        #expect(groups[0].keeper?.stableId == "a")
    }

    @Test("keeper 优先体积最大；体积相同看码率")
    func keeperSelection() {
        let bySize = DuplicateDetector.groups(from: [
            candidate("small", durationMs: 200_000, fileSize: 3_000_000, hash: "h"),
            candidate("large", durationMs: 200_000, fileSize: 12_000_000, hash: "h"),
        ])
        #expect(bySize[0].keeper?.stableId == "large")

        // 体积相同：时长短 → 码率高 → 保留
        let byBitrate = DuplicateDetector.groups(from: [
            candidate("long", durationMs: 300_000, fileSize: 10_000_000, hash: "h"),
            candidate("short", durationMs: 200_000, fileSize: 10_000_000, hash: "h"),
        ])
        #expect(byBitrate[0].keeper?.stableId == "short")
    }

    @Test("分组排序：可回收空间降序，其次曲目数降序")
    func groupSorting() {
        let groups = DuplicateDetector.groups(from: [
            // 组 1：3 首，各 5MB → 可回收 10MB
            candidate("a1", title: "A", fileSize: 5_000_000, hash: "ha"),
            candidate("a2", title: "A", fileSize: 5_000_000, hash: "ha"),
            candidate("a3", title: "A", fileSize: 5_000_000, hash: "ha"),
            // 组 2：2 首，30MB + 20MB → 可回收 20MB（应排第一）
            candidate("b1", title: "B", fileSize: 30_000_000, hash: "hb"),
            candidate("b2", title: "B", fileSize: 20_000_000, hash: "hb"),
        ])

        #expect(groups.count == 2)
        #expect(groups[0].id == "b1")
        #expect(groups[0].reclaimableBytes == 20_000_000)
        #expect(groups[1].id == "a1")
        #expect(groups[1].tracks.count == 3)
    }

    @Test("id 取组内 stableId 最小值，与 keeper 无关")
    func groupIdIsSmallestStableId() {
        let groups = DuplicateDetector.groups(from: [
            candidate("z", fileSize: 20_000_000, hash: "h"),
            candidate("m", fileSize: 5_000_000, hash: "h"),
        ])

        #expect(groups[0].keeper?.stableId == "z")
        #expect(groups[0].id == "m")
    }
}
