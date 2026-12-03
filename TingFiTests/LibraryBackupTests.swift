//
//  LibraryBackupTests.swift
//  TingFiTests
//
//  B10 曲库备份（v1 单文件 JSON）的纯逻辑防回归：
//    · 空库 / 无歌单 / 收藏 / 相对与绝对路径 / 排序稳定 / schemaVersion
//    · 歌单条目顺序与 title/artist 快照
//    · 敏感字段（token / 密码 / 同步密钥 / 设备标识 / 书签）不出现在导出结果
//    · 固定 exportedAt 时重复编码字节级一致
//

import Foundation
import Testing

@testable import TingFi

struct LibraryBackupTests {
    // MARK: - 基本形状

    @Test("空库导出：计数为 0、数组为空、schemaVersion = 2")
    func emptyLibrary() {
        let backup = LibraryBackupBuilder.build(
            source: makeSource(tracks: [], playlists: []),
            exportedAt: fixedDate
        )

        #expect(backup.schemaVersion == 2)
        #expect(backup.trackCount == 0)
        #expect(backup.playlistCount == 0)
        #expect(backup.tracks.isEmpty)
        #expect(backup.playlists.isEmpty)
        #expect(!backup.notes.isEmpty)
        #expect(backup.exportedAt == "2026-12-01T00:00:00Z")
    }

    @Test("无歌单但有曲目：曲目按 stableId 稳定排序")
    func tracksSortedByStableId() {
        let backup = LibraryBackupBuilder.build(
            source: makeSource(
                tracks: [
                    makeTrack(stableId: "s-b", title: "B"),
                    makeTrack(stableId: "s-a", title: "A"),
                ],
                playlists: []
            ),
            exportedAt: fixedDate
        )

        #expect(backup.tracks.map(\.stableId) == ["s-a", "s-b"])
        #expect(backup.trackCount == 2)
        #expect(backup.playlistCount == 0)
    }

    @Test("收藏、专辑与艺人字段随曲目导出")
    func favoriteAndAlbumMetadata() {
        let album = Album(id: 7, artistId: 3, title: "Album X", year: 1999, albumArtist: "Various")
        let track = makeTrack(stableId: "s-1", albumId: 7, fileSize: 4_000_000, durationMs: 200_000)
        let source = makeSource(
            tracks: [track],
            albums: [album],
            artistDisplayNames: ["s-1": "Artist Y"],
            favorites: ["s-1"],
            playlists: []
        )

        let backup = LibraryBackupBuilder.build(source: source, exportedAt: fixedDate)
        let exported = backup.tracks[0]

        #expect(exported.favorite)
        #expect(exported.artist == "Artist Y")
        #expect(exported.album == "Album X")
        #expect(exported.albumArtist == "Various")
        #expect(exported.year == 1999)
        #expect(exported.format == "flac")
        #expect(exported.bitrateKbps == 160)
    }

    @Test("相对路径原样保留，曲库外绝对路径保持绝对")
    func pathShapePreserved() {
        let relative = makeTrack(stableId: "s-rel", path: "Artist/Album/01 Song.flac")
        let absolute = makeTrack(stableId: "s-abs", path: "/Volumes/External/Album/02 Song.mp3")
        let backup = LibraryBackupBuilder.build(
            source: makeSource(tracks: [absolute, relative], playlists: []),
            exportedAt: fixedDate
        )

        let paths = Dictionary(uniqueKeysWithValues: backup.tracks.map { ($0.stableId, $0.path) })
        #expect(paths["s-rel"] == "Artist/Album/01 Song.flac")
        #expect(paths["s-abs"] == "/Volumes/External/Album/02 Song.mp3")
    }

    // MARK: - 歌单

    @Test("歌单按创建顺序导出，条目按 position 排序")
    func playlistsAndItemsOrdered() {
        let later = makePlaylist(id: 2, title: "Later", createdAt: 200)
        let earlier = makePlaylist(id: 1, title: "Earlier", createdAt: 100)
        let tracks = [makeTrack(stableId: "s-a", title: "A"), makeTrack(stableId: "s-b", title: "B")]
        let source = makeSource(
            tracks: tracks,
            artistDisplayNames: ["s-a": "Artist A", "s-b": "Artist B"],
            playlists: [later, earlier],
            playlistItems: [
                1: [
                    PlaylistItem(playlistId: 1, position: 1, trackStableId: "s-b"),
                    PlaylistItem(playlistId: 1, position: 0, trackStableId: "s-a"),
                ],
                2: [PlaylistItem(playlistId: 2, position: 0, trackStableId: "s-a")],
            ]
        )

        let backup = LibraryBackupBuilder.build(source: source, exportedAt: fixedDate)

        #expect(backup.playlists.map(\.name) == ["Earlier", "Later"])
        #expect(backup.playlists[0].kind == .manual)
        #expect(backup.playlists[0].items.map(\.stableId) == ["s-a", "s-b"])
        #expect(backup.playlists[0].items[0].title == "A")
        #expect(backup.playlists[0].items[0].artist == "Artist A")
        #expect(backup.playlistCount == 2)
    }

