//
//  ActionButtonStyle.swift
//  TingFi
//
//  页面动作条按钮的外观档位（图标 / 文字 / 图标+文字）。
//
//  target: shared（iOS 也编译本文件）——不 import AppKit / SwiftUI，
//  只做「枚举 + UserDefaults 持久化」，UI 呈现见 `TingFi/Mac/MacActionButton.swift`。
//
//  2026-12-02：默认 .icon（用户拍板）；非法持久值若来自历史/手工写入，
//  读取时回落 .icon，不让脏数据决定 UI。
//

import Foundation
import Observation

/// 动作条按钮的外观。
enum ActionButtonStyle: String, CaseIterable, Identifiable {
    case icon
    case text
    case iconAndText

    var id: String { rawValue }
}

/// 动作条按钮外观的持久化存储（UserDefaults key：`appearance.actionButtonStyle`）。
///
/// 为什么不是 `.shared`：视图层直连单例是棘轮禁止项（ViewSharedSingletonContractTests），
/// 由 `TingFiMacApp` 持有一个实例并通过环境注入。
@MainActor
@Observable
final class ActionButtonStyleStore {
    /// 持久化键（唯一事实源）。
    static let defaultsKey = "appearance.actionButtonStyle"

    private let defaults: UserDefaults
    /// 真正的存储位（@Observable 追踪它）；对外只暴露带持久化副作用的 `style`。
    private var storedStyle: ActionButtonStyle

    /// 当前外观；写入即持久化。
    ///
    /// 用「计算属性 + 私有存储」而不是 didSet：@Observable 宏会把存储属性改写成
    /// 观察访问器，didSet 的触发时机不再是普通存储语义，持久化副作用容易被静默吞掉。
    var style: ActionButtonStyle {
        get { storedStyle }
        set {
            storedStyle = newValue
            defaults.set(newValue.rawValue, forKey: Self.defaultsKey)
        }
    }

    /// - Parameter defaults: 存储域；测试注入独立 suite，避免污染标准域。
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let raw = defaults.string(forKey: Self.defaultsKey)
        self.storedStyle = raw.flatMap(ActionButtonStyle.init(rawValue:)) ?? .icon
    }
}
