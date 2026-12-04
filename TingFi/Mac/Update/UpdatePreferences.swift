//  ⚠️ 2026-12-04 起更新入口由 Sparkle 接管（见 SparkleUpdater.swift），本文件保留待真机验证后移除。
//
//  UpdatePreferences.swift
//  TingFi
//
//  更新检查的偏好记录（键名是外部契约，不得改）：
//    update.skippedVersion  跳过此版本
//    update.lastCheckAt     上次检查时间
//

import Foundation

struct UpdatePreferences {
    static let skippedVersionKey = "update.skippedVersion"
    static let lastCheckAtKey = "update.lastCheckAt"

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var skippedVersion: String? {
        defaults.string(forKey: Self.skippedVersionKey)
    }

    var lastCheckAt: Date? {
        defaults.object(forKey: Self.lastCheckAtKey) as? Date
    }

    func markChecked(at date: Date = Date()) {
        defaults.set(date, forKey: Self.lastCheckAtKey)
    }

    func skip(version: UpdateVersion) {
        defaults.set(version.displayString, forKey: Self.skippedVersionKey)
    }
}
