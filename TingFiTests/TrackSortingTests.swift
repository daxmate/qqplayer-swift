//
//  TrackSortingTests.swift
//  TingFiTests
//
//  共享排序模型（TrackSorting）纯逻辑测试（2026-12-02 排序补齐第一批）：
//    - 每字段升/降序的基本顺序
//    - 未知值在升/降序都排末尾
//    - 相等值按 title（归一化）/ stableId 升序兜底（输入打乱后输出稳定）
//    - manualOrder 保持传入顺序
//    - 旧 TrackSortOption rawValue → 新 spec 的 9 条映射
//    - format 从扩展名派生（大小写、无扩展名）
//    - 同一输入同一 spec 输出一致（曲库与歌单共用同一求值函数）
//

import Foundation
import Testing

@testable import TingFi

struct TrackSortingTests {
    // MARK: - Helpers

    private func makeTrack(
        _ stableId: String,
        title: String? = nil,
        artistId: Int64? = nil,
        albumId: Int64? = nil,
        durationMs: Int? = nil,
        sampleRate: Int? = nil,
        fileSize: Int64? = nil,
        path: String = "/tmp/track.mp3",
        id: Int64? = nil
    ) -> Track {
        Track(
            id: id,
            stableId: stableId,
            albumId: albumId,
            artistId: artistId,
            title: title ?? stableId,
            genre: nil,
            trackNo: nil,
            discNo: nil,
            durationMs: durationMs,
            sampleRate: sampleRate,
            bitDepth: nil,
            channels: nil,
            path: path,
            fileSize: fileSize,
            modificationDate: nil,
            contentHash: nil,
            replaygainTrackGain: nil,
            replaygainAlbumGain: nil,
            replaygainTrackPeak: nil,
            replaygainAlbumPeak: nil,
            hasEmbeddedArt: false
        )
    }

    private func stableIds(_ tracks: [Track]) -> [String] {
        tracks.map(\.stableId)
    }

    private func sorted(
        _ tracks: [Track],
        _ field: TrackSortField,
        _ direction: TrackSortDirection,
        context: TrackSortContext = TrackSortContext()
    ) -> [Track] {
        TrackSorting.sorted(tracks, by: TrackSortSpec(field: field, direction: direction), context: context)
    }

    // MARK: - 每字段基本顺序

    @Test("title 升/降序")
    func titleOrdering() {
        let tracks = [
            makeTrack("c", title: "cherry"),
            makeTrack("a", title: "Apple"),
            makeTrack("b", title: "banana"),
        ]
        #expect(stableIds(sorted(tracks, .title, .ascending)) == ["a", "b", "c"])
        #expect(stableIds(sorted(tracks, .title, .descending)) == ["c", "b", "a"])
    }

    @Test("artist 升/降序（走上下文）")
    func artistOrdering() {
        let tracks = [
            makeTrack("t1", artistId: 1),
            makeTrack("t2", artistId: 2),
            makeTrack("t3", artistId: 3),
        ]
        let context = TrackSortContext(artistNamesById: [1: "Zed", 2: "alice", 3: "Bob"])
        #expect(stableIds(sorted(tracks, .artist, .ascending, context: context)) == ["t2", "t3", "t1"])
        #expect(stableIds(sorted(tracks, .artist, .descending, context: context)) == ["t1", "t3", "t2"])
    }

    @Test("album 升/降序（走上下文）")
    func albumOrdering() {
        let tracks = [
            makeTrack("t1", albumId: 1),
            makeTrack("t2", albumId: 2),
        ]
        let context = TrackSortContext(albumNamesById: [1: "beta", 2: "Alpha"])
        #expect(stableIds(sorted(tracks, .album, .ascending, context: context)) == ["t2", "t1"])
        #expect(stableIds(sorted(tracks, .album, .descending, context: context)) == ["t1", "t2"])
    }

