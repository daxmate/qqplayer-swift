//
//  GraphicEQ10BandEditorView.swift
//  TingFi
//
//  10 段图形 EQ 自定义编辑器（iOS 壳）。
//  状态在 GraphicEQEditorModel，表单/曲线在 EQGraphicBandsSection（与 macOS 同一份）。
//

import SwiftUI

struct GraphicEQ10BandEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(EQManager.self) private var eqManager
    @Environment(\.appAccentColor) private var appAccentColor

    @State private var model = GraphicEQEditorModel(frequencies: BuiltinEQPresets.bands10)

    var body: some View {
        NavigationView {
            Form {
                EQGraphicBandsSection(
                    model: model,
                    accentColor: appAccentColor,
                    graphBackground: Color(.secondarySystemBackground),
                    graphHeight: 200,
                    onGainsChanged: applyChanges
                )
            }
            .navigationTitle(Localized.eqCustomTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(Localized.eqDone) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                model.loadInitialGains(
                    isCustom: eqManager.activeBuiltinKey == BuiltinEQPresets.customKey,
                    currentGains: eqManager.currentEQGains
                )
            }
        }
    }

    private func applyChanges() {
        // 拖拽实时应用（AVAudioUnitEQ 参数更新开销小）
        eqManager.applyCustomEQGains(model.gains)
    }
}
