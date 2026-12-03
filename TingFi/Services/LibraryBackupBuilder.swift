//
//  LibraryBackupBuilder.swift
//  TingFi
//
//  由曲库读取结果组装 LibraryBackup 的**纯逻辑**（无 DB / 无文件系统访问，可直编单测）。
//  排序口径：tracks 按 stableId；playlists 按 createdAt（同刻按 id）；items 按 position。
//

import Foundation

/// 组装备份所需的一次性输入快照（由 ExportService 从 DatabaseManager 读取）。
struct LibraryBackupSource {
    var tracks: [Track]
    var albums: [Album]
    var artistDisplayNames: [String: String]
    var favoriteStableIds: Set<String>
    var playlists: [Playlist]
    var playlistItemsByPlaylistID: [Int64: [PlaylistItem]]
    var settings: LibraryBackupSettings
    var appVersion: String
    var libraryRoot: String
    /// 用户自定义智能歌单规则；导出时原样写入文件。
    var smartPlaylistRules: [SmartPlaylistRule] = []
    /// 可选播放历史；nil = 不导出。
    var playHistory: [LibraryBackupPlayHistory]?
}

enum LibraryBackupBuilder {
    static func build(source: LibraryBackupSource, exportedAt: Date) -> LibraryBackup {
        let albumsByID = albumIndex(source.albums)
        let tracksByStableID = Dictionary(
            source.tracks.map { ($0.stableId, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let tracks = source.tracks
            .sorted { $0.stableId < $1.stableId }
            .map { backupTrack($0, albumsByID: albumsByID, artistDisplayNames: source.artistDisplayNames, favorites: source.favoriteStableIds) }
        let playlists = source.playlists
            .sorted(by: playlistOrder)
            .map { playlist in
                LibraryBackupPlaylist(
                    name: playlist.title,
                    kind: .manual,
                    items: playlistItems(
                        for: playlist,
                        source: source,
                        tracksByStableID: tracksByStableID,
                        artistDisplayNames: source.artistDisplayNames
                    )
                )
            }

        return LibraryBackup(
            schemaVersion: LibraryBackupFormat.currentVersion,
            exportedAt: LibraryBackupCodec.iso8601String(from: exportedAt),
            appVersion: source.appVersion,
            libraryRoot: source.libraryRoot,
            trackCount: tracks.count,
            playlistCount: playlists.count,
            notes: LibraryBackupFormat.notes,
            tracks: tracks,
            playlists: playlists,
            favorites: tracks.filter(\.favorite).map(\.stableId).sorted(),
            smartPlaylistRules: source.smartPlaylistRules,
            playHistory: source.playHistory,
            settings: source.settings
        )
    }

    // MARK: - Tracks

    private static func albumIndex(_ albums: [Album]) -> [Int64: Album] {
        var result: [Int64: Album] = [:]
        for album in albums {
            guard let id = album.id else { continue }
            result[id] = album
        }
        return result
    }

    private static func backupTrack(
        _ track: Track,
        albumsByID: [Int64: Album],
        artistDisplayNames: [String: String],
        favorites: Set<String>
    ) -> LibraryBackupTrack {
        let album = track.albumId.flatMap { albumsByID[$0] }
        let artist = artistDisplayNames[track.stableId]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return LibraryBackupTrack(
            stableId: track.stableId,
            path: LibraryRoot.storedPath(forAbsolutePath: track.path),
            title: track.title,
            genre: normalized(track.genre),
            artist: normalized(artist),
            album: normalized(album?.title),
            albumArtist: normalized(album?.albumArtist),
            year: album?.year,
            trackNumber: track.trackNo,
            discNumber: track.discNo,
            durationMs: track.durationMs,
            format: format(of: track.path),
            bitrateKbps: bitrateKbps(fileSize: track.fileSize, durationMs: track.durationMs),
            sampleRate: track.sampleRate,
            bitDepth: track.bitDepth,
            contentHash: normalized(track.contentHash),
            favorite: favorites.contains(track.stableId),
            replayGain: replayGain(of: track)
        )
    }

    /// 扩展名小写、不带点；无扩展名 → nil。
    static func format(of path: String) -> String? {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        return ext.isEmpty ? nil : ext
    }

    /// 近似码率（kbps）= 字节 × 8 ÷ 1000 ÷ 秒；缺 fileSize / duration 时不写。
    static func bitrateKbps(fileSize: Int64?, durationMs: Int?) -> Int? {
        guard let fileSize, fileSize > 0, let durationMs, durationMs > 0 else { return nil }
        let kilobits = Double(fileSize) * 8.0 / 1000.0
        let seconds = Double(durationMs) / 1000.0
        guard seconds > 0 else { return nil }
        return Int((kilobits / seconds).rounded())
    }

    private static func replayGain(of track: Track) -> LibraryBackupReplayGain? {
        let value = LibraryBackupReplayGain(
            trackGain: track.replaygainTrackGain,
            albumGain: track.replaygainAlbumGain,
            trackPeak: track.replaygainTrackPeak,
            albumPeak: track.replaygainAlbumPeak
        )
        let hasValue = value.trackGain != nil || value.albumGain != nil
            || value.trackPeak != nil || value.albumPeak != nil
        return hasValue ? value : nil
    }

    // MARK: - Playlists

    private static func playlistOrder(_ lhs: Playlist, _ rhs: Playlist) -> Bool {
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return (lhs.id ?? 0) < (rhs.id ?? 0)
    }

    private static func playlistItems(
        for playlist: Playlist,
        source: LibraryBackupSource,
        tracksByStableID: [String: Track],
        artistDisplayNames: [String: String]
    ) -> [LibraryBackupPlaylistItem] {
        guard let id = playlist.id else { return [] }
        let items = (source.playlistItemsByPlaylistID[id] ?? []).sorted { $0.position < $1.position }
        return items.map { item in
            let track = tracksByStableID[item.trackStableId]
            return LibraryBackupPlaylistItem(
                stableId: item.trackStableId,
                title: track?.title,
                artist: normalized(artistDisplayNames[item.trackStableId])
            )
        }
    }

    // MARK: - Helpers

    private static func normalized(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
