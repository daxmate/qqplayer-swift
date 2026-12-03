//
//  GlassSegmentedControl.swift
//  TingFi
//
//  液态玻璃分段控件（iOS / macOS 共用，2026-12-03 新增）：
//    · iOS 26 / macOS 26 起走系统液态玻璃 `.glassEffect(.regular, in:)`；
//    · 低版本回落 `.ultraThinMaterial` + 1px 低透明度描边，观感尽量接近。
//    · 选中指示器由 `matchedGeometryEffect` 驱动，切换动画 `.snappy(duration: 0.22)`。
//
//  用途：少量选项（2–3 段）的页头切换，如播放统计页「概览 / 历史」。
//  只替换调用点，不改变其余原生 `.segmented` Picker。
//

import SwiftUI

#if os(macOS)
    import AppKit
#endif

/// 分段控件的一个选项（`value` + 已本地化标题）。
struct GlassSegmentOption<Value: Hashable>: Identifiable {
    let value: Value
    let title: String

    var id: Value { value }
}

/// 液态玻璃分段控件：等宽分段 + 滑动选中指示器。
struct GlassSegmentedControl<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [GlassSegmentOption<Value>]

    @Namespace private var indicatorNamespace

    /// 整体高度：iOS 32pt / macOS 28pt（与原生 segmented 观感接近）。
    private var controlHeight: CGFloat {
        #if os(iOS)
            32
        #else
            28
        #endif
    }

    /// 指示器高度 = 整体高度 - 内边距（上下各 `space2`）。
    private var segmentHeight: CGFloat {
        controlHeight - DesignTokens.space2 * 2
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: DesignTokens.radius8, style: .continuous)
    }

    var body: some View {
        container
            .frame(height: controlHeight)
            .accessibilityElement(children: .contain)
    }

    /// 容器背景：新系统走液态玻璃，旧系统用超薄材质 + 细描边兜底。
    @ViewBuilder
    private var container: some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            segmentsStack
                .glassEffect(.regular, in: shape)
        } else {
            segmentsStack
                .background { shape.fill(.ultraThinMaterial) }
                .overlay { shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1) }
        }
    }

    private var segmentsStack: some View {
        HStack(spacing: DesignTokens.space0) {
            ForEach(options) { option in
                segmentButton(option)
            }
        }
        .padding(DesignTokens.space2)
    }

    private func segmentButton(_ option: GlassSegmentOption<Value>) -> some View {
        let isSelected = option.value == selection
        return Button {
            guard !isSelected else { return }
            selection = option.value
            playSelectionHaptic()
        } label: {
            Text(option.title)
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .frame(height: segmentHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background {
            if isSelected {
                indicator
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(.snappy(duration: 0.22), value: selection)
    }

    /// 选中指示器：与容器同形状，浅色填充 + 细描边 + 轻微投影。
    private var indicator: some View {
        shape
            .fill(Color.primary.opacity(0.14))
            .overlay { shape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 1) }
            .shadow(color: Color.black.opacity(0.10), radius: DesignTokens.radius2, x: 0, y: 1)
            .matchedGeometryEffect(id: "glassSegmentIndicator", in: indicatorNamespace)
    }

    /// 切换轻震：iOS 走项目唯一出口 `ActionFeedbackHaptics`；macOS 用 AppKit 触感反馈。
    private func playSelectionHaptic() {
        #if os(iOS)
            ActionFeedbackHaptics.lightImpact()
        #elseif os(macOS)
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        #endif
    }
}