    @Test("duration / fileSize / year / sampleRate / dateAdded 升/降序")
    func numericOrdering() {
        let tracks = [
            makeTrack("t1", durationMs: 300, sampleRate: 44_100, fileSize: 30, id: 3),
            makeTrack("t2", durationMs: 100, sampleRate: 96_000, fileSize: 10, id: 1),
            makeTrack("t3", durationMs: 200, sampleRate: 48_000, fileSize: 20, id: 2),
        ]
        #expect(stableIds(sorted(tracks, .duration, .ascending)) == ["t2", "t3", "t1"])
        #expect(stableIds(sorted(tracks, .duration, .descending)) == ["t1", "t3", "t2"])
        #expect(stableIds(sorted(tracks, .fileSize, .ascending)) == ["t2", "t3", "t1"])
        #expect(stableIds(sorted(tracks, .fileSize, .descending)) == ["t1", "t3", "t2"])
        #expect(stableIds(sorted(tracks, .sampleRate, .ascending)) == ["t1", "t3", "t2"])
        #expect(stableIds(sorted(tracks, .sampleRate, .descending)) == ["t2", "t3", "t1"])
        #expect(stableIds(sorted(tracks, .dateAdded, .ascending)) == ["t2", "t3", "t1"])
        #expect(stableIds(sorted(tracks, .dateAdded, .descending)) == ["t1", "t3", "t2"])

        let context = TrackSortContext(albumYearsById: [1: 1999, 2: 2021])
        let albums = [
            makeTrack("a", albumId: 1),
            makeTrack("b", albumId: 2),
        ]
        #expect(stableIds(sorted(albums, .year, .ascending, context: context)) == ["a", "b"])
        #expect(stableIds(sorted(albums, .year, .descending, context: context)) == ["b", "a"])
    }

    @Test("format 从扩展名派生（大小写、无扩展名）")
    func formatOrdering() {
        let tracks = [
            makeTrack("t1", path: "/music/a.flac"),
            makeTrack("t2", path: "/music/b.MP3"),
            makeTrack("t3", path: "/music/no-extension"),
            makeTrack("t4", path: "/music/d.dsf"),
        ]
        // 归一化后大写：DSF < FLAC < MP3；未知（无扩展名）末尾
        #expect(stableIds(sorted(tracks, .format, .ascending)) == ["t4", "t1", "t2", "t3"])
        #expect(stableIds(sorted(tracks, .format, .descending)) == ["t2", "t1", "t4", "t3"])
        #expect(TrackSorting.formatDisplay(forPath: "/music/a.flac") == "FLAC")
        #expect(TrackSorting.formatDisplay(forPath: "/music/a.Mp3") == "MP3")
        #expect(TrackSorting.formatDisplay(forPath: "/music/no-ext") == nil)
    }

    // MARK: - 播放次数

    @Test("playCount 升/降序：0 与未记录都参与，未知沉底")
    func playCountOrdering() {
        let tracks = [
            makeTrack("t1", title: "a"),
            makeTrack("t2", title: "b"),
            makeTrack("t3", title: "c"),
            makeTrack("", title: "d"),
        ]
        // t1 = 5 次；t2 无记录 → 0；t3 = 0；空 stableId → 未知。
        let context = TrackSortContext(playCountsByStableId: ["t1": 5, "t3": 0])
        #expect(stableIds(sorted(tracks, .playCount, .ascending, context: context)) == ["t2", "t3", "t1", ""])
        #expect(stableIds(sorted(tracks, .playCount, .descending, context: context)) == ["t1", "t2", "t3", ""])
    }

    @Test("playCount storageValue 往返与 menuOrder 位置")
    func playCountPreferenceAndMenuOrder() {
        let spec = TrackSortSpec(field: .playCount, direction: .descending)
        #expect(spec.storageValue == "playCount:descending")
        #expect(TrackSortSpec(storageValue: spec.storageValue) == spec)
        #expect(TrackSortSpec(storageValue: "playCount:ascending") == TrackSortSpec(field: .playCount, direction: .ascending))
        let index = TrackSortField.menuOrder.firstIndex(of: .playCount)
        #expect(index != nil)
        if let index {
            #expect(TrackSortField.menuOrder[index - 1] == .dateAdded)
            #expect(TrackSortField.menuOrder[index + 1] == .fileSize)
        }
    }

    // MARK: - 未知值末尾

    @Test("未知值升/降序都排末尾")
    func unknownLastBothDirections() {
        let tracks = [
            makeTrack("unknown", title: "", durationMs: nil),
            makeTrack("known", title: "Known", durationMs: 42),
        ]
        #expect(stableIds(sorted(tracks, .duration, .ascending)).last == "unknown")
        #expect(stableIds(sorted(tracks, .duration, .descending)).last == "unknown")
        #expect(stableIds(sorted(tracks, .title, .ascending)).last == "unknown")
        #expect(stableIds(sorted(tracks, .title, .descending)).last == "unknown")
    }