    @Test("歌单里的孤儿条目仍导出 stableId，快照字段为空")
    func orphanPlaylistItem() {
        let playlist = makePlaylist(id: 1, title: "Mix", createdAt: 1)
        let source = makeSource(
            tracks: [],
            playlists: [playlist],
            playlistItems: [1: [PlaylistItem(playlistId: 1, position: 0, trackStableId: "missing")]]
        )

        let backup = LibraryBackupBuilder.build(source: source, exportedAt: fixedDate)

        #expect(backup.playlists[0].items.count == 1)
        #expect(backup.playlists[0].items[0].stableId == "missing")
        #expect(backup.playlists[0].items[0].title == nil)
        #expect(backup.playlists[0].items[0].artist == nil)
    }

    // MARK: - 设置与敏感字段

    @Test("设置只含安全子集，不含凭据/设备标识/书签")
    func settingsWhitelistOnly() throws {
        let backup = LibraryBackupBuilder.build(
            source: makeSource(tracks: [makeTrack(stableId: "s-1")], playlists: [], settings: makeSettings()),
            exportedAt: fixedDate
        )
        let data = try LibraryBackupCodec.encode(backup)
        let text = try #require(String(data: data, encoding: .utf8))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let settings = try #require(object["settings"] as? [String: Any])

        #expect(Set(settings.keys) == expectedSettingsKeys)
        for forbidden in ["aria2", "token", "password", "secret", "deviceId", "bookmark"] {
            #expect(!text.localizedCaseInsensitiveContains(forbidden))
        }
        #expect(settings["eqPreset"] as? String == "custom")
        #expect(settings["playbackOrder"] as? String == "shuffle")
    }

    // MARK: - 编码稳定性

    @Test("固定 exportedAt 时重复编码字节级一致")
    func encodingIsDeterministic() throws {
        let source = makeSource(
            tracks: [
                makeTrack(stableId: "s-b", title: "B"),
                makeTrack(stableId: "s-a", title: "A"),
            ],
            playlists: [makePlaylist(id: 1, title: "Mix", createdAt: 1)]
        )
        let first = try LibraryBackupCodec.encode(
            LibraryBackupBuilder.build(source: source, exportedAt: fixedDate)
        )
        let second = try LibraryBackupCodec.encode(
            LibraryBackupBuilder.build(source: source, exportedAt: fixedDate)
        )

        #expect(first == second)
    }

    @Test("exportedAt 为可解析的 ISO8601 UTC 时间")
    func exportedAtIsISO8601() throws {
        let backup = LibraryBackupBuilder.build(
            source: makeSource(tracks: [], playlists: []),
            exportedAt: fixedDate
        )
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        #expect(formatter.date(from: backup.exportedAt) == fixedDate)
    }

    // MARK: - Fixtures

    private var fixedDate: Date {
        Date(timeIntervalSince1970: 1_796_083_200)
    }

    private var expectedSettingsKeys: Set<String> {
        [
            "playbackOrder", "volume", "muted", "eqEnabled", "eqPreset",
            "lyricFontSize", "lyricShowTranslation", "lyricShowRoman",
            "lyricOffset", "lyricOffsetsByRoute", "visualizerEnabled",
        ]
    }

    private func makeSettings() -> LibraryBackupSettings {
        LibraryBackupSettings(
            playbackOrder: "shuffle",
            volume: 0.42,
            muted: false,
            eqEnabled: true,
            eqPreset: "custom",
            lyricFontSize: 17,
            lyricShowTranslation: true,
            lyricShowRoman: false,
            lyricOffset: 0.25,
            lyricOffsetsByRoute: ["carplay": 0.5],
            visualizerEnabled: true
        )
    }

    private func makeSource(
        tracks: [Track],
        albums: [Album] = [],
        artistDisplayNames: [String: String] = [:],
        favorites: Set<String> = [],
        playlists: [Playlist],
        playlistItems: [Int64: [PlaylistItem]] = [:],
        settings: LibraryBackupSettings? = nil
    ) -> LibraryBackupSource {
        LibraryBackupSource(
            tracks: tracks,
            albums: albums,
            artistDisplayNames: artistDisplayNames,
            favoriteStableIds: favorites,
            playlists: playlists,
            playlistItemsByPlaylistID: playlistItems,
            settings: settings ?? makeSettings(),
            appVersion: "9.9.9",
            libraryRoot: "/tmp/Library"
        )
    }

    private func makeTrack(
        stableId: String,
        title: String = "Title",
        path: String = "Artist/Album/01 Song.flac",
        albumId: Int64? = nil,
        fileSize: Int64? = nil,
        durationMs: Int? = nil
    ) -> Track {
        Track(
            id: nil,
            stableId: stableId,
            albumId: albumId,
            artistId: nil,
            title: title,
            genre: nil,
            trackNo: 1,
            discNo: 1,
            durationMs: durationMs,
            sampleRate: 44_100,
            bitDepth: 16,
            channels: 2,
            path: path,
            fileSize: fileSize,
            modificationDate: nil,
            contentHash: "hash-\(stableId)",
            replaygainTrackGain: nil,
            replaygainAlbumGain: nil,
            replaygainTrackPeak: nil,
            replaygainAlbumPeak: nil,
            hasEmbeddedArt: false,
            replaygainSource: nil,
            replaygainAnalysisState: nil,
            replaygainAnalyzedAt: nil,
            replaygainAlbumAnalysisAt: nil
        )
    }

    private func makePlaylist(id: Int64, title: String, createdAt: Int64) -> Playlist {
        Playlist(
            id: id,
            slug: "playlist-\(id)",
            title: title,
            createdAt: createdAt,
            updatedAt: createdAt,
            lastPlayedAt: 0,
            customCoverImagePath: nil
        )
    }
}
