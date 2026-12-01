//
//  MacPlayerView+PlayerSection.swift
//  TingFi
//
//  MacPlayerView 分片（2026-09-21 从 MacPlayerView.swift 原样搬出，纯搬家，无逻辑变更）：
//  播放区（封面/曲目信息/进度条/控制条/频谱）+ 频谱 tap 生命周期 + 收藏态 / 睡眠定时器。
//  同族文件：
//    · Mac/MacPlayerView.swift      — 主片：视图壳（stored property + body）+ 歌词交互 + 播放顺序
//    · Mac/MacQueuePanelView.swift  — 播放队列面板（独立顶层类型）
//
//  ⚠️ 可见性：被主片 `body` 引用的成员（playerSection / updateSpectrumTap）为 internal（原 `private`）。
//

import SwiftUI
extension MacPlayerView {
    // MARK: - Player section

    /// 分片：跨文件可见（原 private）
    var playerSection: some View {
        VStack(spacing: DesignTokens.space16) {
            Spacer()

            // Artwork
            ZStack {
                RoundedRectangle(cornerRadius: DesignTokens.radius16)
                    .fill(Color.gray.opacity(0.15))
                    .frame(width: 240, height: 240)
                    .shadow(radius: 8, y: 4)

                if let artwork {
                    Image(nsImage: artwork)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 240, height: 240)
                        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius16))
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: DesignTokens.font60))
                        .foregroundColor(.secondary)
                }
            }
            .frame(width: 240, height: 240)

            // Track info（displayTrack：真实播放曲目优先；空闲时是「上次播放」占位）
            VStack(spacing: DesignTokens.space4) {
                Text(displayTrack?.displayTitle ?? "not_playing".localized)
                    .font(.title3)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                Text(displayArtistName ?? "")
                    .font(.body)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                if isIdlePlaceholder {
                    // 只做标注，不改播放态：进度条仍停在 0:00，播放键点了才真正加载音频
                    Text("last_played_badge".localized)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .padding(.horizontal, DesignTokens.space8)
                        .padding(.vertical, DesignTokens.space2)
                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                } else if displayTrack == nil, idleResolved {
                    Text("idle_empty_hint".localized)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 320)
                }
            }

            // Progress bar
            VStack(spacing: DesignTokens.space4) {
                Slider(
                    value: Binding(
                        get: { isDragging ? (dragTime ?? playbackTime) : (isIdlePlaceholder ? 0 : playbackTime) },
                        set: { dragTime = $0 }
                    ),
                    // 占位态进度条停在 0:00：不把上次进度当本次进度，也不允许 seek（未加载音频）
                    in: 0 ... max(isIdlePlaceholder ? 0.01 : duration, 0.01),
                    onEditingChanged: { editing in
                        isDragging = editing
                        if !editing, let dragTime {
                            onSeek(dragTime)
                            self.dragTime = nil
                        }
                    }
                )
                .disabled(displayTrack == nil || isIdlePlaceholder || duration <= 0)

                HStack {
                    Text(MacTimeFormat.format(isDragging ? (dragTime ?? playbackTime) : (isIdlePlaceholder ? 0 : playbackTime)))
                    Spacer()
                    Text(MacTimeFormat.format(isIdlePlaceholder ? 0 : duration))
                }
                .font(.caption)
                .foregroundColor(.secondary)
                .monospacedDigit()
            }
            .frame(maxWidth: 420)

            // Controls：窄面板自动降档（2026-11-17 用户报缩窗后播放元素被裁出可视区）
            HStack(spacing: transportControlsSpacing) {
                Button(action: onPrevious) {
                    Image(systemName: "backward.fill")
                        .font(.system(size: DesignTokens.font22))
                }
                .buttonStyle(.plain)
                // 占位态：队列没恢复时没有上一首可切（有队列则照常）
                .disabled(displayTrack == nil || (isIdlePlaceholder && player.playbackQueue.isEmpty))

                Button(action: handlePlayPause) {
                    Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: DesignTokens.font44))
                }
                .buttonStyle(.plain)
                // 占位态可点：点了才真正加载音频并续播这首「上次播放」
                .disabled(displayTrack == nil)

                Button(action: onNext) {
                    Image(systemName: "forward.fill")
                        .font(.system(size: DesignTokens.font22))
                }
                .buttonStyle(.plain)
                .disabled(displayTrack == nil || (isIdlePlaceholder && player.playbackQueue.isEmpty))

                Divider().frame(height: 24)

                // 播放顺序四态：顺序 → 随机 → 循环列表 → 单曲循环
                // （shuffle 分支必须走 toggleShuffle()：保存/恢复 originalQueue，测试锁定）
                Button {
                    player.cyclePlaybackOrderMode()
                } label: {
                    Image(systemName: playOrderIcon)
                        .font(.system(size: DesignTokens.font16))
                }
                .buttonStyle(.plain)
                .foregroundColor(isPlayOrderActive ? appAccentColor : .secondary)
                .help(playOrderTitle)

                Divider().frame(height: 24)

                // App 级音量（音量数学在 PlayerVolumeModel，见 PlayerEngine+Volume+Mac）
                MacVolumeControl(sliderMaxWidth: volumeSliderMaxWidth)

                // 当前曲目收藏（红心）
                Button {
                    guard let track = displayTrack else { return }
                    try? appCoordinator.toggleFavorite(trackStableId: track.stableId)
                } label: {
                    Image(systemName: currentTrackIsFavorite ? "heart.fill" : "heart")
                        .font(.system(size: DesignTokens.font16))
                }
                .buttonStyle(.plain)
                .foregroundColor(currentTrackIsFavorite ? .pink : .secondary)
                .disabled(displayTrack == nil)
                .help(currentTrackIsFavorite ? "remove_from_liked_songs".localized : "add_to_liked_songs".localized)

                // 睡眠定时器（A5）：15/30/45/60/90 分钟与「播完当前曲停」；
                // 状态与倒计时唯一事实源 = AppCoordinator.sleepTimer（双端共用）。
                // 默认隐藏（对齐 iOS showSleepTimerButton=false），设置页可开启。
                if showSleepTimerButton {
                    Menu {
                        Button(Localized.sleepTimer15Minutes) { sleepTimer.start(minutes: 15) }
                        Button(Localized.sleepTimer30Minutes) { sleepTimer.start(minutes: 30) }
                        Button(Localized.sleepTimer45Minutes) { sleepTimer.start(minutes: 45) }
                        Button(Localized.sleepTimer60Minutes) { sleepTimer.start(minutes: 60) }
                        // 新睡眠定时键直取 .localized：LocalizationHelper 已到结构预算上限（599/600 行）。
                        Button("sleep_timer_90_minutes".localized) { sleepTimer.start(minutes: 90) }

                        Divider()

                        Button("sleep_timer_end_of_track".localized) { sleepTimer.startEndOfTrack() }

                        if sleepTimer.isActive {
                            Divider()
                            if let minutes = sleepTimer.remainingMinutesDisplay {
                                Text(String(format: "sleep_timer_remaining_minutes".localized, minutes))
                            } else if sleepTimer.isEndOfTrackMode {
                                Text("sleep_timer_end_of_track_active".localized)
                            }
                            Button(Localized.cancelSleepTimer, role: .destructive) { sleepTimer.cancel() }
                        }
                    } label: {
                        Image(systemName: sleepTimer.isActive ? "timer.circle.fill" : "timer")
                            .font(.system(size: DesignTokens.font16))
                    }
                    .menuStyle(.borderlessButton)
                    .foregroundColor(sleepTimer.isActive ? appAccentColor : .secondary)
                    .help("sleep_timer".localized)
                }

                Divider().frame(height: 24)

                // 播放队列（B 组队列排序持久化）：打开可拖排/删除/跳转的面板。
                // 只有当前在播且非随机时队列面板才有意义——随机模式下播放顺序
                // 由 shuffle 决定（isQueueReorderable=false，面板内提示）。
                Button {
                    showQueuePanel = true
                } label: {
                    Image(systemName: "list.number")
                        .font(.system(size: DesignTokens.font16))
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
                .disabled(displayTrack == nil || player.playbackQueue.isEmpty)
                .help("playing_queue".localized)

                // 跟唱模式开关（双击歌词行的 iOS 语义在 Mac 上没有，给显式按钮）
                Button {
                    karaoke.toggleKaraokeMode()
                } label: {
                    Image(systemName: karaoke.isKaraokeOn ? "mic.fill" : "mic")
                        .font(.system(size: DesignTokens.font16))
                }
                .buttonStyle(.plain)
                .foregroundColor(karaoke.isKaraokeOn ? appAccentColor : .secondary)
                .disabled(displayTrack == nil)
                .help("karaoke_mode_help".localized)

            }

            // 播放页频谱条（D4，web Visualizer 对齐——仅 native 引擎曲目有数据，
            // SFB 曲目 Opus/OGG/DSD 无 tap 数据源，自动隐藏；跟唱大画面时本区隐藏）
            if visualizerEnabled {
                MacVisualizerView()
                    .frame(maxWidth: 420)
                    .frame(height: 44)
                    .padding(.top, DesignTokens.space2)
            }

            Spacer()
        }
        .padding(.top, DesignTokens.space24)
        .padding(.horizontal, DesignTokens.space32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 播放区宽度上报：窄面板降档（控制行间距 / 音量滑杆宽度）的依据
        .background(
            GeometryReader { geometry in
                Color.clear.preference(key: PlayerSectionWidthKey.self, value: geometry.size.width)
            }
        )
        .onPreferenceChange(PlayerSectionWidthKey.self) { width in
            playerSectionWidth = width
        }
        .onChange(of: player.isPlaying) { _, _ in
            updateSpectrumTap()
        }
        .onChange(of: displayTrack?.stableId) { _, _ in
            // 切歌（含空闲占位解析完成）：新曲目无数据 → 清空，避免挂上一首的旧频谱
            updateSpectrumTap(preservingFrozenFrame: false)
        }
        // 视图离场/回场收尾（2026-09-12 审计 L4）：修复前 tap 只由 isPlaying/切歌/
        // 设置变更驱动——主窗进迷你模式或播放页长期不可见时，音频线程 FFT 与
        // 30fps 主线程发布照旧跑。离场摘 tap（幂等），回场按当前状态重装。
        .onAppear {
            updateSpectrumTap()
        }
        .onDisappear {
            // 离场摘 tap（幂等）省 CPU，但保留最后一帧（冻结）
            spectrumAnalyzer.freeze()
        }
    }

    /// 频谱 tap 生命周期：播放中且 native 引擎 → 装 mainMixer tap；否则按
    /// `preservingFrozenFrame` 决定冻结最后一帧还是清空。
    /// （SFB 曲目无 tap 数据源；暂停/切歌/关闭设置都走这里收尾）
    /// 分片：跨文件可见（原 private）
    /// - Parameter preservingFrozenFrame: 非播放态时是否保留最后一帧（true=冻结，false=清空）。
    ///   暂停事件 / 离场回场传 true；切歌传 false（新曲目无数据，避免挂旧频谱）。
    func updateSpectrumTap(preservingFrozenFrame: Bool = true) {
        guard visualizerEnabled else {
            spectrumAnalyzer.removeTap()
            return
        }
        if player.isPlaying, !player.usingSFBEngine {
            spectrumAnalyzer.ensureTap(engine: player.audioEngine)
        } else if preservingFrozenFrame, !player.usingSFBEngine {
            spectrumAnalyzer.freeze()
        } else {
            spectrumAnalyzer.removeTap()
        }
    }

    // MARK: - Favorite

    private var currentTrackIsFavorite: Bool {
        guard let track = displayTrack else { return false }
        return favoriteIds.contains(track.stableId)
    }

    // MARK: - Sleep timer

    /// 唯一控制器（组合根装配；视图层不再持有倒计时 Task / endDate）。
    private var sleepTimer: SleepTimerController {
        appCoordinator.sleepTimer
    }

    // MARK: - 窄面板降档（2026-11-17 用户报：缩窗后播放元素被裁出可视区）

    /// 面板窄于此宽度时控制行降档：间距 24 → 8（图标本身不缩，只有间距与音量滑杆让位）
    private static let playerSectionCompactWidth: CGFloat = 640
    /// 面板再窄于此宽度时音量滑杆再收一档
    private static let playerSectionTightWidth: CGFloat = 520

    /// 播放控制行间距：常规 24 / 紧凑 8
    private var transportControlsSpacing: CGFloat {
        playerSectionWidth > 0 && playerSectionWidth < Self.playerSectionCompactWidth
            ? DesignTokens.space8
            : DesignTokens.space24
    }

    /// 音量滑杆宽度上限：常规 100 / 窄面板 48（内部还可压缩到 44）
    private var volumeSliderMaxWidth: CGFloat {
        playerSectionWidth > 0 && playerSectionWidth < Self.playerSectionTightWidth
            ? DesignTokens.space48
            : DesignTokens.space100
    }
}

/// 播放区宽度上报（PreferenceKey 而非各控件各挂 GeometryReader）
private struct PlayerSectionWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
