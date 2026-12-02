//
//  TrackFilteringTests.swift
//  TingFiTests
//
//  双端单选筛选模型（TrackFiltering）纯逻辑测试（2026-12-02 筛选补齐第二批）：
//    - nil 筛选全通过；format / sampleRate / year / playCount 求值
//    - 未知值（无扩展名 / 采样率缺失 / 专辑年份缺失）命中 .unknown
//    - 播放次数桶边界（0/1/9/10/49/50）与缺记录按 0
//    - storageValue 往返（含 unknown / >=10）
//    - options 只列存在值、数值降序、未知最末、playCount 固定桶序
//    - 先筛后排组合稳定（同输入同输出，未知仍排末尾）
//
//  不依赖模拟器、sleep、真实 UserDefaults。
//

import Foundation
import Testing

@testable import TingFi

struct TrackFilteringTests {
    // MARK: - Helpers

    private func makeTrack(
        _ stableId: String,
        title: String? = nil,
        albumId: Int64? = nil,
        sampleRate: Int? = nil,
        path: String = "/tmp/track.mp3"
    ) -> Track {
        Track(
            id: nil,
            stableId: stableId,
            albumId: albumId,
            artistId: nil,
            title: title ?? stableId,
            genre: nil,
            trackNo: nil,
            discNo: nil,
            durationMs: nil,
            sampleRate: sampleRate,
            bitDepth: nil,
            channels: nil,
            path: path,
            fileSize: nil,
            modificationDate: nil,
            contentHash: nil,
            replaygainTrackGain: nil,
            replaygainAlbumGain: nil,
            replaygainTrackPeak: nil,
            replaygainAlbumPeak: nil,
            hasEmbeddedArt: false
        )
    }

    private func makeFilter(_ field: TrackFilterField, _ value: TrackFilterValue) -> TrackFilter {
        guard let filter = TrackFilter(field: field, value: value) else {
            fatalError("invalid filter fixture: \(field) \(value)")
        }
        return filter
    }

    private func stableIds(_ tracks: [Track]) -> [String] {
        tracks.map(\.stableId)
    }

    // MARK: - 求值

    @Test("nil 筛选全通过")
    func nilFilterPassesAll() {
        let tracks = [makeTrack("a"), makeTrack("b", sampleRate: 44100)]
        let matched = tracks.filter { TrackFiltering.matches($0, filter: nil, context: TrackFilterContext()) }
        #expect(stableIds(matched) == ["a", "b"])
    }

    @Test("format 大小写不敏感且按扩展名")
    func formatMatchesCaseInsensitively() {
        let tracks = [
            makeTrack("flac", path: "/tmp/a.FLAC"),
            makeTrack("mp3", path: "/tmp/b.mp3"),
        ]
        let filter = makeFilter(.format, .format("flac"))
        let matched = tracks.filter { TrackFiltering.matches($0, filter: filter, context: TrackFilterContext()) }
        #expect(stableIds(matched) == ["flac"])
    }

    @Test("format 无扩展名命中 unknown")
    func formatWithoutExtensionIsUnknown() {
        let tracks = [makeTrack("none", path: "/tmp/noext"), makeTrack("mp3", path: "/tmp/a.mp3")]
        let filter = makeFilter(.format, .unknown)
        let matched = tracks.filter { TrackFiltering.matches($0, filter: filter, context: TrackFilterContext()) }
        #expect(stableIds(matched) == ["none"])
    }

    @Test("sampleRate 精确匹配")
    func sampleRateExactMatch() {
        let tracks = [makeTrack("a", sampleRate: 44100), makeTrack("b", sampleRate: 48000)]
        let filter = makeFilter(.sampleRate, .sampleRate(44100))
        let matched = tracks.filter { TrackFiltering.matches($0, filter: filter, context: TrackFilterContext()) }
        #expect(stableIds(matched) == ["a"])
    }

    @Test("sampleRate 缺失命中 unknown")
    func sampleRateNilIsUnknown() {
        let tracks = [makeTrack("nil"), makeTrack("dsd", sampleRate: 2822400)]
        let filter = makeFilter(.sampleRate, .unknown)
        let matched = tracks.filter { TrackFiltering.matches($0, filter: filter, context: TrackFilterContext()) }
        #expect(stableIds(matched) == ["nil"])
    }

    @Test("year 按专辑年代命中")
    func yearUsesAlbumDecade() {
        let tracks = [makeTrack("a", albumId: 1), makeTrack("b", albumId: 2)]
        let context = TrackFilterContext(albumYearsById: [1: 2026, 2: 2019])
        let filter = makeFilter(.year, .decade("2020s"))
        let matched = tracks.filter { TrackFiltering.matches($0, filter: filter, context: context) }
        #expect(stableIds(matched) == ["a"])
    }

