//
//  ListeningStatsHistorySection.swift
//  TingFi
//
//  P1-B8「历史」分段：按本地自然日分组的播放时间线，滚动到底自动加载下一页
//  （每页 50 条，数据来自 ListeningStatsModel）。
//

import SwiftUI

struct ListeningStatsHistorySection: View {
    let model: ListeningStatsModel

    var body: some View {
        LazyVStack(alignment: .leading, spacing: DesignTokens.space16) {
            if model.historyEntries.isEmpty {
                if model.isLoadingHistory {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(DesignTokens.space40)
                } else {
                    ContentUnavailableView(
                        "stats_history_empty".localized,
                        systemImage: "clock.arrow.circlepath"
                    )
                }
            } else {
                ForEach(dayGroups, id: \.day) { group in
                    VStack(alignment: .leading, spacing: DesignTokens.space4) {
                        Text(dayTitle(group.day))
                            .font(.headline)
                            .padding(.bottom, DesignTokens.space4)
                        ForEach(group.entries) { entry in
                            historyRow(entry)
                        }
                    }
                }
            }

            if model.hasMoreHistory && !model.historyEntries.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(DesignTokens.space16)
                    .onAppear {
                        Task { await model.loadNextHistoryPage() }
                    }
            }
        }
    }

    // MARK: - 数据整形

    private struct DayGroup: Identifiable {
        let day: Date
        let entries: [ListeningHistoryEntry]

        var id: Date { day }
    }

    private var dayGroups: [DayGroup] {
        let calendar = Calendar.current
        var order: [Date] = []
        var buckets: [Date: [ListeningHistoryEntry]] = [:]
        for entry in model.historyEntries {
            let day = calendar.startOfDay(for: entry.playedAt)
            if buckets[day] == nil {
                order.append(day)
            }
            buckets[day, default: []].append(entry)
        }
        return order.map { DayGroup(day: $0, entries: buckets[$0] ?? []) }
    }

    private func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) {
            return "stats_today".localized
        }
        if calendar.isDateInYesterday(day) {
            return "stats_yesterday".localized
        }
        return day.formatted(.dateTime.year().month().day().weekday(.wide))
    }

    // MARK: - 行

    private func historyRow(_ entry: ListeningHistoryEntry) -> some View {
        HStack(alignment: .top, spacing: DesignTokens.space12) {
            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text(entry.title ?? "stats_deleted_track".localized)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text(entrySubtitle(entry))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: DesignTokens.space8)

            VStack(alignment: .trailing, spacing: DesignTokens.space2) {
                Text(entry.playedAt.formatted(date: .omitted, time: .shortened))
                    .font(.caption.monospacedDigit())
                Text(ListeningStatsFormat.shortDuration(entry.playDurationMs))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, DesignTokens.space6)
    }

    private func entrySubtitle(_ entry: ListeningHistoryEntry) -> String {
        var parts: [String] = []
        if let artist = entry.artistName, !artist.isEmpty {
            parts.append(artist)
        } else if entry.isTrackAvailable {
            parts.append("stats_unknown_artist".localized)
        }
        if let album = entry.albumTitle, !album.isEmpty {
            parts.append(album)
        }
        if parts.isEmpty {
            return "—"
        }
        return parts.joined(separator: " · ")
    }
}
