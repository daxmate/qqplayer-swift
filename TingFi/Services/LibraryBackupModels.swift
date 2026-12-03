//
//  LibraryBackupModels.swift
//  TingFi
//
//  「导出资料库 / 导入资料库」的文件模型（纯 Codable 值类型 + JSON 编解码，无 I/O）。
//
//  口径（P1-B10，2026-12-03）：
//    · 单文件 JSON，含曲库元数据 / 收藏 / 歌单 / 智能歌单规则 / 可选播放历史；
//    · 不含音频文件、不含 token / 密码 / 同步密钥 / 设备标识 / 文件书签；
//    · schemaVersion 高于当前版本的文件拒绝导入；v1 旧文件仍可解码（无新字段取默认值）；
//    · 同一曲库重复导出字节级一致（exportedAt 由调用方注入）。
//

import Foundation

/// 备份文件格式常量。
enum LibraryBackupFormat {
    /// v1：仅导出（旧版）；v2：可导入 / 合并，新增收藏清单、智能歌单规则、可选播放历史。
    static let currentVersion = 2
    static let legacyVersion = 1
    /// 文件内写明「仅元数据、不含音频」，便于脱离 App 阅读。
    static let notes =
        "Metadata-only library archive (no audio files). Import merges by stable track ID and never deletes existing data."
}

struct LibraryBackup: Codable, Equatable, Sendable {
    var schemaVersion: Int
    /// ISO8601（UTC）。
    var exportedAt: String
    var appVersion: String
    /// 曲库根绝对路径，仅供参考；换机后不可直接套用。
    var libraryRoot: String
    var trackCount: Int
    var playlistCount: Int
    var notes: String
    var tracks: [LibraryBackupTrack]
    var playlists: [LibraryBackupPlaylist]
    /// 收藏曲目的 stableId（与 track.favorite 冗余，便于脱离曲目读取）。
    var favorites: [String]
    /// 用户自定义智能歌单规则（不含运行时派生结果）。
    var smartPlaylistRules: [SmartPlaylistRule]
    /// 可选播放历史；未勾选导出时为 nil。
    var playHistory: [LibraryBackupPlayHistory]?
    var settings: LibraryBackupSettings

    init(
        schemaVersion: Int = LibraryBackupFormat.currentVersion,
        exportedAt: String,
        appVersion: String,
        libraryRoot: String,
        trackCount: Int,
        playlistCount: Int,
        notes: String = LibraryBackupFormat.notes,
        tracks: [LibraryBackupTrack],
        playlists: [LibraryBackupPlaylist],
        favorites: [String] = [],
        smartPlaylistRules: [SmartPlaylistRule] = [],
        playHistory: [LibraryBackupPlayHistory]? = nil,
        settings: LibraryBackupSettings
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.appVersion = appVersion
        self.libraryRoot = libraryRoot
        self.trackCount = trackCount
        self.playlistCount = playlistCount
        self.notes = notes
        self.tracks = tracks
        self.playlists = playlists
        self.favorites = favorites
        self.smartPlaylistRules = smartPlaylistRules
        self.playHistory = playHistory
        self.settings = settings
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        /// v1 旧键；解码时兼容，编码只写 schemaVersion。
        case formatVersion
        case exportedAt
        case appVersion
        case libraryRoot
        case trackCount
        case playlistCount
        case notes
        case tracks
        case playlists
        case favorites
        case smartPlaylistRules
        case playHistory
        case settings
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion)
            ?? c.decodeIfPresent(Int.self, forKey: .formatVersion)
            ?? LibraryBackupFormat.legacyVersion
        exportedAt = try c.decode(String.self, forKey: .exportedAt)
        appVersion = try c.decode(String.self, forKey: .appVersion)
        libraryRoot = try c.decodeIfPresent(String.self, forKey: .libraryRoot) ?? ""
        tracks = try c.decode([LibraryBackupTrack].self, forKey: .tracks)
        playlists = try c.decode([LibraryBackupPlaylist].self, forKey: .playlists)
        trackCount = try c.decodeIfPresent(Int.self, forKey: .trackCount) ?? tracks.count
        playlistCount = try c.decodeIfPresent(Int.self, forKey: .playlistCount) ?? playlists.count
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? LibraryBackupFormat.notes
        favorites = try c.decodeIfPresent([String].self, forKey: .favorites)
            ?? tracks.filter(\.favorite).map(\.stableId)
        smartPlaylistRules = (try? c.decode([SmartPlaylistRule].self, forKey: .smartPlaylistRules)) ?? []
        playHistory = try? c.decodeIfPresent([LibraryBackupPlayHistory].self, forKey: .playHistory)
        settings = try c.decode(LibraryBackupSettings.self, forKey: .settings)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(exportedAt, forKey: .exportedAt)
        try c.encode(appVersion, forKey: .appVersion)
        try c.encode(libraryRoot, forKey: .libraryRoot)
        try c.encode(trackCount, forKey: .trackCount)
        try c.encode(playlistCount, forKey: .playlistCount)
        try c.encode(notes, forKey: .notes)
        try c.encode(tracks, forKey: .tracks)
        try c.encode(playlists, forKey: .playlists)
        try c.encode(favorites, forKey: .favorites)
        try c.encode(smartPlaylistRules, forKey: .smartPlaylistRules)
        try c.encodeIfPresent(playHistory, forKey: .playHistory)
        try c.encode(settings, forKey: .settings)
    }
}

