//
//  MacSmartPlaylistRuleViews.swift
//  TingFi
//
//  macOS 端用户自定义智能歌单的 UI（P1-B6，2026-12-03）：
//  规则区（新建入口 + 已保存卡片）、规则编辑器、规则详情。
//

import SwiftUI

// MARK: - 规则区

struct MacSmartPlaylistRuleSection: View {
    let rules: [SmartPlaylistRule]
    let counts: [UUID: Int]
    let onOpen: (SmartPlaylistRule) -> Void
    let onEdit: (SmartPlaylistRule) -> Void
    let onDelete: (SmartPlaylistRule) -> Void
    let onNew: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space8) {
            HStack(spacing: DesignTokens.space8) {
                Text(Localized.smartRuleSectionTitle)
                    .font(.headline)
                Spacer()
                Button(action: onNew) {
                    Label(Localized.smartRuleNew, systemImage: "plus")
                }
                .buttonStyle(.borderless)
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 150), spacing: DesignTokens.space12)],
                alignment: .leading,
                spacing: DesignTokens.space12
            ) {
                ForEach(rules, id: \.id) { rule in
                    Button {
                        onOpen(rule)
                    } label: {
                        ruleCard(rule)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            onEdit(rule)
                        } label: {
                            Label(Localized.smartRuleEdit, systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            onDelete(rule)
                        } label: {
                            Label(Localized.smartRuleDelete, systemImage: "trash")
                        }
                    }
                }
            }
        }
        .padding(.vertical, DesignTokens.space8)
        .padding(.horizontal, DesignTokens.space16)
    }

    private func ruleCard(_ rule: SmartPlaylistRule) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.space6) {
            ZStack {
                RoundedRectangle(cornerRadius: DesignTokens.radius8)
                    .fill(Color.gray.opacity(0.2))
                    .aspectRatio(1, contentMode: .fit)
                Image(systemName: "music.note.list")
                    .font(.system(size: DesignTokens.font24))
                    .foregroundColor(.secondary)
            }
            Text(rule.trimmedName.isEmpty ? Localized.smartRuleUntitled : rule.trimmedName)
                .font(.callout)
                .fontWeight(.medium)
                .lineLimit(1)
            if !rule.summary.isEmpty {
                Text(rule.summary)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            Text(Localized.smartSongsCount(counts[rule.id] ?? 0))
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

// MARK: - 详情

struct MacSmartPlaylistRuleDetailView: View {
    let rule: SmartPlaylistRule
    let onExit: () -> Void
    @Environment(PlayerEngine.self) private var player
    @State private var tracks: [Track] = []
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var loadTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space0) {
            header
            Divider()
            content
        }
        .onAppear { loadTracks() }
        .onChange(of: rule) { _, _ in loadTracks() }
        .onDisappear { loadTask?.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: .libraryNeedsRefresh)) { _ in
            loadTracks()
        }
    }

    private var header: some View {
        HStack(spacing: DesignTokens.space10) {
            Button(action: onExit) {
                Label(Localized.back, systemImage: "chevron.left")
            }
            .buttonStyle(.borderless)
            .help(Localized.back)
            Text(rule.trimmedName.isEmpty ? Localized.smartRuleUntitled : rule.trimmedName)
                .font(.title2)
                .fontWeight(.bold)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, DesignTokens.space16)
        .padding(.vertical, DesignTokens.space8)
    }

    @ViewBuilder
    private var content: some View {
        if let loadError {
            MacSmartPlaylistEmptyView(message: loadError, systemImage: "exclamationmark.triangle", retry: { loadTracks() })
        } else if isLoading {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if tracks.isEmpty {
            MacSmartPlaylistEmptyView(message: Localized.smartRuleEmpty, retry: nil)
        } else {
            MacTrackListView(
                tracks: tracks,
                activeTrackId: player.currentTrack?.stableId,
                isPlaying: player.isPlaying,
                artistNameResolver: { track in
                    try? LibraryReads.artistDisplayName(
                        forTrackStableId: track.stableId,
                        fallbackArtistId: track.artistId
                    )
                },
                onPlay: { track, queue in
                    Task { await player.playTrack(track, queue: queue) }
                },
                onSelect: { _ in },
                onPlayNext: { player.insertNext($0) }
            )
        }
    }

    private func loadTracks() {
        loadTask?.cancel()
        isLoading = true
        loadError = nil
        let rule = self.rule
        loadTask = Task {
            let loaded: [Track]
            do {
                loaded = try SmartPlaylistRuleEngine.tracks(for: rule)
            } catch {
                await MainActor.run {
                    loadError = Localized.smartLoadFailed
                    isLoading = false
                }
                return
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                tracks = loaded
                isLoading = false
            }
        }
    }
}

