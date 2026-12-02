import Foundation

//
//  TrackFiltering.swift
//  TingFi
//
//  iOS 曲库 / iOS 歌单 / macOS 曲库共用的「筛选」模型（2026-12-02 筛选补齐第二批）。
//
//  设计约束（任务包 §3.A）：
//    - 单选：任意时刻最多一个 TrackFilter（字段 + 值），选新值替换旧值。
//    - 与排序叠加：先筛选，再排序（调用方组合 TrackFiltering.filtered + TrackSorting.sorted）。
//    - 求值纯函数、禁止查库：上下文（专辑年份 / 播放次数）由调用方批量加载后传入。
//    - format 派生复用 TrackSorting.formatDisplay(forPath:)，不写第二份。
//    - 偏好持久化用稳定字符串编码（storageValue），必须可往返。
//

// MARK: - 字段

/// 筛选字段（顺序 = 菜单展示顺序）。
enum TrackFilterField: String, CaseIterable, Codable, Sendable {
    case format
    case sampleRate
    case year
    case playCount

    var localizedTitle: String {
        switch self {
        case .format: return "filter_format".localized
        case .sampleRate: return "filter_sample_rate".localized
        case .year: return "smart_decades".localized
        case .playCount: return "filter_play_count".localized
        }
    }
}

// MARK: - 值

/// 单个筛选值。未知（无扩展名 / 采样率缺失 / 专辑年份缺失）统一用 .unknown。
enum TrackFilterValue: Hashable, Sendable {
    case format(String)
    case sampleRate(Int)
    case decade(String)
    case unknown
    case playCountNever
    case playCountAtLeast(Int)
}

// MARK: - 筛选

/// 单选筛选：字段 + 值。构造时校验并归一化（format 大写）。
struct TrackFilter: Hashable, Sendable {
    let field: TrackFilterField
    let value: TrackFilterValue

    init?(field: TrackFilterField, value: TrackFilterValue) {
        switch (field, value) {
        case let (.format, .format(raw)):
            let normalized = raw.uppercased()
            guard !normalized.isEmpty else { return nil }
            self.value = .format(normalized)
        case (.format, .unknown), (.sampleRate, .unknown), (.year, .unknown):
            self.value = .unknown
        case let (.sampleRate, .sampleRate(rate)):
            guard rate > 0 else { return nil }
            self.value = .sampleRate(rate)
        case let (.year, .decade(key)):
            guard SmartPlaylistStore.decadeBucketDefinitions.contains(where: { $0.key == key }) else { return nil }
            self.value = .decade(key)
        case (.playCount, .playCountNever):
            self.value = .playCountNever
        case let (.playCount, .playCountAtLeast(minimum)):
            guard minimum >= 1 else { return nil }
            self.value = .playCountAtLeast(minimum)
        default:
            return nil
        }
        self.field = field
    }

    /// UserDefaults 稳定编码：format:FLAC / sampleRate:44100 / year:unknown /
    /// year:2020s（年代桶 key）/ playCount:never / playCount:>=10。
    var storageValue: String {
        switch value {
        case let .format(raw): return "\(field.rawValue):\(raw)"
        case let .sampleRate(rate): return "sampleRate:\(rate)"
        case let .decade(key): return "year:\(key)"
        case .unknown: return "\(field.rawValue):unknown"
        case .playCountNever: return "playCount:never"
        case let .playCountAtLeast(minimum): return "playCount:>=\(minimum)"
        }
    }

    init?(storageValue: String) {
        let parts = storageValue.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        // 「decade:」仅为读取兼容的年代前缀，等价于 year 字段（写入始终用 year）。
        let fieldToken = String(parts[0])
        guard let field = TrackFilterField(rawValue: fieldToken == "decade" ? "year" : fieldToken) else { return nil }
        let raw = String(parts[1])
        switch field {
        case .format:
            if raw == "unknown" {
                self.init(field: .format, value: .unknown)
            } else {
                self.init(field: .format, value: .format(raw))
            }
        case .sampleRate:
            if raw == "unknown" {
                self.init(field: .sampleRate, value: .unknown)
            } else if let rate = Int(raw) {
                self.init(field: .sampleRate, value: .sampleRate(rate))
            } else {
                return nil
            }
        case .year:
            if raw == "unknown" {
                self.init(field: .year, value: .unknown)
            } else if let year = Int(raw) {
                // legacy「year:2018」按年代归一化；新值直接是桶 key（year:2020s）。
                self.init(field: .year, value: .decade(SmartPlaylistStore.decadeKey(ofYear: year)))
            } else {
                self.init(field: .year, value: .decade(raw))
            }
        case .playCount:
            if raw == "never" {
                self.init(field: .playCount, value: .playCountNever)
            } else if raw.hasPrefix(">="), let minimum = Int(raw.dropFirst(2)) {
                self.init(field: .playCount, value: .playCountAtLeast(minimum))
            } else {
                return nil
            }
        }
    }
}

