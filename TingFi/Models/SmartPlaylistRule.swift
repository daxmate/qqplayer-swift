//
//  SmartPlaylistRule.swift
//  TingFi
//
//  用户自定义智能歌单的规则模型（P1-B6，2026-12-03）。
//
//  设计约束（任务包 §2）：
//    - 单层条件列表 + all/any 组合，不做嵌套分组。
//    - 字段白名单：title / artist / album / genre / year / durationSec / format / playCount。
//    - 文本字段：contains / is / isNot（大小写不敏感，空值不命中）。
//    - 数值字段（year / durationSec / playCount）：atLeast / atMost / between（端点包含）。
//    - format 复用 TrackSorting.formatDisplay(forPath:)，不写第二份解析。
//    - 求值是纯函数：上下文（专辑年份 / 专辑名 / 艺人名 / 播放次数）由调用方批量加载后传入。
//

import Foundation

// MARK: - 字段

/// 规则可用字段（顺序 = 编辑器菜单顺序；白名单，不许超集）。
enum SmartPlaylistRuleField: String, CaseIterable, Codable, Sendable, Identifiable {
    case title
    case artist
    case album
    case genre
    case year
    case durationSec
    case format
    case playCount

    var id: String { rawValue }

    var isNumeric: Bool {
        switch self {
        case .year, .durationSec, .playCount: return true
        case .title, .artist, .album, .genre, .format: return false
        }
    }

    var localizedTitle: String { "smart_rule_field_\(rawValue)".localized }
}

// MARK: - 操作符

enum SmartPlaylistRuleOperator: String, CaseIterable, Codable, Sendable, Identifiable {
    case contains
    case isExactly = "is"
    case isNot
    case atLeast
    case atMost
    case between

    var id: String { rawValue }

    var isNumeric: Bool {
        switch self {
        case .atLeast, .atMost, .between: return true
        case .contains, .isExactly, .isNot: return false
        }
    }

    /// 某字段可用的操作符（数值字段只给数值操作符，文本字段只给文本操作符）。
    static func available(for field: SmartPlaylistRuleField) -> [SmartPlaylistRuleOperator] {
        field.isNumeric ? [.atLeast, .atMost, .between] : [.contains, .isExactly, .isNot]
    }

    var localizedTitle: String { "smart_rule_op_\(rawValue)".localized }
}

// MARK: - 条件

struct SmartPlaylistRuleCondition: Codable, Equatable, Sendable, Identifiable {
    var id: UUID
    var field: SmartPlaylistRuleField
    var matchOperator: SmartPlaylistRuleOperator
    /// 文本字段的值（contains / is / isNot）。
    var text: String
    /// 数值字段的下界（atLeast / atMost / between）。
    var number: Double?
    /// between 的上界。
    var upperNumber: Double?

    init(
        id: UUID = UUID(),
        field: SmartPlaylistRuleField = .title,
        matchOperator: SmartPlaylistRuleOperator = .contains,
        text: String = "",
        number: Double? = nil,
        upperNumber: Double? = nil
    ) {
        self.id = id
        self.field = field
        self.matchOperator = matchOperator
        self.text = text
        self.number = number
        self.upperNumber = upperNumber
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case field
        case matchOperator = "operator"
        case text
        case number
        case upperNumber
    }

    /// 条件是否可用：字段与操作符匹配、值非空、between 上界 >= 下界。
    var isValid: Bool {
        guard matchOperator.isNumeric == field.isNumeric else { return false }
        if field.isNumeric {
            guard let number else { return false }
            if matchOperator == .between {
                guard let upperNumber else { return false }
                return upperNumber >= number
            }
            return true
        }
        return !trimmedText.isEmpty
    }

    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 「字段 + 操作符 + 值」的本地化摘要。
    var summary: String {
        let fieldTitle = field.localizedTitle
        switch matchOperator {
        case .contains:
            return "smart_rule_summary_contains".localized(with: fieldTitle, trimmedText)
        case .isExactly:
            return "smart_rule_summary_is".localized(with: fieldTitle, trimmedText)
        case .isNot:
            return "smart_rule_summary_is_not".localized(with: fieldTitle, trimmedText)
        case .atLeast:
            return "smart_rule_summary_at_least".localized(with: fieldTitle, Self.displayNumber(number))
        case .atMost:
            return "smart_rule_summary_at_most".localized(with: fieldTitle, Self.displayNumber(number))
        case .between:
            return "smart_rule_summary_between".localized(
                with: fieldTitle,
                Self.displayNumber(number),
                Self.displayNumber(upperNumber)
            )
        }
    }

