//
//  LibraryBackupExportService.swift
//  TingFi
//
//  「导出曲库备份」的 I/O 编排（两端共用）：
//    主线程只取设置快照（PlayerEngine / EQManager 是 @MainActor），
//    读库、组 JSON、写盘全部在后台任务执行，大库不阻塞 UI。
//  写盘一律原子写（Data.write(options: .atomic)），失败向上抛、由 UI 明确提示。
//

import Foundation
@preconcurrency import GRDB

enum LibraryBackupExportService {
    // MARK: - 文件名

    /// TingFi-Library-YYYYMMDD.json（用户本地时区）。
    static func defaultFileName(now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd"
        return "TingFi-Library-\(formatter.string(from: now)).json"
    }

    // MARK: - 设置快照（安全子集）

    /// 只读取白名单字段；凭据 / 同步密钥 / 设备标识 / 书签一概不碰。
    @MainActor
    static func captureSettings() -> LibraryBackupSettings {
        let volume = PlayerVolumePersistence.load()
        let eq = EQManager.shared
        let preferences = DeleteSettings.load()
        return LibraryBackupSettings(
            playbackOrder: playbackOrderName(PlayerEngine.shared.playbackOrderMode),
            volume: volume.volume,
            muted: volume.isMuted,
            eqEnabled: eq.isEnabled,
            eqPreset: eq.activeBuiltinKey,
            lyricFontSize: preferences.lyricFontSize,
            lyricShowTranslation: preferences.lyricShowTranslation,
            lyricShowRoman: preferences.lyricShowRoman,
            lyricOffset: preferences.lyricOffset,
            lyricOffsetsByRoute: preferences.lyricOffsetsByRoute,
            visualizerEnabled: preferences.visualizerEnabled
        )
    }

    /// 备份 JSON 的播放顺序名（对外字段语义，保持既有取值不变）。
    /// 顺序与 `PlaybackOrderMode.rawValue` 一一对应；**新增 case 时必须同步本数组**，
    /// 下方 `precondition` 兜底，防止静默越界或名称错位。
    /// 刻意不写第二份 switch 映射：播放顺序的图标契约禁止同一语义的第二处实现。
    private static let playbackOrderNames = ["sequential", "shuffle", "repeatAll", "repeatOne"]

    private static func playbackOrderName(_ mode: PlaybackOrderMode) -> String {
        precondition(
            playbackOrderNames.count == PlaybackOrderMode.allCases.count,
            "PlaybackOrderMode 新增 case 未同步 playbackOrderNames"
        )
        return playbackOrderNames[mode.rawValue]
    }

    // MARK: - 导出

    /// 导出到指定 URL（NSSavePanel 选中的位置）。返回摘要供 UI 展示。
    static func export(
        to url: URL,
        includePlayHistory: Bool = false,
        exportedAt: Date = Date()
    ) async throws -> LibraryBackupSummary {
        let settings = await captureSettings()
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        let libraryRoot = LibraryRoot.musicRootURL().path

        return try await Task.detached(priority: .userInitiated) { () throws -> LibraryBackupSummary in
            let data = try buildData(
                settings: settings,
                appVersion: appVersion,
                libraryRoot: libraryRoot,
                includePlayHistory: includePlayHistory,
                exportedAt: exportedAt
            )
            try data.write(to: url, options: .atomic)
            AppLog.info(.general, "📤 曲库备份已写入 \(url.lastPathComponent)（\(data.count) 字节）")
            return LibraryBackupSummary(
                trackCount: trackCount(from: data),
                playlistCount: playlistCount(from: data),
                byteCount: data.count,
                fileName: url.lastPathComponent
            )
        }.value
    }

    /// iOS：写入临时目录（每次独立子目录，重复导出不互相覆盖），返回分享用 URL。
    static func makeTemporaryBackup(
        includePlayHistory: Bool = false,
        exportedAt: Date = Date()
    ) async throws -> (url: URL, summary: LibraryBackupSummary) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tingfi-backup-export", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(defaultFileName(now: exportedAt))
        let summary = try await export(to: url, includePlayHistory: includePlayHistory, exportedAt: exportedAt)
        return (url, summary)
    }

    // MARK: - 后台组装

    /// 读库 + 组 JSON。必须在后台任务调用（DatabaseManager 读取是同步的）。
    private static func buildData(
        settings: LibraryBackupSettings,
        appVersion: String,
        libraryRoot: String,
        includePlayHistory: Bool,
        exportedAt: Date
    ) throws -> Data {
        let database = DatabaseManager.shared
        let tracks = try database.getAllTracks()
        let albums = try database.getAllAlbums()
        let favorites = Set(try database.getFavorites())
        let artistNames = try database.getArtistDisplayNames(forTrackStableIds: tracks.map(\.stableId))
        let playlists = try database.getAllPlaylists()
        let smartRules = SmartPlaylistRuleStore.load(from: SmartPlaylistRuleStore.defaultURL())
        let history = includePlayHistory ? try database.read { db in
            try PlayHistoryEntry.order(Column("played_at")).fetchAll(db)
        } : []

        var itemsByPlaylistID: [Int64: [PlaylistItem]] = [:]
        for playlist in playlists {
            guard let id = playlist.id else { continue }
            itemsByPlaylistID[id] = try database.getPlaylistItems(playlistId: id)
        }

        let source = LibraryBackupSource(
            tracks: tracks,
            albums: albums,
            artistDisplayNames: artistNames,
            favoriteStableIds: favorites,
            playlists: playlists,
            playlistItemsByPlaylistID: itemsByPlaylistID,
            settings: settings,
            appVersion: appVersion,
            libraryRoot: libraryRoot,
            smartPlaylistRules: smartRules,
            playHistory: includePlayHistory
                ? history.map {
                    LibraryBackupPlayHistory(
                        stableId: $0.trackStableId,
                        playedAt: $0.playedAt,
                        playDurationMs: $0.playDurationMs
                    )
                }
                : nil
        )
        let backup = LibraryBackupBuilder.build(source: source, exportedAt: exportedAt)
        return try LibraryBackupCodec.encode(backup)
    }

    /// 摘要取自已编码结果，避免再读一次库；计数键名与文件模型一致。
    private static func trackCount(from data: Data) -> Int {
        backupCount(from: data, key: "trackCount")
    }

    private static func playlistCount(from data: Data) -> Int {
        backupCount(from: data, key: "playlistCount")
    }

    private static func backupCount(from data: Data, key: String) -> Int {
        guard
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let count = object[key] as? Int
        else {
            return 0
        }
        return count
    }
}
