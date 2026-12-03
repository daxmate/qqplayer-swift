//
//  LibraryBackupImportService.swift
//  TingFi
//
//  「导入资料库」的合并逻辑（P1-B10，纯同步、调用方放后台任务）。
//
//  合并语义（用户确认弹窗会复述）：
//    · 曲目按 stableId 合并：已存在更新元数据（保留现有文件路径），不存在则新建记录；
//      不复制音频文件，文件缺失的曲目只记入报告（播放入口自然显示为离线）。
//    · 歌单按名称匹配；同名冲突新建副本（后缀来自本地化 key）。
//    · 收藏 / 智能歌单规则只增不删；播放历史按 (stableId, playedAt) 去重。
//    · 导入前先写一份 SQLite 自动快照，失败则中止导入。
//

import Foundation
@preconcurrency import GRDB

enum LibraryBackupImportError: LocalizedError {
    case unreadableFile(String)
    case schemaTooNew(found: Int, supported: Int)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case let .unreadableFile(reason):
            return "library_backup_import_unreadable".localized(with: reason)
        case let .schemaTooNew(found, supported):
            return "library_backup_schema_too_new".localized(with: found, supported)
        case let .writeFailed(reason):
            return "library_backup_import_failed_message".localized(with: reason)
        }
    }
}

struct LibraryBackupImportSummary: Equatable, Sendable {
    var createdTracks: Int
    var updatedTracks: Int
    var missingFiles: Int
    var createdPlaylists: Int
    var copiedPlaylists: Int
    var addedFavorites: Int
    var addedRules: Int
    var addedHistory: Int
    var autoBackupFileName: String?
}

enum LibraryBackupImportService {
    // MARK: - 入口

    static func importArchive(
        from url: URL,
        into database: DatabaseManager = .shared,
        now: Date = Date(),
        autoSnapshotDirectory: URL? = nil
    ) throws -> LibraryBackupImportSummary {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw LibraryBackupImportError.unreadableFile(error.localizedDescription)
        }

        let archive: LibraryBackup
        do {
            archive = try LibraryBackupCodec.decode(data)
        } catch {
            throw LibraryBackupImportError.unreadableFile(error.localizedDescription)
        }

        guard archive.schemaVersion <= LibraryBackupFormat.currentVersion else {
            throw LibraryBackupImportError.schemaTooNew(
                found: archive.schemaVersion,
                supported: LibraryBackupFormat.currentVersion
            )
        }

        // 安全副本：失败直接中止，不留半截导入。
        var autoBackupName: String?
        let snapshotURL = autoSnapshotDirectory.map {
            $0.appendingPathComponent(LibraryBackupDatabaseService.defaultFileName(now: now))
        } ?? LibraryBackupDatabaseService.autoSnapshotURL(kind: "PreImport", now: now)
        if let snapshotURL {
            _ = try LibraryBackupDatabaseService.snapshot(to: snapshotURL, database: database)
            autoBackupName = snapshotURL.lastPathComponent
        }

        var summary = LibraryBackupImportSummary(
            createdTracks: 0,
            updatedTracks: 0,
            missingFiles: 0,
            createdPlaylists: 0,
            copiedPlaylists: 0,
            addedFavorites: 0,
            addedRules: 0,
            addedHistory: 0,
            autoBackupFileName: autoBackupName
        )

