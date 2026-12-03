//
//  LibraryBackupE2ETests.swift
//  TingFiTests
//
//  P1-B10 端到端：真实磁盘 JSON 文件 ↔ 两个独立文件型数据库。
//  覆盖 builder → codec → 落盘 → import 的完整链路，以及重复导入 / 损坏文件 /
//  版本过新 / 文件缺失等降级路径；另测导出服务的写文件胶水。
//

import Foundation
import GRDB
import Testing

@testable import TingFi

@Suite(.serialized)
struct LibraryBackupE2ETests {
    private let fixedDate = Date(timeIntervalSince1970: 1_764_000_000)

    private func makeEnvironment() throws -> BackupE2EEnvironment {
        try BackupE2EEnvironment()
    }

    // MARK: - 端到端

    @Test("文件级端到端：导出 JSON 导入新库，曲目/收藏/歌单顺序/规则/历史一致")
    func endToEndRoundTrip() throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }

        let source = try environment.makeSourceLibrary()
        let (archive, fileURL) = try environment.exportArchive(from: source, date: fixedDate)

        #expect(archive.trackCount == 3)
        #expect(archive.playlistCount == 2)
        #expect(archive.favorites == ["s-1"])
        #expect(archive.settings == environment.expectedSettings)

        // 落盘内容可原样解码（编码 → 文件 → 解码）。
        let data = try Data(contentsOf: fileURL)
        #expect(try LibraryBackupCodec.decode(data) == archive)

        let target = try environment.makeEmptyDatabase(named: "target.sqlite")
        let summary = try LibraryBackupImportService.importArchive(
            from: fileURL,
            into: target,
            now: fixedDate,
            autoSnapshotDirectory: environment.autoSnapshotDirectory
        )

        #expect(summary.createdTracks == 3)
        #expect(summary.updatedTracks == 0)
        #expect(summary.createdPlaylists == 2)
        #expect(summary.missingFiles == 3)
        #expect(summary.autoBackupFileName != nil)

        let tracks = try target.getAllTracks()
        #expect(tracks.count == 3)
        let byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.stableId, $0) })

        let songA = try #require(byID["s-1"])
        #expect(songA.title == "Song A")
        #expect(songA.genre == "Rock")
        #expect(songA.trackNo == 1)
        #expect(songA.durationMs == 189_000)
        #expect(songA.contentHash == "hash-s-1")
        #expect(LibraryRoot.storedPath(forAbsolutePath: songA.path) == "Library/a.flac")
        #expect(songA.isOffline == true)

        let songC = try #require(byID["s-3"])
        #expect(songC.title == "Song C")
        #expect(songC.path == environment.absoluteTrackPath)

        // 收藏只增不删。
        #expect(try Set(target.getFavorites()) == ["s-1"])

        // 专辑 / 艺人按名称合并，不重复建。
        let albums = try target.getAllAlbums()
        #expect(albums.count == 2)
        #expect(Set(albums.map(\.title)) == ["First Album", "Second Album"])
        let artistsByID = Dictionary(uniqueKeysWithValues: try target.getAllArtists().compactMap { artist in
            artist.id.map { ($0, artist.name) }
        })
        #expect(artistsByID[try #require(songA.artistId)] == "Alpha Artist")
        #expect(artistsByID[try #require(byID["s-2"]?.artistId)] == "Alpha Artist")
        #expect(artistsByID[try #require(songC.artistId)] == "Beta Artist")

        // 歌单条目按 position 排序后导入。
        let playlists = try target.getAllPlaylists()
        #expect(playlists.count == 2)
        for expected in environment.expectedPlaylistOrder {
            let playlist = try #require(playlists.first { $0.title == expected.name })
            let items = try target.getPlaylistItems(playlistId: try #require(playlist.id))
            #expect(items.map(\.trackStableId) == expected.items)
        }

        // 智能歌单规则写入默认规则库（只增）。
        #expect(summary.addedRules == 1)
        let storedRules = SmartPlaylistRuleStore.load(from: SmartPlaylistRuleStore.defaultURL())
        #expect(storedRules.contains { $0.name == environment.expectedRuleName })

        // 播放历史按 (stableId, playedAt) 导入。
        #expect(summary.addedHistory == 2)
        let history = try target.read { db in
            try PlayHistoryEntry.order(Column("played_at")).fetchAll(db)
        }
        #expect(history.count == 2)
        #expect(history.map(\.playedAt) == [1_700_000_000, 1_700_000_100])
    }

    @Test("回归：导入后曲目艺名可读，再次导出不丢艺名")
    func importPreservesArtistNames() throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }

        let source = try environment.makeSourceLibrary()
        let (archive, fileURL) = try environment.exportArchive(from: source, date: fixedDate)
        #expect(archive.tracks.first { $0.stableId == "s-1" }?.artist == "Alpha Artist")

        let target = try environment.makeEmptyDatabase(named: "target-artist.sqlite")
        _ = try LibraryBackupImportService.importArchive(
            from: fileURL,
            into: target,
            now: fixedDate,
            autoSnapshotDirectory: environment.autoSnapshotDirectory
        )

        // 艺名列读取走 track_artist 关系表：导入时必须写入。
        let names = try target.getArtistDisplayNames(forTrackStableIds: ["s-1", "s-2", "s-3"])
        #expect(names["s-1"] == "Alpha Artist")
        #expect(names["s-2"] == "Alpha Artist")
        #expect(names["s-3"] == "Beta Artist")

        // 再次导出：导出的 track.artist 不为空，不因导入丢艺名。
        let (reExported, _) = try environment.exportArchive(from: target, date: fixedDate)
        let reExportedByID = Dictionary(uniqueKeysWithValues: reExported.tracks.map { ($0.stableId, $0) })
        #expect(reExportedByID["s-1"]?.artist == "Alpha Artist")
        #expect(reExportedByID["s-2"]?.artist == "Alpha Artist")
        #expect(reExportedByID["s-3"]?.artist == "Beta Artist")
    }

    @Test("回归：归档曲目无艺人时不清空目标库既有艺人关系")
    func importWithoutArtistKeepsExistingRelations() throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }

        let source = try environment.makeSourceLibrary()
        let (archive, _) = try environment.exportArchive(from: source, date: fixedDate)
        var stripped = archive
        stripped.tracks = archive.tracks.map { track in
            var copy = track
            copy.artist = nil
            return copy
        }
        let strippedURL = environment.directory.appendingPathComponent("no-artist.json")
        try LibraryBackupCodec.encode(stripped).write(to: strippedURL)

        let target = try environment.makeEmptyDatabase(named: "target-keep-artist.sqlite")
        let localArtist = try target.upsertArtist(name: "Local Artist")
        try target.setTrackArtists(
            trackStableId: "s-1",
            artistIds: [try #require(localArtist.id)]
        )

        _ = try LibraryBackupImportService.importArchive(
            from: strippedURL,
            into: target,
            now: fixedDate,
            autoSnapshotDirectory: environment.autoSnapshotDirectory
        )

        let names = try target.getArtistDisplayNames(forTrackStableIds: ["s-1"])
        #expect(names["s-1"] == "Local Artist")
    }

    @Test("重复导入同一文件：不重复建曲目，同名歌单建副本，曲目数不变")
    func duplicateImportIsIdempotentForTracks() throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }

        let source = try environment.makeSourceLibrary()
        let (_, fileURL) = try environment.exportArchive(from: source, date: fixedDate)
        let target = try environment.makeEmptyDatabase(named: "target-dup.sqlite")

        _ = try LibraryBackupImportService.importArchive(
            from: fileURL,
            into: target,
            now: fixedDate,
            autoSnapshotDirectory: environment.autoSnapshotDirectory
        )
        #expect(try target.getAllTracks().count == 3)

        let second = try LibraryBackupImportService.importArchive(
            from: fileURL,
            into: target,
            now: fixedDate,
            autoSnapshotDirectory: environment.autoSnapshotDirectory
        )

        #expect(second.createdTracks == 0)
        #expect(second.updatedTracks == 3)
        #expect(second.copiedPlaylists == 2)
        #expect(try target.getAllTracks().count == 3)
        #expect(try target.getAllPlaylists().count == 4)
        #expect(second.addedHistory == 0)
        #expect(second.addedFavorites == 0)
        #expect(second.addedRules == 0)
    }

    @Test("截断/非法 JSON：抛错且目标库曲目数不变")
    func truncatedJSONThrowsWithoutTouchingLibrary() throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }

        let source = try environment.makeSourceLibrary()
        let (_, fileURL) = try environment.exportArchive(from: source, date: fixedDate)
        let target = try environment.makeEmptyDatabase(named: "target-bad-json.sqlite")
        _ = try LibraryBackupImportService.importArchive(
            from: fileURL,
            into: target,
            now: fixedDate,
            autoSnapshotDirectory: environment.autoSnapshotDirectory
        )
        let before = try target.getAllTracks().count
        #expect(before == 3)

        let brokenURL = environment.directory.appendingPathComponent("broken.json")
        let data = try Data(contentsOf: fileURL)
        try data.prefix(data.count / 2).write(to: brokenURL, options: .atomic)

        #expect(throws: LibraryBackupImportError.self) {
            _ = try LibraryBackupImportService.importArchive(
                from: brokenURL,
                into: target,
                now: fixedDate,
                autoSnapshotDirectory: environment.autoSnapshotDirectory
            )
        }
        #expect(try target.getAllTracks().count == before)
    }

    @Test("schemaVersion 高于当前：抛 schemaTooNew，不导入")
    func schemaTooNewRejects() throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }

        let source = try environment.makeSourceLibrary()
        var (archive, _) = try environment.exportArchive(from: source, date: fixedDate)
        archive.schemaVersion = LibraryBackupFormat.currentVersion + 1
        let tooNewURL = environment.directory.appendingPathComponent("too-new.json")
        try LibraryBackupCodec.encode(archive).write(to: tooNewURL, options: .atomic)

        let target = try environment.makeEmptyDatabase(named: "target-too-new.sqlite")
        do {
            _ = try LibraryBackupImportService.importArchive(
                from: tooNewURL,
                into: target,
                now: fixedDate,
                autoSnapshotDirectory: environment.autoSnapshotDirectory
            )
            Issue.record("schemaVersion 过新时应拒绝导入")
        } catch let error as LibraryBackupImportError {
            guard case let .schemaTooNew(found, supported) = error else {
                Issue.record("期望 schemaTooNew，实际 \(error)")
                return
            }
            #expect(found == LibraryBackupFormat.currentVersion + 1)
            #expect(supported == LibraryBackupFormat.currentVersion)
        }
        #expect(try target.getAllTracks().isEmpty)
    }

    @Test("文件不存在：抛错不崩，目标库不变")
    func missingFileThrows() throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }

        let target = try environment.makeEmptyDatabase(named: "target-missing.sqlite")
        let missingURL = environment.directory.appendingPathComponent("nope.json")

        #expect(throws: LibraryBackupImportError.self) {
            _ = try LibraryBackupImportService.importArchive(
                from: missingURL,
                into: target,
                now: fixedDate,
                autoSnapshotDirectory: environment.autoSnapshotDirectory
            )
        }
        #expect(try target.getAllTracks().isEmpty)
    }

    // MARK: - 导出服务胶水

    @Test("导出服务：写文件、summary 与文件计数一致、设置不含凭据")
    @MainActor
    func exportServiceWritesDecodableFile() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }

        let url = environment.directory.appendingPathComponent("export.json")
        let summary = try await LibraryBackupExportService.export(
            to: url,
            includePlayHistory: true,
            exportedAt: fixedDate
        )

        #expect(FileManager.default.fileExists(atPath: url.path))
        let data = try Data(contentsOf: url)
        let archive = try LibraryBackupCodec.decode(data)

        #expect(summary.fileName == url.lastPathComponent)
        #expect(summary.byteCount == data.count)
        #expect(summary.trackCount == archive.trackCount)
        #expect(summary.playlistCount == archive.playlistCount)
        #expect(archive.schemaVersion == LibraryBackupFormat.currentVersion)

        // 设置白名单只含播放 / 音量 / EQ / 歌词偏好；不得出现凭据 / 书签 / 设备标识。
        let raw = try #require(String(data: data, encoding: .utf8))
        let lowercased = raw.lowercased()
        for forbidden in ["\"token\"", "\"password\"", "\"credential\"", "\"apikey\"",
                          "\"bookmark\"", "\"deviceid\"", "\"device_id\"", "\"serial\"",
                          "\"sync_key\"", "\"secret\""] {
            #expect(!lowercased.contains(forbidden), "备份文件不应包含 \(forbidden)")
        }
        #expect(!archive.settings.playbackOrder.isEmpty)
    }
}

