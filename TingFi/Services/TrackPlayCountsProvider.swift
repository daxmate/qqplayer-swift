import Foundation

//
//  TrackPlayCountsProvider.swift
//  TingFi
//
//  播放次数聚合的唯一数据源（2026-12-02 筛选补齐第二批）。
//  口径与 RecommendationDataSource 一致：play_history 每行算一次播放
//  （RecommendationEngine.swift · playCounts[trackStableId, default: 0] += 1）。
//
//  只在需要时加载（打开「播放次数」筛选菜单 / 已选该字段），结果进程内缓存；
//  列表刷新不重复拉全表。读取在后台线程，失败返回空字典，不崩、不阻塞主线程。
//

actor TrackPlayCountsProvider: TrackPlayCountsProviding {
    static let shared = TrackPlayCountsProvider()

    /// 缓存有效期：播放行为会改变计数，过期后允许下一次按需刷新。
    private let cacheLifetime: TimeInterval = 60

    private var cached: [String: Int]?
    private var cachedAt: Date?
    private var inFlight: Task<[String: Int], Never>?

    /// 曲目 stableId → 播放次数（无记录 = 0，由调用方按缺省处理）。
    func playCounts() async -> [String: Int] {
        if let cached, let cachedAt, Date().timeIntervalSince(cachedAt) < cacheLifetime {
            return cached
        }
        if let inFlight {
            return await inFlight.value
        }
        let task = Task.detached(priority: .utility) { () -> [String: Int] in
            do {
                return try DatabaseManager.shared.read { db in
                    var counts: [String: Int] = [:]
                    for play in try PlayHistoryEntry.fetchAll(db) {
                        counts[play.trackStableId, default: 0] += 1
                    }
                    return counts
                }
            } catch {
                AppLog.error(.ui, "Failed to load play counts for filter: \(error)")
                return [:]
            }
        }
        inFlight = task
        let result = await task.value
        inFlight = nil
        cached = result
        cachedAt = Date()
        return result
    }

    /// 播放历史变更后可显式失效（当前筛选流程按 TTL 刷新，无需强制调用）。
    func invalidate() {
        cached = nil
        cachedAt = nil
    }
}
