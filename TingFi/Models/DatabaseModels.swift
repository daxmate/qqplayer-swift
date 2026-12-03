//
//  DatabaseModels.swift
//  TingFi
//
//  Database models for the music library
//

import Foundation
@preconcurrency import GRDB

struct Artist: Codable, FetchableRecord, PersistableRecord {
    var id: Int64?
    var name: String

    static let databaseTableName = "artist"

    nonisolated(unsafe) static let tracks = hasMany(Track.self)
    nonisolated(unsafe) static let albums = hasMany(Album.self)
}

struct Album: Codable, FetchableRecord, PersistableRecord {
    var id: Int64?
    var artistId: Int64?
    var title: String
    var year: Int?
    var albumArtist: String?

    static let databaseTableName = "album"

    nonisolated(unsafe) static let artist = belongsTo(Artist.self)
    nonisolated(unsafe) static let tracks = hasMany(Track.self)

    enum CodingKeys: String, CodingKey {
        case id, title, year
        case artistId = "artist_id"
        case albumArtist = "album_artist"
    }
}

struct Track: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    var id: Int64?
    var stableId: String
    var albumId: Int64?
    var artistId: Int64?
    var title: String
    var genre: String?
    var trackNo: Int?
    var discNo: Int?
    var durationMs: Int?
    var sampleRate: Int?
    var bitDepth: Int?
    var channels: Int?
    var path: String
    var fileSize: Int64?
    /// Filesystem modification timestamp in microseconds since 1970.
    /// Optional so databases created by older app versions decode safely and
    /// receive a one-time metadata refresh on their next library scan.
    var modificationDate: Int64?
    /// SHA-256 of the audio file contents: the cross-device song identity
    /// (sync manifest reconciliation key, lan-sync-design §6.1/§7). Computed
    /// once at ingest; NULL means "not fingerprinted yet" (lazy backfill for
    /// pre-existing libraries, mirrors modificationDate's optional pattern so
    /// databases created by older app versions decode safely).
    var contentHash: String?
    var replaygainTrackGain: Double?
    var replaygainAlbumGain: Double?
    var replaygainTrackPeak: Double?
    var replaygainAlbumPeak: Double?
    var hasEmbeddedArt: Bool = false
    /// ReplayGain 数据来源（tag = 文件标签；analyzed = 本地分析）。NULL = 无数据。
    var replaygainSource: String?
    /// ReplayGain 分析状态（pending / done / failed）；NULL = 未跑过。
    var replaygainAnalysisState: String?
    /// ReplayGain 分析完成时间（epoch seconds）；NULL = 未跑过。
    var replaygainAnalyzedAt: Int?
    /// 专辑 gain 分析尝试时间（epoch seconds）；NULL = 未跑过（成功失败都记，避免反复重试）。
    var replaygainAlbumAnalysisAt: Int?
    /// 导入时文件缺失 = true（离线曲目）；文件重新出现后由导入 / 扫描清除。
    var isOffline: Bool = false

    static let databaseTableName = "track"

    nonisolated(unsafe) static let artist = belongsTo(Artist.self)
    nonisolated(unsafe) static let album = belongsTo(Album.self)

    enum CodingKeys: String, CodingKey {
        case id, title, genre, path
        case stableId = "stable_id"
        case albumId = "album_id"
        case artistId = "artist_id"
        case trackNo = "track_no"
        case discNo = "disc_no"
        case durationMs = "duration_ms"
        case sampleRate = "sample_rate"
        case bitDepth = "bit_depth"
        case channels, fileSize = "file_size"
        case modificationDate = "modification_date"
        case contentHash = "content_hash"
        case replaygainTrackGain = "replaygain_track_gain"
        case replaygainAlbumGain = "replaygain_album_gain"
        case replaygainTrackPeak = "replaygain_track_peak"
        case replaygainAlbumPeak = "replaygain_album_peak"
        case hasEmbeddedArt = "has_embedded_art"
        case replaygainSource = "replaygain_source"
        case replaygainAnalysisState = "replaygain_analysis_state"
        case replaygainAnalyzedAt = "replaygain_analyzed_at"
        case replaygainAlbumAnalysisAt = "replaygain_album_analysis_at"
        case isOffline = "is_offline"
    }
}

struct Favorite: Codable, FetchableRecord, PersistableRecord {
    var trackStableId: String

    static let databaseTableName = "favorite"

    enum CodingKeys: String, CodingKey {
        case trackStableId = "track_stable_id"
    }
}

