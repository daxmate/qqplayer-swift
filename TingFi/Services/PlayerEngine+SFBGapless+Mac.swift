//
//  PlayerEngine+SFBGapless+Mac.swift
//  TingFi
//
//  macOS SFB 路径的无缝（gapless）预排：把下一首解码器排进 SFBAudioPlayer 队列，
//  曲终由引擎接续，避免 player.stop() + 重建解码器带来的固定间隙。
//
//  判定：曲目选择复用 GaplessNextIndex（与 iOS 预调度同一语义）；格式兼容性交给
//  引擎自身 formatWillBeGaplessIfEnqueued（声道数 / 采样率 / 声道布局等价）。
//  不兼容时不排、保留普通切歌间隙并落日志 —— 不做伪 gapless。
//
//  2026-12-01 A3：从 PlayerEngine+AudioScheduling.swift（macOS 分支）拆出，
//  保证单文件不超结构预算（600 行）。
//

#if os(macOS)
    import Foundation

    extension PlayerEngine {
        // MARK: - SFB 无缝预排（macOS）

        /// 把队列里的下一首预排进 SFBAudioPlayer（同格式才排；不兼容则保留普通切歌）。
        ///
        /// 曲目选择复用 `GaplessNextIndex`（与 iOS 预调度同一判定），格式判定交给引擎
        /// （`formatWillBeGaplessIfEnqueued`）——不在这里复制第二套格式语义。
        func preloadSFBGaplessNextIfNeeded() {
            guard usingSFBEngine, isPlaying, !isLoadingTrack else { return }
            guard let nextIndex = GaplessNextIndex.next(
                queueCount: playbackQueue.count,
                currentIndex: currentIndex,
                isRepeating: isRepeating,
                isLoopingSong: isLoopingSong
            ), playbackQueue.indices.contains(nextIndex) else { return }

            let candidate = playbackQueue[nextIndex]
            guard sfbPendingGaplessNext?.stableId != candidate.stableId else { return }

            let url = LibraryRoot.absoluteURL(forStoredPath: candidate.path)
            sfbPendingGaplessNext = candidate
            sfbAudioManager.onGaplessNextStarted = { [weak self] in
                self?.handleSFBGaplessNextStarted()
            }

            Task { @MainActor [weak self] in
                guard let self else { return }
                let queued = await self.sfbAudioManager.prepareGaplessNext(url: url)
                // 预排没成功（格式不一致 / 解码失败）：清掉待接续标记，曲终走普通切歌（允许间隙）。
                if !queued, self.sfbPendingGaplessNext?.stableId == candidate.stableId {
                    self.sfbPendingGaplessNext = nil
                }
            }
        }

        /// 引擎已无缝切到预排的下一首：推进 index / currentTrack / 进度，不重启引擎。
        private func handleSFBGaplessNextStarted() {
            guard usingSFBEngine, let pending = sfbPendingGaplessNext else { return }
            guard let nextIndex = GaplessNextIndex.next(
                      queueCount: playbackQueue.count,
                      currentIndex: currentIndex,
                      isRepeating: isRepeating,
                      isLoopingSong: isLoopingSong
                  ), playbackQueue.indices.contains(nextIndex),
                  playbackQueue[nextIndex].stableId == pending.stableId else {
                // 队列在预排后变过（正常路径已被 clearQueuedGaplessNext 作废）：停手，交给曲终兜底。
                sfbPendingGaplessNext = nil
                return
            }

            currentIndex = nextIndex
            // Play history: settle the finished track before switching.
            PlayHistoryRecorder.shared.playbackEnded(track: currentTrack, at: duration)
            currentTrack = pending
            duration = sfbAudioManager.duration
            playbackTime = 0
            playbackTimeUpdatedAt = Date()
            seekTimeOffset = 0
            nodeTimelineStartSampleTime = 0
            lastKnownPlaybackPosition = 0
            lastControlCenterUpdate = 0
            playbackState = .playing
            isPlaying = true
            // Play history: the gapless next track starts a new session.
            PlayHistoryRecorder.shared.playbackBegan(track: pending, at: 0)

            sfbPendingGaplessNext = nil
            sfbGaplessWatchdogDeadline = nil
            // macOS 的 updateNowPlayingInfoEnhanced() 每次重建 info 字典，无需 iOS 的缓存复位。
            updateNowPlayingInfoEnhanced()
            updateWidgetData()
            // 链式预排：继续保持「下一首已就绪」。
            preloadSFBGaplessNextIfNeeded()
        }

        /// 预排后曲终未按时接续的兜底：宽限 2s，再不接续就作废预排并走普通切歌。
        func handleSFBGaplessStallIfNeeded() {
            if let deadline = sfbGaplessWatchdogDeadline {
                guard Date() >= deadline else { return }
                AppLog.warn(.general, "⚠️ Gapless 接续超时（delegate 未到），回退普通切歌")
            } else {
                sfbGaplessWatchdogDeadline = Date().addingTimeInterval(2)
                return
            }

            sfbAudioManager.clearQueuedGaplessNext()
            sfbPendingGaplessNext = nil
            sfbGaplessWatchdogDeadline = nil
            Task { @MainActor [weak self] in
                await self?.handleTrackEnd()
            }
        }
    }
#endif
