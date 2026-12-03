//
//  LibraryBackupImportTests.swift
//  TingFiTests
//
//  P1-B10 导入 / 整库备份的防回归：
//    · JSON 编解码往返、v1 旧文件兼容
//    · schemaVersion 高于当前 → 拒绝导入并给原因
//    · stableId 合并：更新元数据且不产生重复
//    · 同名歌单 → 新建副本
//    · SQLite 快照 / 恢复
//

import Foundation
import GRDB
import Testing

@testable import TingFi

struct LibraryBackupImportTests {
    // MARK: - 编解码

    @Test("JSON 往返保持曲目 / 歌单 / 收藏 / 规则 / 历史")
    func jsonRoundTrip() throws {
        let archive = makeArchive(
            tracks: [archiveTrack(stableId: "s-1", title: "Song", favorite: true)],
            playlists: [
                LibraryBackupPlaylist(
                    name: "Mix",
                    kind: .manual,
                    items: [LibraryBackupPlaylistItem(stableId: "s-1", title: "Song", artist: nil)]
                ),
            ],
            favorites: ["s-1"],
            rules: [SmartPlaylistRule(name: "Recent", conditions: [])],
            history: [LibraryBackupPlayHistory(stableId: "s-1", playedAt: 10, playDurationMs: 1_000)]
        )

        let decoded = try LibraryBackupCodec.decode(LibraryBackupCodec.encode(archive))
        #expect(decoded == archive)
        #expect(decoded.schemaVersion == LibraryBackupFormat.currentVersion)
    }

    @Test("v1 旧文件（formatVersion、无新字段）可解码并补默认收藏")
    func legacyV1Decodes() throws {
        let archive = makeArchive(
            tracks: [archiveTrack(stableId: "s-1", title: "Song", favorite: true)],
            favorites: ["s-1"],
            rules: [SmartPlaylistRule(name: "Recent", conditions: [])]
        )
        let data = try LibraryBackupCodec.encode(archive)
        var object = try #require(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        object.removeValue(forKey: "schemaVersion")
        object["formatVersion"] = 1
        object.removeValue(forKey: "favorites")
        object.removeValue(forKey: "smartPlaylistRules")
        object.removeValue(forKey: "playHistory")
        let legacyData = try JSONSerialization.data(withJSONObject: object)

        let decoded = try LibraryBackupCodec.decode(legacyData)
        #expect(decoded.schemaVersion == 1)
        #expect(decoded.favorites == ["s-1"])
        #expect(decoded.smartPlaylistRules.isEmpty)
        #expect(decoded.playHistory == nil)
    }

    @Test("schemaVersion 高于当前：拒绝导入并给出原因")
    func rejectsNewerSchema() throws {
        let archive = makeArchive(schemaVersion: LibraryBackupFormat.currentVersion + 1)
        let url = try writeTemporary(archive)

        do {
            _ = try LibraryBackupImportService.importArchive(
                from: url,
                into: try makeDatabase(),
                autoSnapshotDirectory: temporaryDirectory()
            )
            Issue.record("应当拒绝更高版本")
        } catch let error as LibraryBackupImportError {
            guard case let .schemaTooNew(found, supported) = error else {
                Issue.record("错误类型不对：\(error)")
                return
            }
            #expect(found == LibraryBackupFormat.currentVersion + 1)
            #expect(supported == LibraryBackupFormat.currentVersion)
        }
    }

    // MARK: - 合并

    @Test("stableId 合并：更新元数据、不产生重复曲目")
    func mergesByStableID() throws {
        let database = try makeDatabase()
        try database.upsertTrack(
            track(stableId: "s-1", title: "Old Title", path: "Library/old.flac")
        )

        let archive = makeArchive(tracks: [
            archiveTrack(stableId: "s-1", title: "New Title", favorite: false, path: "Library/old.flac"),
        ])
        _ = try LibraryBackupImportService.importArchive(
            from: try writeTemporary(archive),
            into: database,
            autoSnapshotDirectory: temporaryDirectory()
        )

        let tracks = try database.getAllTracks()
        #expect(tracks.count == 1)
        #expect(tracks.first?.title == "New Title")
        #expect(tracks.first?.isOffline == true)
    }