// MARK: - 编辑器

/// 规则编辑器弹出目标（`rule == nil` = 新建）。
/// 每次呈现都重新分配 `id`，`sheet(item:)` 才能在同一规则上连续编辑。
struct MacSmartRuleEditorTarget: Identifiable {
    let id = UUID()
    let rule: SmartPlaylistRule?
}

struct MacSmartPlaylistRuleEditorSheet: View {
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
        VStack(alignment: .leading, spacing: DesignTokens.space12) {
            Text(Localized.smartRuleEditorTitle)
                .font(.title3)
                .fontWeight(.semibold)

            TextField(Localized.smartRuleNamePlaceholder, text: $name)
                .textFieldStyle(.roundedBorder)

            Picker(Localized.smartRuleEditorTitle, selection: $matchMode) {
                ForEach(SmartPlaylistRuleMatchMode.allCases) { mode in
                    Text(mode.localizedTitle).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.space10) {
                    ForEach($conditions) { $condition in
                        MacSmartPlaylistRuleConditionRow(condition: $condition) {
                            conditions.removeAll { $0.id == condition.id }
                        }
                        Divider()
                    }
                    Button {
                        conditions.append(SmartPlaylistRuleCondition())
                    } label: {
                        Label(Localized.smartRuleAddCondition, systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
                }
            }
            .frame(minHeight: 220)

            if !currentRule.isValid {
                Text(validationHint)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            HStack {
                Spacer()
                Button(Localized.smartRuleCancel) { dismiss() }
                Button(Localized.smartRuleSave) {
                    onSave(currentRule)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!currentRule.isValid)
            }
        }
        .padding(DesignTokens.space20)
        .frame(minWidth: 520, minHeight: 420)
    }

    private var validationHint: String {
        if currentRule.trimmedName.isEmpty {
            return Localized.smartRuleNameRequired
        }
        return Localized.smartRuleEmptyConditionsHint
    }
}

// MARK: - 条件行

private struct MacSmartPlaylistRuleConditionRow: View {
    @Binding var condition: SmartPlaylistRuleCondition
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space6) {
            HStack(spacing: DesignTokens.space8) {
                Picker(Localized.smartRuleEditorTitle, selection: fieldBinding) {
                    ForEach(SmartPlaylistRuleField.allCases) { field in
                        Text(field.localizedTitle).tag(field)
                    }
                }
                .labelsHidden()
                .frame(width: 120)

                Picker(Localized.smartRuleEditorTitle, selection: operatorBinding) {
                    ForEach(SmartPlaylistRuleOperator.available(for: condition.field)) { op in
                        Text(op.localizedTitle).tag(op)
                    }
                }
                .labelsHidden()
                .frame(width: 110)

                if condition.field.isNumeric {
                    numericEditors
                } else {
                    TextField(Localized.smartRuleValuePlaceholder, text: $condition.text)
                        .textFieldStyle(.roundedBorder)
                }

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
            }
        }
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
            TextField(Localized.smartRuleLowerPlaceholder, text: numberBinding(isUpper: false))
                .textFieldStyle(.roundedBorder)
                .frame(width: 90)
            TextField(Localized.smartRuleUpperPlaceholder, text: numberBinding(isUpper: true))
                .textFieldStyle(.roundedBorder)
                .frame(width: 90)
        } else {
            TextField(Localized.smartRuleValuePlaceholder, text: numberBinding(isUpper: false))
                .textFieldStyle(.roundedBorder)
                .frame(width: 110)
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
