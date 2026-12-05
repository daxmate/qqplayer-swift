//
//  EQSettingsComponents.swift
//  TingFi
//
//  EQ 设置/导入页的共享展示件（iOS / macOS 共用；只负责内容排版，
//  行手势（swipe/按钮）、容器与材质仍由各平台壳决定）。
//

import SwiftUI

/// 预设行内容：名称 + 副标题 + 选中勾选（平台外壳负责整行点击/滑动/按钮）。
struct EQPresetRowLabel: View {
    let name: String
    let subtitle: String
    let subtitleColor: Color
    let isSelected: Bool
    let accentColor: Color
    let checkmarkSize: CGFloat

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text(name)
                    .font(.headline)

                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(subtitleColor)
            }

            Spacer()

            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(accentColor)
                    .font(.system(size: checkmarkSize))
            }
        }
    }
}

/// 空列表提示（标题 + 说明两行）。
struct EQPresetEmptyState: View {
    let title: String
    let description: String

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space8) {
            Text(title)
                .foregroundColor(.secondary)
                .italic()

            Text(description)
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }
}

/// GraphicEQ 文本格式说明（设置页与导入页共用；代码块底色由平台注入）。
struct EQFormatInfoContent: View {
    let title: String
    let description: String
    let codeBackground: Color

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space8) {
            Text(title)
                .font(.caption)
                .foregroundColor(.secondary)

            Text("GraphicEQ: 20 -7.9; 21 -7.9; 22 -8.0; 23 -8.0; ...")
                .font(.caption2.monospaced())
                .foregroundColor(.secondary)
                .padding(DesignTokens.space8)
                .background(codeBackground)
                .cornerRadius(DesignTokens.radius4)

            Text(description)
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }
}
