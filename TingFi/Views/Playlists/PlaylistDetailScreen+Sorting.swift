//
//  PlaylistDetailScreen+Sorting.swift
//  TingFi
//
//  歌单详情页的**排序**分区：排序求值 + 排序偏好持久化：
//  sortedTracks（按共享 TrackSortSpec 求值 + CarPlay 过滤） · loadSortPreference / saveSortPreference
//  （UserDefaults 读写）。
//
//  2026-09-21 从 PlaylistDetailScreen.swift 原样搬出（纯搬家，无逻辑变更）。同族文件：
//    · Views/Playlists/PlaylistDetailScreen.swift — 主片：stored property + body
//    · Views/Playlists/PlaylistDetailScreen+DataLoading.swift — 曲目/歌手名缓存加载
//    · Views/Playlists/PlaylistDetailScreen+PlaybackActions.swift — 播放引擎门面 + 行操作反馈
//    · Views/Playlists/PlaylistDetailScreen+Sorting.swift — 排序求值 + 排序偏好持久化
//    · Views/Playlists/PlaylistDetailScreen+CustomCover.swift — 封面小图 + 自定义封面读写
//
// target: ios-only（PlaylistDetailScreen 分片：与原文件归属一致）
//

import SwiftUI

extension PlaylistDetailScreen {
    /// 分片：跨文件可见（原 private）
    /// 先筛选，再排序（manualOrder 保持筛选后的原始顺序）。
    var sortedTracks: [Track] {
        // CarPlay 连接时剔除不兼容格式（名单与判据的唯一入口 = CarPlayTrackFilter）
        let visible = TrackFiltering.filtered(CarPlayTrackFilter.filtered(tracks), filter: filter, context: filterContext)
        return TrackSorting.sorted(visible, by: sortSpec, context: sortContext)
    }

    var sortContext: TrackSortContext {
        TrackSortContext(
            artistNamesById: artistSortCache,
            albumNamesById: albumSortCache,
            albumYearsById: albumYearSortCache,
            playCountsByStableId: playCountsByStableId
        )
    }

    var filterContext: TrackFilterContext {
        TrackFilterContext(
            albumYearsById: albumYearSortCache,
            playCountsByStableId: playCountsByStableId
        )
    }

    /// 菜单展开时按需准备筛选上下文（专辑年份 + 播放次数）。
    func prepareFilterOptions() {
        prepareSortContext(for: .year)
        loadPlayCounts()
    }

    func loadPlayCounts() {
        Task {
            let counts = await playCountsProvider.playCounts()
            playCountsByStableId = counts
        }
    }

    /// 按当前字段准备排序上下文（歌手 / 专辑名 / 专辑年份均一次批量加载）。
    func prepareSortContext(for field: TrackSortField) {
        switch field {
        case .artist:
            artistSortCache = buildArtistCache(for: tracks)
        case .album, .year:
            let albumIds = Array(Set(tracks.compactMap { $0.albumId }))
            do {
                let metadata = try LibraryReads.albumSortMetadata(albumIds: albumIds)
                albumSortCache = metadata.names
                albumYearSortCache = metadata.years
            } catch {
                AppLog.error(.ui, "Failed to build album sort cache: \(error)")
            }
        case .playCount:
            loadPlayCounts()
        default:
            break
        }
    }

    /// 分片：跨文件可见（原 private）
    func loadSortPreference() {
        guard let playlistId = playlist.id else { return }
        sortSpec = TrackSortPreference.load(
            key: "sortPreference_playlist_\(playlistId)",
            default: TrackSortSpec(field: .manualOrder)
        )
    }

    /// 分片：跨文件可见（原 private）
    func saveSortPreference() {
        guard let playlistId = playlist.id else { return }
        TrackSortPreference.save(sortSpec, key: "sortPreference_playlist_\(playlistId)")
    }
}
