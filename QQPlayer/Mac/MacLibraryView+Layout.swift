//
//  MacLibraryView+Layout.swift
//  QQPlayer
//
//  MacLibraryView 的「版式」分片（QQPlayerMac target only，2026-12-01）。
//
//  为什么单独一个文件：StructuralBudgetContractTests 的单文件 600 行预算 ——
//  MacLibraryView.swift 保留主结构（body / 玻璃 / 工具栏 / sheet），这里只放
//  「两种版式怎么搭」（默认三栏 / 底部条两栏）。
//
//  分片约定（照抄 +Data / +Sidebar / +Content / +SyncPanel）：body 要引用的成员
//  一律 internal（不能 private），跨文件可见。
//

import SwiftUI

extension MacLibraryView {
    /// NavigationSplitView 的可见性绑定：真相源在 MacViewMenuState（菜单与视图共用一份）
    /// 分片：跨文件可见（原 private）
    var columnVisibilityBinding: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { viewMenuState.columnVisibility },
            set: { viewMenuState.columnVisibility = $0 }
        )
    }

    /// 主窗版式：两种模式只切换分栏子树，玻璃 / 工具栏 / sheet / 通知等修饰器都留在外层
    /// 共用链上；@State 全在 MacLibraryView 上 —— 切模式不会丢列表选中（滚动位置由列表
    /// 内部维护，分栏子树重建时会回到顶部）。
    /// 分片：跨文件可见（原 private）
    @ViewBuilder
    var splitLayout: some View {
        if viewMenuState.isPlayerBarVisible {
            playerBarLayout
        } else {
            threeColumnLayout
        }
    }

    /// 默认版式（改版前）：三栏 —— 侧栏 + 列表 + 右栏播放区（上控制、下歌词）。
    /// 分片：跨文件可见（原 private）
    var threeColumnLayout: some View {
        NavigationSplitView(columnVisibility: columnVisibilityBinding) {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
        } content: {
            contentColumn
                // 三栏时 detail（播放区）吸收多余宽度，内容列保留 600 上限
                .navigationSplitViewColumnWidth(min: 320, ideal: 420, max: 600)
        } detail: {
            MacPlayerView(
                track: player.currentTrack,
                artistName: currentArtistName,
                isPlaying: player.isPlaying,
                duration: player.duration,
                playbackTime: player.progress.playbackTime,
                onPlayPause: togglePlayPause,
                onNext: { Task { await player.nextTrack(autoplay: true) } },
                onPrevious: { Task { await player.previousTrack(autoplay: true) } },
                onSeek: { time in
                    Task { await player.seek(to: time) }
                }
            )
        }
    }

    /// 底部条版式：两栏 —— 侧栏 + 列表（吃满剩余宽度）+ 底部 MacPlayerBar；
    /// 右栏让给列表，歌词改由主窗内覆盖层提供。
    /// 分片：跨文件可见（原 private）
    var playerBarLayout: some View {
        NavigationSplitView(columnVisibility: columnVisibilityBinding) {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
        } detail: {
            contentColumn
                // 两栏时内容列是唯一弹性列：不给上限，否则整组被卡在 ~880 并居中，
                // 两侧露出窗口背景（玻璃背景跟随分栏尺寸 → 透明边）。
                .navigationSplitViewColumnWidth(min: 320, ideal: 700)
        }
        // 播放条挂整窗 safeAreaInset（不是某一栏），列表/网格自动给它让出高度。
        .safeAreaInset(edge: .bottom, spacing: DesignTokens.space0) {
            MacPlayerBar(
                artistName: currentArtistName,
                isGlassActive: isWindowGlassActive,
                onShowLyrics: { isLyricsOverlayPresented = true },
                onShowPlayerPanel: { viewMenuState.showPlayerPanel() }
            )
        }
        // 歌词覆盖层：主窗内浮层（只叠加图层，不重建分栏，列表选中/滚动不受影响）
        .overlay {
            if isLyricsOverlayPresented {
                MacLyricsOverlay(artistName: currentArtistName) {
                    isLyricsOverlayPresented = false
                }
            }
        }
    }

    /// 两种版式共用的内容列（列表 / 网格）：玻璃底与交替行底色口径一致。
    /// 分片：跨文件可见（原 private）
    var contentColumn: some View {
        contentList
            .scrollContentBackground(isWindowGlassActive ? .hidden : .automatic)
            .alternatingRowBackgrounds(isWindowGlassActive ? .disabled : .automatic)
    }
}