    // MARK: - 兜底与确定性

    @Test("相等主键按 title 归一化升序兜底（升降序一致）")
    func equalValuesTieBreakByTitle() {
        let tracks = [
            makeTrack("t1", title: "B side", durationMs: 100),
            makeTrack("t2", title: "a side", durationMs: 100),
        ]
        #expect(stableIds(sorted(tracks, .duration, .ascending)) == ["t2", "t1"])
        #expect(stableIds(sorted(tracks, .duration, .descending)) == ["t2", "t1"])
    }

    @Test("title 相同按 stableId 升序兜底")
    func equalTitleTieBreakByStableId() {
        let tracks = [
            makeTrack("t9", title: "same", durationMs: 100),
            makeTrack("t1", title: "same", durationMs: 100),
        ]
        #expect(stableIds(sorted(tracks, .duration, .ascending)) == ["t1", "t9"])
        #expect(stableIds(sorted(tracks, .duration, .descending)) == ["t1", "t9"])
    }

    @Test("输入打乱后输出稳定（同集合同 spec）")
    func deterministicAcrossInputOrders() {
        let tracks = [
            makeTrack("t1", title: "b", durationMs: 300),
            makeTrack("t2", title: "a", durationMs: 100),
            makeTrack("t3", title: "c", durationMs: 200),
        ]
        let spec = TrackSortSpec(field: .duration, direction: .ascending)
        let first = stableIds(TrackSorting.sorted(tracks, by: spec))
        let second = stableIds(TrackSorting.sorted(tracks.reversed(), by: spec))
        #expect(first == second)
        #expect(first == ["t2", "t3", "t1"])
    }

    // MARK: - manualOrder

    @Test("manualOrder 保持传入顺序（升降序无差别）")
    func manualOrderPreservesInput() {
        let tracks = [
            makeTrack("t3", title: "c"),
            makeTrack("t1", title: "a"),
            makeTrack("t2", title: "b"),
        ]
        #expect(stableIds(sorted(tracks, .manualOrder, .ascending)) == ["t3", "t1", "t2"])
        #expect(stableIds(sorted(tracks, .manualOrder, .descending)) == ["t3", "t1", "t2"])
    }

    // MARK: - 旧偏好迁移

    @Test("旧 rawValue → 新 spec 9 条映射")
    func legacyMapping() {
        #expect(TrackSortSpec(legacyRawValue: "playlistOrder") == TrackSortSpec(field: .manualOrder))
        #expect(TrackSortSpec(legacyRawValue: "dateNewest") == TrackSortSpec(field: .dateAdded, direction: .descending))
        #expect(TrackSortSpec(legacyRawValue: "dateOldest") == TrackSortSpec(field: .dateAdded, direction: .ascending))
        #expect(TrackSortSpec(legacyRawValue: "nameAZ") == TrackSortSpec(field: .title, direction: .ascending))
        #expect(TrackSortSpec(legacyRawValue: "nameZA") == TrackSortSpec(field: .title, direction: .descending))
        #expect(TrackSortSpec(legacyRawValue: "artistAZ") == TrackSortSpec(field: .artist, direction: .ascending))
        #expect(TrackSortSpec(legacyRawValue: "artistZA") == TrackSortSpec(field: .artist, direction: .descending))
        #expect(TrackSortSpec(legacyRawValue: "sizeLargest") == TrackSortSpec(field: .fileSize, direction: .descending))
        #expect(TrackSortSpec(legacyRawValue: "sizeSmallest") == TrackSortSpec(field: .fileSize, direction: .ascending))
        #expect(TrackSortSpec(legacyRawValue: "unknownValue") == nil)
    }

    @Test("新编码往返 + 旧值不被误解析")
    func storageRoundTrip() {
        let spec = TrackSortSpec(field: .year, direction: .descending)
        #expect(TrackSortSpec(storageValue: spec.storageValue) == spec)
        #expect(TrackSortSpec(storageValue: "manualOrder") == TrackSortSpec(field: .manualOrder))
        #expect(TrackSortSpec(storageValue: "dateNewest") == nil)
        #expect(TrackSortSpec(storageValue: "title:sideways") == nil)
        #expect(TrackSortSpec(storageValue: "") == nil)
    }
}
