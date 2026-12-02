//
//  SilenceProfileCache.swift
//  TingFi
//
//  静音扫描结果的内存缓存（有界 LRU，进程内有效，不落盘）。
//
//  背景：切曲时要快速决定跳过哪几段静音。同一首歌反复扫描纯属浪费——
//  解码一遍整曲远比重用一份几十个区间的小数组贵。本缓存按
//  「trackId + 文件 mtime + 参数版本」缓存扫描结果；文件被替换或参数口径变化
//  时旧结果自然失效。
//
//  并发：actor 串行化，所有插入 / 查询天然互斥；容量上限固定，淘汰最久未用条目。
//

import Foundation

/// 静音扫描结果缓存键。
///
/// mtime 用 Date? 而不是秒级时间戳：文件系统可能给到亚秒精度，直接透传
/// contentModificationDate 能避免同一秒内改写导致的误命中。
struct SilenceProfileCacheKey: Hashable, Sendable {
    let trackId: String
    let modificationDate: Date?
    /// 扫描参数 / 判定口径的版本号。口径变化时提升它，让旧结果整体失效。
    let parameterVersion: String
}

/// 有界 LRU 内存缓存（actor：并发插入 / 查询不会撕裂内部字典）。
actor SilenceProfileCache {
    private struct Entry {
        var ranges: [ClosedRange<TimeInterval>]
        var lastAccess: UInt64
    }

    private let capacity: Int
    private var storage: [SilenceProfileCacheKey: Entry] = [:]
    private var accessCounter: UInt64 = 0

    /// - Parameter capacity: 最多保留多少首歌的结果；小于 1 时按 1 处理。
    init(capacity: Int = 128) {
        self.capacity = max(1, capacity)
    }

    /// 读取缓存；命中时刷新该条目的最近使用顺序。
    func value(for key: SilenceProfileCacheKey) -> [ClosedRange<TimeInterval>]? {
        guard var entry = storage[key] else { return nil }
        accessCounter += 1
        entry.lastAccess = accessCounter
        storage[key] = entry
        return entry.ranges
    }

    /// 写入缓存；超容量时淘汰最久未用条目。
    func insert(_ ranges: [ClosedRange<TimeInterval>], for key: SilenceProfileCacheKey) {
        accessCounter += 1
        storage[key] = Entry(ranges: ranges, lastAccess: accessCounter)
        while storage.count > capacity {
            guard let oldest = storage.min(by: { $0.value.lastAccess < $1.value.lastAccess })?.key else {
                break
            }
            storage.removeValue(forKey: oldest)
        }
    }

    /// 当前条目数（测试与诊断用）。
    func count() -> Int {
        storage.count
    }

    /// 清空缓存（测试用；运行期切曲不依赖它）。
    func removeAll() {
        storage.removeAll()
        accessCounter = 0
    }
}
