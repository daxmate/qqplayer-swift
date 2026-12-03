//
//  ListeningStatsService.swift
//  TingFi
//
//  播放统计页 / 历史时间线的**唯一数据入口**（P1-B8，2026-12-03）。
//
//  口径：play_history 每行 = 一次播放会话（PlayHistoryRecorder 结算时落一行），
//  与 TrackPlayCountsProvider / RecommendationEngine 的「每行一次播放」一致。
//  本文件只负责读：聚合下推 SQLite（GROUP BY / LIMIT），不新增 Track.playCount
//  字段，也不在视图层写 SQL；空库、已删除曲目、NULL 艺人/专辑、时区/夏令时都按
//  「安全降级」处理（见各方法注释）。
//

import Foundation
import GRDB

// MARK: - 展示模型

struct ListeningStatsSummary: Sendable, Equatable {
    var totalPlayCount: Int
    var uniqueTrackCount: Int
    var totalListeningDurationMs: Int64
    var playCountLast7Days: Int
    var playCountLast30Days: Int
}

enum ListeningStatsRanking: String, CaseIterable, Identifiable, Sendable {
    case tracks
    case artists
    case albums

    var id: String { rawValue }
}

enum ListeningStatsOrdering: String, CaseIterable, Identifiable, Sendable {
    case playCount
    case listeningTime

    var id: String { rawValue }
}

/// 排行条目。`title` 为 nil 表示历史里的曲目已从曲库删除（曲目榜会出现）；
/// 艺人/专辑榜用 INNER JOIN track，天然不含已删除曲目。
struct ListeningStatsTopItem: Identifiable, Sendable, Equatable {
    let id: String
    let title: String?
    let subtitle: String?
    let playCount: Int
    let listeningDurationMs: Int64
}

struct ListeningDailyPlayCount: Identifiable, Sendable, Equatable {
    let day: Date
    let playCount: Int

    var id: Date { day }
}

/// 历史时间线的一行；track 被删除时 title 为 nil，视图显示「已删除曲目」。
struct ListeningHistoryEntry: Identifiable, Sendable, Equatable {
    let id: Int64
    let trackStableId: String
    let title: String?
    let artistName: String?
    let albumTitle: String?
    let playedAt: Date
    let playDurationMs: Int64

    var isTrackAvailable: Bool { title != nil }
}

struct ListeningHistoryPage: Sendable, Equatable {
    let entries: [ListeningHistoryEntry]
    let hasMore: Bool
}

// MARK: - 查询服务

/// 纯读服务：持有 `DatabaseReader`（DatabaseManager 满足），可在后台线程调用。
/// `calendar` 可注入——「最近 7/30 天」和每日趋势都按**注入日历的本地自然日**分组，
/// 单测用固定时区即可复现跨日 / 夏令时边界。
struct ListeningStatsService: Sendable {
    private let database: DatabaseManager
    private let calendar: Calendar

    init(database: DatabaseManager, calendar: Calendar = .current) {
        self.database = database
        self.calendar = calendar
    }

    // MARK: 概览