struct Playlist: Codable, FetchableRecord, PersistableRecord {
    var id: Int64?
    var slug: String
    var title: String
    var createdAt: Int64
    var updatedAt: Int64
    var lastPlayedAt: Int64
    var customCoverImagePath: String? // Custom user-selected cover image

    static let databaseTableName = "playlist"

    nonisolated(unsafe) static let items = hasMany(PlaylistItem.self)

    enum CodingKeys: String, CodingKey {
        case id, slug, title
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case lastPlayedAt = "last_played_at"
        case customCoverImagePath = "custom_cover_image_path"
    }
}

// MARK: - Play History

/// One play session: a song started playing and was later switched away,
/// stopped, or finished naturally. Pauses keep the same record open; only
/// settling (track switch / stop / track end) closes it and stores the actual
/// listened duration.
struct PlayHistoryEntry: Codable, FetchableRecord, PersistableRecord {
    var id: Int64?
    var trackStableId: String
    var playedAt: Int64
    var playDurationMs: Int64

    static let databaseTableName = "play_history"

    enum CodingKeys: String, CodingKey {
        case id
        case trackStableId = "track_stable_id"
        case playedAt = "played_at"
        case playDurationMs = "play_duration_ms"
    }
}

struct PlaylistItem: Codable, FetchableRecord, PersistableRecord {
    var playlistId: Int64
    var position: Int
    var trackStableId: String

    static let databaseTableName = "playlist_item"

    nonisolated(unsafe) static let playlist = belongsTo(Playlist.self)

    enum CodingKeys: String, CodingKey {
        case position
        case playlistId = "playlist_id"
        case trackStableId = "track_stable_id"
    }
}

// MARK: - Graphic EQ Models

enum EQPresetType: String, Codable {
    case imported    // Imported GraphicEQ with variable bands
    case manual      // Manual 16-band EQ
}

struct EQPreset: Codable, FetchableRecord, PersistableRecord, Identifiable {
    var id: Int64?
    var name: String
    var isBuiltIn: Bool
    var isActive: Bool
    var presetType: EQPresetType
    var createdAt: Int64
    var updatedAt: Int64

    static let databaseTableName = "eq_preset"

    nonisolated(unsafe) static let bands = hasMany(EQBand.self)

    enum CodingKeys: String, CodingKey {
        case id, name
        case isBuiltIn = "is_built_in"
        case isActive = "is_active"
        case presetType = "preset_type"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

struct EQBand: Codable, FetchableRecord, PersistableRecord {
    var id: Int64?
    var presetId: Int64
    var frequency: Double
    var gain: Double
    var bandwidth: Double
    var bandIndex: Int

    static let databaseTableName = "eq_band"

    nonisolated(unsafe) static let preset = belongsTo(EQPreset.self)

    enum CodingKeys: String, CodingKey {
        case id, frequency, gain, bandwidth
        case presetId = "preset_id"
        case bandIndex = "band_index"
    }
}

struct EQSettings: Codable, FetchableRecord, PersistableRecord {
    var id: Int64?
    var isEnabled: Bool
    var activePresetId: Int64?
    var globalGain: Double
    var updatedAt: Int64

    static let databaseTableName = "eq_settings"

    nonisolated(unsafe) static let activePreset = belongsTo(EQPreset.self, key: "activePresetId")

    enum CodingKeys: String, CodingKey {
        case id
        case isEnabled = "is_enabled"
        case activePresetId = "active_preset_id"
        case globalGain = "global_gain"
        case updatedAt = "updated_at"
    }
}

/// A track paired with its position and a ForEach-safe unique row ID.
///
/// Queues and playlists may contain the same track more than once. Using the
/// bare stableId as a ForEach identifier then produces duplicate IDs, which
/// UICollectionView rejects at runtime ("invalid number of items in section")
/// when the List animates an update.
struct IdentifiedTrackRow {
    let index: Int
    let track: Track
    let rowId: String
}

extension Array where Element == Track {
    /// Rows for a SwiftUI ForEach that stay unique even when the same track
    /// appears multiple times: repeat occurrences get "#n" appended to their ID.
    func uniquelyIdentifiedRows() -> [IdentifiedTrackRow] {
        var occurrences: [String: Int] = [:]
        return enumerated().map { index, track in
            let n = occurrences[track.stableId, default: 0]
            occurrences[track.stableId] = n + 1
            let rowId = n == 0 ? track.stableId : "\(track.stableId)#\(n)"
            return IdentifiedTrackRow(index: index, track: track, rowId: rowId)
        }
    }
}