        let existingTracks = try database.getAllTracks()
        var tracksByStableID = Dictionary(
            existingTracks.map { ($0.stableId, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var artistIDsByName: [String: Int64] = [:]
        for artist in try database.getAllArtists() {
            artistIDsByName[artist.name.lowercased()] = artist.id
        }

        for archivedTrack in archive.tracks {
            let absolutePath = LibraryRoot.absolutePath(forStoredPath: archivedTrack.path)
            let fileMissing = !FileManager.default.fileExists(atPath: absolutePath)
            let existing = tracksByStableID[archivedTrack.stableId]
            let artistID = try resolveArtistID(
                name: archivedTrack.artist,
                database: database,
                cache: &artistIDsByName
            )
            let albumID = try resolveAlbumID(
                title: archivedTrack.album,
                albumArtist: archivedTrack.albumArtist,
                year: archivedTrack.year,
                artistID: artistID,
                database: database
            )

            if var track = existing {
                track.title = archivedTrack.title
                track.genre = archivedTrack.genre ?? track.genre
                track.albumId = albumID ?? track.albumId
                track.artistId = artistID ?? track.artistId
                track.trackNo = archivedTrack.trackNumber ?? track.trackNo
                track.discNo = archivedTrack.discNumber ?? track.discNo
                track.durationMs = archivedTrack.durationMs ?? track.durationMs
                track.sampleRate = archivedTrack.sampleRate ?? track.sampleRate
                track.bitDepth = archivedTrack.bitDepth ?? track.bitDepth
                track.contentHash = archivedTrack.contentHash ?? track.contentHash
                track.isOffline = fileMissing
                try database.upsertTrack(track)
                tracksByStableID[track.stableId] = track
                summary.updatedTracks += 1
            } else {
                let track = Track(
                    id: nil,
                    stableId: archivedTrack.stableId,
                    albumId: albumID,
                    artistId: artistID,
                    title: archivedTrack.title,
                    genre: archivedTrack.genre,
                    trackNo: archivedTrack.trackNumber,
                    discNo: archivedTrack.discNumber,
                    durationMs: archivedTrack.durationMs,
                    sampleRate: archivedTrack.sampleRate,
                    bitDepth: archivedTrack.bitDepth,
                    channels: nil,
                    path: archivedTrack.path,
                    fileSize: nil,
                    modificationDate: nil,
                    contentHash: archivedTrack.contentHash,
                    replaygainTrackGain: archivedTrack.replayGain?.trackGain,
                    replaygainAlbumGain: archivedTrack.replayGain?.albumGain,
                    replaygainTrackPeak: archivedTrack.replayGain?.trackPeak,
                    replaygainAlbumPeak: archivedTrack.replayGain?.albumPeak,
                    hasEmbeddedArt: false,
                    replaygainSource: nil,
                    replaygainAnalysisState: nil,
                    replaygainAnalyzedAt: nil,
                    replaygainAlbumAnalysisAt: nil,
                    isOffline: fileMissing
                )
                try database.upsertTrack(track)
                tracksByStableID[track.stableId] = track
                summary.createdTracks += 1
            }

            // 艺名读取走 track_artist 关系表；归档带艺人时同步写入，
            // 缺艺人时保留目标库既有关系（避免把已有数据清空）。
            if let artistID {
                try database.setTrackArtists(
                    trackStableId: archivedTrack.stableId,
                    artistIds: [artistID]
                )
            }

            if fileMissing {
                summary.missingFiles += 1
            }
        }

        summary.addedFavorites = try mergeFavorites(
            archive: archive,
            database: database
        )
        summary.addedRules = try mergeSmartRules(archive.smartPlaylistRules)
        summary.addedHistory = try mergePlayHistory(
            archive.playHistory,
            knownStableIDs: Set(tracksByStableID.keys),
            database: database
        )
        (summary.createdPlaylists, summary.copiedPlaylists) = try mergePlaylists(
            archive.playlists,
            validStableIDs: Set(tracksByStableID.keys),
            database: database
        )

        return summary
    }

    // MARK: - 曲目关联

    private static func resolveArtistID(
        name: String?,
        database: DatabaseManager,
        cache: inout [String: Int64]
    ) throws -> Int64? {
        guard let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let key = name.lowercased()
        if let cached = cache[key] { return cached }
        let artist = try database.upsertArtist(name: name)
        if let id = artist.id {
            cache[key] = id
        }
        return artist.id
    }

    private static func resolveAlbumID(
        title: String?,
        albumArtist: String?,
        year: Int?,
        artistID: Int64?,
        database: DatabaseManager
    ) throws -> Int64? {
        guard let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let album = try database.upsertAlbum(
            title: title,
            artistId: artistID,
            year: year,
            albumArtist: albumArtist
        )
        return album.id
    }

    // MARK: - 收藏

    private static func mergeFavorites(archive: LibraryBackup, database: DatabaseManager) throws -> Int {
        let archived = Set(archive.favorites + archive.tracks.filter(\.favorite).map(\.stableId))
        guard !archived.isEmpty else { return 0 }
        let current = Set(try database.getFavorites())
        let missing = archived.subtracting(current)
        guard !missing.isEmpty else { return 0 }
        try database.addToFavorites(trackStableIds: Array(missing))
        return missing.count
    }

    // MARK: - 智能歌单

    private static func mergeSmartRules(_ rules: [SmartPlaylistRule]) throws -> Int {
        guard !rules.isEmpty else { return 0 }
        let url = SmartPlaylistRuleStore.defaultURL()
        var current = SmartPlaylistRuleStore.load(from: url)
        let existingNames = Set(current.map { $0.trimmedName })
        var added = 0
        for rule in rules where !rule.trimmedName.isEmpty && !existingNames.contains(rule.trimmedName) {
            current.append(rule)
            added += 1
        }
        guard added > 0 else { return 0 }
        _ = SmartPlaylistRuleStore.save(current, to: url)
        return added
    }

    // MARK: - 播放历史

    private static func mergePlayHistory(
        _ history: [LibraryBackupPlayHistory]?,
        knownStableIDs: Set<String>,
        database: DatabaseManager
    ) throws -> Int {
        guard let history, !history.isEmpty else { return 0 }
        let existing = try database.read { db in
            Set(
                try PlayHistoryEntry.fetchAll(db).map {
                    "\($0.trackStableId)|\($0.playedAt)"
                }
            )
        }
        let newEntries = history.filter {
            knownStableIDs.contains($0.stableId)
                && !existing.contains("\($0.stableId)|\($0.playedAt)")
        }
        guard !newEntries.isEmpty else { return 0 }
        try database.write { db in
            for entry in newEntries {
                try PlayHistoryEntry(
                    id: nil,
                    trackStableId: entry.stableId,
                    playedAt: entry.playedAt,
                    playDurationMs: entry.playDurationMs
                ).insert(db)
            }
        }
        return newEntries.count
    }

    // MARK: - 歌单

    private static func mergePlaylists(
        _ playlists: [LibraryBackupPlaylist],
        validStableIDs: Set<String>,
        database: DatabaseManager
    ) throws -> (created: Int, copied: Int) {
        guard !playlists.isEmpty else { return (0, 0) }
        var existingNames = Set(try database.getAllPlaylists().map { $0.title })
        var created = 0
        var copied = 0

        for playlist in playlists {
            let hasConflict = existingNames.contains(playlist.name)
            let title = hasConflict
                ? uniquePlaylistTitle(
                    base: playlist.name + "library_playlist_copy_suffix".localized,
                    existing: existingNames
                )
                : playlist.name

            let saved = try database.createPlaylist(title: title)
            guard let playlistID = saved.id else { continue }
            existingNames.insert(title)
            if hasConflict { copied += 1 } else { created += 1 }

            for item in playlist.items where validStableIDs.contains(item.stableId) {
                try database.addToPlaylist(playlistId: playlistID, trackStableId: item.stableId)
            }
        }
        return (created, copied)
    }

    private static func uniquePlaylistTitle(base: String, existing: Set<String>) -> String {
        guard existing.contains(base) else { return base }
        var index = 2
        var candidate = "\(base) \(index)"
        while existing.contains(candidate) {
            index += 1
            candidate = "\(base) \(index)"
        }
        return candidate
    }
}