// MARK: - Fixtures

private struct BackupE2EEnvironment {
    let directory: URL
    let autoSnapshotDirectory: URL
    let absoluteTrackPath: String

    let expectedSettings = LibraryBackupSettings(
        playbackOrder: "shuffle",
        volume: 0.42,
        muted: true,
        eqEnabled: true,
        eqPreset: "rock",
        lyricFontSize: 20,
        lyricShowTranslation: true,
        lyricShowRoman: false,
        lyricOffset: 0.5,
        lyricOffsetsByRoute: ["default": 0.25],
        visualizerEnabled: true
    )
    let expectedRuleName: String
    let expectedPlaylistOrder: [(name: String, items: [String])] = [
        ("Morning", ["s-2", "s-1"]),
        ("Night", ["s-3", "s-2", "s-1"]),
    ]

    init() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tingfi-b10-e2e", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        directory = root
        autoSnapshotDirectory = root.appendingPathComponent("snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: autoSnapshotDirectory, withIntermediateDirectories: true)
        absoluteTrackPath = root.appendingPathComponent("absolute/c.flac").path
        expectedRuleName = "E2E Rule \(UUID().uuidString.prefix(8))"
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: directory)
    }

    func makeEmptyDatabase(named name: String) throws -> DatabaseManager {
        let manager = DatabaseManager(dbWriter: try DatabaseQueue(path: directory.appendingPathComponent(name).path))
        try manager.createTables()
        return manager
    }

    func makeSourceLibrary() throws -> DatabaseManager {
        let database = try makeEmptyDatabase(named: "source.sqlite")

        let alpha = try database.upsertArtist(name: "Alpha Artist")
        let beta = try database.upsertArtist(name: "Beta Artist")
        let firstAlbum = try database.upsertAlbum(
            title: "First Album",
            artistId: alpha.id,
            year: 2001,
            albumArtist: "Alpha Artist"
        )
        let secondAlbum = try database.upsertAlbum(
            title: "Second Album",
            artistId: beta.id,
            year: 2019,
            albumArtist: "Beta Artist"
        )

        let tracks = [
            makeTrack(
                stableId: "s-1",
                title: "Song A",
                genre: "Rock",
                trackNo: 1,
                albumId: firstAlbum.id,
                artistId: alpha.id,
                path: "Library/a.flac",
                contentHash: "hash-s-1"
            ),
            makeTrack(
                stableId: "s-2",
                title: "Song B",
                genre: "Jazz",
                trackNo: 2,
                albumId: firstAlbum.id,
                artistId: alpha.id,
                path: "Library/b.flac",
                contentHash: "hash-s-2"
            ),
            makeTrack(
                stableId: "s-3",
                title: "Song C",
                genre: nil,
                trackNo: 1,
                albumId: secondAlbum.id,
                artistId: beta.id,
                path: absoluteTrackPath,
                contentHash: "hash-s-3",
                isOffline: true
            ),
        ]
        for track in tracks {
            try database.upsertTrack(track)
        }
        try database.setTrackArtists(trackStableId: "s-1", artistIds: [try #require(alpha.id)])
        try database.setTrackArtists(trackStableId: "s-2", artistIds: [try #require(alpha.id)])
        try database.setTrackArtists(trackStableId: "s-3", artistIds: [try #require(beta.id)])

        try database.addToFavorites(trackStableId: "s-1")

        let morning = try database.createPlaylist(title: "Morning")
        let night = try database.createPlaylist(title: "Night")
        let morningID = try #require(morning.id)
        let nightID = try #require(night.id)
        // 故意按非字母顺序添加，验证导入后条目顺序 = position 顺序。
        try database.addToPlaylist(playlistId: morningID, trackStableId: "s-2")
        try database.addToPlaylist(playlistId: morningID, trackStableId: "s-1")
        try database.addToPlaylist(playlistId: nightID, trackStableId: "s-3")
        try database.addToPlaylist(playlistId: nightID, trackStableId: "s-2")
        try database.addToPlaylist(playlistId: nightID, trackStableId: "s-1")

        try database.write { db in
            try PlayHistoryEntry(trackStableId: "s-1", playedAt: 1_700_000_000, playDurationMs: 60_000).insert(db)
            try PlayHistoryEntry(trackStableId: "s-2", playedAt: 1_700_000_100, playDurationMs: 30_000).insert(db)
        }
        return database
    }

    func exportArchive(from database: DatabaseManager, date: Date) throws -> (LibraryBackup, URL) {
        let tracks = try database.getAllTracks()
        let albums = try database.getAllAlbums()
        let favorites = Set(try database.getFavorites())
        let artistNames = try database.getArtistDisplayNames(forTrackStableIds: tracks.map(\.stableId))
        let playlists = try database.getAllPlaylists()
        var itemsByPlaylist: [Int64: [PlaylistItem]] = [:]
        for playlist in playlists {
            let id = try #require(playlist.id)
            itemsByPlaylist[id] = try database.getPlaylistItems(playlistId: id)
        }
        let history = try database.read { db in
            try PlayHistoryEntry.order(Column("played_at")).fetchAll(db)
        }

        let source = LibraryBackupSource(
            tracks: tracks,
            albums: albums,
            artistDisplayNames: artistNames,
            favoriteStableIds: favorites,
            playlists: playlists,
            playlistItemsByPlaylistID: itemsByPlaylist,
            settings: expectedSettings,
            appVersion: "test",
            libraryRoot: directory.path,
            smartPlaylistRules: [
                SmartPlaylistRule(
                    name: expectedRuleName,
                    matchMode: .any,
                    conditions: [
                        SmartPlaylistRuleCondition(field: .genre, matchOperator: .isExactly, text: "Rock"),
                    ]
                ),
            ],
            playHistory: history.map {
                LibraryBackupPlayHistory(
                    stableId: $0.trackStableId,
                    playedAt: $0.playedAt,
                    playDurationMs: $0.playDurationMs
                )
            }
        )

        let archive = LibraryBackupBuilder.build(source: source, exportedAt: date)
        let url = directory.appendingPathComponent("library.json")
        try LibraryBackupCodec.encode(archive).write(to: url, options: .atomic)
        return (archive, url)
    }

    // swiftlint:disable:next function_parameter_count
    private func makeTrack(
        stableId: String,
        title: String,
        genre: String?,
        trackNo: Int?,
        albumId: Int64?,
        artistId: Int64?,
        path: String,
        contentHash: String,
        isOffline: Bool? = nil
    ) -> Track {
        Track(
            id: nil,
            stableId: stableId,
            albumId: albumId,
            artistId: artistId,
            title: title,
            genre: genre,
            trackNo: trackNo,
            discNo: 1,
            durationMs: 189_000,
            sampleRate: 44_100,
            bitDepth: 16,
            channels: 2,
            path: path,
            fileSize: 12_345_678,
            modificationDate: nil,
            contentHash: contentHash,
            replaygainTrackGain: -1.5,
            replaygainAlbumGain: -1.2,
            replaygainTrackPeak: 0.98,
            replaygainAlbumPeak: 0.97,
            hasEmbeddedArt: true,
            replaygainSource: "tag",
            replaygainAnalysisState: "done",
            replaygainAnalyzedAt: 1_700_000_000,
            replaygainAlbumAnalysisAt: 1_700_000_001,
            isOffline: isOffline
        )
    }
}
