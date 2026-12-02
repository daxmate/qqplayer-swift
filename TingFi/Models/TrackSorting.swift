//
//  TrackSorting.swift
//  TingFi
//
//  iOS / macOS 唯一的排序字段、方向与求值实现（2026-12-02 排序补齐第一批）。
//
//  设计约束（见任务包 §3）：
//    - 两端共用同一套字段与求值逻辑；每字段支持升/降序；未知值统一排末尾。
//    - 排序比较器内禁止查库：上下文（歌手名 / 专辑名 / 专辑年份）由调用方一次性
//      批量加载后传入 TrackSortContext。
//    - 偏好持久化用稳定字符串编码（storageValue），并兼容旧 TrackSortOption
//      rawValue（9 条映射，见 legacyRawValue）。
//
//  已知值判定：文本字段空串 = 未知；数值字段 nil = 未知；format 无扩展名 = 未知。
//  未知值无论升序还是降序都排在末尾（tie-break 亦不参与）。
//

import Foundation

// MARK: - 字段

/// 全库排序字段（顺序 = 菜单展示顺序；manualOrder 仅歌单上下文）。
enum TrackSortField: String, CaseIterable, Codable, Sendable {
    case manualOrder
    case title
    case artist
    case album
    case duration
    case dateAdded
    case playCount
    case fileSize
    case year
    case format
    case sampleRate

    /// 菜单展示顺序（两端统一口径）。
    static let menuOrder: [TrackSortField] = [
        .manualOrder,
        .title,
        .artist,
        .album,
        .duration,
        .dateAdded,
        .playCount,
        .fileSize,
        .year,
        .format,
        .sampleRate,
    ]

    /// 手动顺序没有方向语义。
    var supportsDirection: Bool { self != .manualOrder }

    var localizedTitle: String {
        switch self {
        case .manualOrder: return "sort_manual_order".localized
        case .title: return "title".localized
        case .artist: return "artist".localized
        case .album: return "album".localized
        case .duration: return "duration".localized
        case .dateAdded: return "sort_field_date_added".localized
        case .playCount: return "track_detail_play_count".localized
        case .fileSize: return "track_detail_file_size".localized
        case .year: return "track_detail_year".localized
        case .format: return "track_detail_format".localized
        case .sampleRate: return "track_detail_sample_rate".localized
        }
    }
}

// MARK: - 方向 / 规则

enum TrackSortDirection: String, Codable, Sendable {
    case ascending
    case descending
}

/// 排序规则：字段 + 方向。manualOrder 忽略方向。
struct TrackSortSpec: Equatable, Sendable {
    var field: TrackSortField
    var direction: TrackSortDirection

    init(field: TrackSortField, direction: TrackSortDirection = .ascending) {
        self.field = field
        self.direction = direction
    }

    /// UserDefaults 稳定编码：field:direction（manualOrder 只编码字段名）。
    var storageValue: String {
        field == .manualOrder ? field.rawValue : "\(field.rawValue):\(direction.rawValue)"
    }

    /// 解析新编码；失败返回 nil（调用方再尝试旧 rawValue 映射）。
    init?(storageValue: String) {
        let parts = storageValue.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard let field = TrackSortField(rawValue: String(parts[0])) else { return nil }
        if field == .manualOrder {
            self.init(field: .manualOrder)
            return
        }
        guard parts.count == 2,
              let direction = TrackSortDirection(rawValue: String(parts[1]))
        else { return nil }
        self.init(field: field, direction: direction)
    }

    /// 旧 TrackSortOption rawValue → 新 spec（9 条，必须全部覆盖）。
    init?(legacyRawValue: String) {
        switch legacyRawValue {
        case "playlistOrder": self.init(field: .manualOrder)
        case "dateNewest": self.init(field: .dateAdded, direction: .descending)
        case "dateOldest": self.init(field: .dateAdded, direction: .ascending)
        case "nameAZ": self.init(field: .title, direction: .ascending)
        case "nameZA": self.init(field: .title, direction: .descending)
        case "artistAZ": self.init(field: .artist, direction: .ascending)
        case "artistZA": self.init(field: .artist, direction: .descending)
        case "sizeLargest": self.init(field: .fileSize, direction: .descending)
        case "sizeSmallest": self.init(field: .fileSize, direction: .ascending)
        default: return nil
        }
    }
}

/// 排序上下文：调用方一次性批量加载（禁止在比较器里查库）。
struct TrackSortContext: Equatable, Sendable {
    var artistNamesById: [Int64: String] = [:]
    var albumNamesById: [Int64: String] = [:]
    var albumYearsById: [Int64: Int] = [:]
    /// 播放次数（stableId → 次数）；缺记录按 0 处理，stableId 为空才算未知。
    var playCountsByStableId: [String: Int] = [:]
}

// MARK: - 持久化

/// 排序偏好读写（UserDefaults）：先新编码 → 再旧 rawValue 映射 → 默认值。
/// 命中旧值时按新格式回写（不删除旧 key）。
enum TrackSortPreference {
    /// macOS 排序偏好 key（任务包建议名）。
    static let macKey = "macSortPreference"