    @Test("同名歌单冲突：保留原歌单并新建副本")
    func playlistNameConflictCopies() throws {
        let database = try makeDatabase()
        _ = try database.createPlaylist(title: "Road Trip")

        let archive = makeArchive(
            tracks: [archiveTrack(stableId: "s-1", title: "Song")],
            playlists: [
                LibraryBackupPlaylist(
                    name: "Road Trip",
                    kind: .manual,
                    items: [LibraryBackupPlaylistItem(stableId: "s-1", title: "Song", artist: nil)]
                ),
            ]
        )

        let summary = try LibraryBackupImportService.importArchive(
            from: try writeTemporary(archive),
            into: database,
            autoSnapshotDirectory: temporaryDirectory()
        )

        #expect(summary.copiedPlaylists == 1)
        let playlists = try database.getAllPlaylists()
        #expect(playlists.count == 2)
        #expect(playlists.contains { $0.title == "Road Trip" })
        #expect(playlists.contains { $0.title.hasPrefix("Road Trip") && $0.title != "Road Trip" })
    }

    // MARK: - SQLite 备份 / 恢复

    @Test("SQLite 快照保留数据，恢复写回目标库")
    func snapshotAndRestore() throws {
        let source = try makeDatabase()
        try source.upsertTrack(track(stableId: "s-1", title: "Snapshot", path: "Library/a.flac"))
        let directory = temporaryDirectory()
        let backupURL = directory.appendingPathComponent(LibraryBackupDatabaseService.defaultFileName())

        let bytes = try LibraryBackupDatabaseService.snapshot(to: backupURL, database: source)
        #expect(bytes > 0)

        let destination = try makeDatabase()
        try LibraryBackupDatabaseService.restore(from: backupURL, database: destination)
        #expect(try destination.getAllTracks().map(\.stableId) == ["s-1"])
    }

    // MARK: - Fixtures

    private func makeDatabase() throws -> DatabaseManager {
        let manager = DatabaseManager(dbWriter: try DatabaseQueue())
        try manager.createTables()
        return manager
    }

    private func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tingfi-b10-tests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeTemporary(_ archive: LibraryBackup) throws -> URL {
        let url = temporaryDirectory().appendingPathComponent("archive.json")
        try LibraryBackupCodec.encode(archive).write(to: url)
        return url
    }

    private func makeArchive(
        schemaVersion: Int = LibraryBackupFormat.currentVersion,
        tracks: [LibraryBackupTrack] = [],
        playlists: [LibraryBackupPlaylist] = [],
        favorites: [String] = [],
        rules: [SmartPlaylistRule] = [],
        history: [LibraryBackupPlayHistory]? = nil
    ) -> LibraryBackup {
        LibraryBackup(
            schemaVersion: schemaVersion,
            exportedAt: "2026-12-03T00:00:00Z",
            appVersion: "test",
            libraryRoot: "/tmp/library",
            trackCount: tracks.count,
            playlistCount: playlists.count,
            tracks: tracks,
            playlists: playlists,
            favorites: favorites,
            smartPlaylistRules: rules,
            playHistory: history,
            settings: settings()
        )
    }

    private func archiveTrack(
        stableId: String,
        title: String,
        favorite: Bool = false,
        path: String? = nil
    ) -> LibraryBackupTrack {
        LibraryBackupTrack(
            stableId: stableId,
            path: path ?? "Library/\(stableId).flac",
            title: title,
            genre: nil,
            artist: "Artist",
            album: nil,
            albumArtist: nil,
            year: nil,
            trackNumber: nil,
            discNumber: nil,
            durationMs: 1_000,
            format: "flac",
            bitrateKbps: nil,
            sampleRate: nil,
            bitDepth: nil,
            contentHash: "hash-\(stableId)",
            favorite: favorite,
            replayGain: nil
        )
    }

    private func track(stableId: String, title: String, path: String) -> Track {
        Track(
            id: nil,
            stableId: stableId,
            albumId: nil,
            artistId: nil,
            title: title,
            genre: nil,
            trackNo: nil,
            discNo: nil,
            durationMs: 1_000,
            sampleRate: nil,
            bitDepth: nil,
            channels: nil,
            path: path,
            fileSize: nil,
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

    private func settings() -> LibraryBackupSettings {
        LibraryBackupSettings(
            playbackOrder: "sequential",
            volume: 0.5,
            muted: false,
            eqEnabled: false,
            eqPreset: nil,
            lyricFontSize: 16,
            lyricShowTranslation: false,
            lyricShowRoman: false,
            lyricOffset: 0,
            lyricOffsetsByRoute: [:],
            visualizerEnabled: false
        )
    }
}