    /// 总播放次数 / 去重曲目数 / 总收听时长 / 最近 7、30 天播放次数。
    /// 窗口按「含今天在内的最近 N 个自然日」计算（startOfDay 起算，DST 安全）。
    func summary(now: Date = Date()) throws -> ListeningStatsSummary {
        let todayStart = calendar.startOfDay(for: now)
        let start7 = calendar.date(byAdding: .day, value: -6, to: todayStart) ?? todayStart
        let start30 = calendar.date(byAdding: .day, value: -29, to: todayStart) ?? todayStart
        let timestamp7 = Int64(start7.timeIntervalSince1970)
        let timestamp30 = Int64(start30.timeIntervalSince1970)

        return try database.read { db in
            let total = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM play_history"
            ) ?? 0
            let uniqueTracks = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(DISTINCT track_stable_id) FROM play_history"
            ) ?? 0
            let duration = try Int64.fetchOne(
                db,
                sql: "SELECT COALESCE(SUM(play_duration_ms), 0) FROM play_history"
            ) ?? 0
            let last7 = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM play_history WHERE played_at >= ?",
                arguments: [timestamp7]
            ) ?? 0
            let last30 = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM play_history WHERE played_at >= ?",
                arguments: [timestamp30]
            ) ?? 0
            return ListeningStatsSummary(
                totalPlayCount: total,
                uniqueTrackCount: uniqueTracks,
                totalListeningDurationMs: duration,
                playCountLast7Days: last7,
                playCountLast30Days: last30
            )
        }
    }

    // MARK: 排行

    /// Top 曲目 / 艺人 / 专辑（按播放次数或播放时长排序）。
    /// - 曲目榜：LEFT JOIN，历史中已删除的曲目仍占位（title = nil）。
    /// - 艺人/专辑榜：JOIN track，已删除曲目的历史不计入（无法归属）。
    func topItems(
        ranking: ListeningStatsRanking,
        ordering: ListeningStatsOrdering,
        limit: Int = 10
    ) throws -> [ListeningStatsTopItem] {
        guard limit > 0 else { return [] }
        let orderClause = ordering == .playCount
            ? "play_count DESC, duration_ms DESC, item_title COLLATE NOCASE ASC"
            : "duration_ms DESC, play_count DESC, item_title COLLATE NOCASE ASC"

        let sql: String
        switch ranking {
        case .tracks:
            sql = """
            SELECT ph.track_stable_id AS item_id,
                   t.title AS item_title,
                   ar.name AS item_artist,
                   al.title AS item_album,
                   COUNT(*) AS play_count,
                   COALESCE(SUM(ph.play_duration_ms), 0) AS duration_ms
            FROM play_history ph
            LEFT JOIN track t ON t.stable_id = ph.track_stable_id
            LEFT JOIN artist ar ON ar.id = t.artist_id
            LEFT JOIN album al ON al.id = t.album_id
            GROUP BY ph.track_stable_id
            ORDER BY \(orderClause)
            LIMIT ?
            """
        case .artists:
            sql = """
            SELECT COALESCE(CAST(ar.id AS TEXT), '') AS item_id,
                   ar.name AS item_title,
                   NULL AS item_artist,
                   NULL AS item_album,
                   COUNT(*) AS play_count,
                   COALESCE(SUM(ph.play_duration_ms), 0) AS duration_ms
            FROM play_history ph
            JOIN track t ON t.stable_id = ph.track_stable_id
            LEFT JOIN artist ar ON ar.id = t.artist_id
            GROUP BY ar.id
            ORDER BY \(orderClause)
            LIMIT ?
            """
        case .albums:
            sql = """
            SELECT COALESCE(CAST(al.id AS TEXT), '') AS item_id,
                   al.title AS item_title,
                   ar.name AS item_artist,
                   NULL AS item_album,
                   COUNT(*) AS play_count,
                   COALESCE(SUM(ph.play_duration_ms), 0) AS duration_ms
            FROM play_history ph
            JOIN track t ON t.stable_id = ph.track_stable_id
            LEFT JOIN album al ON al.id = t.album_id
            LEFT JOIN artist ar ON ar.id = t.artist_id
            GROUP BY al.id
            ORDER BY \(orderClause)
            LIMIT ?
            """
        }

        return try database.read { db in
            try Row.fetchAll(db, sql: sql, arguments: [limit]).map { row in
                let itemId: String = row["item_id"]
                let title: String? = row["item_title"]
                let artist: String? = row["item_artist"]
                let album: String? = row["item_album"]
                let playCount: Int = row["play_count"]
                let duration: Int64 = row["duration_ms"]
                let subtitle: String?
                switch ranking {
                case .tracks:
                    subtitle = Self.joinedSubtitle(artist: artist, album: album)
                case .artists:
                    subtitle = nil
                case .albums:
                    subtitle = artist
                }
                return ListeningStatsTopItem(
                    id: itemId,
                    title: title,
                    subtitle: subtitle,
                    playCount: playCount,
                    listeningDurationMs: duration
                )
            }
        }
    }

    // MARK: 趋势

    /// 最近 `days` 个自然日的每日播放次数（含今天，按注入日历的本地日切分）。
    /// 实现：先在 Swift 侧算出每天 [start, end) 边界（DST 安全），再用一条
    /// `WITH days(...) LEFT JOIN play_history ... GROUP BY` 查询取计数——
    /// 单次查询、无 N+1，空日补 0。
    func dailyPlayCounts(days: Int = 30, now: Date = Date()) throws -> [ListeningDailyPlayCount] {
        let dayCount = max(1, days)
        let todayStart = calendar.startOfDay(for: now)
        var dayStarts: [Date] = []
        dayStarts.reserveCapacity(dayCount)
        for offset in stride(from: dayCount - 1, through: 0, by: -1) {
            let start = calendar.date(byAdding: .day, value: -offset, to: todayStart) ?? todayStart
            dayStarts.append(start)
        }

        var arguments: [Int64] = []
        var selects: [String] = []
        arguments.reserveCapacity(dayCount * 2)
        selects.reserveCapacity(dayCount)
        for start in dayStarts {
            let end = calendar.date(byAdding: .day, value: 1, to: start)
                ?? start.addingTimeInterval(24 * 60 * 60)
            selects.append("SELECT ?, ?")
            arguments.append(Int64(start.timeIntervalSince1970))
            arguments.append(Int64(end.timeIntervalSince1970))
        }

        let sql = """
        WITH days(start_ts, end_ts) AS (
            \(selects.joined(separator: " UNION ALL "))
        )
        SELECT d.start_ts AS start_ts,
               COUNT(ph.id) AS play_count
        FROM days d
        LEFT JOIN play_history ph
               ON ph.played_at >= d.start_ts AND ph.played_at < d.end_ts
        GROUP BY d.start_ts
        ORDER BY d.start_ts
        """

        return try database.read { db in
            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
            var counts: [Int64: Int] = [:]
            counts.reserveCapacity(rows.count)
            for row in rows {
                let start: Int64 = row["start_ts"]
                let count: Int = row["play_count"]
                counts[start] = count
            }
            return dayStarts.map { start in
                ListeningDailyPlayCount(
                    day: start,
                    playCount: counts[Int64(start.timeIntervalSince1970)] ?? 0
                )
            }
        }
    }

    // MARK: 历史时间线

    /// 按 played_at DESC、id DESC 分页；多取一条判断是否还有下一页。
    /// 已删除曲目的历史仍然返回（title = nil），由视图显示「已删除曲目」。
    func history(limit: Int = 50, offset: Int = 0) throws -> ListeningHistoryPage {
        let pageSize = max(1, limit)
        let safeOffset = max(0, offset)
        let sql = """
        SELECT ph.id AS id,
               ph.track_stable_id AS track_stable_id,
               t.title AS title,
               ar.name AS artist_name,
               al.title AS album_title,
               ph.played_at AS played_at,
               COALESCE(ph.play_duration_ms, 0) AS duration_ms
        FROM play_history ph
        LEFT JOIN track t ON t.stable_id = ph.track_stable_id
        LEFT JOIN artist ar ON ar.id = t.artist_id
        LEFT JOIN album al ON al.id = t.album_id
        ORDER BY ph.played_at DESC, ph.id DESC
        LIMIT ? OFFSET ?
        """

        return try database.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: sql,
                arguments: [pageSize + 1, safeOffset]
            )
            let hasMore = rows.count > pageSize
            let entries = rows.prefix(pageSize).map { row -> ListeningHistoryEntry in
                let id: Int64 = row["id"]
                let stableId: String = row["track_stable_id"]
                let title: String? = row["title"]
                let artist: String? = row["artist_name"]
                let album: String? = row["album_title"]
                let playedAt: Int64 = row["played_at"]
                let duration: Int64 = row["duration_ms"]
                return ListeningHistoryEntry(
                    id: id,
                    trackStableId: stableId,
                    title: title,
                    artistName: artist,
                    albumTitle: album,
                    playedAt: Date(timeIntervalSince1970: TimeInterval(playedAt)),
                    playDurationMs: duration
                )
            }
            return ListeningHistoryPage(entries: entries, hasMore: hasMore)
        }
    }

    // MARK: - Helpers

    private static func joinedSubtitle(artist: String?, album: String?) -> String? {
        let parts = [artist, album].compactMap { value -> String? in
            guard let value, !value.isEmpty else { return nil }
            return value
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
