//
//  PlayerEngine+DecodedPlayback.swift
//  TingFi
//
//  交叉淡化批 4 · B1b：解码路由（ogg / opus / vorbis 等「SFB 可解、非 DSD」格式）
//  在 iOS 原生双 deck 上的载入、起播、暂停 / 恢复、seek、位置与曲终收尾。
//
//  为什么单独成文件：PlayerEngine+AudioScheduling.swift 已顶到 600 行结构预算；
//  iOS 的 currentTimeForCurrentNativeFile 也一并搬入本文件（公式与 clamp 不变，
//  只多 decoded 分支）。B1b 的接线集中在这里，native / SFB 路径保持原样。
//
// target: ios-only

#if os(iOS)
    import AVFoundation
    import Foundation
    import SFBAudioEngine

    extension PlayerEngine {
        // MARK: - 载入

        /// 解码路由载入：用 `SFBTrack` 的统一工厂取 `PCMDecoding`，按解码器处理格式
        /// 建引擎目标格式（标准 Float32）与解码源。
        ///
        /// 调用方（performLoadTrack）保证：已 cleanup、`usingSFBEngine == false`。
        /// 失败一律抛出（交由 performLoadTrack 的 catch 走可见错误），不静默。
        ///
        /// **只准备、不落地状态**：返回的 source / format / duration 必须由调用方在
        /// `isCurrentLoad` 校验通过后再写入属性 —— 否则被取消的旧载入会把解码源
        /// 留在属性上（切到 native 的下一首时 play() 会误判为解码路由）。
        func prepareDecodedSource(
            at url: URL,
            track: Track,
            wasUsingSFBEngine: Bool
        ) async throws -> (source: DecodedTrackSource, format: AVAudioFormat, duration: TimeInterval) {
            // SFBTrack 的 init 同步读整首歌元数据（TagLib），放后台避免主线程卡顿。
            let sfbtrack = await Task.detached(priority: .userInitiated) { SFBTrack(url: url) }.value
            try Task.checkCancellation()

            guard let decoder = try sfbtrack.decoder(enableDoP: false) else {
                AppLog.error(.general, "❌ 解码路由：没有可用解码器 \(url.lastPathComponent)")
                throw PlayerError.invalidAudioFile
            }
            do {
                try decoder.open()
            } catch {
                // 与 SFBAudioEngineManager 的处理一致：个别解码器不显式 open 也能读，
                // 真正的读失败由 DecodedTrackSource 上抛并触发可见降级。
                AppLog.warn(.general, "⚠️ 解码路由：decoder.open() 失败（继续尝试）：\(error.localizedDescription)")
            }

            let processingFormat = decoder.processingFormat
            guard processingFormat.sampleRate > 0,
                  processingFormat.channelCount > 0,
                  let targetFormat = AVAudioFormat(
                      standardFormatWithSampleRate: processingFormat.sampleRate,
                      channels: processingFormat.channelCount
                  ) else {
                AppLog.error(.general, "❌ 解码路由：解码器输出格式非法 \(processingFormat)")
                throw PlayerError.invalidAudioFile
            }

            // 与 native 路径一致：只在从 SFB 切回时重建会话 / 引擎图（DoP 配置不兼容）。
            if wasUsingSFBEngine {
                await resetAudioSessionForNative()
                resetAudioEngineForNative()
            }
            ensureAudioSessionSetup()
            do {
                try activateAudioSession()
            } catch {
                AppLog.warn(.general, "⚠️ 解码路由：激活音频会话失败：\(error)")
            }
            await configureAudioSession(for: targetFormat)
            ensureAudioEngineSetup(with: targetFormat)

            let source = try DecodedTrackSource(decoder: decoder, targetFormat: targetFormat)
            let decodedDuration = await source.durationSeconds
            let fallbackDuration = Double(track.durationMs ?? 0) / 1000
            let resolvedDuration = decodedDuration > 0 ? decodedDuration : fallbackDuration
            AppLog.info(
                .general,
                "🎧 解码路由已就绪：\(url.lastPathComponent) · \(targetFormat.sampleRate)Hz/\(targetFormat.channelCount)ch · \(resolvedDuration)s"
            )
            return (source: source, format: targetFormat, duration: resolvedDuration)
        }

        /// 释放解码源并作废流水线（换曲 / 停止 / 载入失败共用）。
        func clearDecodedPlayback() {
            decodedSource = nil
            decodedTargetFormat = nil
        }

        // MARK: - 起播 / 恢复

        /// 解码路由起播（含暂停后恢复）：没有 audioFile，按解码源从 playbackTime 重排。
        func playDecoded() {
            guard decodedSource != nil, decodedTargetFormat != nil else { return }
            guard playbackState != .loading, !isLoadingTrack else {
                AppLog.warn(.general, "⚠️ 解码路由：载入中，忽略 play()")
                return
            }
            ensureAudioSessionSetup()
            do {
                try activateAudioSession()
            } catch {
                AppLog.error(.general, "❌ 解码路由：activateAudioSession 失败：\(error)")
            }

            guard startDecodedPlayback(from: playbackTime) else { return }

            isPlaying = true
            playbackState = .playing
            startPlaybackTimer()
            PlayHistoryRecorder.shared.playbackBegan(track: currentTrack, at: playbackTime)
            stopSilentPlaybackForPause()
            endBackgroundMonitoring()
            startBackgroundMonitoring()
            updateNowPlayingInfoEnhanced()
            updateWidgetData()
            AppLog.info(.general, "▶️ 解码路由起播：\(currentTrack?.title ?? "nil") @ \(playbackTime)s")
        }

        /// 从指定位置开始解码播放（起播 / 恢复 / seek 共用）。
        ///
        /// 作废旧代次 → 停节点（让上一代 pump 立刻退出、其完成回调为 false 不推进队列）
        /// → 按新代次重排。完成回调只在**代次仍是当前**时生效。
        @discardableResult
        func startDecodedPlayback(from position: TimeInterval) -> Bool {
            guard let source = decodedSource, let format = decodedTargetFormat else { return false }
            ensureAudioEngineSetup(with: format)
            cancelPendingCompletions()
            stopAllCrossfadeDecks()
            seekTimeOffset = position
            nodeTimelineStartSampleTime = 0

            if !audioEngine.isRunning {
                do {
                    try audioEngine.start()
                } catch {
                    AppLog.error(.general, "❌ 解码路由：启动音频引擎失败：\(error)")
                    return false
                }
            }

            let generation = scheduleGeneration.current
            let scheduled = scheduleDecoded(start: position, source: source) { [weak self] success in
                Task { @MainActor [weak self] in
                    guard let self, self.scheduleGeneration.isCurrent(generation) else { return }
                    self.handleDecodedPlaybackCompletion(success: success)
                }
            }
            guard scheduled else { return false }
            crossfadeActivePlayerNode.play()
            return true
        }

        /// 解码源完成回调（每代次恰好一次；调用方已校验代次仍是当前）。
        ///
        /// - `true`：源正常播完 → 走与 scheduleSegment 相同的 `handleTrackEnd()`；
        /// - `false`：暂停 / seek / 换曲都会作废代次（调用方已过滤），到这里只剩
        ///   解码失败 —— 记日志、停播并给可见错误，不推进队列。
        func handleDecodedPlaybackCompletion(success: Bool) {
            guard decodedSource != nil, !usingSFBEngine, currentTrack != nil else { return }

            guard success else {
                guard isPlaying else { return }
                AppLog.error(.general, "❌ 解码播放失败：停止当前曲并上报可见错误")
                isPlaying = false
                playbackState = .paused
                stopPlaybackTimer()
                stopAllCrossfadeDecks()
                endBackgroundMonitoring()
                reportPlaybackFailure(
                    PlaybackFailureMessage.messageKey(
                        pathExtension: LibraryRoot.absoluteURL(forStoredPath: currentTrack?.path ?? "").pathExtension
                    ).localized
                )
                updateNowPlayingInfoEnhanced()
                return
            }

            guard isPlaying else { return }
            // 与 scheduleSegment 的完成路径一致：交给统一的曲终推进（睡眠定时 / 循环 / 下一首）。
            isPlaying = false
            Task { @MainActor [weak self] in
                await self?.handleTrackEnd()
            }
        }

        // MARK: - seek

        /// 解码路由 seek。
        ///
        /// - playing：作废代次 + 停节点 → 源内 seek → 按新位置重排并继续播；
        /// - paused：只把源挪到目标位置并更新位置，恢复播放时再由 play() 重排。
        func seekDecoded(to time: TimeInterval) async {
            guard let source = decodedSource, let format = decodedTargetFormat else { return }
            let wasPlaying = isPlaying
            let target = PlaybackPositionMath.clamp(time, duration: duration)

            if wasPlaying {
                cancelPendingCompletions()
                stopAllCrossfadeDecks()
                ensureAudioEngineSetup(with: format)
            }

            do {
                try await source.seek(to: target)
            } catch {
                AppLog.error(.general, "❌ 解码路由 seek 失败：\(error.localizedDescription)")
                if wasPlaying {
                    isPlaying = false
                    playbackState = .paused
                    stopPlaybackTimer()
                    stopAllCrossfadeDecks()
                    endBackgroundMonitoring()
                    reportPlaybackFailure(
                        PlaybackFailureMessage.messageKey(
                            pathExtension: LibraryRoot.absoluteURL(forStoredPath: currentTrack?.path ?? "").pathExtension
                        ).localized
                    )
                    updateNowPlayingInfoEnhanced()
                }
                return
            }

            seekTimeOffset = target
            playbackTime = target
            nodeTimelineStartSampleTime = 0

            if wasPlaying {
                guard startDecodedPlayback(from: target) else { return }
                isPlaying = true
                playbackState = .playing
                startPlaybackTimer()
            }
            updateNowPlayingInfoEnhanced()
            AppLog.info(.general, "⏩ 解码路由 seek：\(target)s（playing=\(wasPlaying)）")
        }

        // MARK: - 位置

        /// 当前实时播放位置（iOS）。
        ///
        /// decoded 路由用 `decodedTargetFormat.sampleRate` 作分母（解码源输出即该格式），
        /// native 路由仍用 `audioFile.processingFormat.sampleRate`；
        /// 两者共用 `PlaybackPositionMath`（公式与 clamp 完全一致，有单测）。
        func currentTimeForCurrentNativeFile() -> TimeInterval {
            guard let currentSampleTime = currentNodeSampleTime() else {
                // 中断诊断（2026-08-29）：引擎已停 / 节点无效时退回冻结的 playbackTime。
                let fallbackDiag = "🔍 [intr] currentTime fallback to playbackTime=\(playbackTime)s "
                    + "(audioFile=\(audioFile != nil) decoded=\(decodedSource != nil) "
                    + "sampleTime=nil engineRunning=\(audioEngine.isRunning))"
                AppLog.warn(.general, fallbackDiag)
                InterruptionDiagnostics.log(fallbackDiag)
                return playbackTime
            }

            let sampleRate: Double
            if let decodedTargetFormat {
                sampleRate = decodedTargetFormat.sampleRate
            } else if let audioFile {
                sampleRate = audioFile.processingFormat.sampleRate
            } else {
                return playbackTime
            }

            let relativeSampleTime = max(0, currentSampleTime - nodeTimelineStartSampleTime)
            let clamped = PlaybackPositionMath.playbackSeconds(
                seekOffset: seekTimeOffset,
                relativeSampleTime: relativeSampleTime,
                sampleRate: sampleRate,
                duration: duration
            )
            // 中断诊断（2026-08-30）：引擎存活、sampleTime 有效时刷新实时位置缓存。
            // ⚠️ fallback 分支绝不更新，避免把冻结值污染进缓存。
            lastKnownPlaybackPosition = clamped
            lastKnownPlaybackPositionUpdatedAt = Date()
            return clamped
        }
    }
#endif