    @Test("年代分桶边界 1959/1960/2020/2026/非法年份")
    func decadeBucketBoundaries() {
        #expect(SmartPlaylistStore.decadeKey(ofYear: 1959) == "1950s")
        #expect(SmartPlaylistStore.decadeKey(ofYear: 1960) == "1960s")
        #expect(SmartPlaylistStore.decadeKey(ofYear: 2020) == "2020s")
        #expect(SmartPlaylistStore.decadeKey(ofYear: 2026) == "2020s")
        #expect(SmartPlaylistStore.decadeKey(ofYear: nil) == "unknown")
        #expect(SmartPlaylistStore.decadeKey(ofYear: 0) == "unknown")
        #expect(SmartPlaylistStore.decadeKey(ofYear: 99999) == "unknown")
    }

    @Test("year 专辑缺失或非法年份命中 unknown")
    func yearMissingAlbumIsUnknown() {
        let tracks = [makeTrack("a", albumId: 1), makeTrack("invalid", albumId: 2), makeTrack("noalbum")]
        let context = TrackFilterContext(albumYearsById: [1: 2020, 2: 99999])
        let filter = makeFilter(.year, .unknown)
        let matched = tracks.filter { TrackFiltering.matches($0, filter: filter, context: context) }
        #expect(stableIds(matched) == ["invalid", "noalbum"])
    }

    @Test("playCount 桶边界 0/1/9/10/49/50")
    func playCountBucketBoundaries() {
        let tracks = ["p0", "p1", "p9", "p10", "p49", "p50"].map { makeTrack($0) }
        let context = TrackFilterContext(playCountsByStableId: [
            "p1": 1, "p9": 9, "p10": 10, "p49": 49, "p50": 50,
        ])

        let never = makeFilter(.playCount, .playCountNever)
        #expect(stableIds(tracks.filter { TrackFiltering.matches($0, filter: never, context: context) }) == ["p0"])

        let atLeast1 = makeFilter(.playCount, .playCountAtLeast(1))
        #expect(stableIds(tracks.filter { TrackFiltering.matches($0, filter: atLeast1, context: context) })
            == ["p1", "p9", "p10", "p49", "p50"])

