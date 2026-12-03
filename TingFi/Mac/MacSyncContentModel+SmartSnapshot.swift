//
//  MacSyncContentModel+SmartSnapshot.swift
//  TingFi
//
//  P1b（2026-11-16）：选择集入口（含智能源整组勾选 = 快照）——从
//  `MacSyncContentModel.swift` 原样搬出（结构预算：单文件 ≤ 600 行，语义零变化）。
//  声明仍是 `MacSyncContentModel` 的成员，只是换了文件；为此把被本扩展访问的
//  成员从 `private` 提为 `internal`（**只改可见性**）。
//

import Foundation

@MainActor
extension MacSyncContentModel {
    // MARK: - 选择集

    /// 切到「全曲库」模式（View 二次确认后才调）。
    func setLibraryWide() { setMode(.library) }

    /// 切到歌单级（保留已勾选的歌单）。
    func setPlaylistsMode() { setMode(.playlists) }

    /// 切到单曲级（保留已勾选的单曲）。
    func setTracksMode() { setMode(.tracks) }

    /// 勾选 / 取消勾选一个歌单（智能源快照原样保留）。
    func togglePlaylist(_ id: String) {
        var picks = selectedPlaylistIDs
        if picks.contains(id) { picks.remove(id) } else { picks.insert(id) }
        applyPicks(
            mode: .playlists,
            playlistIDs: picks,
            trackPaths: selectedTrackPaths,
            smartSnapshots: smartSnapshots
        )
    }

    /// 勾选 / 取消勾选一个智能源（P1b 口径：**整组勾选 = 快照**）。
    ///
    /// - 本端（上传方向）：同步取该来源**当前**曲目 → 写入快照。
    /// - 对端（下载方向）：分页拉对端该来源**当前**曲目 → 聚合写入同一张快照表；
    ///   之后源变化不跟随（用户 2026-11-16 拍板），取消勾选 = 删快照。
    /// - 源 0 首：**不写入** + 返回行内提示（复用既有「没有找到歌曲」文案，不新增键）。
    /// - 失败：不写入，返回既有对端失败提示键（行内展示，不阻塞列表）。
    /// - `generation` 守卫：方向切换 / 关面板后返回的结果一律丢弃。
    ///
    /// 返回值 = 本次操作产生的行内提示（nil = 无提示）。提示由 View 用 `@State` 持有，
    /// 不进模型发布状态（避免新增迁移家族标记）。
    @discardableResult
    func toggleSmartSource(_ ref: SyncBrowseSourceRef) async -> String? {
        guard ref.kind == .smart else { return nil }
        if isSmartSourceSelected(ref.id) {
            apply(selection.removingSmartSnapshot(sourceID: ref.id))
            return nil
        }
        switch source {
        case .local:
            let paths = currentRelativePaths(of: ref)
            guard !paths.isEmpty else { return "sync_run_tracks_empty".localized }
            apply(selection.settingSmartSnapshot(sourceID: ref.id, paths: paths))
            return nil
        case .peer:
            return await applyPeerSmartSnapshot(ref)
        case .none:
            return nil
        }
    }

    /// 对端智能源 → 快照：逐页拉取（query 空 = 该来源全量），聚合后走唯一写入口。
    ///
    /// 帧互斥：对端客户端一条帧链只应有**一个**在途请求——先取消在途曲目加载并换新
    /// 客户端（与方向切换同一条既有路径，不新造锁），再开始分页。
    private func applyPeerSmartSnapshot(_ ref: SyncBrowseSourceRef) async -> String? {
        guard let peer else { return peerContentUnavailableError().messageKey.localized }
        let token = SyncSmartSnapshotToken(generation: generation)
        cancelInFlightTrackLoad()
        var pagePaths: [[String]] = []
        var offset = 0
        do {
            while true {
                let page = try await peer.loadTrackPage(source: ref, query: "", offset: offset)
                guard token.isCurrent(generation) else { return nil }
                pagePaths.append(page.options.map(\.relativePath))
                // 空页仍 hasMore 时兜底退出（与本地分页同一口径），不无限拉。
                guard page.hasMore, !page.options.isEmpty else { break }
                offset += page.options.count
            }
        } catch {
            guard token.isCurrent(generation) else { return nil }
            let mapped = SyncUIPeerContentError.from(error)
            // 本端取消（方向切换 / 关面板）不是失败，不弹提示。
            if case .cancelled = mapped { return nil }
            return mapped.messageKey.localized
        }
        switch SyncSmartSnapshotPlan.decide(isSelected: false, pagePaths: pagePaths) {
        case let .write(paths):
            apply(selection.settingSmartSnapshot(sourceID: ref.id, paths: paths))
            return nil
        case .remove:
            return nil
        case .empty:
            return "sync_run_tracks_empty".localized
        }
    }

    /// 取快照前的帧互斥：有在途曲目加载才取消（无在途不扰动客户端）。
    /// isLoadingTracks 在起任务前同步置位，是「有在途请求」的可靠判据。
    private func cancelInFlightTrackLoad() {
        guard isLoadingTracks else { return }
        loadTask?.cancel()
        peer?.cancelInFlight()
    }

    /// 该来源**当前**曲目全集（按既有分页链路逐页取；不新写 SQL / 网络）。
    private func currentRelativePaths(of source: SyncBrowseSourceRef) -> [String] {
        var paths: [String] = []
        var offset = 0
        while true {
            let page = local.trackPage(source: source, query: "", offset: offset)
            paths.append(contentsOf: page.options.map(\.relativePath))
            guard page.hasMore, !page.options.isEmpty else { break }
            offset += page.options.count
        }
        return paths
    }

    /// 勾选 / 取消勾选一首歌。
    func toggleTrack(_ relativePath: String) {
        var picks = selectedTrackPaths
        if picks.contains(relativePath) { picks.remove(relativePath) } else { picks.insert(relativePath) }
        applyPicks(
            mode: .tracks,
            playlistIDs: selectedPlaylistIDs,
            trackPaths: picks,
            smartSnapshots: smartSnapshots
        )
    }

    /// 手动指定单曲集合（替换整个单曲级选择）。
    func setManualTracks(_ relativePaths: [String]) {
        applyPicks(
            mode: .tracks,
            playlistIDs: selectedPlaylistIDs,
            trackPaths: Set(relativePaths),
            smartSnapshots: smartSnapshots
        )
    }

    /// 清空选择（不推不拉）。
    func clearSelection() { clearSelection(persist: true) }
}
