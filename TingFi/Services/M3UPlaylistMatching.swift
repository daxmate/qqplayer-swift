//
//  M3UPlaylistMatching.swift
//  TingFi
//
//  M3U 条目 → 曲库曲目的四级匹配（纯逻辑，可单测）。
//
//  口径（2026-12-01 maintainer 定，别改）：
//    ① 条目的绝对路径（file:// URL 先解成路径）standardized 后与曲库 track 绝对路径精确匹配；
//    ② 相对路径先相对 M3U 所在目录解析，再按 ① 匹配；
//    ③ 仅文件名匹配（同名多首取曲库顺序第一首，并在结果里计数）；
//    ④ EXTINF 标题按 "Artist - Title" 拆开，标题+歌手归一化（忽略大小写/空白）后匹配，
//       双方时长都已知时差 ≤2s 才接受。
//  未命中跳过并计数；同一文件内重复路径（解析后）去重；同一曲目被多条命中只收一次。
//

import Foundation

/// 曲库侧参与匹配的最小投影（把 Track 拍平成纯值，匹配不再碰 DB）。
struct M3UMatchTrack: Equatable, Sendable {
    let stableId: String
    /// 绝对路径（standardized 后）。
    let absolutePath: String
    let fileName: String
    let title: String
    let artist: String?
    /// 时长（秒）；nil = 曲库不知道。
    let durationSeconds: Int?
}

struct M3UMatchOutcome: Equatable, Sendable {
    /// 解析出的条目总数（含重复与未匹配）。
    let totalEntries: Int
    /// 命中的曲目（保持 M3U 顺序、按 stableId 去重）。
    let matchedStableIds: [String]
    let unmatchedCount: Int
    /// 跳过数 = 重复路径 + 同一曲目重复命中。
    let duplicateCount: Int
    /// 仅文件名命中且同名候选 >1 的条目数（取第一首）。
    let ambiguousFileNameCount: Int

    var matchedCount: Int { matchedStableIds.count }
}

enum M3UTrackMatcher {
    /// 匹配索引（曲库只建一次，避免每条都线性扫全库）。
    private struct Index {
        var byPath: [String: M3UMatchTrack] = [:]
        var byFileName: [String: [M3UMatchTrack]] = [:]
        var byTitleArtist: [String: [M3UMatchTrack]] = [:]
        var byTitle: [String: [M3UMatchTrack]] = [:]

        init(tracks: [M3UMatchTrack]) {
            for track in tracks {
                byPath[track.absolutePath] = byPath[track.absolutePath] ?? track
                byFileName[track.fileName.lowercased(), default: []].append(track)
                let titleKey = M3UTrackMatcher.normalizedKey(track.title)
                if !titleKey.isEmpty {
                    byTitle[titleKey, default: []].append(track)
                    if let artist = track.artist, !M3UTrackMatcher.normalizedKey(artist).isEmpty {
                        let key = titleKey + M3UTrackMatcher.titleArtistSeparator + M3UTrackMatcher.normalizedKey(artist)
                        byTitleArtist[key, default: []].append(track)
                    }
                }
            }
        }
    }

    static func match(entries: [M3UEntry], tracks: [M3UMatchTrack], m3uDirectory: URL?) -> M3UMatchOutcome {
        let index = Index(tracks: tracks)

        var matchedStableIds: [String] = []
        var matched = Set<String>()
        var seenLocations = Set<String>()
        var duplicateCount = 0
        var unmatchedCount = 0
        var ambiguousFileNameCount = 0

        for entry in entries {
            let resolvedPath = resolvedPath(for: entry.location, relativeTo: m3uDirectory)
            let dedupeKey = resolvedPath ?? entry.location.trimmingCharacters(in: .whitespaces)
            if seenLocations.contains(dedupeKey) {
                duplicateCount += 1
                continue
            }
            seenLocations.insert(dedupeKey)

            guard let track = match(
                entry: entry,
                resolvedPath: resolvedPath,
                index: index,
                ambiguousFileNameCount: &ambiguousFileNameCount
            ) else {
                unmatchedCount += 1
                continue
            }

            if matched.contains(track.stableId) {
                duplicateCount += 1
            } else {
                matched.insert(track.stableId)
                matchedStableIds.append(track.stableId)
            }
        }

        // 兜底：未匹配 = 总数 - 命中 - 跳过（含上面因重复直接 continue 的条目）。
        let accounted = matchedStableIds.count + duplicateCount + unmatchedCount
        let missing = max(0, entries.count - accounted)
        return M3UMatchOutcome(
            totalEntries: entries.count,
            matchedStableIds: matchedStableIds,
            unmatchedCount: unmatchedCount + missing,
            duplicateCount: duplicateCount,
            ambiguousFileNameCount: ambiguousFileNameCount
        )
    }

