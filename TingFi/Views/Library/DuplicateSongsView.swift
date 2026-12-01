//
//  DuplicateSongsView.swift
//  TingFi
//
//  设置 →「资料库」→「查找重复歌曲」（iOS 只读，2026-12-01 B4 批）。
//
//  与 macOS 共用同一套检测/分组（`DuplicateDetector` + `DuplicateLibraryService`），
//  本页只呈现结果，**不提供删除**（任务书 §3 iOS）；处置入口在 macOS。
//
// target: ios-only
//

import SwiftUI

struct DuplicateSongsView: View {
    @State private var groups: [DuplicateGroup] = []
    @State private var scannedTrackCount = 0
    @State private var isScanning = true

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
                Section {
                    Text("duplicates_read_only_note".localized)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .glassClearRowBackground()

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
        .task { await scan() }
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
        }
    }

    private func row(_ track: DuplicateCandidate, in group: DuplicateGroup) -> some View {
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
        .padding(.vertical, DesignTokens.space2)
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

    private func scan() async {
        isScanning = true
        let snapshot = await Task.detached(priority: .userInitiated) {
            (try? DuplicateLibraryService.scan()) ?? .empty
        }.value
        groups = snapshot.groups
        scannedTrackCount = snapshot.scannedTrackCount
        isScanning = false
    }
}
