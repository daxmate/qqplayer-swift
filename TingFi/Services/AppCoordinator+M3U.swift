//
//  AppCoordinator+M3U.swift
//  TingFi
//
//  M3U / M3U8 歌单导入导出的应用层（两端共用）。
//
//  职责边界：
//    · 文本编解码 → M3UCodec（纯逻辑）
//    · 条目↔曲库匹配 → M3UTrackMatcher（纯逻辑）
//    · 本文件只做 I/O 编排：读文件 / 建歌单 / 逐条入库 / 导出文本，全部走既有入口
//      （DatabaseManager + createPlaylist + syncPlaylistsToCloud），不新增第二套写路径。
//    · 视图层只拿结果：不做匹配、不拼 M3U 文本。
//

import Foundation
import UniformTypeIdentifiers

/// 导入结果（UI 只读摘要）。
struct M3UImportOutcome {
    let playlist: Playlist
    let totalEntries: Int
    let matchedCount: Int
    let unmatchedCount: Int
    let duplicateCount: Int
    /// 仅文件名命中且曲库同名 >1 的条目数（取第一首；只进日志/报告，不占摘要四数）。
    let ambiguousFileNameCount: Int
}

/// 导出产物：文件名 + 文本（写盘位置由平台 UI 决定：macOS 存盘面板 / iOS 分享临时目录）。
struct M3UExportDocument {
    let fileName: String
    let text: String
}

enum M3UPlaylistError: Error, Equatable {
    /// UTF-8 / GB18030 都解不出文本。
    case unreadableFile
    /// 解析后没有任何条目。
    case noEntries
    /// 条目全部未匹配到曲库（携带条目数）→ 不建空歌单。
    case allUnmatched(totalEntries: Int)
    case missingPlaylist
}

extension M3UPlaylistError {
    /// 用户可见文案（两端共用同一口径，避免 macOS / iOS 各写一套）。
    var userFacingMessage: String {
        switch self {
        case .unreadableFile:
            Localized.m3uErrorUnreadable
        case .noEntries:
            Localized.m3uErrorNoEntries
        case .allUnmatched(let total):
            Localized.m3uImportNothingMessage(total: total)
        case .missingPlaylist:
            Localized.m3uExportFailedTitle
        }
    }

    static func message(for error: Error) -> String {
        (error as? M3UPlaylistError)?.userFacingMessage ?? error.localizedDescription
    }
}

/// M3U / M3U8 面板与 fileImporter 的允许类型（两端共用同一份）。
enum M3UFileTypes {
    static let all: [UTType] = {
        var types: [UTType] = [.plainText]
        for fileExtension in ["m3u", "m3u8"] {
            let type = UTType(filenameExtension: fileExtension, conformingTo: .plainText)
                ?? UTType(filenameExtension: fileExtension)
            if let type, !types.contains(type) {
                types.append(type)
            }
        }
        return types
    }()
}

@MainActor
extension AppCoordinator {
    // MARK: - 导入

    /// 读取 M3U 文件 → 按四级规则匹配曲库 → 新建歌单并逐条入库。
    /// 全部未匹配时抛 allUnmatched，不建空歌单。
    func importM3UPlaylist(from url: URL) throws -> M3UImportOutcome {
        let data = try readM3UData(at: url)
        let entries = try M3UCodec.decode(data: data)
        guard !entries.isEmpty else { throw M3UPlaylistError.noEntries }

        let tracks = try databaseManager.getAllTracks()
        let displayNames = try databaseManager.getArtistDisplayNames(
            forTrackStableIds: tracks.map(\.stableId),
            fallbackArtistIdsByStableId: Dictionary(
                uniqueKeysWithValues: tracks.compactMap { track in
                    track.artistId.map { (track.stableId, $0) }
                }
            )
        )
        let projections = tracks.map { track in
            let absoluteURL = LibraryRoot.absoluteURL(forStoredPath: track.path).standardizedFileURL
            return M3UMatchTrack(
                stableId: track.stableId,
                absolutePath: absoluteURL.path,
                fileName: absoluteURL.lastPathComponent,
                title: track.title,
                artist: displayNames[track.stableId],
                durationSeconds: track.durationMs.map { Int((Double($0) / 1000).rounded()) }
            )
        }

        let outcome = M3UTrackMatcher.match(
            entries: entries,
            tracks: projections,
            m3uDirectory: url.deletingLastPathComponent()
        )
        guard !outcome.matchedStableIds.isEmpty else {
            throw M3UPlaylistError.allUnmatched(totalEntries: outcome.totalEntries)
        }

        let baseName = url.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let playlist = try createPlaylist(title: try uniquePlaylistTitle(base: baseName))
        guard let playlistId = playlist.id else { throw M3UPlaylistError.missingPlaylist }

        for stableId in outcome.matchedStableIds {
            try databaseManager.addToPlaylist(playlistId: playlistId, trackStableId: stableId)
        }
        // 逐条 addToPlaylist 只写库；云端镜像一次收口，避免每条都重写一份歌单 JSON。
        syncPlaylistsToCloud()
        NotificationCenter.default.post(name: .playlistsChanged, object: nil)
        AppLog.info(
            .general,
            "📥 M3U 导入：匹配 \(outcome.matchedCount)/\(outcome.totalEntries)（未匹配 \(outcome.unmatchedCount)，重复 \(outcome.duplicateCount)，同名取首 \(outcome.ambiguousFileNameCount)）→ \(playlist.title)"
        )

        return M3UImportOutcome(
            playlist: playlist,
            totalEntries: outcome.totalEntries,
            matchedCount: outcome.matchedCount,
            unmatchedCount: outcome.unmatchedCount,
            duplicateCount: outcome.duplicateCount,
            ambiguousFileNameCount: outcome.ambiguousFileNameCount
        )
    }

