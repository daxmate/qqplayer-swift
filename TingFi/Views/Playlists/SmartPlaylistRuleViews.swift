// target: ios-only
//
//  SmartPlaylistRuleViews.swift
//  TingFi
//
//  iOS 端用户自定义智能歌单的 UI（P1-B6，2026-12-03）：
//  - 规则卡片（名称 + 条件摘要 + 曲目数）
//  - 规则编辑器（条件行 + all/any + 名称 + 保存/取消）
//  - 规则详情（曲目列表 + 播放入口，复用 SmartPlaylistTrackList）
//
//  视图只调用 Services 的静态入口，不直连 DatabaseManager。
//

import SwiftUI

// MARK: - 卡片

struct SmartPlaylistRuleCardView: View {
    let rule: SmartPlaylistRule
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space8) {
            ZStack {
                RoundedRectangle(cornerRadius: DesignTokens.radius12)
                    .fill(Color.gray.opacity(0.2))
                    .aspectRatio(1, contentMode: .fit)
                Image(systemName: "music.note.list")
                    .font(.system(size: DesignTokens.font40))
                    .foregroundColor(.secondary)
            }
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius12))

            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text(displayName)
                    .font(.headline)
                    .lineLimit(1)
                if !rule.summary.isEmpty {
                    Text(rule.summary)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                Text(Localized.smartSongsCount(count))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(displayName)
    }

    private var displayName: String {
        rule.trimmedName.isEmpty ? Localized.smartRuleUntitled : rule.trimmedName
    }
}

struct NewSmartPlaylistRuleCardView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space8) {
            ZStack {
                RoundedRectangle(cornerRadius: DesignTokens.radius12)
                    .strokeBorder(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [6]))
                    .aspectRatio(1, contentMode: .fit)
                Image(systemName: "plus")
                    .font(.system(size: DesignTokens.font32))
                    .foregroundColor(.secondary)
            }
            Text(Localized.smartRuleNew)
                .font(.headline)
                .lineLimit(1)
                .foregroundColor(.secondary)
        }
    }
}

// MARK: - 详情

struct SmartPlaylistRuleDetailScreen: View {
    let rule: SmartPlaylistRule
    @Environment(AppCoordinator.self) private var appCoordinator
    @State private var tracks: [Track] = []
    @State private var artistNameCache: [Int64: String] = [:]
    @State private var artistDisplayNameCache: [String: String] = [:]
    @State private var isLoading = true
    @State private var loadError: String?

    private var playerEngine: PlayerEngine {
        appCoordinator.playerEngine
    }

    var body: some View {
        ZStack {
            Group {
                if let loadError {
                    SmartPlaylistErrorView(message: loadError) {
                        loadTracks()
                    }
                } else if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if tracks.isEmpty {
                    SmartPlaylistEmptyView(message: Localized.smartRuleEmpty)
                } else {
                    SmartPlaylistTrackList(
                        tracks: tracks,
                        artistNameCache: artistNameCache,
                        artistDisplayNameCache: artistDisplayNameCache
                    ) { track, queue in
                        Task {
                            await playerEngine.playTrack(track, queue: queue)
                        }
                    }
                }
            }
        }
        .background {
            ArtworkGlassScreenBackground {
                ScreenSpecificBackgroundView(screen: .playlistDetail)
            }
        }
        .navigationTitle(rule.trimmedName.isEmpty ? Localized.smartRuleUntitled : rule.trimmedName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { loadTracks() }
        .onReceive(NotificationCenter.default.publisher(for: .libraryNeedsRefresh)) { _ in
            loadTracks()
        }
    }

    private func loadTracks() {
        isLoading = true
        loadError = nil
        do {
            tracks = try SmartPlaylistRuleEngine.tracks(for: rule)
        } catch {
            loadError = Localized.smartLoadFailed
        }
        let cache = SmartPlaylistArtistCache.load(for: tracks)
        artistNameCache = cache.byId
        artistDisplayNameCache = cache.byStableId
        isLoading = false
    }
}

// MARK: - 编辑器

struct SmartPlaylistRuleEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var matchMode: SmartPlaylistRuleMatchMode
    @State private var conditions: [SmartPlaylistRuleCondition]
    private let originalID: UUID
    private let onSave: (SmartPlaylistRule) -> Void