    /// 求值：纯函数，上下文由调用方一次批量加载。
    func matches(track: Track, context: SmartPlaylistRuleContext) -> Bool {
        guard isValid else { return false }
        switch field {
        case .title:
            return Self.matchText(track.title, operator: matchOperator, value: trimmedText)
        case .genre:
            return Self.matchText(track.genre, operator: matchOperator, value: trimmedText)
        case .artist:
            return Self.matchText(artistName(for: track, context: context), operator: matchOperator, value: trimmedText)
        case .album:
            return Self.matchText(albumTitle(for: track, context: context), operator: matchOperator, value: trimmedText)
        case .format:
            return Self.matchText(
                TrackSorting.formatDisplay(forPath: track.path),
                operator: matchOperator,
                value: trimmedText
            )
        case .year:
            guard let year = albumYear(for: track, context: context) else { return false }
            return Self.matchNumber(Double(year), operator: matchOperator, number: number, upper: upperNumber)
        case .durationSec:
            guard let duration = track.durationMs else { return false }
            return Self.matchNumber(
                Double(duration) / 1000,
                operator: matchOperator,
                number: number,
                upper: upperNumber
            )
        case .playCount:
            let count = context.playCountsByStableId[track.stableId] ?? 0
            return Self.matchNumber(Double(count), operator: matchOperator, number: number, upper: upperNumber)
        }
    }

    // MARK: - 求值辅助

    private static func matchText(
        _ candidate: String?,
        operator matchOperator: SmartPlaylistRuleOperator,
        value: String
    ) -> Bool {
        guard !value.isEmpty else { return false }
        switch matchOperator {
        case .contains:
            guard let candidate, !candidate.isEmpty else { return false }
            return candidate.range(of: value, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        case .isExactly:
            guard let candidate else { return false }
            return candidate.compare(value, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        case .isNot:
            guard let candidate else { return true }
            return candidate.compare(value, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame
        default:
            return false
        }
    }

    private static func matchNumber(
        _ candidate: Double,
        operator matchOperator: SmartPlaylistRuleOperator,
        number: Double?,
        upper: Double?
    ) -> Bool {
        guard let number else { return false }
        switch matchOperator {
        case .atLeast: return candidate >= number
        case .atMost: return candidate <= number
        case .between:
            guard let upper else { return false }
            return candidate >= number && candidate <= upper
        default:
            return false
        }
    }

    private func albumYear(for track: Track, context: SmartPlaylistRuleContext) -> Int? {
        guard let albumId = track.albumId else { return nil }
        return context.albumYearsById[albumId]
    }

    private func albumTitle(for track: Track, context: SmartPlaylistRuleContext) -> String? {
        guard let albumId = track.albumId else { return nil }
        return context.albumTitlesById[albumId]
    }

    private func artistName(for track: Track, context: SmartPlaylistRuleContext) -> String? {
        guard let artistId = track.artistId else { return nil }
        return context.artistNamesById[artistId]
    }

    private static func displayNumber(_ value: Double?) -> String {
        guard let value else { return "?" }
        if value.rounded() == value {
            return String(Int(value))
        }
        return String(format: "%.1f", value)
    }
}

// MARK: - 组合模式

enum SmartPlaylistRuleMatchMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case all
    case any

    var id: String { rawValue }

    var localizedTitle: String { "smart_rule_match_\(rawValue)".localized }
}

// MARK: - 规则

struct SmartPlaylistRule: Codable, Equatable, Sendable, Identifiable {
    var id: UUID
    var name: String
    var matchMode: SmartPlaylistRuleMatchMode
    var conditions: [SmartPlaylistRuleCondition]

    init(
        id: UUID = UUID(),
        name: String = "",
        matchMode: SmartPlaylistRuleMatchMode = .all,
        conditions: [SmartPlaylistRuleCondition] = []
    ) {
        self.id = id
        self.name = name
        self.matchMode = matchMode
        self.conditions = conditions
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 空名称 / 空条件 / 任一条件非法 → 不合法（保存时禁用，不许静默存成「全部歌曲」）。
    var isValid: Bool {
        !trimmedName.isEmpty && !conditions.isEmpty && conditions.allSatisfy(\.isValid)
    }

    /// 卡片副标题：条件摘要（含组合模式）。
    var summary: String {
        guard !conditions.isEmpty else { return "" }
        let mode = matchMode.localizedTitle
        let body = conditions.map(\.summary).joined(separator: " · ")
        return "\(mode)：\(body)"
    }

    /// 纯函数求值：所有条件按 all/any 组合。
    func evaluate(track: Track, context: SmartPlaylistRuleContext) -> Bool {
        guard !conditions.isEmpty else { return false }
        switch matchMode {
        case .all:
            return conditions.allSatisfy { $0.matches(track: track, context: context) }
        case .any:
            return conditions.contains { $0.matches(track: track, context: context) }
        }
    }
}

// MARK: - 求值上下文

/// 规则求值上下文：调用方一次批量加载，求值期间禁止查库。
struct SmartPlaylistRuleContext: Equatable, Sendable {
    var albumYearsById: [Int64: Int] = [:]
    var albumTitlesById: [Int64: String] = [:]
    var artistNamesById: [Int64: String] = [:]
    var playCountsByStableId: [String: Int] = [:]
}
