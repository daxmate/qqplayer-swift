//
//  MacDuplicateSongsView.swift
//  TingFi
//
//  设置 →「音乐库」→「查找重复歌曲…」（macOS sheet，2026-12-01 B4 批）。
//
//  只做平台呈现与「处置」：检测/分组来自 `DuplicateDetector`（共享），数据装配来自
//  `DuplicateLibraryService`（共享），删除走唯一入口 `TrackDeletionService.trash`
//  （= Mac 既有语义：文件进系统废纸篓，DB 引用一并清理），不自己碰 FileManager。
//
//  target: macos-only
//

import AppKit
import SwiftUI

struct MacDuplicateSongsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appAccentColor) private var appAccentColor

    @State private var groups: [DuplicateGroup] = []
    @State private var selectedStableIds = Set<String>()
    @State private var scannedTrackCount = 0
    @State private var isScanning = true
    @State private var isDeleting = false
    @State private var showsDeleteConfirm = false
    @State private var failureMessage: String?

    var body: some View {
        VStack(spacing: DesignTokens.space0) {
            header
            Divider()
            content
            Divider()
            actionBar
        }
        .frame(minWidth: 760, minHeight: 520)
        .macSheetGlass()
        .alert("duplicates_confirm_title".localized, isPresented: $showsDeleteConfirm) {
            Button(Localized.cancel, role: .cancel) {}
            Button("duplicates_confirm_action".localized, role: .destructive) {
                deleteSelected()
            }
        } message: {
            Text("duplicates_confirm_message".localized(with: selectedStableIds.count, formattedSelectedSize))
        }
        .task { await scan() }
    }

    // MARK: - 头部 / 底栏

    private var header: some View {
        HStack(spacing: DesignTokens.space8) {
            Text("duplicates_title".localized)
                .font(.headline)
            Spacer()
            if !isScanning {
                Text("duplicates_summary".localized(with: groups.count, duplicateTrackCount))
                    .font(.callout)
                    .foregroundColor(.secondary)
            }
        }
        .padding(DesignTokens.space12)
    }

    private var actionBar: some View {
        HStack(spacing: DesignTokens.space8) {
            if isDeleting {
                ProgressView()
                    .controlSize(.small)
            }
            if let failureMessage {
                Text(failureMessage)
                    .font(.caption)
                    .foregroundColor(.orange)
            } else if !isScanning {
                Text("duplicates_selection_summary".localized(with: selectedStableIds.count))
                    .font(.callout)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button(Localized.done) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(role: .destructive) {
                showsDeleteConfirm = true
            } label: {
                Text("duplicates_delete_selected".localized(with: selectedStableIds.count))
            }
            .disabled(selectedStableIds.isEmpty || isDeleting || isScanning)
        }
        .padding(DesignTokens.space12)
    }

    // MARK: - 列表

    @ViewBuilder
    private var content: some View {
        if isScanning {
            VStack(spacing: DesignTokens.space8) {
                ProgressView()
                Text("duplicates_scanning".localized)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if groups.isEmpty {
            VStack(spacing: DesignTokens.space8) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: DesignTokens.font32))
                    .foregroundColor(.secondary)
                Text("duplicates_empty".localized)
                    .foregroundColor(.secondary)
                if scannedTrackCount == 0 {
                    Text("duplicates_empty_library".localized)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.tracks) { track in
                            row(track, in: group)
                        }
                    } header: {
                        groupHeader(group)
                    }
                }
            }
            .macSettingsGlassListBackground()
        }
    }

    private func groupHeader(_ group: DuplicateGroup) -> some View {
        HStack(spacing: DesignTokens.space8) {
            Text(
                "duplicates_group_summary".localized(
                    with: group.tracks.count,
                    group.formattedReclaimable ?? "—"
                )
            )
            Spacer()
            Text(group.kind == .exact ? "duplicates_kind_exact".localized : "duplicates_kind_likely".localized)
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private func row(_ track: DuplicateCandidate, in group: DuplicateGroup) -> some View {
        HStack(spacing: DesignTokens.space12) {
            selectionControl(for: track, in: group)

            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                HStack(spacing: DesignTokens.space8) {
                    Text(track.displayTitle)
                        .lineLimit(1)
                    if track.stableId == group.keeper?.stableId {
                        Text("duplicates_keep".localized)
                            .font(.caption2)
                            .padding(.horizontal, DesignTokens.space4)
                            .padding(.vertical, DesignTokens.space2)
                            .background(Capsule().fill(appAccentColor.opacity(0.18)))
                    }
                }
                Text(subtitle(for: track))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Text(track.path)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(track.path)
            }

            Spacer(minLength: DesignTokens.space12)

            Button("duplicates_reveal_in_finder".localized) {
                reveal(track)
            }
            .buttonStyle(.link)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func selectionControl(for track: DuplicateCandidate, in group: DuplicateGroup) -> some View {
        if track.stableId == group.keeper?.stableId {
            Image(systemName: "lock.fill")
                .foregroundColor(.secondary)
                .help("duplicates_keep_hint".localized)
        } else {
            let isSelected = selectedStableIds.contains(track.stableId)
            Button {
                toggleSelection(track)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(isSelected ? appAccentColor : .secondary)
            }
            .buttonStyle(.plain)
            .help("duplicates_select_hint".localized)
        }
    }

    // MARK: - 文案

    private var duplicateTrackCount: Int {
        groups.reduce(0) { $0 + max($1.tracks.count - 1, 0) }
    }

    private var selectedTracks: [DuplicateCandidate] {
        groups.flatMap { $0.duplicateTracks }.filter { selectedStableIds.contains($0.stableId) }
    }

    private var formattedSelectedSize: String {
        let total = selectedTracks.compactMap(\.fileSize).reduce(0, +)
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: total)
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

    private func toggleSelection(_ track: DuplicateCandidate) {
        if selectedStableIds.contains(track.stableId) {
            selectedStableIds.remove(track.stableId)
        } else {
            selectedStableIds.insert(track.stableId)
        }
    }

    private func reveal(_ track: DuplicateCandidate) {
        MacUpdateVerifier.revealInFinder(LibraryRoot.absoluteURL(forStoredPath: track.path))
    }

    private func scan() async {
        isScanning = true
        failureMessage = nil
        let snapshot = await Task.detached(priority: .userInitiated) {
            (try? DuplicateLibraryService.scan()) ?? .empty
        }.value
        groups = snapshot.groups
        scannedTrackCount = snapshot.scannedTrackCount
        // 默认：勾选除 keeper 外的全部重复副本（任务书 §3 macOS）。
        selectedStableIds = Set(snapshot.groups.flatMap { $0.duplicateTracks.map(\.stableId) })
        isScanning = false
    }

    private func deleteSelected() {
        let tracks = selectedTracks
        guard !tracks.isEmpty, !isDeleting else { return }
        let items = tracks.map {
            TrackDeletionService.Item(stableId: $0.stableId, title: $0.title, path: $0.path)
        }
        let libraryRoot = MacLibraryRoot.resolvedRootURL
        isDeleting = true
        failureMessage = nil

        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                await TrackDeletionService.trash(
                    items: items,
                    environment: .live(
                        log: { AppLog.info(.general, $0) },
                        libraryRoot: libraryRoot
                    )
                )
            }.value

            isDeleting = false
            if outcome.failed > 0 {
                failureMessage = "duplicates_delete_failed".localized(with: outcome.failed)
            }
            await scan()
        }
    }
}
