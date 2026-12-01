//
//  UserDefaultsKeyMigrator.swift
//  TingFi
//
//  一次性把旧前缀的 UserDefaults key 迁到新前缀（2026-12-01 更名批）。
//
//  背景：设置项散落在 `qqplayer.*` / `QQPlayer.*`（如 `qqplayer.log.level`、
//  `QQPlayer.macPlayerBarVisible`）。改名后如果直接读新 key，老用户设置会全部回默认。
//  做法：首次启动扫一遍 defaults，把旧前缀 key 的值搬到 `tingfi.<后缀>`，再删旧 key，
//  最后写标记 key，后续启动直接 return（不重复扫）。
//
//  口径：
//    · 新 key 已有值时不覆盖（新值优先——可能是用户在新版本里改过的）
//    · 幂等：标记 key 存在即不再执行；重复执行也不会产生新写入
//    · 纯逻辑、UserDefaults 可注入，单测覆盖「迁移后新 key 有值、旧 key 已删、重复执行幂等」
//

import Foundation

enum UserDefaultsKeyMigrator {
    /// 旧前缀（大小写两套都真实存在：`qqplayer.log.level` / `QQPlayer.macPlayerBarVisible`）。
    static let legacyPrefixes = ["qqplayer.", "QQPlayer."]
    /// 新前缀。
    static let currentPrefix = "tingfi."
    /// 不带点前缀的历史 key（键名整串匹配，不能按前缀套）。
    static let legacyExactKeys = ["QQPlayerState": "TingFiState"]
    /// 迁移完成标记（放在新前缀下，避免被下一次扫描当成旧 key）。
    static let markerKey = "tingfi.migration.userDefaults.v1"

    /// 生产入口。
    @discardableResult
    static func migrateIfNeeded(defaults: UserDefaults = .standard) -> Int {
        guard !defaults.bool(forKey: markerKey) else { return 0 }
        var migrated = 0
        for (legacyKey, currentKey) in legacyExactKeys {
            guard let value = defaults.object(forKey: legacyKey) else { continue }
            if defaults.object(forKey: currentKey) == nil {
                defaults.set(value, forKey: currentKey)
            }
            defaults.removeObject(forKey: legacyKey)
            migrated += 1
        }
        for (key, value) in defaults.dictionaryRepresentation() {
            guard let prefix = legacyPrefixes.first(where: { key.hasPrefix($0) }) else { continue }
            let suffix = String(key.dropFirst(prefix.count))
            guard !suffix.isEmpty else { continue }
            let newKey = currentPrefix + suffix
            if defaults.object(forKey: newKey) == nil {
                defaults.set(value, forKey: newKey)
            }
            defaults.removeObject(forKey: key)
            migrated += 1
        }
        defaults.set(true, forKey: markerKey)
        return migrated
    }
}
