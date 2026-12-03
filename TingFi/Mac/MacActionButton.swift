//
//  MacActionButton.swift
//  TingFi
//
//  页面动作条通用按钮：图标 / 文字 / 图标+文字，由外观设置即时切换。
//
//  target: macos-only
//
//  设计口径（2026-12-02 用户拍板）：
//    · 默认「图标」；图标档必须保留 `.help` 与 `.accessibilityLabel`，否则只剩图形没有语义。
//    · 外观从 `@AppStorage(ActionButtonStyle.storageKey)` 读：视图各自读同一个键自动同步，
//      不引入 .shared（视图直连单例是棘轮禁止项），也不走环境注入（组合根契约要登记）。
//    · 统一 `.fixedSize()`：图标档不被 actionBar 的 HStack 拉伸变形。
//

import SwiftUI

/// 动作条按钮（图标 / 文字 / 图标+文字随外观设置切换）。
struct MacActionButton: View {
    /// 外观持久值（String；与设置页 Picker 同一个键，改完所有动作条即时刷新）。
    @AppStorage(ActionButtonStyle.storageKey) private var styleRaw = ActionButtonStyle.defaultStyle.rawValue

    let title: String
    let systemImage: String
    var role: ButtonRole?
    let action: () -> Void

    init(
        title: String,
        systemImage: String,
        role: ButtonRole? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.role = role
        self.action = action
    }

    var body: some View {
        Button(role: role, action: action) {
            label
        }
        .help(title)
        .accessibilityLabel(title)
        .fixedSize()
    }

    @ViewBuilder
    private var label: some View {
        switch ActionButtonStyle.resolved(from: styleRaw) {
        case .icon:
            Image(systemName: systemImage)
        case .text:
            Text(title)
        case .iconAndText:
            Label(title, systemImage: systemImage)
        }
    }
}

/// 动作条控件（Menu / Button）的共享标题视图：图标 / 文字 / 图标+文字随外观设置切换。
///
/// 与 `MacActionButton` 的区别：本视图只产出 label，不包 Button，供 `Menu` 的 label 位置使用
/// （Menu 不能套 Button）。语义（.help / .accessibilityLabel）仍由调用方挂在控件上。
struct MacActionLabel: View {
    @AppStorage(ActionButtonStyle.storageKey) private var styleRaw = ActionButtonStyle.defaultStyle.rawValue

    let title: String
    let systemImage: String

    var body: some View {
        switch ActionButtonStyle.resolved(from: styleRaw) {
        case .icon:
            Image(systemName: systemImage)
        case .text:
            Text(title)
        case .iconAndText:
            Label(title, systemImage: systemImage)
        }
    }
}

// MARK: - 文案访问器（Mac 专属；不放进 LocalizationHelper 以免顶破 600 行棘轮）

extension ActionButtonStyle {
    /// 外观设置里 Picker 的显示名。
    var localizedTitle: String {
        switch self {
        case .icon:
            Localized.buttonStyleIcon
        case .text:
            Localized.buttonStyleText
        case .iconAndText:
            Localized.buttonStyleIconAndText
        }
    }
}

extension Localized {
    static var buttonStyleTitle: String { "button_style_title".localized }
    static var buttonStyleIcon: String { "button_style_icon".localized }
    static var buttonStyleText: String { "button_style_text".localized }
    static var buttonStyleIconAndText: String { "button_style_icon_and_text".localized }
}