// MARK: - 菜单选项

/// 一个可选的筛选值（菜单条目）+ 当前曲目里命中的数量。
struct TrackFilterOption: Identifiable, Equatable, Sendable {
    let value: TrackFilterValue
    let title: String
    let count: Int

    var id: String {
        switch value {
        case let .format(raw): return "format:\(raw)"
        case let .sampleRate(rate): return "sampleRate:\(rate)"
        case let .decade(key): return "year:\(key)"
        case .unknown: return "unknown"
        case .playCountNever: return "playCount:never"
        case let .playCountAtLeast(minimum): return "playCount:>=\(minimum)"
        }
    }
}

// MARK: - 上下文

/// 筛选上下文：调用方一次性批量加载（禁止在求值里查库）；缺省 = 未知 / 0。
struct TrackFilterContext: Equatable, Sendable {
    var albumYearsById: [Int64: Int] = [:]
    var playCountsByStableId: [String: Int] = [:]
}

// MARK: - 持久化

/// 筛选偏好读写（UserDefaults）：nil = 无筛选（写空串）。命名对齐 TrackSortPreference。
enum TrackFilterPreference {
    static let macKey = "macFilterPreference"

    static func loadOptional(key: String) -> TrackFilter? {
        guard let raw = UserDefaults.standard.string(forKey: key), !raw.isEmpty else { return nil }
        return TrackFilter(storageValue: raw)
    }

    static func save(_ filter: TrackFilter?, key: String) {
        UserDefaults.standard.set(filter?.storageValue ?? "", forKey: key)
    }
}

// MARK: - 求值

enum TrackFiltering {
    /// 纯函数：先筛选（不改顺序）。filter == nil 原样返回。
    static func filtered(_ tracks: [Track], filter: TrackFilter?, context: TrackFilterContext) -> [Track] {
        guard let filter else { return tracks }
        return tracks.filter { matches($0, filter: filter, context: context) }
    }

    /// 纯函数求值入口：filter == nil 恒 true。
    static func matches(_ track: Track, filter: TrackFilter?, context: TrackFilterContext) -> Bool {
        guard let filter else { return true }
        switch filter.value {
        case let .format(expected):
            guard filter.field == .format else { return false }
            return TrackSorting.formatDisplay(forPath: track.path)?.uppercased() == expected.uppercased()
        case let .sampleRate(expected):
            guard filter.field == .sampleRate else { return false }
            return track.sampleRate == expected
        case let .decade(expected):
            guard filter.field == .year else { return false }
            let key = SmartPlaylistStore.decadeKey(ofYear: albumYear(for: track, context: context))
            return key == expected
        case .unknown:
            switch filter.field {
            case .format: return TrackSorting.formatDisplay(forPath: track.path) == nil
            case .sampleRate: return track.sampleRate == nil
            case .year: return SmartPlaylistStore.decadeKey(ofYear: albumYear(for: track, context: context)) == "unknown"
            case .playCount: return playCount(for: track, context: context) == 0
            }
        case .playCountNever:
            guard filter.field == .playCount else { return false }
            return playCount(for: track, context: context) == 0
        case let .playCountAtLeast(minimum):
            guard filter.field == .playCount else { return false }
            return playCount(for: track, context: context) >= minimum
        }
    }

