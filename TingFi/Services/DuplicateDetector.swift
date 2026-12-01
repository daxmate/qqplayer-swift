//
//  DuplicateDetector.swift
//  TingFi
//
//  「查找重复歌曲」的**唯一判定口径**（2026-12-01 B4 批，纯逻辑可单测）。
//
//  输入是 Track 的检测快照（`DuplicateCandidate`），输出分组；不访问 DB / 文件系统 / UI。
//  口径（与任务书 §2 逐条对应）：
//    · 精确重复：`contentHash` 非空且相等 → 同组（kind = exact）；
//    · 疑似重复：标题 + 歌手归一化（去首尾空白、大小写不敏感、连续空白折叠）后相等，
//      且两侧时长均已知、差值 ≤ 1.5s → 同组（kind = likely）；
//    · 同一曲目同时落入两种关系 → 并查集合并，只出现在一个最终组；
//      组内只要含 exact 证据，组 kind = exact，否则 likely；
//    · 单曲组不输出；组按「可回收空间」降序，其次按组内曲目数降序。
//
//  组合建议（`keeperStableId`）：组内体积最大 → 码率最高 → 时长最长 → stableId 升序；
//  UI 用它做「默认保留一首、勾选其余」的默认值。
//
// target: 两端共享（iOS + TingFiMac 白名单）。
//

import Foundation

/// 参与重复检测的曲目快照（Track 的检测所需字段；不含 DB / 文件系统依赖）。
struct DuplicateCandidate: Identifiable, Sendable, Equatable {
    let stableId: String
    let title: String
    let artistName: String
    let albumTitle: String?
    let path: String
    let durationMs: Int?
    let fileSize: Int64?
    let contentHash: String?

    var id: String { stableId }

    /// 文件格式（按路径扩展名大写；无扩展名 → nil）。
    var formatLabel: String? {
        let ext = (path as NSString).pathExtension
        return ext.isEmpty ? nil : ext.uppercased()
    }

    /// 有效码率（kbps，按文件大小 / 时长估算；任一缺失 → nil）。
    var bitrateKbps: Int? {
        guard let size = fileSize, size > 0, let duration = durationMs, duration > 0 else { return nil }
        let bitsPerSecond = Double(size) * 8.0 / (Double(duration) / 1000.0)
        return Int((bitsPerSecond / 1000.0).rounded())
    }

    /// 人类可读时长（m:ss / h:mm:ss）。
    var formattedDuration: String? {
        guard let duration = durationMs, duration > 0 else { return nil }
        let totalSeconds = duration / 1000
        let seconds = totalSeconds % 60
        let minutes = (totalSeconds / 60) % 60
        let hours = totalSeconds / 3600
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}

/// 一个重复分组（输出模型；两端共用）。
struct DuplicateGroup: Identifiable, Sendable, Equatable {
    enum Kind: String, Sendable {
        /// 组内存在内容哈希一致的证据。
        case exact
        /// 仅标题 + 歌手归一化 + 时长接近。
        case likely
    }

    /// 组内 stableId 排序后的最小值（与 keeper 无关，重扫后保持稳定）。
    let id: String
    let kind: Kind
    /// 组内全部曲目（首项 = 建议保留的 keeper）。
    let tracks: [DuplicateCandidate]
    /// 可回收空间 = 组内已知大小之和 - 最大文件大小（大小未知的曲目不参与）。
    let reclaimableBytes: Int64

    /// 建议保留的曲目（排序后首项）。
    var keeper: DuplicateCandidate? { tracks.first }

    /// 除 keeper 外的重复副本。
    var duplicateTracks: [DuplicateCandidate] { Array(tracks.dropFirst()) }

    /// 可回收空间的人类可读文案（ByteCountFormatter，与回收区同一风格）。
    var formattedReclaimable: String? {
        guard reclaimableBytes > 0 else { return nil }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: reclaimableBytes)
    }
}

/// 重复检测口径（纯逻辑，无副作用）。
enum DuplicateDetector {
    /// 疑似重复的时长容差（毫秒）。
    static let durationToleranceMs = 1500

