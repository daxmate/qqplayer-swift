//
//  ListeningStatsView.swift
//  TingFi
//
//  P1-B8 播放统计页（iOS / macOS 共用）：概览卡片 + Top 排行 + 30 天趋势 +
//  历史时间线分段。数据全部来自 ListeningStatsModel / ListeningStatsService，
//  视图不持有 SQL。布局跟随现有 DesignTokens，不做固定像素宽度。
//

import Charts
import SwiftUI

struct ListeningStatsView: View {
    @Environment(\.appAccentColor) private var accentColor

    @State private var model = ListeningStatsModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.space24) {
                switch model.section {
                case .overview:
                    overviewContent
                case .history:
                    ListeningStatsHistorySection(model: model)
                }
            }
            .padding(DesignTokens.space16)
            .frame(maxWidth: 960, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        // 顶部渐隐：上卷内容接近吸顶页头时淡出，避免页头与内容之间出现一条分界带。
        // mask 必须在 safeAreaInset 之前，否则页头本身也会被淡掉。
        .mask(alignment: .top) {
            VStack(spacing: DesignTokens.space0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: DesignTokens.space48)
                Color.black
            }
        }
        .safeAreaInset(edge: .top, spacing: DesignTokens.space0) {
            sectionPickerHeader
        }
        #if os(iOS)
        // 封面毛玻璃底（仅 iOS）：走「背景修饰器」接法，避免作为 ZStack 子节点参与布局撑宽页面。
        // macOS 不挂：整窗已由 MacWindowGlass 统一兜底，这里再铺一层 0.30 雾面会比右栏的 0.62 更暗，
        // 中栏与右栏就会明显两种颜色（2026-12-03 真机回归）。macOS 中栏保持透明，跟着整窗玻璃走。
        .background {
            ArtworkGlassScreenBackground {
                ScreenSpecificBackgroundView(screen: .stats)
            }
        }
        #endif
        .navigationTitle("stats_title".localized)
        .statsInlineNavigationTitle()
        .task {
            await model.loadOverviewIfNeeded()
            if model.section == .overview {
                await model.reloadRanking()
            }
        }
        .onChange(of: model.section) { _, newValue in
            guard newValue == .history else { return }
            Task { await model.loadNextHistoryPage(reset: model.historyEntries.isEmpty) }
        }
        .onChange(of: model.ranking) { _, _ in
            Task { await model.reloadRanking() }
        }
        .onChange(of: model.ordering) { _, _ in
            Task { await model.reloadRanking() }
        }
    }

    /// 分段切换固定在页头，避免上卷内容钻到 macOS 叠加标题下方。
    private var sectionPickerHeader: some View {
        HStack(spacing: DesignTokens.space0) {
            Picker(selection: $model.section) {
                Text("stats_overview".localized).tag(ListeningStatsModel.Section.overview)
                Text("stats_history".localized).tag(ListeningStatsModel.Section.history)
            } label: {
                Text("stats_title".localized)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: .infinity)

            Spacer(minLength: DesignTokens.space0)
        }
        .padding(.horizontal, DesignTokens.space16)
        .padding(.vertical, DesignTokens.space8)
    }

    // MARK: - 概览

    @ViewBuilder
    private var overviewContent: some View {
        if let summary = model.summary {
            summaryGrid(summary)
            rankingSection
            trendSection
        } else if model.isLoadingOverview {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(DesignTokens.space40)
        } else if let error = model.loadError {
            ContentUnavailableView(
                "stats_loading_failed".localized,
                systemImage: "exclamationmark.triangle",
                description: Text(error)
            )
        }
    }

    private func summaryGrid(_ summary: ListeningStatsSummary) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 150), spacing: DesignTokens.space12)],
            spacing: DesignTokens.space12
        ) {
            statCard(
                title: "stats_total_plays".localized,
                value: "\(summary.totalPlayCount)",
                systemImage: "play.circle"
            )
            statCard(
                title: "stats_unique_tracks".localized,
                value: "\(summary.uniqueTrackCount)",
                systemImage: "music.note"
            )
            statCard(
                title: "stats_total_listening".localized,
                value: ListeningStatsFormat.totalListening(summary.totalListeningDurationMs),
                systemImage: "clock"
            )
            statCard(
                title: "stats_last_7_days".localized,
                value: "\(summary.playCountLast7Days)",
                systemImage: "calendar"
            )
            statCard(
                title: "stats_last_30_days".localized,
                value: "\(summary.playCountLast30Days)",
                systemImage: "calendar.badge.clock"
            )
        }
    }

    private func statCard(title: String, value: String, systemImage: String) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.space6) {
            Label(title, systemImage: systemImage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
            Text(value)
                .font(.title2.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DesignTokens.space12)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.radius12, style: .continuous)
                .fill(Color.secondary.opacity(0.08))
        )
    }

    // MARK: - 排行

    private var rankingSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space12) {
            Text("stats_ranking_title".localized)
                .font(.headline)

            HStack(alignment: .center, spacing: DesignTokens.space12) {
                Picker(selection: $model.ranking) {
                    Text("stats_top_tracks".localized).tag(ListeningStatsRanking.tracks)
                    Text("stats_top_artists".localized).tag(ListeningStatsRanking.artists)
                    Text("stats_top_albums".localized).tag(ListeningStatsRanking.albums)
                } label: {
                    Text("stats_ranking_title".localized)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: .infinity)

                Picker(selection: $model.ordering) {
                    Text("stats_sort_play_count".localized).tag(ListeningStatsOrdering.playCount)
                    Text("stats_sort_listening_time".localized).tag(ListeningStatsOrdering.listeningTime)
                } label: {
                    Text("stats_sort_play_count".localized)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }

            if model.topItems.isEmpty {
                if model.isLoadingRanking {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(DesignTokens.space24)
                } else {
                    Text("stats_empty".localized)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, DesignTokens.space24)
                }
            } else {
                VStack(spacing: DesignTokens.space0) {
                    ForEach(Array(model.topItems.enumerated()), id: \.element.id) { index, item in
                        topItemRow(index: index, item: item)
                        if index < model.topItems.count - 1 {
                            Divider()
                        }
                    }
                }
            }
        }
    }

    private func topItemRow(index: Int, item: ListeningStatsTopItem) -> some View {
        HStack(spacing: DesignTokens.space12) {
            Text("\(index + 1)")
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22, alignment: .trailing)

            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text(displayTitle(for: item))
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                if let subtitle = item.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: DesignTokens.space8)

            VStack(alignment: .trailing, spacing: DesignTokens.space2) {
                // 主值跟随排序口径：按时长排序时时长是主值、次数是副值，反之亦然。
                if model.ordering == .listeningTime {
                    Text(ListeningStatsFormat.shortDuration(item.listeningDurationMs))
                        .font(.subheadline.monospacedDigit())
                    Text("stats_plays_count".localized(with: item.playCount))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text("stats_plays_count".localized(with: item.playCount))
                        .font(.subheadline.monospacedDigit())
                    Text(ListeningStatsFormat.shortDuration(item.listeningDurationMs))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, DesignTokens.space8)
    }

    private func displayTitle(for item: ListeningStatsTopItem) -> String {
        if let title = item.title, !title.isEmpty {
            return title
        }
        switch model.ranking {
        case .tracks: return "stats_deleted_track".localized
        case .artists: return "stats_unknown_artist".localized
        case .albums: return "stats_unknown_album".localized
        }
    }

    // MARK: - 趋势

    private var trendSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space12) {
            Text("stats_trend_title".localized)
                .font(.headline)

            if model.dailyPlayCounts.isEmpty || model.dailyPlayCounts.allSatisfy({ $0.playCount == 0 }) {
                Text("stats_empty".localized)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, DesignTokens.space24)
            } else {
                Chart(model.dailyPlayCounts) { point in
                    BarMark(
                        x: .value("stats_chart_day".localized, point.day, unit: .day),
                        y: .value("stats_chart_plays".localized, point.playCount)
                    )
                    .foregroundStyle(accentColor)
                    .cornerRadius(DesignTokens.radius2)
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.month().day())
                    }
                }
                .frame(height: 180)
            }
        }
    }
}

// MARK: - 格式化

enum ListeningStatsFormat {
    /// 单曲 / 单次收听的时钟格式（m:ss / h:mm:ss）。
    static func shortDuration(_ milliseconds: Int64) -> String {
        let totalSeconds = max(0, milliseconds) / 1000
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    /// 总收听时长（本地化单位）。
    static func totalListening(_ milliseconds: Int64) -> String {
        let totalSeconds = max(0, milliseconds) / 1000
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        if hours > 0 {
            return "stats_duration_hours_minutes".localized(with: hours, minutes)
        }
        if minutes > 0 {
            return "stats_duration_minutes".localized(with: minutes)
        }
        return "stats_duration_seconds".localized(with: totalSeconds % 60)
    }
}

// MARK: - 平台差异

private extension View {
    /// iOS 统计页收紧大标题：inline 后大标题区消失，分段控件紧贴导航栏下方。
    /// macOS 没有 `navigationBarTitleDisplayMode`，原样返回。
    @ViewBuilder
    func statsInlineNavigationTitle() -> some View {
        #if os(iOS)
            navigationBarTitleDisplayMode(.inline)
        #else
            self
        #endif
    }
}