    /// 菜单选项：只列当前曲目里真实存在的值。
    /// 顺序：format 字母升序、sampleRate 数值降序、year 年代桶由新到旧、playCount 固定桶序；未知最末。
    static func options(
        field: TrackFilterField,
        tracks: [Track],
        context: TrackFilterContext
    ) -> [TrackFilterOption] {
        switch field {
        case .format:
            var counts: [String: Int] = [:]
            var unknownCount = 0
            for track in tracks {
                if let format = TrackSorting.formatDisplay(forPath: track.path) {
                    counts[format, default: 0] += 1
                } else {
                    unknownCount += 1
                }
            }
            var options = counts
                .map { TrackFilterOption(value: .format($0.key), title: $0.key, count: $0.value) }
                .sorted { $0.title < $1.title }
            if unknownCount > 0 {
                options.append(TrackFilterOption(value: .unknown, title: "filter_unknown".localized, count: unknownCount))
            }
            return options
        case .sampleRate:
            var counts: [Int: Int] = [:]
            var unknownCount = 0
            for track in tracks {
                if let rate = track.sampleRate {
                    counts[rate, default: 0] += 1
                } else {
                    unknownCount += 1
                }
            }
            var options = counts
                .sorted { $0.key > $1.key }
                .map { TrackFilterOption(value: .sampleRate($0.key), title: sampleRateTitle($0.key), count: $0.value) }
            if unknownCount > 0 {
                options.append(TrackFilterOption(value: .unknown, title: "filter_unknown".localized, count: unknownCount))
            }
            return options
        case .year:
            var counts: [String: Int] = [:]
            for track in tracks {
                let key = SmartPlaylistStore.decadeKey(ofYear: albumYear(for: track, context: context))
                counts[key, default: 0] += 1
            }
            // 桶定义由旧到新，菜单按新到旧展示；unknown 桶（无年份）有量时排最末。
            var options: [TrackFilterOption] = []
            for bucket in SmartPlaylistStore.decadeBucketDefinitions.reversed() where bucket.key != "unknown" {
                guard let count = counts[bucket.key], count > 0 else { continue }
                options.append(TrackFilterOption(value: .decade(bucket.key), title: bucket.label, count: count))
            }
            if let unknownCount = counts["unknown"], unknownCount > 0 {
                options.append(TrackFilterOption(value: .unknown, title: "filter_unknown".localized, count: unknownCount))
            }
            return options
        case .playCount:
            let counts = tracks.map { playCount(for: $0, context: context) }
            var options: [TrackFilterOption] = []
            let neverCount = counts.filter { $0 == 0 }.count
            let atLeast1 = counts.filter { $0 >= 1 }.count
            let atLeast10 = counts.filter { $0 >= 10 }.count
            let atLeast50 = counts.filter { $0 >= 50 }.count
            if neverCount > 0 {
                options.append(TrackFilterOption(
                    value: .playCountNever,
                    title: "filter_play_count_never".localized,
                    count: neverCount
                ))
            }
            if atLeast1 > 0 {
                options.append(TrackFilterOption(
                    value: .playCountAtLeast(1),
                    title: playCountAtLeastTitle(1),
                    count: atLeast1
                ))
            }
            if atLeast10 > 0 {
                options.append(TrackFilterOption(
                    value: .playCountAtLeast(10),
                    title: playCountAtLeastTitle(10),
                    count: atLeast10
                ))
            }
            if atLeast50 > 0 {
                options.append(TrackFilterOption(
                    value: .playCountAtLeast(50),
                    title: playCountAtLeastTitle(50),
                    count: atLeast50
                ))
            }
            return options
        }
    }

    /// 采样率展示：44100 → 44.1 kHz，48000 → 48 kHz。
    static func sampleRateTitle(_ rate: Int) -> String {
        if rate % 1000 == 0 { return "\(rate / 1000) kHz" }
        return String(format: "%.1f kHz", Double(rate) / 1000)
    }

    private static func playCountAtLeastTitle(_ minimum: Int) -> String {
        "filter_play_count_at_least".localized(with: minimum)
    }

    private static func albumYear(for track: Track, context: TrackFilterContext) -> Int? {
        guard let albumId = track.albumId else { return nil }
        return context.albumYearsById[albumId]
    }

    private static func playCount(for track: Track, context: TrackFilterContext) -> Int {
        context.playCountsByStableId[track.stableId] ?? 0
    }
}
