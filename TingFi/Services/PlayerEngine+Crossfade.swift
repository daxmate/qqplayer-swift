//
//  PlayerEngine+Crossfade.swift
//  TingFi
//
//  iOS 原生播放路径的交叉淡化双 deck 接线（批 2）。
//
//  口径（2026-12-02 大象拍板，见 memory/qqplayer/crossfade-recon-2026-12-02.md）：
//  1) 默认关；开启后自动切曲按设置时长（1...12s），手动 next/prev 固定 0.4s；
//  2) 仅 native 路径 + 同格式/同采样率/同声道；SFB 回退现状；
//  3) 单曲循环、睡眠定时「播完当前曲停止」禁用；
//  4) 与 gapless 互斥：可淡化时 armed 不排 gapless，不可淡化时原路径零回归。
//
//  图：deckA/B(playerNode/deckBNode) → deckGain(EQ bypass, globalGain) → fadeMixer
//      → timePitch → 用户 EQ → mainMixer。淡化只动 deckGain，不碰 mainMixer.outputVolume
//      （后者被 macOS 音量与睡眠淡出占用）。
//
// target: ios-only

#if os(iOS)
    import AVFoundation
    import Foundation

    extension PlayerEngine {
        // MARK: - deck 访问

        /// 当前出声 deck。commit 后为 B；下次淡化时 A 作为入曲 deck。
        var crossfadeActivePlayerNode: AVAudioPlayerNode {
            crossfadeActiveDeck == .b ? deckBNode : playerNode
        }

        func crossfadePlayerNode(for deck: CrossfadeDeck) -> AVAudioPlayerNode {
            deck == .b ? deckBNode : playerNode
        }

        func crossfadeGainNode(for deck: CrossfadeDeck) -> AVAudioUnitEQ {
            deck == .b ? deckBGainNode : deckAGainNode
        }

        /// 只读阶段（状态机唯一来源）。
        var crossfadePhase: CrossfadePhase {
            crossfadeState.phase
        }

        // MARK: - 资格

        /// 把队列/引擎/设置现状映射成批 1 的纯资格输入。
        private func crossfadeEligibilityInput(
            track: Track,
            file: AVAudioFile,
            currentFile: AVAudioFile,
            enabled: Bool
        ) -> CrossfadeEligibilityInput {
            let url = LibraryRoot.absoluteURL(forStoredPath: track.path)
            return CrossfadeEligibilityInput(
                enabled: enabled,
                hasNextTrack: true,
                nextTrackIsNative: !SFBAudioEngineManager.canHandle(url: url),
                formatCompatible: canGaplesslySchedule(currentFile, with: file),
                sampleRateMatches: abs(file.processingFormat.sampleRate - currentFile.processingFormat.sampleRate) < 0.1,
                channelCountMatches: file.processingFormat.channelCount == currentFile.processingFormat.channelCount,
                isSingleTrackLoop: isLoopingSong,
                sleepTimerStopsAtTrackEnd: sleepTimerEndOfTrackArmedObserver?() ?? false,
                engineAvailable: audioEngine.isRunning && audioFile != nil && !usingSFBEngine
            )
        }

        // MARK: - 预载完成后武装

        /// 下一首已预载（nextAudioFile/nextTrack）时尝试武装自动交叉淡化。
        /// - Returns: true = 本次已由淡化/gapless 互斥逻辑接管（调用方不要排 gapless）。
        @discardableResult
        func armCrossfadeIfPossible() -> Bool {
            switch crossfadePhase {
            case .armed:
                startCrossfadeMonitorIfNeeded()
                return true
            case .preloading, .fading, .committed:
                return true
            case .idle:
                break
            }

            let settings = DeleteSettings.load()
            guard settings.crossfadeEnabled,
                  !usingSFBEngine,
                  isPlaying,
                  audioEngine.isRunning,
                  let currentFile = audioFile,
                  let next = nextTrack,
                  let nextIndex = nextTrackIndex,
                  let nextFile = nextAudioFile,
                  playbackQueue.indices.contains(nextIndex),
                  playbackQueue[nextIndex].stableId == next.stableId,
                  nextIndex != currentIndex else {
                return false
            }

            let remaining = max(0, duration - currentTimeForCurrentNativeFile())
            let plan = CrossfadePlan(
                configuredSeconds: CrossfadePolicy.clamp(settings.crossfadeSeconds),
                remainingSeconds: remaining
            )
            guard plan.actualFadeSeconds > 0 else { return false }

            let input = crossfadeEligibilityInput(
                track: next,
                file: nextFile,
                currentFile: currentFile,
                enabled: true
            )
            let eligibility = CrossfadeEligibility.evaluate(input)
            guard eligibility.isEligible else {
                AppLog.info(.general, "ℹ️ 交叉淡化资格不足（\(eligibility.reason?.rawValue ?? "unknown")），走原切换")
                return false
            }

            crossfadeState.handle(.play)
            crossfadeState.handle(.ready)
            crossfadePlan = plan
            crossfadePendingTrack = next
            crossfadePendingIndex = nextIndex
            crossfadePendingFile = nextFile
            crossfadePendingStartSeconds = 0
            crossfadeOutgoingReplayGainDB = eqManager.replayGainOffset
            crossfadeIncomingReplayGainDB = ReplayGainManager.shared.gain(for: next)
            crossfadeDidCommit = false
            startCrossfadeMonitorIfNeeded()
            AppLog.info(.general, "⏳ 交叉淡化已武装：\(plan.actualFadeSeconds)s，下一首 \(next.title)")
            return true
        }

        /// 仅撤掉「尚未开淡」的武装；fading/committed 由各自调用方显式 cancel。
        func cancelArmedCrossfade() {
            guard crossfadePhase == .preloading || crossfadePhase == .armed else { return }
            stopCrossfadeMonitor()
            crossfadeState.handle(.cancel)
            clearCrossfadePending()
        }

        // MARK: - 触发监控

        func startCrossfadeMonitorIfNeeded() {
            guard crossfadeMonitorTimer == nil, crossfadePhase == .armed else { return }
            crossfadeMonitorTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.checkCrossfadeTrigger()
                }
            }
        }

        func stopCrossfadeMonitor() {
            crossfadeMonitorTimer?.invalidate()
            crossfadeMonitorTimer = nil
        }

        /// 前台 0.25s / 后台 0.5s 都会调用；后台精度就是 0.5s（已拍板先走定时器方案）。
        func checkCrossfadeTrigger() {
            // 后台 0.5s / 前台 0.25s 兜底也推进正在进行的淡化（tick timer 可能被系统节流）。
            if crossfadePhase == .fading || crossfadePhase == .committed {
                crossfadeTick()
                return
            }
            guard crossfadePhase == .armed,
                  isPlaying,
                  audioEngine.isRunning,
                  let plan = crossfadePlan,
                  let pending = crossfadePendingTrack,
                  let pendingFile = crossfadePendingFile else {
                return
            }
            let remaining = duration - currentTimeForCurrentNativeFile()
            guard remaining <= plan.triggerThresholdSeconds else { return }
            _ = startCrossfade(
                track: pending,
                file: pendingFile,
                index: crossfadePendingIndex,
                plan: plan,
                startSeconds: crossfadePendingStartSeconds
            )
        }

        // MARK: - 开淡

        /// 在非出声 deck 上排好入曲并启动包络 tick。
        @discardableResult
        private func startCrossfade(
            track: Track,
            file: AVAudioFile,
            index: Int?,
            plan: CrossfadePlan,
            startSeconds: Double
        ) -> Bool {
            guard audioEngine.isRunning else {
                AppLog.warn(.general, "⚠️ 交叉淡化取消：引擎未运行")
                cancelCrossfade(restoreGain: true)
                return false
            }
            guard crossfadePhase == .armed else { return false }

            let sampleRate = file.processingFormat.sampleRate
            let startFrame = AVAudioFramePosition((max(0, startSeconds) * sampleRate).rounded())
            guard startFrame >= 0, startFrame < file.length else {
                AppLog.warn(.general, "⚠️ 交叉淡化取消：入曲起点越界 frame=\(startFrame)")
                cancelCrossfade(restoreGain: true)
                return false
            }
            let remainingFrames = file.length - startFrame
            guard remainingFrames > 0, remainingFrames <= AVAudioFramePosition(AVAudioFrameCount.max) else {
                AppLog.warn(.general, "⚠️ 交叉淡化取消：入曲帧数越界 \(remainingFrames)")
                cancelCrossfade(restoreGain: true)
                return false
            }
            let frameCount = AVAudioFrameCount(remainingFrames)

            let outgoingDeck = crossfadeActiveDeck
            let incomingDeck: CrossfadeDeck = outgoingDeck == .a ? .b : .a
            let incomingNode = crossfadePlayerNode(for: incomingDeck)
            incomingNode.stop()
            incomingNode.reset()
            crossfadeGainNode(for: incomingDeck).globalGain = CrossfadeEnvelope.silenceDecibels
            crossfadeGainNode(for: outgoingDeck).globalGain = CrossfadeEnvelope.decibels(forGain: 1)

            let generation = scheduleGeneration.current
            incomingNode.scheduleSegment(
                file,
                startingFrame: startFrame,
                frameCount: frameCount,
                at: nil,
                completionCallbackType: .dataPlayedBack
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.crossfadeIncomingSegmentFinished(
                        deck: incomingDeck,
                        generation: generation,
                        trackStableId: track.stableId,
                        trackIndex: index
                    )
                }
            }

            crossfadeOutgoingDeck = outgoingDeck
            crossfadeIncomingDeck = incomingDeck
            crossfadeOutgoingReplayGainDB = eqManager.replayGainOffset
            crossfadeIncomingReplayGainDB = ReplayGainManager.shared.gain(for: track)
            crossfadePlan = plan
            crossfadePendingTrack = track
            crossfadePendingIndex = index
            crossfadePendingFile = file
            crossfadePendingStartSeconds = max(0, startSeconds)
            crossfadeDidCommit = false
            crossfadeFadeStartedAt = Date()

            incomingNode.play()
            if crossfadePhase == .armed {
                crossfadeState.handle(.trigger)
            }
            startCrossfadeTickTimer()
            AppLog.info(.general, "🎚️ 交叉淡化开始：\(plan.actualFadeSeconds)s deck=\(incomingDeck.rawValue)")
            return true
        }

        // MARK: - 包络 tick

        private func startCrossfadeTickTimer() {
            crossfadeTickTimer?.invalidate()
            crossfadeTickTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.crossfadeTick()
                }
            }
        }

        func crossfadeTick() {
            guard crossfadePhase == .fading || crossfadePhase == .committed,
                  let startedAt = crossfadeFadeStartedAt,
                  let plan = crossfadePlan else {
                return
            }
            let fadeSeconds = plan.actualFadeSeconds
            guard fadeSeconds > 0 else {
                finishCrossfade()
                return
            }
            let progress = min(1, max(0, Date().timeIntervalSince(startedAt) / fadeSeconds))
            applyCrossfadeGains(progress: progress)
            if !crossfadeDidCommit, progress >= CrossfadePlan.commitProgress {
                commitCrossfade()
            }
            if progress >= 1 {
                finishCrossfade()
            }
        }

        /// 增益 = 包络 dB + 各自 ReplayGain 相对共享 EQ 已下发值的补偿。
        private func applyCrossfadeGains(progress: Double) {
            let gains = CrossfadePolicy.envelope.gains(at: progress)
            let sharedRG = eqManager.replayGainOffset
            let outgoingDB = CrossfadeEnvelope.decibels(forGain: gains.outgoing)
                + Float(crossfadeOutgoingReplayGainDB - sharedRG)
            let incomingDB = CrossfadeEnvelope.decibels(forGain: gains.incoming)
                + Float(crossfadeIncomingReplayGainDB - sharedRG)
            crossfadeGainNode(for: crossfadeOutgoingDeck).globalGain = outgoingDB
            crossfadeGainNode(for: crossfadeIncomingDeck).globalGain = incomingDB
        }

        // MARK: - commit（50%）

        @discardableResult
        private func commitCrossfade() -> Bool {
            guard !crossfadeDidCommit,
                  let next = crossfadePendingTrack,
                  let nextIndex = crossfadePendingIndex,
                  let nextFile = crossfadePendingFile else {
                return false
            }
            crossfadeDidCommit = true
            crossfadeState.handle(.commit)
            crossfadeActiveDeck = crossfadeIncomingDeck

            currentIndex = nextIndex
            duration = Double(nextFile.length) / nextFile.processingFormat.sampleRate
            seekTimeOffset = crossfadePendingStartSeconds
            nodeTimelineStartSampleTime = 0
            playbackTime = crossfadePendingStartSeconds
                + elapsedOfPlayerNode(crossfadePlayerNode(for: crossfadeIncomingDeck), sampleRate: nextFile.processingFormat.sampleRate)
            audioFile = nextFile
            currentTrack = next
            playbackState = .playing
            isPlaying = true

            PlayHistoryRecorder.shared.playbackBegan(track: next, at: 0)
            nextAudioFile = nil
            nextTrack = nil
            nextTrackIndex = nil
            nextTimelineStartSampleTime = nil
            gaplessScheduled = false
            isPreloadingNext = false

            resetNowPlayingCachesForTrackChange()
            lastControlCenterUpdate = 0
            updateNowPlayingInfoEnhanced()
            updateWidgetData()
            AppLog.info(.general, "🔀 交叉淡化 commit：切到 \(next.title)（activeDeck=\(crossfadeActiveDeck.rawValue)）")
            return true
        }

        private func elapsedOfPlayerNode(_ node: AVAudioPlayerNode, sampleRate: Double) -> Double {
            guard sampleRate > 0,
                  audioEngine.attachedNodes.contains(node),
                  audioEngine.isRunning,
                  let nodeTime = node.lastRenderTime,
                  let playerTime = node.playerTime(forNodeTime: nodeTime) else {
                return 0
            }
            return max(0, Double(playerTime.sampleTime) / sampleRate)
        }

        // MARK: - 收尾

        private func finishCrossfade() {
            crossfadeTickTimer?.invalidate()
            crossfadeTickTimer = nil
            stopCrossfadeMonitor()
            if !crossfadeDidCommit, !commitCrossfade() {
                // 待切数据已失效：不要停掉当前出声 deck，只复位状态。
                crossfadeState.reset()
                clearCrossfadePending()
                return
            }
            let outgoingNode = crossfadePlayerNode(for: crossfadeOutgoingDeck)
            outgoingNode.stop()
            outgoingNode.reset()
            crossfadeGainNode(for: crossfadeOutgoingDeck).globalGain = 0
            crossfadeGainNode(for: crossfadeIncomingDeck).globalGain = 0
            crossfadeState.reset()
            clearCrossfadePending()
            AppLog.info(.general, "✅ 交叉淡化收尾（activeDeck=\(crossfadeActiveDeck.rawValue)）")
            preloadAndScheduleNextIfNeeded()
        }

        private func crossfadeIncomingSegmentFinished(
            deck: CrossfadeDeck,
            generation: UInt64,
            trackStableId: String?,
            trackIndex: Int?
        ) async {
            if crossfadePhase == .fading || crossfadePhase == .committed, deck == crossfadeIncomingDeck {
                // 入曲比淡化还短：强制收尾（commit 已在 50% 完成或在此补做）。
                finishCrossfade()
                return
            }
            await handleScheduledSegmentFinished(
                generation: generation,
                trackStableId: trackStableId,
                trackIndex: trackIndex,
                deck: deck
            )
        }

        // MARK: - cancel / pause / 生命周期

        /// 取消淡化。fading 停入曲；committed 停出曲（入曲已成当前曲，继续播）。
        func cancelCrossfade(restoreGain: Bool) {
            let phase = crossfadePhase
            guard phase != .idle else {
                stopCrossfadeMonitor()
                return
            }
            crossfadeTickTimer?.invalidate()
            crossfadeTickTimer = nil
            stopCrossfadeMonitor()
            switch phase {
            case .fading:
                let incoming = crossfadePlayerNode(for: crossfadeIncomingDeck)
                incoming.stop()
                incoming.reset()
            case .committed:
                let outgoing = crossfadePlayerNode(for: crossfadeOutgoingDeck)
                outgoing.stop()
                outgoing.reset()
            case .preloading, .armed, .idle:
                break
            }
            if restoreGain {
                deckAGainNode.globalGain = 0
                deckBGainNode.globalGain = 0
            }
            crossfadeState.reset()
            clearCrossfadePending()
            AppLog.info(.general, "⏹ 交叉淡化取消（phase=\(phase.rawValue)）")
        }

        /// 暂停钩子：fading 回 armed 并恢复 A 增益；committed 直接收尾出曲 deck。
        func handlePauseDuringCrossfade() {
            switch crossfadePhase {
            case .preloading, .armed:
                stopCrossfadeMonitor()
                crossfadeState.handle(.cancel)
                clearCrossfadePending()
            case .fading:
                crossfadeTickTimer?.invalidate()
                crossfadeTickTimer = nil
                stopCrossfadeMonitor()
                let incoming = crossfadePlayerNode(for: crossfadeIncomingDeck)
                incoming.stop()
                incoming.reset()
                crossfadeGainNode(for: crossfadeIncomingDeck).globalGain = 0
                crossfadeGainNode(for: crossfadeOutgoingDeck).globalGain = 0
                crossfadeState.handle(.pause)
                crossfadeDidCommit = false
                crossfadeFadeStartedAt = nil
            case .committed:
                crossfadeTickTimer?.invalidate()
                crossfadeTickTimer = nil
                stopCrossfadeMonitor()
                let outgoing = crossfadePlayerNode(for: crossfadeOutgoingDeck)
                outgoing.stop()
                outgoing.reset()
                crossfadeGainNode(for: crossfadeOutgoingDeck).globalGain = 0
                crossfadeGainNode(for: crossfadeIncomingDeck).globalGain = 0
                crossfadeState.reset()
                clearCrossfadePending()
            case .idle:
                break
            }
        }

        /// 停掉两个 deck 并复位状态（换曲/停止/重排前的统一入口）。
        func stopAllCrossfadeDecks() {
            cancelCrossfade(restoreGain: false)
            playerNode.stop()
            deckBNode.stop()
            playerNode.reset()
            deckBNode.reset()
            deckAGainNode.globalGain = 0
            deckBGainNode.globalGain = 0
            crossfadeActiveDeck = .a
        }

        private func clearCrossfadePending() {
            crossfadePlan = nil
            crossfadePendingTrack = nil
            crossfadePendingIndex = nil
            crossfadePendingFile = nil
            crossfadePendingStartSeconds = 0
            crossfadeFadeStartedAt = nil
            crossfadeDidCommit = false
        }

        /// 手动 next/prev：固定 0.4s 淡化；任何条件不满足都返回 false 让调用方回退原路径。
        func attemptManualCrossfade(targetIndex: Int) async -> Bool {
            guard DeleteSettings.load().crossfadeEnabled,
                  isPlaying,
                  !usingSFBEngine,
                  audioEngine.isRunning,
                  let currentFile = audioFile,
                  playbackQueue.indices.contains(targetIndex),
                  targetIndex != currentIndex else {
                return false
            }
            if crossfadePhase != .idle {
                cancelCrossfade(restoreGain: true)
            }

            let target = playbackQueue[targetIndex]
            let remaining = max(0, duration - currentTimeForCurrentNativeFile())
            let plan = CrossfadePolicy.manualFade(remainingSeconds: remaining)
            guard plan.actualFadeSeconds > 0 else { return false }

            let url = LibraryRoot.absoluteURL(forStoredPath: target.path)
            guard !SFBAudioEngineManager.canHandle(url: url) else { return false }

            let file: AVAudioFile
            if nextTrack?.stableId == target.stableId, nextTrackIndex == targetIndex, let preloaded = nextAudioFile {
                file = preloaded
            } else {
                do {
                    file = try await openNativeAudioFile(at: url)
                } catch {
                    AppLog.info(.general, "ℹ️ 手动淡化回退：无法打开 \(target.title)（\(error.localizedDescription)）")
                    return false
                }
            }

            let input = crossfadeEligibilityInput(
                track: target,
                file: file,
                currentFile: currentFile,
                enabled: true
            )
            let eligibility = CrossfadeEligibility.evaluate(input)
            guard eligibility.isEligible else {
                AppLog.info(.general, "ℹ️ 手动淡化资格不足（\(eligibility.reason?.rawValue ?? "unknown")），走原切歌")
                return false
            }

            let startSeconds = await crossfadeStartSeconds(for: target, url: url)
            // 先走状态机进入 armed，再开淡（手动路径不受自动触发阈值影响）。
            crossfadeState.handle(.play)
            crossfadeState.handle(.ready)
            return startCrossfade(
                track: target,
                file: file,
                index: targetIndex,
                plan: plan,
                startSeconds: startSeconds
            )
        }

        /// 跳过开头静音：有缓存 profile 用纯函数算起点，否则 0 并记日志。
        private func crossfadeStartSeconds(for track: Track, url: URL) async -> Double {
            guard DeleteSettings.load().skipSilenceEnabled else { return 0 }
            guard let ranges = await SilenceProfileScanner.shared.cachedProfile(for: url, trackId: track.stableId) else {
                AppLog.info(.general, "ℹ️ 交叉淡化入曲无静音 profile，从 0 开始：\(track.title)")
                return 0
            }
            return SilenceSkipPolicy.adjustedStartPosition(start: 0, ranges: ranges)
        }
    }
#endif
