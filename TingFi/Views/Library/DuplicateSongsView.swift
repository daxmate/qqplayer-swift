//
//  DuplicateSongsView.swift
//  TingFi
//
//  设置 →「资料库」→「查找重复歌曲」（iOS，2026-12-01 B4 批；2026-12-02 支持删除）。
//
//  与 macOS 共用同一套检测/分组（`DuplicateDetector` + `DuplicateLibraryService`），
//  本页只做呈现与处置，交互对齐 `MacDuplicateSongsView`：默认勾选每组除 keeper 外的
//  全部副本，keeper 不可选；删除走 iOS 唯一入口 `TrackDeletionService.delete(items:)`
//  （按 `DeleteSettings` 决定永久删除 / 移入回收区），不自己碰 FileManager。
//
// target: ios-only
//

import SwiftUI

struct DuplicateSongsView: View {
    @State private var groups: [DuplicateGroup] = []
    @State private var selectedStableIds = Set<String>()
    @State private var scannedTrackCount = 0
    @State private var isScanning = true
    @State private var isDeleting = false
    @State private var showsDeleteConfirm = false
    @State private var failureMessage: String?

    var body: some View {
        List {
            if isScanning {
                Section {
                    HStack(spacing: DesignTokens.space8) {
                        ProgressView()
                        Text("duplicates_scanning".localized)
                            .foregroundColor(.secondary)
                    }
                }
                .glassClearRowBackground()
            } else if groups.isEmpty {
                Section {
                    Text("duplicates_empty".localized)
                        .foregroundColor(.secondary)
                    if scannedTrackCount == 0 {
                        Text("duplicates_empty_library".localized)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .glassClearRowBackground()
            } else {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.tracks) { track in
                            row(track, in: group)
                        }
                    } header: {
                        groupHeader(group)
                    }
                }
                .glassClearRowBackground()
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("duplicates_title".localized)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { actionBar }
        .confirmationDialog(
            "delete_files_confirmation".localized,
            isPresented: $showsDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("delete_files".localized, role: .destructive) { deleteSelected() }
            Button(Localized.cancel, role: .cancel) {}
        } message: {
            Text("delete_files_confirmation_message".localized(with: selectedStableIds.count))
        }
        .task { await scan() }
    }

    // MARK: - 头部 / 底栏

    private func groupHeader(_ group: DuplicateGroup) -> some View {
        HStack(spacing: DesignTokens.space8) {
            Text(
                "duplicates_group_summary".localized(
                    with: group.tracks.count,
                    group.formattedReclaimable ?? "—"
                )
            )
            Spacer()
        }
    }

    private var actionBar: some View {
        VStack(spacing: DesignTokens.space8) {
            if let failureMessage {
                Text(failureMessage)
                    .font(.caption)
                    .foregroundColor(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if !isScanning {
                Text("duplicates_selection_summary".localized(with: selectedStableIds.count))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(role: .destructive) {
                showsDeleteConfirm = true
            } label: {
                Text("duplicates_delete_selected_ios".localized(with: selectedStableIds.count))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(selectedStableIds.isEmpty || isDeleting || isScanning)
        }
        .padding(DesignTokens.space12)
        .background(.bar)
    }

    // MARK: - 行

    private func row(_ track: DuplicateCandidate, in group: DuplicateGroup) -> some View {
        HStack(spacing: DesignTokens.space12) {
            selectionControl(for: track, in: group)
            VStack(alignment: .leading, spacing: DesignTokens.space4) {
                HStack(spacing: DesignTokens.space8) {
                    Text(track.displayTitle)
                        .lineLimit(1)
                    if track.stableId == group.keeper?.stableId {
                        Text("duplicates_keep".localized)
                            .font(.caption2)
                            .padding(.horizontal, DesignTokens.space4)
                            .padding(.vertical, DesignTokens.space2)
                            .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                    }
                    Spacer()
                }
                Text(subtitle(for: track))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                Text(track.path)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, DesignTokens.space2)
    }

    @ViewBuilder
    private func selectionControl(for track: DuplicateCandidate, in group: DuplicateGroup) -> some View {
        if track.stableId == group.keeper?.stableId {
            Image(systemName: "lock.fill")
                .foregroundColor(.secondary)
                .accessibilityLabel("duplicates_keep_hint".localized)
        } else {
            let isSelected = selectedStableIds.contains(track.stableId)
            Button {
                toggleSelection(track)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(isSelected ? .accentColor : .secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(track.displayTitle)
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        }
    }

    private func subtitle(for track: DuplicateCandidate) -> String {
        var parts: [String] = []
        if !track.displayArtist.isEmpty { parts.append(track.displayArtist) }
        if let album = track.displayAlbumTitle, !album.isEmpty { parts.append(album) }
        if let format = track.formatLabel { parts.append(format) }
        if let bitrate = track.bitrateKbps { parts.append("\(bitrate) kbps") }
        if let duration = track.formattedDuration { parts.append(duration) }
        return parts.joined(separator: " · ")
    }

    // MARK: - 交互

    private var selectedTracks: [DuplicateCandidate] {
        groups.flatMap { group in
            group.tracks.filter { selectedStableIds.contains($0.stableId) }
        }
    }

    private func toggleSelection(_ track: DuplicateCandidate) {
        if selectedStableIds.contains(track.stableId) {
            selectedStableIds.remove(track.stableId)
        } else {
            selectedStableIds.insert(track.stableId)
        }
    }

    private func deleteSelected() {
        let tracks = selectedTracks
        guard !tracks.isEmpty, !isDeleting else { return }
        let items = tracks.map {
            TrackDeletionService.Item(stableId: $0.stableId, title: $0.displayTitle, path: $0.path)
        }
        isDeleting = true
        failureMessage = nil

        Task {
            // 删除仪式（设置分支 / 删文件 / 删 DB 引用 / 一次通知刷新）见 TrackDeletionService。
            let outcome = TrackDeletionService.delete(items: items)
            isDeleting = false
            await scan(clearingFailure: false)
            if outcome.failed > 0 {
                failureMessage = "duplicates_delete_failed".localized(with: outcome.failed)
            }
        }
    }

    private func scan(clearingFailure: Bool = true) async {
        isScanning = true
        if clearingFailure { failureMessage = nil }
        let snapshot = await Task.detached(priority: .userInitiated) {
            (try? DuplicateLibraryService.scan()) ?? .empty
        }.value
        groups = snapshot.groups
        scannedTrackCount = snapshot.scannedTrackCount
        // 默认：勾选除 keeper 外的全部重复副本（与 macOS 一致）。
        selectedStableIds = Set(snapshot.groups.flatMap { $0.duplicateTracks.map(\.stableId) })
        isScanning = false
    }
}
