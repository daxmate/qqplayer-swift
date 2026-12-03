//
//  LastFMScrobbleQueue.swift
//  TingFi
//
//  离线 scrobble 队列：App Support 下的 JSON 文件。
//
//  - 入队去重（同一 artist + title + timestamp 只保留一条）。
//  - 失败重试指数退避：30s 起翻倍，封顶 1 小时。
//  - 条目最多保留 24 小时，过期丢弃（成功即整条删除）。
//
//  本文件只做文件读写 / 纯计算，不涉及网络与 UI。
//

import Foundation

enum LastFMScrobbleQueue {
    static let fileName = "lastfm-scrobble-queue.json"
    static let currentVersion = 1
    static let retentionSeconds: TimeInterval = 24 * 60 * 60
    static let baseBackoffSeconds: TimeInterval = 30
    static let maximumBackoffSeconds: TimeInterval = 60 * 60

    private struct Document: Codable {
        var version: Int
        var items: [LastFMScrobbleItem]
    }

    // MARK: - 位置

    static func defaultURL(fileManager: FileManager = .default) -> URL? {
        #if os(macOS)
            guard let root = LibraryRoot.macAppSupportRootURL(fileManager: fileManager) else {
                return nil
            }
            return root.appendingPathComponent(fileName)
        #else
            guard let root = fileManager.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first else { return nil }
            return root.appendingPathComponent(fileName)
        #endif
    }

    // MARK: - 读写

    static func load(from url: URL?, now: Date = Date()) -> [LastFMScrobbleItem] {
        guard let url,
              let data = try? Data(contentsOf: url),
              let document = try? JSONDecoder().decode(Document.self, from: data),
              document.version <= currentVersion
        else { return [] }
        return document.items.filter { !isExpired($0, at: now) }
    }

    static func save(_ items: [LastFMScrobbleItem], to url: URL?) throws {
        guard let url else { return }
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let document = Document(version: currentVersion, items: items)
        let data = try JSONEncoder().encode(document)
        try data.write(to: url, options: .atomic)
    }

    // MARK: - 规则

    /// 入队：同一次播放（identityKey 相同）只保留一条。
    static func enqueue(
        _ item: LastFMScrobbleItem,
        in items: [LastFMScrobbleItem]
    ) -> [LastFMScrobbleItem] {
        guard !items.contains(where: { $0.identityKey == item.identityKey }) else {
            return items
        }
        return items + [item]
    }

    static func isExpired(_ item: LastFMScrobbleItem, at date: Date) -> Bool {
        date.timeIntervalSince(item.firstQueuedAt) > retentionSeconds
    }

    /// 指数退避：attempts 0 → 30s，1 → 60s，2 → 120s … 封顶 1 小时。
    static func backoffSeconds(attempts: Int) -> TimeInterval {
        let exponent = max(0, min(attempts, 7))
        let delay = baseBackoffSeconds * pow(2, Double(exponent))
        return min(maximumBackoffSeconds, delay)
    }
}
