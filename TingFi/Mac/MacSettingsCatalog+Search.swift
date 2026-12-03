//
//  MacSettingsCatalog+Search.swift
//  TingFi
//
//  从 MacSettingsCatalog.swift 拆出（结构预算 ≤600 行，2026-12-03）：
//  ⌘K 搜索匹配（Match 行类型 + 归一 + 匹配）。契约解析仍只读 MacSettingsCatalog.swift。
//

import Foundation

extension MacSettingsCatalog {
    // MARK: - ⌘K 命中行

    /// ⌘K「设置」分组的一行：分类行（`itemID == nil`）或设置项行。
    struct Match: Hashable, Identifiable {
        /// 行标识（分类行 = 分类 rawValue；项行 = 锚点 id）
        let id: String
        let category: Category
        let titleKey: String
        /// 设置项锚点 id；nil = 只切分类不滚动
        let itemID: String?

        var title: String { titleKey.localized }
        var isCategory: Bool { itemID == nil }
        var icon: String { isCategory ? "folder" : "gearshape" }
    }

    // MARK: - 匹配

    /// 归一：大小写/变音符/全半角折叠 + 简繁统一到简体。
    /// 字形归一复用 `DisplayScriptNormalizer`（唯一字形入口），不另建映射。
    static func normalized(_ text: String) -> String {
        let folded = text.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: Locale(identifier: "zh_Hans_CN")
        )
        return DisplayScriptNormalizer.toSimplified(folded)
    }

    /// 分类名 + 项标题 + 别名任一包含 query（归一后子串匹配）即命中。
    /// 空 query → 空结果（⌘K 空查询显示提示，不铺设置列表）。
    /// 顺序：按分类顺序，分类行在其条目行之前（用户输入「刮削」时分类行先出）。
    static func matches(for query: String) -> [Match] {
        let q = normalized(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !q.isEmpty else { return [] }
        var result: [Match] = []
        for category in Category.allCases {
            let categoryHaystack = ([category.title] + category.aliases).map(normalized)
            if categoryHaystack.contains(where: { $0.contains(q) }) {
                result.append(
                    Match(id: category.rawValue, category: category, titleKey: category.titleKey, itemID: nil)
                )
            }
            for item in items where item.category == category {
                let haystack = ([item.title] + item.aliases).map(normalized)
                if haystack.contains(where: { $0.contains(q) }) {
                    result.append(
                        Match(id: item.id, category: category, titleKey: item.titleKey, itemID: item.id)
                    )
                }
            }
        }
        return result
    }
}
