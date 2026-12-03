//
//  ListeningStatsModel.swift
//  TingFi
//
//  统计页状态模型（P1-B8）：概览 / 排行 / 趋势 / 历史分页的加载与失败态。
//  DB 读在 detached task 里跑，不阻塞主线程；查询全部收敛在
//  ListeningStatsService（视图不写 SQL）。
//

import Foundation
import Observation

@MainActor
@Observable
final class ListeningStatsModel {
    enum Section: String, CaseIterable, Identifiable {
        case overview
        case history

        var id: String { rawValue }
    }

    static let topItemLimit = 10
    static let historyPageSize = 50
    static let trendDayCount = 30

    /// 当前分段：概览 / 历史。
    var section: Section = .overview
    /// 排行维度与排序方式（视图上的两个分段控件直接绑定）。
    var ranking: ListeningStatsRanking = .tracks
    var ordering: ListeningStatsOrdering = .playCount

    private(set) var summary: ListeningStatsSummary?
    private(set) var topItems: [ListeningStatsTopItem] = []
    private(set) var dailyPlayCounts: [ListeningDailyPlayCount] = []
    private(set) var historyEntries: [ListeningHistoryEntry] = []
    private(set) var hasMoreHistory = true

    private(set) var isLoadingOverview = false
    private(set) var isLoadingRanking = false
    private(set) var isLoadingHistory = false
    private(set) var loadError: String?

    private var service: ListeningStatsService?
    private var hasLoadedOverview = false

    // MARK: - 生命周期

    /// 由视图在 `.task` 里注入数据库连接（视图不直接持有 SQL / 服务）。
    func prepare(using database: DatabaseManager) {
        if service == nil {
            service = ListeningStatsService(database: database)
        }
    }

    func loadOverviewIfNeeded(database: DatabaseManager) async {
        prepare(using: database)
        guard !hasLoadedOverview else { return }
        hasLoadedOverview = true
        await reloadOverview()
    }

    // MARK: - 概览 / 趋势

    func reloadOverview() async {
        guard let service, !isLoadingOverview else { return }
        isLoadingOverview = true
        loadError = nil
        defer { isLoadingOverview = false }

        do {
            let summary = try await Task.detached(priority: .userInitiated) {
                try service.summary()
            }.value
            let dayCount = Self.trendDayCount
            let daily = try await Task.detached(priority: .userInitiated) {
                try service.dailyPlayCounts(days: dayCount)
            }.value
            self.summary = summary
            self.dailyPlayCounts = daily
        } catch {
            AppLog.error(.ui, "Failed to load listening stats overview: \(error)")
            loadError = error.localizedDescription
        }
    }

    // MARK: - 排行

    func reloadRanking() async {
        guard let service, !isLoadingRanking else { return }
        let ranking = self.ranking
        let ordering = self.ordering
        isLoadingRanking = true
        loadError = nil
        defer { isLoadingRanking = false }

        let limit = Self.topItemLimit
        do {
            topItems = try await Task.detached(priority: .userInitiated) {
                try service.topItems(
                    ranking: ranking,
                    ordering: ordering,
                    limit: limit
                )
            }.value
        } catch {
            AppLog.error(.ui, "Failed to load listening stats ranking: \(error)")
            loadError = error.localizedDescription
        }
    }

    // MARK: - 历史分页

    /// - Parameter reset: true 时从第一页重来（切换分段 / 手动刷新用）。
    func loadNextHistoryPage(reset: Bool = false) async {
        guard let service, !isLoadingHistory else { return }
        if !reset && !hasMoreHistory { return }
        if reset {
            historyEntries = []
            hasMoreHistory = true
        }
        let offset = historyEntries.count
        let pageSize = Self.historyPageSize
        isLoadingHistory = true
        loadError = nil
        defer { isLoadingHistory = false }

        do {
            let page = try await Task.detached(priority: .userInitiated) {
                try service.history(limit: pageSize, offset: offset)
            }.value
            historyEntries.append(contentsOf: page.entries)
            hasMoreHistory = page.hasMore
        } catch {
            AppLog.error(.ui, "Failed to load listening history page: \(error)")
            loadError = error.localizedDescription
        }
    }
}
