//
//  LibraryBackupModels.swift
//  TingFi
//
//  「导出曲库备份」v1 的文件模型（纯 Codable 值类型 + JSON 编码，无任何 I/O）。
//
//  口径（2026-12-01 B10）：
//    · 单文件 JSON，只含曲库元数据 / 收藏 / 歌单 / 安全设置；
//    · 不含音频文件、不含 token / 密码 / 同步密钥 / 设备标识 / 文件书签；
//    · 同一曲库重复导出字节级一致（exportedAt 由调用方注入）。
//

import Foundation

/// 备份文件格式常量。读到更高版本应拒绝解析；v1 只负责写。
enum LibraryBackupFormat {
    static let currentVersion = 1
    /// 文件内写明「仅元数据、不自动恢复」，便于脱离 App 阅读。
    static let notes =
        "Metadata-only backup (no audio files). This version does not restore the library automatically."
}

struct LibraryBackup: Codable, Equatable, Sendable {
    var formatVersion: Int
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
    var settings: LibraryBackupSettings
}

struct LibraryBackupTrack: Codable, Equatable, Sendable {
    var stableId: String
    /// 优先相对曲库根的路径，否则为绝对路径（保留 track.path 的存储形态）。
    var path: String
    var title: String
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

/// 歌单类型。v1 只导出手动歌单；智能歌单是运行时派生（无用户规则可存），故不落盘。
enum LibraryBackupPlaylistKind: String, Codable, Equatable, Sendable {
    case manual
    case smart
}

struct LibraryBackupPlaylist: Codable, Equatable, Sendable {
    var name: String
    var kind: LibraryBackupPlaylistKind
    var items: [LibraryBackupPlaylistItem]
}

/// 歌单条目：stableId 用于将来匹配；title / artist 是导出时快照，脱离曲库也能读。
struct LibraryBackupPlaylistItem: Codable, Equatable, Sendable {
    var stableId: String
    var title: String?
    var artist: String?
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

/// JSON 编码：sortedKeys + prettyPrinted，保证同输入同输出。
enum LibraryBackupCodec {
    static func encode(_ backup: LibraryBackup) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(backup)
    }

    static func iso8601String(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }
}
