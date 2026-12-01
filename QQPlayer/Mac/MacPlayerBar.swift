//
//  MacPlayerBar.swift
//  QQPlayer
//
//  主窗底部播放条（2026-12-01「显示菜单 C 版」，QQPlayerMac target only）。
//
//  **只在「播放器栏」模式（两栏 + 底部条）出现**；默认三栏模式由右栏 MacPlayerView
//  承担播放控制，没有本视图。左下封面上点一下 = 切回默认三栏（右栏播放区）。
//
//  为什么挂 safeAreaInset 而不是放进分栏：播放条是**整窗**级常驻控件，横跨侧栏与列表；
//  挂在 NavigationSplitView 外层（`.safeAreaInset(edge: .bottom)`）既不吃分栏宽度，
//  又让列表/网格自动给条子让出高度。挂进某一栏会被栏宽裁切。
//
//  口径：
//  - 动作全部转调既有入口（PlayerEngine / MacVolumeControl），本文件不写播放逻辑、
//    不碰 UserDefaults、不做音量数学。
//  - 进度拖动期间显示拖动值（`isDragging` + `dragTime`），松手才 seek —— 与播放页 Slider 同款。
//  - 无曲目：按钮禁用、时间走 `MacTimeFormat`（内部已夹 NaN/∞），不会出现 NaN / inf。
//

import SwiftUI

struct MacPlayerBar: View {
    @Environment(PlayerEngine.self) private var player

    /// 歌手展示名（主窗已解析好的来源，与播放页一致）
    let artistName: String?
    /// 整窗玻璃是否生效（判定唯一实现在 MacLibraryView，这里只按结果选材质）
    let isGlassActive: Bool
    /// 曲名区 / 「歌词」按钮 → 打开歌词覆盖层
    let onShowLyrics: () -> Void
    /// 左下封面 → 恢复默认三栏（右栏播放区）
    let onShowPlayerPanel: () -> Void

    /// 拖动进度时的临时值（nil = 未拖动，跟随播放进度）
    @State private var dragTime: TimeInterval?
    @State private var isDragging = false

    /// 播放条高度（主窗最小高度按它评估）
    static let height: CGFloat = 72
    /// 左区封面边长
    private static let artworkSize: CGFloat = 44
    /// 中区（控制 + 进度）固定宽度：两侧弹性区各分剩余宽度，中心不随窗口漂移
    private static let transportWidth: CGFloat = 400

    private var track: Track? { player.currentTrack }
    private var hasTrack: Bool { track != nil }

    var body: some View {
        HStack(spacing: DesignTokens.space12) {
            trackSection
                .frame(maxWidth: .infinity, alignment: .leading)
            transportSection
                .frame(width: Self.transportWidth)
            trailingSection
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, DesignTokens.space16)
        .frame(height: Self.height)
        .background { background }
        .overlay(alignment: .top) { Divider() }
    }

    // MARK: - 左：封面（回默认三栏）+ 曲名区（开歌词覆盖层）

    private var trackSection: some View {
        HStack(spacing: DesignTokens.space10) {
            // 封面 = 切回默认三栏（右栏播放区）；曲名区仍是歌词入口，两个用途分开。
            Button(action: onShowPlayerPanel) {
                MacArtworkThumbnail(track: track, size: Self.artworkSize)
            }
            .buttonStyle(.plain)
            .help("player_bar_show_player".localized)
            .accessibilityLabel("player_bar_show_player".localized)

            Button(action: onShowLyrics) {
                VStack(alignment: .leading, spacing: DesignTokens.space2) {
                    Text(track?.displayTitle ?? "not_playing".localized)
                        .font(.system(size: DesignTokens.font14, weight: .medium))
                        .lineLimit(1)
                    if let artistName, !artistName.isEmpty {
                        Text(artistName)
                            .font(.system(size: DesignTokens.font12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("lyrics_display".localized)
            .accessibilityLabel("lyrics_display".localized)
        }
    }

    // MARK: - 中：传输控制 + 进度

    private var transportSection: some View {
        HStack(spacing: DesignTokens.space12) {
            Button {
                Task { await player.previousTrack(autoplay: true) }
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: DesignTokens.font13))
            }
            .buttonStyle(.plain)
            .disabled(!hasTrack)
            .help("shortcut_prev_track".localized)

            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: DesignTokens.font26))
            }
            .buttonStyle(.plain)
            .disabled(!hasTrack)
            .help("shortcut_play_pause".localized)

            Button {
                Task { await player.nextTrack(autoplay: true) }
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: DesignTokens.font13))
            }
            .buttonStyle(.plain)
            .disabled(!hasTrack)
            .help("shortcut_next_track".localized)

            progressSection
        }
    }

    private var progressSection: some View {
        VStack(spacing: DesignTokens.space2) {
            Slider(
                value: Binding(
                    get: { isDragging ? (dragTime ?? player.playbackTime) : player.playbackTime },
                    set: { dragTime = $0 }
                ),
                in: 0 ... max(player.duration, 0.01),
                onEditingChanged: { editing in
                    isDragging = editing
                    guard !editing, let dragged = dragTime else { return }
                    dragTime = nil
                    Task { await player.seek(to: dragged) }
                }
            )
            .disabled(!hasTrack || player.duration <= 0)

            HStack {
                Text(MacTimeFormat.format(isDragging ? (dragTime ?? player.playbackTime) : player.playbackTime))
                Spacer(minLength: DesignTokens.space4)
                Text(MacTimeFormat.format(player.duration))
            }
            .font(.system(size: DesignTokens.font12))
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - 右：音量 + 歌词

    private var trailingSection: some View {
        HStack(spacing: DesignTokens.space12) {
            MacVolumeControl(sliderMaxWidth: DesignTokens.space100)
            Button(action: onShowLyrics) {
                Image(systemName: "quote.bubble")
                    .font(.system(size: DesignTokens.font15))
            }
            .buttonStyle(.plain)
            .help("lyrics_display".localized)
            .accessibilityLabel("lyrics_display".localized)
        }
    }

    // MARK: - 背景

    /// 玻璃生效 → 系统半透明材质（窗底封面模糊透上来）；关闭 → 系统 `.bar`。
    /// 不新造第三套玻璃实现：材质只跟随 `isGlassActive` 这一个既有判定结果。
    @ViewBuilder
    private var background: some View {
        if isGlassActive {
            Rectangle().fill(.ultraThinMaterial)
        } else {
            Rectangle().fill(.bar)
        }
    }
}
