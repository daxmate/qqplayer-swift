//
//  Localized+SkipSilence.swift
//  TingFi
//
//  切曲跳过开头静音的文案入口（第 4 批）。
//
//  单独成文件而不是继续堆进 LocalizationHelper.swift：那个文件已逼近
//  结构预算上限（>600 行即红），新增键走独立扩展，避免触发棘轮。
//

import Foundation

extension Localized {
    static var skipSilenceEnabled: String { "skip_silence_enabled".localized }
    static var skipSilenceEnabledDescription: String { "skip_silence_enabled_description".localized }
}