    // MARK: - 导出

    /// 按歌单当前顺序生成 M3U8 文本。
    /// 路径策略：曲库内（track.path 为相对路径）写相对曲库根的路径，其余写绝对路径。
    func m3uExportDocument(for playlist: Playlist) throws -> M3UExportDocument {
        guard let playlistId = playlist.id else { throw M3UPlaylistError.missingPlaylist }
        let items = try databaseManager.getPlaylistItems(playlistId: playlistId)
        let tracks = try LibraryReads.tracksPreservingOrder(stableIds: items.map(\.trackStableId))
        let displayNames = try databaseManager.getArtistDisplayNames(
            forTrackStableIds: tracks.map(\.stableId),
            fallbackArtistIdsByStableId: Dictionary(
                uniqueKeysWithValues: tracks.compactMap { track in
                    track.artistId.map { (track.stableId, $0) }
                }
            )
        )

        let entries = tracks.map { track in
            let location = LibraryRoot.isRelativeStoredPath(track.path)
                ? track.path
                : LibraryRoot.absoluteURL(forStoredPath: track.path).path
            let artist = displayNames[track.stableId]?.trimmingCharacters(in: .whitespaces)
            let title: String
            if let artist, !artist.isEmpty {
                title = "\(artist) - \(track.title)"
            } else {
                title = track.title
            }
            return M3UEntry(
                durationSeconds: track.durationMs.map { Int((Double($0) / 1000).rounded()) },
                title: title,
                location: location
            )
        }

        return M3UExportDocument(
            fileName: sanitizedFileName(playlist.title) + ".m3u8",
            text: M3UCodec.encode(entries: entries)
        )
    }

    // MARK: - 内部工具

    private func readM3UData(at url: URL) throws -> Data {
        // fileImporter / NSOpenPanel 给的 URL 在沙盒下需要显式开域；非沙盒路径返回 false 也无害。
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            return try Data(contentsOf: url)
        } catch {
            throw M3UPlaylistError.unreadableFile
        }
    }

    /// 歌单重名 → 追加「 2」「 3」…（与任务口径一致）。
    private func uniquePlaylistTitle(base: String) throws -> String {
        let stem = base.isEmpty ? Localized.playlist : base
        let existing = Set(try databaseManager.getAllPlaylists().map(\.title))
        guard existing.contains(stem) else { return stem }
        var index = 2
        while existing.contains("\(stem) \(index)") {
            index += 1
        }
        return "\(stem) \(index)"
    }

    private func sanitizedFileName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? Localized.playlist : trimmed
        return base
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
    }
}

// MARK: - 文案访问器（不进 LocalizationHelper：那里已到 600 行棘轮）

extension Localized {
    static var m3uImportMenu: String { "m3u_import_menu".localized }
    static var m3uExportMenu: String { "m3u_export_menu".localized }
    static var m3uExportCurrentMenu: String { "m3u_export_current_menu".localized }
    static var m3uExportPlaylistMissing: String { "m3u_export_playlist_missing".localized }
    static var m3uImportSuccessTitle: String { "m3u_import_success_title".localized }
    static var m3uImportNothingTitle: String { "m3u_import_nothing_title".localized }
    static var m3uImportFailedTitle: String { "m3u_import_failed_title".localized }
    static var m3uExportEmptyTitle: String { "m3u_export_empty_title".localized }
    static var m3uExportEmptyMessage: String { "m3u_export_empty_message".localized }
    static var m3uExportContinue: String { "m3u_export_continue".localized }
    static var m3uExportFailedTitle: String { "m3u_export_failed_title".localized }
    static var m3uErrorUnreadable: String { "m3u_error_unreadable".localized }
    static var m3uErrorNoEntries: String { "m3u_error_no_entries".localized }

    static func m3uImportSummary(
        playlist: String,
        total: Int,
        matched: Int,
        unmatched: Int,
        duplicates: Int
    ) -> String {
        String(
            format: "m3u_import_summary".localized,
            playlist, total, matched, unmatched, duplicates
        )
    }

    static func m3uImportNothingMessage(total: Int) -> String {
        String(format: "m3u_import_nothing_message".localized, total)
    }
}