        let atLeast10 = makeFilter(.playCount, .playCountAtLeast(10))
        #expect(stableIds(tracks.filter { TrackFiltering.matches($0, filter: atLeast10, context: context) })
            == ["p10", "p49", "p50"])

        let atLeast50 = makeFilter(.playCount, .playCountAtLeast(50))
        #expect(stableIds(tracks.filter { TrackFiltering.matches($0, filter: atLeast50, context: context) }) == ["p50"])
    }

    @Test("playCount 缺记录按 0 处理")
    func playCountMissingRecordIsZero() {
        let tracks = [makeTrack("missing"), makeTrack("played")]
        let context = TrackFilterContext(playCountsByStableId: ["played": 3])
        let never = makeFilter(.playCount, .playCountNever)
        #expect(stableIds(tracks.filter { TrackFiltering.matches($0, filter: never, context: context) }) == ["missing"])
    }

    // MARK: - 持久化

    @Test("storageValue 往返（含 unknown / >=10）")
    func storageValueRoundTrip() {
        let cases: [TrackFilter] = [
            makeFilter(.format, .format("flac")),
            makeFilter(.format, .unknown),
            makeFilter(.sampleRate, .sampleRate(44100)),
            makeFilter(.sampleRate, .unknown),
            makeFilter(.year, .decade("2020s")),
            makeFilter(.year, .unknown),
            makeFilter(.playCount, .playCountNever),
            makeFilter(.playCount, .playCountAtLeast(10)),
        ]
        for filter in cases {
            let parsed = TrackFilter(storageValue: filter.storageValue)
            #expect(parsed == filter, "roundtrip failed for \(filter.storageValue)")
        }
        #expect(TrackFilter(storageValue: "sampleRate:44100")?.field == .sampleRate)
        #expect(TrackFilter(storageValue: "playCount:>=10")?.value == .playCountAtLeast(10))
        #expect(TrackFilter(storageValue: "year:2020s")?.value == .decade("2020s"))
        #expect(TrackFilter(storageValue: "decade:2020s")?.value == .decade("2020s"))
        #expect(TrackFilter(storageValue: "year:2018")?.value == .decade("2010s"))
        #expect(TrackFilter(storageValue: "year:1900s") == nil)
        #expect(TrackFilter(storageValue: "bogus") == nil)
    }

    // MARK: - 选项

    @Test("options 只列存在值、数值降序、未知最末")
    func optionsOrderingAndExistence() {
        let tracks = [
            makeTrack("a", sampleRate: 44100),
            makeTrack("b", sampleRate: 96000),
            makeTrack("c", sampleRate: 44100),
            makeTrack("d"),
        ]
        let options = TrackFiltering.options(field: .sampleRate, tracks: tracks, context: TrackFilterContext())
        #expect(options.map(\.value) == [.sampleRate(96000), .sampleRate(44100), .unknown])
        #expect(options.map(\.count) == [1, 2, 1])

        let years = TrackFiltering.options(
            field: .year,
            tracks: [makeTrack("x", albumId: 1), makeTrack("y", albumId: 2), makeTrack("z")],
            context: TrackFilterContext(albumYearsById: [1: 2020, 2: 1998])
        )
        #expect(years.map(\.value) == [.decade("2020s"), .decade("1990s"), .unknown])
    }

    @Test("年代选项：只列非空桶、由新到旧、unknown 最末")
    func decadeOptionsOrderAndCounts() {
        let tracks = [
            makeTrack("a", albumId: 1), makeTrack("b", albumId: 2),
            makeTrack("c", albumId: 3), makeTrack("d", albumId: 4),
            makeTrack("n1"), makeTrack("n2"),
        ]
        let context = TrackFilterContext(albumYearsById: [1: 1958, 2: 1995, 3: 1998, 4: 2024])
        let options = TrackFiltering.options(field: .year, tracks: tracks, context: context)
        #expect(options.map(\.value) == [.decade("2020s"), .decade("1990s"), .decade("1950s"), .unknown])
        #expect(options.map(\.count) == [1, 2, 1, 2])
    }

    @Test("playCount 选项固定桶序且只列非空桶")
    func playCountOptionsFixedBuckets() {
        let tracks = ["p0", "p2", "p12", "p60"].map { makeTrack($0) }
        let context = TrackFilterContext(playCountsByStableId: ["p2": 2, "p12": 12, "p60": 60])
        let options = TrackFiltering.options(field: .playCount, tracks: tracks, context: context)
        #expect(options.map(\.value) == [
            .playCountNever,
            .playCountAtLeast(1),
            .playCountAtLeast(10),
            .playCountAtLeast(50),
        ])
        #expect(options.map(\.count) == [1, 3, 2, 1])
    }

    // MARK: - 先筛后排

    @Test("先筛后排组合稳定（未知仍排末尾）")
    func filterThenSortIsStable() {
        let tracks = [
            makeTrack("flac-old", albumId: 1, path: "/tmp/a.flac"),
            makeTrack("mp3-new", albumId: 2, path: "/tmp/b.mp3"),
            makeTrack("flac-unknown", path: "/tmp/c.flac"),
            makeTrack("flac-new", albumId: 2, path: "/tmp/d.FLAC"),
        ]
        let filter = makeFilter(.format, .format("FLAC"))
        let context = TrackFilterContext(albumYearsById: [1: 1999, 2: 2020])
        let spec = TrackSortSpec(field: .year, direction: .descending)

        func pipeline() -> [String] {
            let visible = TrackFiltering.filtered(tracks, filter: filter, context: context)
            return TrackSorting.sorted(visible, by: spec, context: TrackSortContext(albumYearsById: context.albumYearsById))
                .map(\.stableId)
        }

        #expect(pipeline() == ["flac-new", "flac-old", "flac-unknown"])
        #expect(pipeline() == pipeline())
    }

    @Test("先筛后排：年代筛选 + 播放次数排序")
    func decadeFilterThenPlayCountSort() {
        let tracks = [
            makeTrack("a20", albumId: 1),
            makeTrack("c90", albumId: 3),
            makeTrack("b20", albumId: 2),
            makeTrack("noalbum"),
        ]
        let context = TrackFilterContext(
            albumYearsById: [1: 2021, 2: 2026, 3: 1994],
            playCountsByStableId: ["a20": 2, "b20": 9, "c90": 100]
        )
        let filter = makeFilter(.year, .decade("2020s"))
        let spec = TrackSortSpec(field: .playCount, direction: .descending)
        let visible = TrackFiltering.filtered(tracks, filter: filter, context: context)
        let sorted = TrackSorting.sorted(
            visible,
            by: spec,
            context: TrackSortContext(playCountsByStableId: context.playCountsByStableId)
        ).map(\.stableId)
        #expect(sorted == ["b20", "a20"])
    }
}
