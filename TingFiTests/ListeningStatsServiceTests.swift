//
//  ListeningStatsServiceTests.swift
//  TingFiTests
//
//  P1-B8 数据层回归：summary / top 排行 / 每日趋势（含 DST）/ 历史分页 /
//  空库与已删除曲目的安全降级。使用生产 schema（DatabaseManager.createTables）
//  在内存库上跑真实 SQL。
//

import Foundation
import GRDB
import Testing

@testable import TingFi

struct ListeningStatsServiceTests {
    // MARK: - Fixtures

    /// 固定时区，避免测试机时区影响自然日切分。
    private static let shanghaiCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    private static let newYorkCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }()

    private static func makeStore() throws -> (DatabaseManager, DatabaseQueue) {
        let dbQueue = try DatabaseQueue()
        let manager = DatabaseManager(dbWriter: dbQueue)
        try manager.createTables()
        return (manager, dbQueue)
    }

    private static func insertArtist(_ db: Database, id: Int64, name: String) throws {
        try db.execute(
            sql: "INSERT INTO artist (id, name) VALUES (?, ?)",
            arguments: [id, name]
        )
    }

    private static func insertAlbum(_ db: Database, id: Int64, artistId: Int64, title: String) throws {
        try db.execute(
            sql: "INSERT INTO album (id, artist_id, title) VALUES (?, ?, ?)",
            arguments: [id, artistId, title]
        )
    }

    private static func insertTrack(
        _ db: Database,
        stableId: String,
        title: String,
        artistId: Int64?,
        albumId: Int64?
    ) throws {
        try db.execute(
            sql: """
            INSERT INTO track (stable_id, title, path, artist_id, album_id, duration_ms)
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            arguments: [stableId, title, "/tmp/\(stableId).flac", artistId, albumId, 180_000]
        )
    }

    private static func insertPlay(
        _ db: Database,
        stableId: String,
        at date: Date,
        durationMs: Int64
    ) throws {
        try db.execute(
            sql: """
            INSERT INTO play_history (track_stable_id, played_at, play_duration_ms)
            VALUES (?, ?, ?)
            """,
            arguments: [stableId, Int64(date.timeIntervalSince1970), durationMs]
        )
    }

    /// 上海时区（无夏令时）的固定日期。
    private static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        return shanghaiCalendar.date(from: components)!
    }

    /// 纽约时区（夏令时用例）。
    private static func newYorkDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        return newYorkCalendar.date(from: components)!
    }

    // MARK: - Summary

    @Test("summary：总次数 / 去重曲目 / 总时长 / 7、30 天窗口")
    func summaryCountsAndWindows() throws {
        let (manager, dbQueue) = try Self.makeStore()
        let calendar = Self.shanghaiCalendar
        let now = Self.date(2026, 5, 10, 12, 0)

        try dbQueue.write { db in
            try Self.insertPlay(db, stableId: "a", at: now.addingTimeInterval(-3600), durationMs: 1_000)
            try Self.insertPlay(db, stableId: "a", at: now.addingTimeInterval(-86400), durationMs: 2_000)
            try Self.insertPlay(db, stableId: "a", at: now.addingTimeInterval(-2 * 86400), durationMs: 3_000)
            // 8 天前：不在最近 7 天，但在最近 30 天内。
            try Self.insertPlay(db, stableId: "b", at: now.addingTimeInterval(-8 * 86400), durationMs: 4_000)
            // 40 天前：两个窗口都不算。
            try Self.insertPlay(db, stableId: "b", at: now.addingTimeInterval(-40 * 86400), durationMs: 5_000)
        }

        let service = ListeningStatsService(database: manager, calendar: calendar)
        let summary = try service.summary(now: now)

        #expect(summary.totalPlayCount == 5)
        #expect(summary.uniqueTrackCount == 2)
        #expect(summary.totalListeningDurationMs == 15_000)
        #expect(summary.playCountLast7Days == 3)
        #expect(summary.playCountLast30Days == 4)
    }

    @Test("summary：空库全部为 0")
    func summaryEmptyDatabase() throws {
        let (manager, _) = try Self.makeStore()
        let service = ListeningStatsService(database: manager, calendar: Self.shanghaiCalendar)
        let summary = try service.summary(now: Date())

        #expect(summary.totalPlayCount == 0)
        #expect(summary.uniqueTrackCount == 0)
        #expect(summary.totalListeningDurationMs == 0)
        #expect(summary.playCountLast7Days == 0)
        #expect(summary.playCountLast30Days == 0)
    }

    // MARK: - Ranking

    @Test("topTracks：按次数 / 时长排序与 limit")
    func topTracksOrdering() throws {
        let (manager, dbQueue) = try Self.makeStore()
        let calendar = Self.shanghaiCalendar
        let now = Self.date(2026, 5, 10, 12, 0)

        try dbQueue.write { db in
            try Self.insertArtist(db, id: 1, name: "Artist A")
            try Self.insertAlbum(db, id: 10, artistId: 1, title: "Album X")
            try Self.insertArtist(db, id: 2, name: "Artist B")
            try Self.insertAlbum(db, id: 20, artistId: 2, title: "Album Y")
            try Self.insertTrack(db, stableId: "a", title: "Song A", artistId: 1, albumId: 10)
            try Self.insertTrack(db, stableId: "b", title: "Song B", artistId: 2, albumId: 20)

            // a：3 次、总 3 秒；b：1 次、总 100 秒。
            try Self.insertPlay(db, stableId: "a", at: now, durationMs: 1_000)
            try Self.insertPlay(db, stableId: "a", at: now, durationMs: 1_000)
            try Self.insertPlay(db, stableId: "a", at: now, durationMs: 1_000)
            try Self.insertPlay(db, stableId: "b", at: now, durationMs: 100_000)
        }

        let service = ListeningStatsService(database: manager, calendar: calendar)
        let byCount = try service.topItems(ranking: .tracks, ordering: .playCount)
        #expect(byCount.map(\.id) == ["a", "b"])
        #expect(byCount[0].playCount == 3)
        #expect(byCount[0].title == "Song A")
        #expect(byCount[0].subtitle == "Artist A · Album X")

        let byDuration = try service.topItems(ranking: .tracks, ordering: .listeningTime)
        #expect(byDuration.map(\.id) == ["b", "a"])

        let limited = try service.topItems(ranking: .tracks, ordering: .playCount, limit: 1)
        #expect(limited.count == 1)
        #expect(limited[0].id == "a")
    }

    @Test("topArtists / topAlbums：按艺人/专辑聚合并排除已删除曲目")
    func topArtistsAndAlbums() throws {
        let (manager, dbQueue) = try Self.makeStore()
        let calendar = Self.shanghaiCalendar
        let now = Self.date(2026, 5, 10, 12, 0)

        try dbQueue.write { db in
            try Self.insertArtist(db, id: 1, name: "Artist A")
            try Self.insertAlbum(db, id: 10, artistId: 1, title: "Album X")
            try Self.insertTrack(db, stableId: "a", title: "Song A", artistId: 1, albumId: 10)
            try Self.insertPlay(db, stableId: "a", at: now, durationMs: 1_000)
            try Self.insertPlay(db, stableId: "a", at: now, durationMs: 1_000)
            // 已删除曲目的历史：曲目榜保留，艺人/专辑榜排除。
            try Self.insertPlay(db, stableId: "ghost", at: now, durationMs: 9_000)
        }

        let service = ListeningStatsService(database: manager, calendar: calendar)

        let artists = try service.topItems(ranking: .artists, ordering: .playCount)
        #expect(artists.count == 1)
        #expect(artists[0].title == "Artist A")
        #expect(artists[0].playCount == 2)

        let albums = try service.topItems(ranking: .albums, ordering: .playCount)
        #expect(albums.count == 1)
        #expect(albums[0].title == "Album X")
        #expect(albums[0].subtitle == "Artist A")

        let tracks = try service.topItems(ranking: .tracks, ordering: .playCount)
        #expect(tracks.contains { $0.id == "ghost" && $0.title == nil })
        #expect(tracks.contains { $0.id == "a" && $0.title == "Song A" })
    }

    // MARK: - Daily trend

    @Test("dailyPlayCounts：按本地自然日分组、空日补 0、顺序稳定")
    func dailyBuckets() throws {
        let (manager, dbQueue) = try Self.makeStore()
        let calendar = Self.shanghaiCalendar
        let now = Self.date(2026, 5, 10, 9, 0)

        try dbQueue.write { db in
            // 5/9 23:30 与 5/9 00:10 同属一天。
            try Self.insertPlay(db, stableId: "a", at: Self.date(2026, 5, 9, 23, 30), durationMs: 1_000)
            try Self.insertPlay(db, stableId: "a", at: Self.date(2026, 5, 9, 0, 10), durationMs: 1_000)
            // 5/10 00:05 属于今天。
            try Self.insertPlay(db, stableId: "a", at: Self.date(2026, 5, 10, 0, 5), durationMs: 1_000)
            // 窗口外（4/1）。
            try Self.insertPlay(db, stableId: "a", at: Self.date(2026, 4, 1, 12, 0), durationMs: 1_000)
        }

        let service = ListeningStatsService(database: manager, calendar: calendar)
        let days = try service.dailyPlayCounts(days: 3, now: now)

        #expect(days.count == 3)
        #expect(days.map(\.playCount) == [0, 2, 1])
        #expect(days.map { calendar.startOfDay(for: $0.day) } == days.map(\.day))
        #expect(days[0].day == Self.date(2026, 5, 8, 0, 0))
        #expect(days[2].day == Self.date(2026, 5, 10, 0, 0))
    }

    @Test("dailyPlayCounts：夏令时切换日仍按本地日切分")
    func dailyBucketsAcrossDST() throws {
        // 2026-03-08 美国东部进入夏令时（02:00 → 03:00）。
        let (manager, dbQueue) = try Self.makeStore()
        let calendar = Self.newYorkCalendar
        let now = Self.newYorkDate(2026, 3, 8, 12, 0)

        try dbQueue.write { db in
            try Self.insertPlay(db, stableId: "a", at: Self.newYorkDate(2026, 3, 8, 1, 30), durationMs: 1_000)
            try Self.insertPlay(db, stableId: "a", at: Self.newYorkDate(2026, 3, 8, 3, 30), durationMs: 1_000)
            try Self.insertPlay(db, stableId: "a", at: Self.newYorkDate(2026, 3, 7, 23, 30), durationMs: 1_000)
        }

        let service = ListeningStatsService(database: manager, calendar: calendar)
        let days = try service.dailyPlayCounts(days: 2, now: now)

        #expect(days.map(\.playCount) == [1, 2])
    }

    // MARK: - History

    @Test("history：分页无重复无遗漏，按时间倒序")
    func historyPagination() throws {
        let (manager, dbQueue) = try Self.makeStore()
        let calendar = Self.shanghaiCalendar
        let base = Self.date(2026, 5, 1, 8, 0)

        try dbQueue.write { db in
            for index in 0 ..< 5 {
                try Self.insertPlay(
                    db,
                    stableId: "s\(index)",
                    at: base.addingTimeInterval(TimeInterval(index * 60)),
                    durationMs: 1_000
                )
            }
        }

        let service = ListeningStatsService(database: manager, calendar: calendar)
        let first = try service.history(limit: 2, offset: 0)
        let second = try service.history(limit: 2, offset: 2)
        let third = try service.history(limit: 2, offset: 4)

        #expect(first.entries.map(\.trackStableId) == ["s4", "s3"])
        #expect(first.hasMore)
        #expect(second.entries.map(\.trackStableId) == ["s2", "s1"])
        #expect(second.hasMore)
        #expect(third.entries.map(\.trackStableId) == ["s0"])
        #expect(third.hasMore == false)

        let allIds = (first.entries + second.entries + third.entries).map(\.id)
        #expect(Set(allIds).count == 5)
    }

    @Test("history：曲目被删除时仍返回记录并标记 title=nil")
    func historyDeletedTrack() throws {
        let (manager, dbQueue) = try Self.makeStore()
        let calendar = Self.shanghaiCalendar
        let now = Self.date(2026, 5, 10, 12, 0)

        try dbQueue.write { db in
            try Self.insertPlay(db, stableId: "gone", at: now, durationMs: 1_000)
        }

        let service = ListeningStatsService(database: manager, calendar: calendar)
        let page = try service.history(limit: 50, offset: 0)

        #expect(page.entries.count == 1)
        #expect(page.entries[0].title == nil)
        #expect(page.entries[0].isTrackAvailable == false)
        #expect(page.hasMore == false)
    }

    @Test("history：空库返回空页")
    func historyEmptyDatabase() throws {
        let (manager, _) = try Self.makeStore()
        let service = ListeningStatsService(database: manager, calendar: Self.shanghaiCalendar)
        let page = try service.history()

        #expect(page.entries.isEmpty)
        #expect(page.hasMore == false)
    }
}