    init(rule: SmartPlaylistRule?, onSave: @escaping (SmartPlaylistRule) -> Void) {
        let base = rule ?? SmartPlaylistRule()
        _name = State(initialValue: base.name)
        _matchMode = State(initialValue: base.matchMode)
        _conditions = State(initialValue: base.conditions.isEmpty ? [SmartPlaylistRuleCondition()] : base.conditions)
        originalID = base.id
        self.onSave = onSave
    }

    private var currentRule: SmartPlaylistRule {
        SmartPlaylistRule(id: originalID, name: name, matchMode: matchMode, conditions: conditions)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(Localized.smartRuleNamePlaceholder, text: $name)
                }

                Section {
                    Picker(Localized.smartRuleEditorTitle, selection: $matchMode) {
                        ForEach(SmartPlaylistRuleMatchMode.allCases) { mode in
                            Text(mode.localizedTitle).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    ForEach($conditions) { $condition in
                        SmartPlaylistRuleConditionRow(condition: $condition) {
                            removeCondition(id: condition.id)
                        }
                    }

                    Button {
                        conditions.append(SmartPlaylistRuleCondition())
                    } label: {
                        Label(Localized.smartRuleAddCondition, systemImage: "plus")
                    }
                } footer: {
                    if !currentRule.isValid {
                        Text(validationHint)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle(Localized.smartRuleEditorTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(Localized.smartRuleCancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(Localized.smartRuleSave) {
                        onSave(currentRule)
                        dismiss()
                    }
                    .disabled(!currentRule.isValid)
                }
            }
        }
    }

    private var validationHint: String {
        if currentRule.trimmedName.isEmpty {
            return Localized.smartRuleNameRequired
        }
        return Localized.smartRuleEmptyConditionsHint
    }

    private func removeCondition(id: UUID) {
        conditions.removeAll { $0.id == id }
    }
}

// MARK: - 条件行

private struct SmartPlaylistRuleConditionRow: View {
    @Binding var condition: SmartPlaylistRuleCondition
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space8) {
            HStack(spacing: DesignTokens.space8) {
                Picker(Localized.smartRuleEditorTitle, selection: fieldBinding) {
                    ForEach(SmartPlaylistRuleField.allCases) { field in
                        Text(field.localizedTitle).tag(field)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)

                Picker(Localized.smartRuleEditorTitle, selection: operatorBinding) {
                    ForEach(SmartPlaylistRuleOperator.available(for: condition.field)) { op in
                        Text(op.localizedTitle).tag(op)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            if condition.field.isNumeric {
                numericEditors
            } else {
                TextField(Localized.smartRuleValuePlaceholder, text: $condition.text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            Button(role: .destructive, action: onDelete) {
                Label(Localized.smartRuleRemoveCondition, systemImage: "trash")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, DesignTokens.space4)
    }

    private var fieldBinding: Binding<SmartPlaylistRuleField> {
        Binding(
            get: { condition.field },
            set: { newField in
                condition.field = newField
                condition.matchOperator = SmartPlaylistRuleOperator.available(for: newField).first ?? .contains
                condition.text = ""
                condition.number = nil
                condition.upperNumber = nil
            }
        )
    }

    private var operatorBinding: Binding<SmartPlaylistRuleOperator> {
        Binding(
            get: { condition.matchOperator },
            set: { condition.matchOperator = $0 }
        )
    }

    @ViewBuilder
    private var numericEditors: some View {
        if condition.matchOperator == .between {
            HStack(spacing: DesignTokens.space8) {
                TextField(Localized.smartRuleLowerPlaceholder, text: numberBinding(isUpper: false))
                    .keyboardType(.decimalPad)
                TextField(Localized.smartRuleUpperPlaceholder, text: numberBinding(isUpper: true))
                    .keyboardType(.decimalPad)
            }
        } else {
            TextField(Localized.smartRuleValuePlaceholder, text: numberBinding(isUpper: false))
                .keyboardType(.decimalPad)
        }
    }

    private func numberBinding(isUpper: Bool) -> Binding<String> {
        Binding(
            get: {
                let value = isUpper ? condition.upperNumber : condition.number
                guard let value else { return "" }
                if value.rounded() == value {
                    return String(Int(value))
                }
                return String(format: "%.1f", value)
            },
            set: { newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                let parsed = trimmed.isEmpty ? nil : Double(trimmed)
                if isUpper {
                    condition.upperNumber = parsed
                } else {
                    condition.number = parsed
                }
            }
        )
    }
}