    /// 输入曲目快照 → 重复分组（单曲组不输出）。
    static func groups(from candidates: [DuplicateCandidate]) -> [DuplicateGroup] {
        guard candidates.count > 1 else { return [] }

        var unionFind = UnionFind(count: candidates.count)
        var exactEvidence = Array(repeating: false, count: candidates.count)

        // 1) 精确重复：内容哈希非空且相等。
        var hashBuckets: [String: [Int]] = [:]
        for (index, candidate) in candidates.enumerated() {
            guard let hash = normalizedHash(candidate.contentHash) else { continue }
            hashBuckets[hash, default: []].append(index)
        }
        for indices in hashBuckets.values where indices.count > 1 {
            for index in indices {
                exactEvidence[index] = true
            }
            for index in indices.dropFirst() {
                unionFind.union(indices[0], index)
            }
        }

        // 2) 疑似重复：标题 + 歌手归一化相等，且时长均已知、差值 ≤ 容差。
        var likelyBuckets: [String: [Int]] = [:]
        for (index, candidate) in candidates.enumerated() {
            let key = likelyKey(title: candidate.title, artist: candidate.artistName)
            likelyBuckets[key, default: []].append(index)
        }
        for indices in likelyBuckets.values where indices.count > 1 {
            for i in 0 ..< (indices.count - 1) {
                for j in (i + 1) ..< indices.count {
                    let first = candidates[indices[i]]
                    let second = candidates[indices[j]]
                    guard durationsAreClose(first.durationMs, second.durationMs) else { continue }
                    unionFind.union(indices[i], indices[j])
                }
            }
        }

        // 3) 汇总各连通分量。
        var components: [Int: [Int]] = [:]
        for index in candidates.indices {
            components[unionFind.find(index), default: []].append(index)
        }

        var groups: [DuplicateGroup] = []
        for indices in components.values where indices.count > 1 {
            let hasExact = indices.contains { exactEvidence[$0] }
            let members = indices.map { candidates[$0] }.sorted(by: isPreferredKeeper)
            let reclaimable = Self.reclaimableBytes(of: members)
            let id = indices.map { candidates[$0].stableId }.min() ?? members[0].stableId
            groups.append(
                DuplicateGroup(
                    id: id,
                    kind: hasExact ? .exact : .likely,
                    tracks: members,
                    reclaimableBytes: reclaimable
                )
            )
        }

        return groups.sorted { lhs, rhs in
            if lhs.reclaimableBytes != rhs.reclaimableBytes {
                return lhs.reclaimableBytes > rhs.reclaimableBytes
            }
            if lhs.tracks.count != rhs.tracks.count {
                return lhs.tracks.count > rhs.tracks.count
            }
            return lhs.id < rhs.id
        }
    }

    // MARK: - 归一化

    /// 内容哈希归一化：空串 / 纯空白 → nil（=「未指纹」）。
    static func normalizedHash(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed.lowercased()
    }

    /// 疑似重复键：标题 + 歌手各自归一化（去首尾空白、大小写不敏感、连续空白折叠）。
    static func likelyKey(title: String, artist: String) -> String {
        normalize(title) + "\u{1F}" + normalize(artist)
    }

    private static func normalize(_ raw: String) -> String {
        raw.split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
    }

    private static func durationsAreClose(_ lhs: Int?, _ rhs: Int?) -> Bool {
        guard let lhs, let rhs else { return false }
        return abs(lhs - rhs) <= durationToleranceMs
    }

    // MARK: - 排序 / 可回收空间

    /// keeper 优先级：体积最大 → 码率最高 → 时长最长 → stableId 升序。
    private static func isPreferredKeeper(_ lhs: DuplicateCandidate, _ rhs: DuplicateCandidate) -> Bool {
        let lhsSize = lhs.fileSize ?? -1
        let rhsSize = rhs.fileSize ?? -1
        if lhsSize != rhsSize { return lhsSize > rhsSize }

        let lhsBitrate = lhs.bitrateKbps ?? -1
        let rhsBitrate = rhs.bitrateKbps ?? -1
        if lhsBitrate != rhsBitrate { return lhsBitrate > rhsBitrate }

        let lhsDuration = lhs.durationMs ?? -1
        let rhsDuration = rhs.durationMs ?? -1
        if lhsDuration != rhsDuration { return lhsDuration > rhsDuration }

        return lhs.stableId < rhs.stableId
    }

    private static func reclaimableBytes(of tracks: [DuplicateCandidate]) -> Int64 {
        let sizes = tracks.compactMap(\.fileSize)
        guard let largest = sizes.max() else { return 0 }
        return sizes.reduce(0, +) - largest
    }
}

// MARK: - 并查集（按秩合并 + 路径压缩）

private struct UnionFind {
    private var parents: [Int]
    private var ranks: [Int]

    init(count: Int) {
        parents = Array(0 ..< count)
        ranks = Array(repeating: 0, count: count)
    }

    mutating func find(_ index: Int) -> Int {
        var current = index
        while parents[current] != current {
            parents[current] = parents[parents[current]]
            current = parents[current]
        }
        return current
    }

    mutating func union(_ first: Int, _ second: Int) {
        let firstRoot = find(first)
        let secondRoot = find(second)
        guard firstRoot != secondRoot else { return }

        if ranks[firstRoot] < ranks[secondRoot] {
            parents[firstRoot] = secondRoot
        } else if ranks[firstRoot] > ranks[secondRoot] {
            parents[secondRoot] = firstRoot
        } else {
            parents[secondRoot] = firstRoot
            ranks[firstRoot] += 1
        }
    }
}