struct LibraryBackupTrack: Codable, Equatable, Sendable {
    var stableId: String
    /// 优先相对曲库根的路径，否则为绝对路径（保留 track.path 的存储形态）。
    var path: String
    var title: String
    var genre: String?
    var artist: String?
    var album: String?
    var albumArtist: String?
    var year: Int?
    var trackNumber: Int?
    var discNumber: Int?
    var durationMs: Int?
    /// 扩展名（小写、不带点）。
    var format: String?
    /// 由 fileSize / duration 推算，近似值，仅便于阅读。
    var bitrateKbps: Int?
    var sampleRate: Int?
    var bitDepth: Int?
    var contentHash: String?
    var favorite: Bool
    var replayGain: LibraryBackupReplayGain?
}

struct LibraryBackupReplayGain: Codable, Equatable, Sendable {
    var trackGain: Double?
    var albumGain: Double?
    var trackPeak: Double?
    var albumPeak: Double?
}

/// 歌单类型。v1/v2 的曲库文件只导出用户可见歌单；智能歌单规则单独放在 smartPlaylistRules。
enum LibraryBackupPlaylistKind: String, Codable, Equatable, Sendable {
    case manual
    case smart
}

struct LibraryBackupPlaylist: Codable, Equatable, Sendable {
    var name: String
    var kind: LibraryBackupPlaylistKind
    var items: [LibraryBackupPlaylistItem]
}

/// 歌单条目：stableId 用于导入合并；title / artist 是导出时快照，脱离曲库也能读。
struct LibraryBackupPlaylistItem: Codable, Equatable, Sendable {
    var stableId: String
    var title: String?
    var artist: String?
}

/// 播放历史条目（可选导出；导入时按 (stableId, playedAt) 去重）。
struct LibraryBackupPlayHistory: Codable, Equatable, Sendable {
    var stableId: String
    var playedAt: Int64
    var playDurationMs: Int64
}

/// 安全设置子集：只含播放 / 音量 / EQ / 歌词偏好，**绝不**包含凭据类字段。
struct LibraryBackupSettings: Codable, Equatable, Sendable {
    /// sequential / shuffle / repeatAll / repeatOne。
    var playbackOrder: String
    /// 0…1。
    var volume: Double
    var muted: Bool
    var eqEnabled: Bool
    /// 内置预设 key；"custom" = 自定义 10 段；nil = 未使用内置预设。
    var eqPreset: String?
    var lyricFontSize: Double
    var lyricShowTranslation: Bool
    var lyricShowRoman: Bool
    var lyricOffset: Double
    /// key = LyricOffsetRoute.rawValue。
    var lyricOffsetsByRoute: [String: Double]
    var visualizerEnabled: Bool
}

/// 导出摘要（UI 只读，不写进文件）。
struct LibraryBackupSummary: Equatable, Sendable {
    var trackCount: Int
    var playlistCount: Int
    var byteCount: Int
    var fileName: String
}

/// JSON 编解码：sortedKeys + prettyPrinted，保证同输入同输出。
enum LibraryBackupCodec {
    static func encode(_ backup: LibraryBackup) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(backup)
    }

    static func decode(_ data: Data) throws -> LibraryBackup {
        try JSONDecoder().decode(LibraryBackup.self, from: data)
    }

    static func iso8601String(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }
}
