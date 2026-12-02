import SwiftUI

///
///  MacTrackListView+Filter.swift
///  TingFi
///
///  2026-12-02 从 MacTrackListView.swift 原样搬出（结构预算 ≤600 行；纯搬家，无逻辑变更）。
///  跨文件可见性：被搬出方法引用的存储属性 / 私有辅助方法由 private 放宽为 internal。
///

extension MacTrackListView {
    /// 让显示行与排序状态同步（Table 内部按 sortOrder 重排，此处镜像供播放队列用）。
    /// 重要：从 onChange 事件调用时必须把「新值」作为参数传入（freshTracks/freshSort）。
    /// onChange 闭包捕获的是变化前的旧 self，直接读 self.tracks/self.sortOrder 会拿到
    /// 旧数据，导致刚删除的行被旧数组重建复活（2026-09-03 现场探针定位的幽灵行根因）。
    func syncDisplayedRows(
        tracks freshTracks: [Track]? = nil,
        sort freshSort: [SortDescriptor<MacTrackTableRow>]? = nil,
        album albumKey: MacAlbumFilterKey?
    ) {
        let candidates = freshTracks ?? tracks
        let sourceTracks: [Track]
        if let albumKey {
            sourceTracks = candidates.filter { albumFilterKey(for: $0) == albumKey }
        } else {
            sourceTracks = candidates
        }
        // 先筛选，再排序；专辑网格不经过这里（保持全库总览）。
        let visibleTracks = TrackFiltering.filtered(sourceTracks, filter: filter, context: filterContext)
        let sourceSort = freshSort ?? sortOrder
        let sorted = visibleTracks
            .map {
                MacTrackTableRow(
                    id: $0.stableId,
                    track: $0,
                    artistName: artistNameResolver($0) ?? "",
                    albumName: albumTitle(for: $0),
                    albumYear: facts.albumYear(forTrack: $0),
                    playCount: playCountSortValue(for: $0)
                )
            }
            .sorted(using: sourceSort)
        displayedRows = sorted
    }

    // MARK: - 筛选（单选；先筛后排）

    /// 播放次数排序值：stableId 为空 = 未知（nil）；有 stableId 无记录 = 已知 0。
    func playCountSortValue(for track: Track) -> Int? {
        let trimmed = track.stableId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return playCountsByStableId[trimmed] ?? 0
    }

    var filterContext: TrackFilterContext {
        var years: [Int64: Int] = [:]
        for track in tracks {
            guard let albumId = track.albumId, years[albumId] == nil else { continue }
            if let year = facts.albumYear(forTrack: track) {
                years[albumId] = year
            }
        }
        return TrackFilterContext(albumYearsById: years, playCountsByStableId: playCountsByStableId)
    }

    /// 恢复上次筛选（macFilterPreference）。
    func restoreFilterPreference() {
        filter = TrackFilterPreference.loadOptional(key: TrackFilterPreference.macKey)
    }

    func prepareFilterOptions() {
        loadPlayCounts()
    }

    func loadPlayCounts() {
        Task {
            playCountsByStableId = await playCountsProvider.playCounts()
            if filter?.field == .playCount || sortSpec?.field == .playCount {
                syncDisplayedRows(album: albumFilter)
            }
        }
    }

    func filterDidChange() {
        TrackFilterPreference.save(filter, key: TrackFilterPreference.macKey)
        if filter?.field == .playCount {
            loadPlayCounts()
        } else {
            syncDisplayedRows(album: albumFilter)
        }
    }

    /// 筛选后空态（原内联 overlay；拆片时原样搬出）。
    @ViewBuilder
    var filterEmptyOverlay: some View {
        if filter != nil, !tracks.isEmpty, displayedRows.isEmpty {
            VStack(spacing: DesignTokens.space12) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .font(.system(size: DesignTokens.font32))
                    .foregroundColor(.secondary)
                Text("filter_empty_title".localized)
                    .foregroundColor(.secondary)
                Button("filter_empty_action".localized) {
                    filter = nil
                    filterDidChange()
                }
            }
        }
    }
}
