//
//  MacManualEQEditorView.swift
//  TingFi
//
//  macOS manual parametric EQ 壳（容器/导航/header/材质）。
//  表单内容与编辑状态机在共享层（EQParametricEditorSection / EQSelectedBandSection / ManualEQEditorModel）。
//  增益范围与 iOS 统一为 ±18 dB（2026-12-05 用户拍板；由平台注入 gainRange）。
//  TingFiMac target only。
//

import SwiftUI

// MARK: - Create Manual EQ

struct MacCreateManualEQView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(EQManager.self) private var eqManager

    @State private var presetName = ""
    @State private var bandCount = 0
    @State private var createError: String?

    var body: some View {
        VStack(spacing: DesignTokens.space0) {
            header
            Form {
                Section(Localized.presetName) {
                    TextField(Localized.enterPresetName, text: $presetName)
                }

                Section(Localized.eqBands) {
                    Stepper(value: $bandCount, in: 0 ... 16) {
                        Text("\(bandCount) / 16")
                    }
                }

                if let createError {
                    Section(Localized.eqError) {
                        Text(createError)
                            .foregroundColor(.red)
                            .font(.caption)
                    }
                }

                Section(Localized.presetInfo) {
                    VStack(alignment: .leading, spacing: DesignTokens.space8) {
                        Text(Localized.eqCreateManualDescription)
                            .font(.caption)
                            .foregroundColor(.secondary)

                        Text(Localized.eqEditBandsHint)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .macSheetGlassListBackground()
        }
        .frame(minWidth: 420, minHeight: 380)
        .macSheetGlass()
    }

    private var header: some View {
        HStack(spacing: DesignTokens.space12) {
            Text(Localized.eqCreateManual)
                .font(.title2)
                .fontWeight(.bold)
            Spacer()
            Button(Localized.eqCancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(Localized.eqCreate) {
                createPreset()
            }
            .disabled(presetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding()
    }

    private func createPreset() {
        Task {
            do {
                let preset = try await eqManager.createManualParametricPreset(name: presetName, bandCount: bandCount)

                await MainActor.run {
                    eqManager.activatePreset(preset)
                    createError = nil
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    createError = Localized.failedToCreate(error.localizedDescription)
                }
            }
        }
    }
}

// MARK: - Manual EQ Editor

/// macOS 壳：VStack + 自定义 header + grouped Form + 窗口尺寸；表单内容在共享层。
struct MacManualEQEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(EQManager.self) private var eqManager
    @Environment(\.appAccentColor) private var appAccentColor

    let preset: EQPreset
    @State private var model = ManualEQEditorModel(gainRange: -18.0 ... 18.0)

    var body: some View {
        VStack(spacing: DesignTokens.space0) {
            header
            if model.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onAppear {
                        loadBands()
                    }
            } else {
                Form {
                    Section {
                        HStack {
                            Text(preset.name)
                                .font(.headline)
                            Spacer()
                            Text(Localized.eqBandsCount(model.editableBandCount, model.maxBands))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    EQParametricEditorSection(
                        model: model,
                        accentColor: appAccentColor,
                        graphBackground: Color(nsColor: .controlBackgroundColor),
                        graphHeight: 240,
                        usesBorderedButtons: false
                    )

                    EQSelectedBandSection(model: model, accentColor: appAccentColor)

                    Section {
                        Button(Localized.resetToFlat) {
                            model.resetToFlat()
                        }
                    }
                }
                .formStyle(.grouped)
                // 设置窗谱系的 sheet：让路判据取两键并集（与其它 EQ 子页同款）
                .macSheetGlassListBackground()
                .onChange(of: model.editableBandCount) { _, _ in
                    model.normalizeSelection()
                }
            }
        }
        .frame(minWidth: 520, minHeight: 620)
        .alert(Localized.eqError, isPresented: Binding(
            get: { model.saveError != nil },
            set: { if !$0 { model.saveError = nil } }
        )) {
            Button(Localized.done, role: .cancel) {}
        } message: {
            Text(model.saveError ?? "")
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: DesignTokens.space12) {
            Text(Localized.editEqualizer)
                .font(.title2)
                .fontWeight(.bold)
            Spacer()
            Button(Localized.eqCancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(Localized.eqSave) {
                saveChanges()
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding()
    }

    // MARK: - Data

    private func loadBands() {
        Task {
            do {
                try await model.loadBands(for: preset, from: eqManager)
            } catch {
                AppLog.error(.ui, "❌ Failed to load bands: \(error)")
            }
        }
    }

    private func saveChanges() {
        Task {
            do {
                try await model.save(preset: preset, to: eqManager)
                await MainActor.run {
                    dismiss()
                }
            } catch {
                AppLog.error(.ui, "❌ Failed to save changes: \(error)")
                await MainActor.run {
                    model.saveError = NSLocalizedString("failed_to_save", value: "Failed to save changes", comment: "") + ": \(error.localizedDescription)"
                }
            }
        }
    }
}