    static func loadOptional(key: String) -> TrackSortSpec? {
        guard let raw = UserDefaults.standard.string(forKey: key), !raw.isEmpty else { return nil }
        if let spec = TrackSortSpec(storageValue: raw) { return spec }
        if let migrated = TrackSortSpec(legacyRawValue: raw) {
            UserDefaults.standard.set(migrated.storageValue, forKey: key)
            return migrated
        }
        return nil
    }

    static func load(key: String, default defaultValue: TrackSortSpec) -> TrackSortSpec {
        loadOptional(key: key) ?? defaultValue
    }

    /// nil = 默认顺序（写空串，显式持久化）。
    static func save(_ spec: TrackSortSpec?, key: String) {
        UserDefaults.standard.set(spec?.storageValue ?? "", forKey: key)
    }
}

// MARK: - 求值

enum TrackSorting {
    /// 纯函数求值入口（iOS 曲库 / 歌单共用同一实现）。
    static func sorted(
        _ tracks: [Track],
        by spec: TrackSortSpec,
        context: TrackSortContext = TrackSortContext()
    ) -> [Track] {
        guard spec.field != .manualOrder else { return tracks }
        return tracks.enumerated()
            .sorted { lhs, rhs in
                let left = key(for: lhs.element, field: spec.field, context: context)
                let right = key(for: rhs.element, field: spec.field, context: context)
                if left.isUnknown != right.isUnknown { return !left.isUnknown }
                let compared = left.compare(to: right)
                if compared != 0 {
                    return spec.direction == .ascending ? compared < 0 : compared > 0
                }
                return tieBreak(lhs, rhs) < 0
            }
            .map(\.element)
    }

    /// 文本排序键的归一化口径（本地化不敏感：大小写 / 变音 / 全半角折叠）。
    static func normalizedText(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// path 扩展名派生的大写格式（FLAC / MP3 / DSF）；无扩展名 = nil（未知）。
    static func formatDisplay(forPath path: String) -> String? {
        let ext = URL(fileURLWithPath: path).pathExtension.uppercased()
        return ext.isEmpty ? nil : ext
    }

    // MARK: 键

    private enum SortKey {
        case text(String)
        case number(Int64)
        case unknown

        var isUnknown: Bool {
            if case .unknown = self { return true }
            return false
        }

        func compare(to other: SortKey) -> Int {
            switch (self, other) {
            case let (.text(lhs), .text(rhs)):
                if lhs == rhs { return 0 }
                return lhs < rhs ? -1 : 1
            case let (.number(lhs), .number(rhs)):
                if lhs == rhs { return 0 }
                return lhs < rhs ? -1 : 1
            default:
                return 0
            }
        }
    }

    private static func key(
        for track: Track,
        field: TrackSortField,
        context: TrackSortContext
    ) -> SortKey {
        switch field {
        case .manualOrder:
            return .unknown
        case .title:
            return textKey(track.title)
        case .artist:
            return textKey(context.artistNamesById[track.artistId ?? -1])
        case .album:
            return textKey(context.albumNamesById[track.albumId ?? -1])
        case .duration:
            return numberKey(track.durationMs.map { Int64($0) })
        case .dateAdded:
            return numberKey(track.id)
        case .playCount:
            return playCountKey(track.stableId, context.playCountsByStableId)
        case .fileSize:
            return numberKey(track.fileSize)
        case .year:
            return numberKey(context.albumYearsById[track.albumId ?? -1].map { Int64($0) })
        case .format:
            return textKey(formatDisplay(forPath: track.path))
        case .sampleRate:
            return numberKey(track.sampleRate.map { Int64($0) })
        }
    }

    private static func textKey(_ value: String?) -> SortKey {
        guard let value else { return .unknown }
        let normalized = normalizedText(value)
        return normalized.isEmpty ? .unknown : .text(normalized)
    }

    private static func numberKey(_ value: Int64?) -> SortKey {
        guard let value else { return .unknown }
        return .number(value)
    }

    /// 播放次数键：stableId 为空 = 未知；有 stableId 但无记录 = 已知 0。
    private static func playCountKey(_ stableId: String, _ counts: [String: Int]) -> SortKey {
        let trimmed = stableId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .unknown }
        return .number(Int64(counts[trimmed] ?? 0))
    }

    /// 相等值兜底：title（归一化）升序 → stableId 升序 → 输入顺序（确定性）。
    private static func tieBreak(
        _ lhs: EnumeratedSequence<[Track]>.Element,
        _ rhs: EnumeratedSequence<[Track]>.Element
    ) -> Int {
        let leftTitle = normalizedText(lhs.element.title)
        let rightTitle = normalizedText(rhs.element.title)
        if leftTitle != rightTitle { return leftTitle < rightTitle ? -1 : 1 }
        if lhs.element.stableId != rhs.element.stableId {
            return lhs.element.stableId < rhs.element.stableId ? -1 : 1
        }
        if lhs.offset != rhs.offset { return lhs.offset < rhs.offset ? -1 : 1 }
        return 0
    }
}
