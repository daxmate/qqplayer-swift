import SwiftUI

// MARK: - Create Manual EQ View

struct CreateManualEQView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(EQManager.self) private var eqManager

    @State private var presetName = ""
    @State private var bandCount = 0
    @State private var createError: String?

    var body: some View {
        NavigationView {
            Form {
                Section(Localized.presetName) {
                    TextField(Localized.enterPresetName, text: $presetName)
                }

                Section(Localized.eqBands) {
                    Stepper(value: $bandCount, in: 0 ... 16) {
                        Text(Localized.eqBandsCount(bandCount, 16))
                    }
                }

                if let error = createError {
                    Section(Localized.eqError) {
                        Text(error)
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
            .navigationTitle(Localized.eqCreateManual)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(Localized.eqCancel) {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(Localized.eqCreate) {
                        createPreset()
                    }
                    .disabled(presetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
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

// MARK: - Manual EQ Editor View

/// iOS 壳：只剩导航/工具栏/材质；表单内容与编辑状态机都在共享层。
struct ManualEQEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(EQManager.self) private var eqManager
    @Environment(\.appAccentColor) private var appAccentColor

    let preset: EQPreset
    @State private var model = ManualEQEditorModel(gainRange: -18.0 ... 18.0)

    var body: some View {
        NavigationView {
            if model.isLoading {
                ProgressView()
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
                        graphBackground: Color(.secondarySystemBackground),
                        graphHeight: 260,
                        usesBorderedButtons: true
                    )

                    EQSelectedBandSection(model: model, accentColor: appAccentColor)

                    Section {
                        Button(Localized.resetToFlat) { model.resetToFlat() }
                    }
                }
                .navigationTitle(Localized.editEqualizer)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button(Localized.eqCancel) {
                            dismiss()
                        }
                    }

                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button(Localized.eqSave) {
                            saveChanges()
                        }
                    }
                }
                .onChange(of: model.editableBandCount) { _, _ in
                    model.normalizeSelection()
                }
                .alert(Localized.eqError, isPresented: Binding(
                    get: { model.saveError != nil },
                    set: { if !$0 { model.saveError = nil } }
                )) {
                    Button(Localized.done, role: .cancel) { }
                } message: {
                    Text(model.saveError ?? "")
                }
            }
        }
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
