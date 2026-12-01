//
//  MacLyricsOverlay.swift
//  QQPlayer
//
//  主窗内歌词覆盖层（2026-12-01「显示菜单 C 版」，QQPlayerMac target only）。
//
//  为什么是覆盖层而不是分栏：两栏版式下没有第三栏放播放/歌词页，右栏的 `MacPlayerView`
//  改为「按需浮层」——半透明遮罩 + 居中卡片。卡片**直接托管**现有 `MacPlayerView`，
//  歌词渲染 / 跟唱 / EQ 联动全部沿用，本文件只做容器与关闭动作。
//
//  尺寸：`MacPlayerView` 内部是自定义竖向 Layout（面板固定高 + 播放区弹性高）并带几何测量，
//  放进容器必须给**明确的可用尺寸**（不要靠 GeometryReader 传 0 高）——
//  卡片宽 min(720, 可用宽 − 2×32)、高 = 可用高 − 2×32。
//
//  关闭：Esc（`.cancelAction` + `onExitCommand` 双保险）、点遮罩、右上角关闭按钮。
//

import SwiftUI

struct MacLyricsOverlay: View {
    @Environment(PlayerEngine.self) private var player

    /// 歌手展示名（主窗已解析好的来源）
    let artistName: String?
    let onClose: () -> Void

    private static let margin: CGFloat = 32
    private static let maxCardWidth: CGFloat = 720
    private static let minCardWidth: CGFloat = 320
    private static let minCardHeight: CGFloat = 320
    private static let cornerRadius: CGFloat = 16

    var body: some View {
        GeometryReader { geo in
            let cardWidth = min(Self.maxCardWidth, max(Self.minCardWidth, geo.size.width - Self.margin * 2))
            let cardHeight = max(Self.minCardHeight, geo.size.height - Self.margin * 2)
            ZStack {
                Color.black.opacity(0.35)
                    .ignoresSafeArea()
                    .onTapGesture(perform: onClose)
                card(width: cardWidth, height: cardHeight)
                escapeShortcut
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .onExitCommand(perform: onClose)
    }

    // MARK: - 卡片

    private func card(width: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .fill(.regularMaterial)
            MacPlayerView(
                track: player.currentTrack,
                artistName: artistName,
                isPlaying: player.isPlaying,
                duration: player.duration,
                playbackTime: player.progress.playbackTime,
                onPlayPause: { player.togglePlayPause() },
                onNext: { Task { await player.nextTrack(autoplay: true) } },
                onPrevious: { Task { await player.previousTrack(autoplay: true) } },
                onSeek: { time in Task { await player.seek(to: time) } }
            )
            closeButton
                .padding(DesignTokens.space12)
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        // 卡片整体可命中：点空白处不会穿透到遮罩（避免误关）
        .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: DesignTokens.space24, y: DesignTokens.space8)
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: DesignTokens.font20))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help("close".localized)
        .accessibilityLabel("close".localized)
    }

    /// Esc 关闭：与 `onExitCommand` 双保险（焦点不在卡片上时 cancelAction 仍生效）。
    private var escapeShortcut: some View {
        Button("", action: onClose)
            .keyboardShortcut(.cancelAction)
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
    }
}
