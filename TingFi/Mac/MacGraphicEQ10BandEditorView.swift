//
//  MacGraphicEQ10BandEditorView.swift
//  TingFi
//
//  macOS 10 段图形 EQ 自定义编辑器壳（对齐 iOS）：
//  状态在 GraphicEQEditorModel，表单/曲线在 EQGraphicBandsSection（与 iOS 同一份）。
//  曲线背景用 controlBackgroundColor 替代 iOS 的 secondarySystemBackground。
//  TingFiMac target only。
//

import SwiftUI

struct MacGraphicEQ10BandEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(EQManager.self) private var eqManager
    @Environment(\.appAccentColor) private var appAccentColor

    @State private var model = GraphicEQEditorModel(frequencies: BuiltinEQPresets.bands10)

    var body: some View {
        VStack(spacing: DesignTokens.space0) {
            header
            Form {
                EQGraphicBandsSection(
                    model: model,
                    accentColor: appAccentColor,
                    graphBackground: Color(nsColor: .controlBackgroundColor),
                    graphHeight: 200,
                    onGainsChanged: applyChanges
                )
            }
            .formStyle(.grouped)
            .macSheetGlassListBackground()
            .onAppear {
                model.loadInitialGains(
                    isCustom: eqManager.activeBuiltinKey == BuiltinEQPresets.customKey,
                    currentGains: eqManager.currentEQGains
                )
            }
        }
        .frame(minWidth: 480, minHeight: 600)
        .macSheetGlass()
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: DesignTokens.space12) {
            Text(Localized.eqCustomTitle)
                .font(.title2)
                .fontWeight(.bold)
            Spacer()
            Button(Localized.eqDone) { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding()
    }

    private func applyChanges() {
        // 拖拽实时应用（AVAudioUnitEQ 参数更新开销小）
        eqManager.applyCustomEQGains(model.gains)
    }
}
