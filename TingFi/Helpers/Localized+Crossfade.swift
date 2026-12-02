//
//  Localized+Crossfade.swift
//  TingFi
//
//  交叉淡化设置的文案入口（批 1）。
//
//  单独成文件而不是继续堆进 LocalizationHelper.swift：那个文件已达结构预算上限，
//  新增键走独立扩展，避免触发棘轮。
//

import Foundation

extension Localized {
    static var crossfadeEnabled: String { "crossfade_enabled".localized }
    static var crossfadeEnabledDescription: String { "crossfade_enabled_description".localized }
    static var crossfadeDuration: String { "crossfade_duration".localized }
    static var crossfadeDurationSeconds: String { "crossfade_duration_seconds".localized }
}