    // MARK: - 单条匹配

    private static func match(
        entry: M3UEntry,
        resolvedPath: String?,
        index: Index,
        ambiguousFileNameCount: inout Int
    ) -> M3UMatchTrack? {
        // ① / ② 绝对路径精确匹配（相对路径已在 resolvedPath 里解析成绝对路径）。
        if let resolvedPath, let track = index.byPath[resolvedPath] {
            return track
        }

        // ③ 仅文件名。
        if let fileName = fileName(of: resolvedPath ?? entry.location) {
            let candidates = index.byFileName[fileName.lowercased()] ?? []
            if candidates.count > 1 { ambiguousFileNameCount += 1 }
            if let first = candidates.first { return first }
        }

        // ④ 标题 + 歌手（时长容差 2s）；缺歌手时退回仅标题。
        let parts = splitTitle(entry.title)
        guard let title = parts.title else { return nil }
        let titleKey = normalizedKey(title)
        guard !titleKey.isEmpty else { return nil }

        let candidates: [M3UMatchTrack]
        if let artist = parts.artist, !normalizedKey(artist).isEmpty {
            candidates = index.byTitleArtist[titleKey + titleArtistSeparator + normalizedKey(artist)] ?? []
        } else {
            candidates = index.byTitle[titleKey] ?? []
        }
        return candidates.first { durationCompatible(entry.durationSeconds, $0.durationSeconds) }
    }

    // MARK: - 路径 / 标题工具（纯函数，测试直接调）

    /// 路径行 → standardized 绝对路径。file:// URL 先解路径；相对路径相对 M3U 目录。
    /// 无法解析（空、相对但目录未知）→ nil。
    static func resolvedPath(for location: String, relativeTo directory: URL?) -> String? {
        let raw = location.trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { return nil }

        if raw.lowercased().hasPrefix("file:") {
            if let url = URL(string: raw), url.isFileURL {
                return url.standardizedFileURL.path
            }
            // 非法 URL 形态的 file: 行：按普通路径兜底。
        }

        let decoded = raw.removingPercentEncoding ?? raw
        if decoded.hasPrefix("/") {
            return URL(fileURLWithPath: decoded).standardizedFileURL.path
        }
        guard let directory else { return nil }
        return directory.appendingPathComponent(decoded).standardizedFileURL.path
    }

    /// 路径行 → 文件名（无路径分隔符时就是原文）。
    static func fileName(of location: String) -> String? {
        let raw = location.trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { return nil }
        if raw.lowercased().hasPrefix("file:"), let url = URL(string: raw), url.isFileURL {
            return url.lastPathComponent.isEmpty ? nil : url.lastPathComponent
        }
        let decoded = raw.removingPercentEncoding ?? raw
        let name = (decoded as NSString).lastPathComponent
        return name.isEmpty ? nil : name
    }

    /// "Artist - Title" → (artist, title)；没有分隔符时 artist = nil、title = 原文。
    static func splitTitle(_ raw: String?) -> (artist: String?, title: String?) {
        let text = (raw ?? "").trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return (nil, nil) }
        guard let range = text.range(of: " - ") else { return (nil, text) }
        let artist = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        let title = String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        guard !artist.isEmpty, !title.isEmpty else { return (nil, text) }
        return (artist, title)
    }

    static func normalizedKey(_ value: String) -> String {
        value.lowercased().filter { !$0.isWhitespace }
    }

    private static let titleArtistSeparator = "\u{1F}"

    private static func durationCompatible(_ entry: Int?, _ track: Int?) -> Bool {
        guard let entry, let track, entry >= 0, track >= 0 else { return true }
        return abs(entry - track) <= 2
    }
}
