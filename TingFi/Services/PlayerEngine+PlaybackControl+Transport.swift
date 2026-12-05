//  PlayerEngine+PlaybackControl+Transport.swift
//  TingFi
//
//  Playback transport for PlayerEngine (iOS): play, pause, stop and
//  cancelling pending completion handlers.
//
//  2026-09-19 从 PlayerEngine+PlaybackControl.swift 原样搬出（纯搬家）。
//
//  Q7 第二阶段（2026-12-05）：执行侧的副作用出口改走 PlayerEngineDependencies
//  （PlayerEngineTransportServices.swift）。生产依赖 = PlayerEngine 自身（文件末尾的
//  conformance 逐字转调原方法）→ 生产路径行为/日志/顺序零变化；测试注入替身后可在
//  无音频设备的单元测试里跑完 play() 的每个 TransportAction 分支
//  （TingFiTests/PlayerEngineTransportTests.swift）。
#if os(iOS)
    import AVFoundation
    import Foundation
    extension PlayerEngine {
        /// 无当前曲目时先补冷启动装配/状态恢复，再决定重入 play() 还是报可见错误。
        /// 不能静默 return：车机上没有任何日志可看，用户只会觉得按钮坏了。
        private func handlePlayWithoutCurrentTrack() {
            let routing = transportDependencies.routing
            guard !routing.isColdStartPlayPending else { return }
            routing.isColdStartPlayPending = true
            AppLog.warn(.general, "⚠️ play() 时没有当前曲目：先补冷启动装配与状态恢复")

            Task { @MainActor [weak self, routing] in
                defer { routing.isColdStartPlayPending = false }
                guard let self else { return }

                routing.ensureColdStartPlayback(reason: "cold-play")
                let restored = await routing.restorePlaybackStateIfNeeded(reason: "cold-play")
                guard restored else {
                    let message = "playback_no_tracks_hint".localized
                    AppLog.error(.general, "❌ play() 无曲目可播：状态恢复后仍为空")
                    self.reportPlaybackFailure(message)
                    return
                }
                AppLog.info(.general, "✅ play() 冷启动恢复出曲目，重入 play()")
                self.play()
            }
        }

        func play() {
            AppLog.info(.general, "▶️ play() called - state: \(playbackState), loading: \(isLoadingTrack), usingSFBEngine: \(usingSFBEngine)")

            // 决策上收（Q7）：快照 → 纯函数 plan → 按动作执行原有代码路径。
            perform(PlaybackTransportPlanner.plan(transportSnapshot()))
        }

        /// play() 决策所需的当前状态快照（只采值，不改状态）。
        private func transportSnapshot() -> PlaybackTransportPlanner.Snapshot {
            PlaybackTransportPlanner.Snapshot(
                hasCurrentTrack: currentTrack != nil,
                isColdStartPlayPending: transportDependencies.routing.isColdStartPlayPending,
                usingSFBEngine: usingSFBEngine,
                hasDecodedSource: decodedSource != nil,
                hasAudioFile: audioFile != nil,
                isLoadingTrack: isLoadingTrack,
                playbackState: playbackState,
                hasRestoredState: hasRestoredState,
                audioFileFrames: audioFile?.length ?? 0,
                sampleRate: audioFile?.processingFormat.sampleRate ?? 0
            )
        }

        /// 按 planner 的动作执行旧 play() 的对应代码路径。
        /// 行为零变化：日志文案/顺序、状态写入、return 时机均与拆分前一致。
        /// internal（非 private）：Q7 第二阶段测试直接驱动单个动作（解码路由依赖 actor 解码源，
        /// 无法在测试里造出非空 decodedSource；快照 → 动作的映射由 Planner 测试锁定）。
        func perform(_ action: TransportAction) {
            let deps = transportDependencies
            switch action {
            case .ensureColdStartAndRestore, .rejectNoTrack:
                // 冷启动收口（2026-11-09）：CarPlay 直接接管屏幕时 App 可能还没恢复出曲目。
                // 旧逻辑在 guard 里只 warn 后 return —— 车机上点播放等于没反应、界面也没提示。
                // 现在先补一次冷启动装配 + 状态恢复，恢复出曲目再重入；确实没得播才报可见错误。
                // 冷启动已在途时由 handlePlayWithoutCurrentTrack() 内部的 guard 静默返回。
                handlePlayWithoutCurrentTrack()

            case .playViaSFB:
                // Delegate to SFBAudioEngine if it's handling this track
                do {
                    try deps.routing.playViaSFB()
                    isPlaying = true
                    playbackState = .playing
                    deps.telemetry.startPlaybackTimer()
                    AppLog.info(.general, "✅ SFBAudioEngine resumed playback")
                    deps.telemetry.recordPlaybackBegan(track: currentTrack, at: deps.telemetry.nowPlayingElapsedTime())
                    deps.telemetry.updateNowPlayingInfoEnhanced()
                    deps.telemetry.updateWidgetData()
                    return
                } catch {
                    // P1-B 降级（2026-08-29）：CarPlay 切换时 SFBAudioEngineManager.updateCarPlayStatus()
                    // 会 stop() + audioPlayer = nil，但此处 usingSFBEngine 未复位 → 之后每次 play 都抛
                    // "AudioPlayer not initialized" 被静默吞掉：界面显示在播、实际无声，只能重选曲目恢复。
                    // 失败时复位标志并落入下方 native 路径（不 return）：audioFile 为 nil 时自动走
                    // loadTrack 重载；audioFile 是上一首 native 曲目残留时置 nil 强制重载，
                    // 避免用错误文件出声。
                    AppLog.error(.general, "❌ Failed to play with SFBAudioEngine: \(error) — falling back to native engine")
                    usingSFBEngine = false
                    isPlaying = false
                    playbackState = .paused
                    audioFile = nil
                    deps.telemetry.stopPlaybackTimer()
                }
                // 旧代码此处继续向下判定；复位后按新快照重新决策，路径完全等价。
                perform(PlaybackTransportPlanner.plan(transportSnapshot()))

            case .playDecoded:
                // 解码路由（ogg / opus / vorbis …）：没有 audioFile，按解码源起播 / 恢复。
                deps.routing.playDecoded()

            case .reloadThenPlayPreservingPosition:
                deps.routing.reloadCurrentTrackThenReplay()

            case .rejectLoading:
                AppLog.warn(.general, "⚠️ Cannot play: audioFile=\(audioFile != nil), state=\(playbackState), loading=\(isLoadingTrack)")

            case .resumeFromPause:
                guard let audioFile else { return }
                prepareNativePlayback(with: audioFile)
                resumeNativePlayback(audioFile: audioFile)

            case .startFresh:
                guard let audioFile else { return }
                prepareNativePlayback(with: audioFile)
                startFreshNativePlayback(audioFile: audioFile)

            case .rejectInvalidFileLength:
                guard let audioFile else { return }
                prepareNativePlayback(with: audioFile)
                beginNativeSchedulingPrologue(audioFile: audioFile)
                let durationHours = Double(audioFile.length) / audioFile.processingFormat.sampleRate / 3600.0
                AppLog.error(.general, "❌ Invalid audio file length: \(audioFile.length) frames (\(String(format: "%.1f", durationHours))h)")
            }
        }

        /// audioFile 为空但已有曲目：保位重载（中断恢复）或首次状态恢复后重播。
        /// internal（非 private）：作为 PlaybackRoutingControlling 的生产实现被传输路径调用。
        func reloadCurrentTrackThenReplay() {
            Task {
                // Task 晚于当前 turn 执行，期间 normalizeIndexAndTrack()（清空队列时
                // 置 currentTrack=nil）可能先跑 → 直接强解包会崩溃。先捕获局部值。
                guard let track = currentTrack else { return }
                var loaded = true
                // If state was already restored but audioFile is nil (e.g., after interruption),
                // we need to reload the current track with preserved position
                if hasRestoredState {
                    AppLog.info(.general, "🔄 Reloading track after interruption, preserving position: \(playbackTime)s")
                    let savedPosition = playbackTime
                    loaded = await loadTrack(track, preservePlaybackTime: true)

                    // Restore position after reload
                    if loaded && savedPosition > 0 {
                        await seek(to: savedPosition)
                        AppLog.info(.general, "✅ Restored position after reload: \(savedPosition)s")
                    }
                } else {
                    // First-time state restoration
                    await ensurePlayerStateRestored()
                }

                // After loading, try to play again
                if loaded {
                    self.play()
                }
            }
        }

        /// 旧 play() 原生路径的公共前置：引擎/会话装配与激活（激活失败只记日志，继续尝试）。
        private func prepareNativePlayback(with audioFile: AVAudioFile) {
            let deps = transportDependencies
            // Set up audio engine only when needed (FIRST) with file's format
            // For new tracks, always ensure proper format configuration
            deps.audioGraph.ensureAudioEngineSetup(with: audioFile.processingFormat)

            // Ensure basic audio session setup first
            deps.audioSession.ensureAudioSessionSetup()

            // CRITICAL: Activate audio session BEFORE starting engine (iOS 18 fix)
            do {
                try deps.audioSession.activateAudioSession()
            } catch {
                AppLog.error(.general, "❌ Session activate failed: \(error)")
                // Try to continue anyway - might still work
            }
            MemoryDiagnostics.log("开始播放:\(currentTrack?.title ?? "nil")")
        }

        /// 旧 play() 原生起播的公共前置：作废旧回调、停淡化 deck，并打印格式/长度。
        private func beginNativeSchedulingPrologue(audioFile: AVAudioFile) {
            let deps = transportDependencies
            cancelPendingCompletions()
            deps.audioGraph.stopAllCrossfadeDecks()

            AppLog.info(.general, "🔊 Audio format - Sample Rate: \(audioFile.processingFormat.sampleRate), Channels: \(audioFile.processingFormat.channelCount)")
            AppLog.info(.general, "🔊 Audio file length: \(audioFile.length) frames")
        }

        /// 暂停恢复：从 playbackTime 重新排段并接续播放态。
        private func resumeNativePlayback(audioFile: AVAudioFile) {
            let deps = transportDependencies
            AppLog.info(.general, "▶️ Resuming from pause at position: \(playbackTime)s")

            // When resuming from pause, we need to re-schedule audio from the correct position
            // instead of just continuing the engine, because the timing may have drifted
            cancelPendingCompletions()
            deps.audioGraph.stopAllCrossfadeDecks()

            // Re-schedule from the stored pause position
            // Note: audioFile 由 planner 的 .resumeFromPause 分支保证非空（此处仅解包）

            // CRITICAL: Update seekTimeOffset to match the resume position
            // This ensures time calculation (seekTimeOffset + nodePlaybackTime) is correct
            seekTimeOffset = playbackTime
            nodeTimelineStartSampleTime = 0

            let framePosition = AVAudioFramePosition(playbackTime * audioFile.processingFormat.sampleRate)

            // IMPORTANT: Ensure audio engine is running BEFORE scheduling
            do {
                if !deps.audioGraph.isAudioEngineRunning {
                    try deps.audioGraph.startAudioEngine()
                    AppLog.info(.general, "✅ Started audio engine before scheduling (resume)")
                }
            } catch {
                AppLog.error(.general, "❌ Failed to start audio engine when resuming: \(error)")
                return
            }

            deps.audioGraph.scheduleSegment(from: framePosition, file: audioFile, track: currentTrack, trackIndex: currentIndex)

            deps.audioGraph.playActivePlayerNode()
            isPlaying = true
            playbackState = .playing
            deps.telemetry.startPlaybackTimer()
            deps.telemetry.recordPlaybackBegan(track: currentTrack, at: playbackTime)

            // End paused state monitoring and start regular playing monitoring
            deps.telemetry.stopSilentPlaybackForPause()
            deps.telemetry.endBackgroundMonitoring()
            deps.telemetry.startBackgroundMonitoring()

            AppLog.info(.general, "✅ Resumed playback from position: \(playbackTime)s")

            // Update Now Playing info with enhanced approach
            deps.telemetry.updateNowPlayingInfoEnhanced()
            deps.telemetry.updateWidgetData()
            deps.telemetry.preloadAndScheduleNextIfNeeded()
        }

        /// 从头/当前有效位置起播。长度合法性由 planner 的 .rejectInvalidFileLength 保证
        /// （快照与执行同一 turn 读取同一 audioFile，无并发窗口）。
        private func startFreshNativePlayback(audioFile: AVAudioFile) {
            let deps = transportDependencies
            beginNativeSchedulingPrologue(audioFile: audioFile)

            // IMPORTANT: Ensure audio engine is running BEFORE scheduling
            if !deps.audioGraph.isAudioEngineRunning {
                do {
                    try deps.audioGraph.startAudioEngine()
                    AppLog.info(.general, "✅ Audio engine started before scheduling")
                } catch {
                    AppLog.error(.general, "❌ Failed to start audio engine: \(error)")
                    return
                }
            }

            // Preserve current seek offset and playback time when resuming
            let currentPosition = playbackTime
            let startFrame = AVAudioFramePosition(currentPosition * audioFile.processingFormat.sampleRate)

            // Schedule appropriate segment based on current position
            if startFrame > 0 && startFrame < audioFile.length {
                // Continue from current position
                seekTimeOffset = currentPosition
                nodeTimelineStartSampleTime = 0
                deps.audioGraph.scheduleSegment(from: startFrame, file: audioFile, track: currentTrack, trackIndex: currentIndex)
                AppLog.info(.general, "✅ Resuming playback from \(currentPosition)s (frame: \(startFrame))")
            } else {
                // Start from beginning - but only reset if we're actually at the beginning
                if playbackTime > 1.0 {
                    // We're not actually at the beginning, so preserve current position
                    let startFrame2 = AVAudioFramePosition(playbackTime * audioFile.processingFormat.sampleRate)
                    seekTimeOffset = playbackTime
                    nodeTimelineStartSampleTime = 0
                    deps.audioGraph.scheduleSegment(from: startFrame2, file: audioFile, track: currentTrack, trackIndex: currentIndex)
                    AppLog.info(.general, "✅ Resuming playback from current position: \(playbackTime)s")
                } else {
                    // Actually starting from beginning
                    // 中断诊断（2026-08-29）：从头播路径——记录触发条件（playbackTime<=1 或 startFrame 越界）
                    let fromBeginningDiag = "🔍 [intr] PLAY FROM BEGINNING: playbackTime=\(playbackTime)s "
                        + "currentPosition=\(currentPosition)s startFrame=\(startFrame) "
                        + "fileLength=\(audioFile.length) sampleRate=\(audioFile.processingFormat.sampleRate)"
                    AppLog.warn(.general, fromBeginningDiag)
                    InterruptionDiagnostics.log(fromBeginningDiag)
                    seekTimeOffset = 0
                    playbackTime = 0
                    nodeTimelineStartSampleTime = 0
                    deps.audioGraph.scheduleSegment(from: 0, file: audioFile, track: currentTrack, trackIndex: currentIndex)
                    AppLog.info(.general, "✅ Starting playback from beginning")
                }
            }

            AppLog.info(.general, "✅ Audio segment scheduled successfully")

            // Set up audio session notifications only when needed
            deps.telemetry.ensureAudioSessionNotificationsSetup()

            // Set up remote commands only when needed
            deps.telemetry.ensureRemoteCommandsSetup()

            deps.audioGraph.playActivePlayerNode()
            isPlaying = true
            playbackState = .playing
            deps.telemetry.startPlaybackTimer()
            deps.telemetry.recordPlaybackBegan(track: currentTrack, at: playbackTime)

            // Update Now Playing info with enhanced approach
            deps.telemetry.updateNowPlayingInfoEnhanced()
            deps.telemetry.updateWidgetData()
            deps.telemetry.preloadAndScheduleNextIfNeeded()

            AppLog.info(.general, "✅ Playback started and control center claimed")
        }

        func pause(fromControlCenter: Bool = false) {
            AppLog.info(.general, "⏸️ pause() called - usingSFBEngine: \(usingSFBEngine)")

            // Delegate to SFBAudioEngine if it's handling this track
            if usingSFBEngine {
                // P1-B 降级：CarPlay 切换后 SFBAudioEngineManager 的 audioPlayer 已被置 nil，
                // 下面 pause() 是空操作，且 usingSFBEngine 会一直残留导致 play()/seek() 哑播。
                // 检测到 CarPlay 环境即复位标志并落入 native 暂停路径（与 play()/seek() 一致）。
                if !sfbAudioManager.isCarPlayEnvironment {
                    sfbAudioManager.pause()
                    isPlaying = false
                    playbackState = .paused
                    stopPlaybackTimer()
                    // Let the app suspend while paused - see the note in the native
                    // pause path below.
                    stopSilentPlaybackForPause()
                    endBackgroundMonitoring()
                    AppLog.info(.general, "✅ SFBAudioEngine paused")
                    PlayHistoryRecorder.shared.playbackPaused(track: currentTrack, at: nowPlayingElapsedTime())
                    updateNowPlayingInfoEnhanced()
                    updateWidgetData()
                    return
                }
                AppLog.warn(.general, "⚠️ SFBAudioEngine player unavailable in CarPlay — falling back to native pause")
                usingSFBEngine = false
            }

            // Capture current playback position before pausing（解码路由同样按实时位置采样）
            if audioFile != nil || decodedSource != nil {
                let currentPosition = currentTimeForCurrentNativeFile()

                AppLog.info(.general, "🔄 Pausing at position: \(currentPosition)s (from Control Center: \(fromControlCenter))")

                // Store the exact pause position
                playbackTime = currentPosition
                seekTimeOffset = currentPosition
            }

            // 解码路由：作废代次并停节点，让 pump 退出（完成回调 false 不推进队列）；
            // 恢复播放时 play() 会从 playbackTime 重新排。
            if decodedSource != nil {
                cancelPendingCompletions()
                stopAllCrossfadeDecks()
            }

            // 淡化中暂停：按状态机回 armed 并恢复 A 增益；已提交则立即收尾出曲 deck。
            handlePauseDuringCrossfade()

            // Use AVAudioEngine.pause() instead of playerNode.pause()
            audioEngine.pause()

            // Update state
            isPlaying = false
            playbackState = .paused
            stopPlaybackTimer()
            PlayHistoryRecorder.shared.playbackPaused(track: currentTrack, at: playbackTime)

            AppLog.info(.general, "🔄 Paused audio engine - stored position: \(playbackTime)s")

            // Update Now Playing info with enhanced approach
            updateNowPlayingInfoEnhanced()
            updateWidgetData()

            // Release everything that keeps the process awake. A paused player has
            // no reason to stay resident: the lock screen and Control Center are
            // driven by MPRemoteCommandCenter + MPNowPlayingInfoCenter, and iOS
            // resumes us to service a remote command. Previously we looped a
            // near-silent buffer here purely to dodge suspension, which pinned the
            // audio route awake indefinitely and kept every timer below alive -
            // the app effectively never slept after a pause.
            stopSilentPlaybackForPause()
            endBackgroundMonitoring()

            // Save state when pausing
            savePlayerState()
        }

        @inline(__always)
        func cancelPendingCompletions() {
            _ = scheduleGeneration.begin()
            gaplessScheduled = false
            nextTimelineStartSampleTime = nil
        }

        func stop() {
            // Play history: settle any open session (stop from background uses the
            // live render position, which the foreground timer does not refresh).
            PlayHistoryRecorder.shared.playbackEnded(track: currentTrack, at: isPlaying ? nowPlayingElapsedTime() : playbackTime)
            cancelEngineConfigurationRecovery()
            cancelPendingCompletions()
            clearDecodedPlayback()
            clearPreloadedNext()
            stopAllCrossfadeDecks()
            isPlaying = false
            playbackState = .stopped
            playbackTime = 0

            // Stop accessing security-scoped resource if any
            if let securedURL = currentSecurityScopedURL {
                securedURL.stopAccessingSecurityScopedResource()
                currentSecurityScopedURL = nil
                AppLog.info(.general, "🔓 Stopped accessing security-scoped resource on stop")
            }
            stopPlaybackTimer()

            // Stop all background monitoring and silent playback
            stopSilentPlaybackForPause()
            endBackgroundMonitoring()

            // Update Now Playing info to show stopped state (but keep track info)
            updateNowPlayingInfoEnhanced()

            // Don't clear remote commands during track transitions - keep Control Center connected
            // Remote commands should only be cleared when the app is truly shutting down
            AppLog.info(.general, "🎛️ Keeping remote commands connected for Control Center")

            // Don't deactivate audio session during track transitions - keep Control Center connected
            // Audio session should stay active to maintain Control Center connection
            // Only deactivate when the app is truly backgrounded or user explicitly stops playback
            AppLog.info(.general, "🎧 Keeping audio session active to maintain Control Center connection")

            // Save state when stopping
            savePlayerState()
        }
    }

    // MARK: - 生产依赖实现（Q7 第二阶段）

    // 注入前这些出口本来就是引擎自己的方法；这里只做协议转调（同文件可访问 private 成员），
    // 生产路径的日志、状态写入与调用顺序与注入前逐字一致。

    extension PlayerEngine: PlaybackAudioGraphControlling {
        var isAudioEngineRunning: Bool { audioEngine.isRunning }

        func startAudioEngine() throws { try audioEngine.start() }

        func playActivePlayerNode() { crossfadeActivePlayerNode.play() }
    }

    extension PlayerEngine: PlaybackAudioSessionControlling {}

    extension PlayerEngine: PlaybackTelemetryPublishing {
        func recordPlaybackBegan(track: Track?, at position: TimeInterval) {
            PlayHistoryRecorder.shared.playbackBegan(track: track, at: position)
        }
    }

    extension PlayerEngine: PlaybackRoutingControlling {
        var isColdStartPlayPending: Bool {
            get { AppLaunchBootstrap.isColdStartPlayPending }
            set { AppLaunchBootstrap.isColdStartPlayPending = newValue }
        }

        func ensureColdStartPlayback(reason: String) {
            AppLaunchBootstrap.ensure(reason: reason)
        }

        func restorePlaybackStateIfNeeded(reason: String) async -> Bool {
            await AppLaunchBootstrap.restoreStateIfNeeded(reason: reason)
        }

        func playViaSFB() throws {
            try sfbAudioManager.play()
        }
    }
#endif
