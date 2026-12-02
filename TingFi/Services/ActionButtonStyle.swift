//
//  ActionButtonStyle.swift
//  TingFi
//
//  页面动作条按钮的外观档位（图标 / 文字 / 图标+文字）。
//
//  target: shared（iOS 也编译本文件）——不 import AppKit / SwiftUI，
//  只做「枚举 + 持久化键 + 原始值解析」，UI 呈现见 `TingFi/Mac/MacActionButton.swift`。
//
//  2026-12-02：默认 .icon（用户拍板）。持久化走 `@AppStorage(<storageKey>)` 的 String，
//  视图各自读同一个键 → 跨窗口/跨视图自动同步，不需要单例也不需要环境注入
//  （视图直连单例、环境装配各自都有棘轮契约）。非法持久值（历史/手工写入）读取时
//  回落 .icon，不让脏数据决定 UI。
//

import Foundation

/// 动作条按钮的外观。
enum ActionButtonStyle: String, CaseIterable, Identifiable {
    case icon
    case text
    case iconAndText

    /// 持久化键（唯一事实源）：外观设置与动作条按钮都读这个键。
    static let storageKey = "appearance.actionButtonStyle"

    /// 默认档位（新用户 / 无持久值）。
    static let defaultStyle: ActionButtonStyle = .icon

    var id: String { rawValue }

    /// 把持久化字符串解析成档位；nil 或非法原始值 → `defaultStyle`。
    static func resolved(from raw: String?) -> ActionButtonStyle {
        guard let raw, let style = ActionButtonStyle(rawValue: raw) else {
            return defaultStyle
        }
        return style
    }
}
