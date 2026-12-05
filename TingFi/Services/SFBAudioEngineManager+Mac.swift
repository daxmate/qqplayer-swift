//  SFBAudioEngineManager+Mac.swift
//  TingFi
//
//  macOS SFB playback chain for SFBAudioEngineManager: AudioPlayer (SFBAudioEngine)
//  is cross-platform. No CarPlay / AVAudioSession / DSD DoP preference on macOS —
//  DSD decodes to PCM and the system audio output handles the rest.
//
//  2026-09-21 从 SFBAudioEngineManager+Playback.swift 的 `#else` 分支原样搬出
//  （纯搬家；`#if os(iOS)… #else … #endif` 改为独立文件的 `#if os(macOS)`）。
#if os(macOS)
    import AVFoundation
    import Foundation
    import SFBAudioEngine

    extension SFBAudioEngineManager {
        // macOS SFB playback: AudioPlayer (SFBAudioEngine) is cross-platform.
        // No CarPlay / AVAudioSession / DSD DoP preference on macOS — DSD decodes
        // to PCM and the system audio output handles the rest.

        // EQ 状态变化（开关/预设/全局增益）时把运行时数据应用到已 attach 的
        // SFB EQ 节点；共享实现在主文件（configureSFBEQBands/applySFBEQSettings）。
        func updateEQSettings() {
            applySFBEQSettings()
        }

        func loadAndPlay(url: URL) async throws {
            try Task.checkCancellation()

            setupAudioPlayer()
            guard let player = audioPlayer else {
                throw NSError(domain: "SFBAudioEngineManager", code: -1, userInfo: [
                    NSLocalizedDescriptionKey: "SFBAudioEngine unavailable - AudioPlayer initialization failed",
                ])
            }

            player.stop()
            // 新一轮手动/自动切歌：作废已预排的下一首（player.stop() 已清空解码队列，这里只清状态）
            clearGaplessQueueState()
            cleanupEqualizer()
            try Task.checkCancellation()

            let track = await Task.detached(priority: .userInitiated) { SFBTrack(url: url) }.value
            try Task.checkCancellation()
            currentTrack = track
            duration = track.duration

            guard let decoder = try track.decoder(enableDoP: false) else {
                throw NSError(domain: "SFBAudioEngineManager", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Unsupported audio format",
                ])
            }

            do {
                try decoder.open()
            } catch {
                AppLog.warn(.general, "⚠️ Failed to open decoder: \(error)")
            }

            decoderSampleRate = decoder.processingFormat.sampleRate
            decoderFrameLength = decoder.length
            if duration == 0, decoderFrameLength > 0, decoderSampleRate > 0 {
                duration = Double(decoderFrameLength) / decoderSampleRate
            }

            try player.play(decoder)
            // EQ 已启用时把 EQ 节点插入播放图（对齐 iOS 分支 attachEqualizerToEngine
            // 调用点；未启用/先前失败时内部自动跳过）
            attachEqualizerToEngine(with: decoder.processingFormat)
            currentTime = 0
            isPlaying = true
            startUpdateTimer()
            AppLog.info(.general, "✅ macOS SFBAudioEngine playback started: \(url.lastPathComponent)")
        }

        func play() throws {
            guard let player = audioPlayer else {
                throw NSError(domain: "SFBAudioEngineManager", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: "AudioPlayer not initialized",
                ])
            }
            try player.play()
            isPlaying = true
            startUpdateTimer()
        }

        func pause() {
            audioPlayer?.pause()
            isPlaying = false
            updateTimer?.invalidate()
        }

        func stop() {
            audioPlayer?.stop()
            clearGaplessQueueState()
            isPlaying = false
            currentTime = 0
            currentTrack = nil
            decoderFrameLength = 0
            decoderSampleRate = 0
            updateTimer?.invalidate()
            cleanupEqualizer()
        }

        // MARK: - Gapless 预排（同格式相邻曲目）

        /// 把下一首解码器预排进 SFBAudioPlayer 的解码队列；曲终由引擎无缝接续。
        ///
        /// 判定复用引擎自身语义（`formatWillBeGaplessIfEnqueued` = 声道数 / 采样率 / 声道布局等价，
        /// 与 iOS 端 `GaplessFormatCompatibility` 同一语义，但以实际渲染格式为准）：
        /// 不兼容时**不排**、返回 false，由 PlayerEngine 保留普通切歌（允许间隙），并落日志。
        func prepareGaplessNext(url: URL) async -> Bool {
            guard let player = audioPlayer, isPlaying else { return false }
            guard !hasQueuedGaplessNext else { return queuedGaplessNextURL == url }
            guard queuedGaplessNextURL != url else { return true }

            let track = await Task.detached(priority: .userInitiated) { SFBTrack(url: url) }.value
            guard let decoder = try? track.decoder(enableDoP: false) else {
                AppLog.warn(.general, "⚠️ Gapless 预排跳过（无法创建解码器）：\(url.lastPathComponent)")
                return false
            }

            // 先 open：`processingFormat` 在首次 open 时才写入；SFBAudioPlayer 的解码循环
            // 会跳过已 open 的解码器（AudioPlayer.mm `if (!decoderState->decoder_.isOpen)`）。
            do {
                try decoder.open()
            } catch {
                AppLog.warn(.general, "⚠️ Gapless 预排跳过（open 失败）：\(error)")
                return false
            }

            guard player.formatWillBeGaplessIfEnqueued(decoder.processingFormat) else {
                AppLog.info(
                    .general,
                    "ℹ️ Gapless 不适用（格式/采样率/声道不一致，保留普通切歌间隙）：\(url.lastPathComponent)"
                )
                return false
            }

            do {
                try player.enqueue(decoder)
            } catch {
                AppLog.warn(.general, "⚠️ Gapless 预排失败（enqueue）：\(error)")
                return false
            }

            queuedGaplessNextURL = url
            queuedGaplessNextDecoder = decoder
            queuedGaplessNextDuration = track.duration
            AppLog.info(.general, "✅ Gapless 下一首已排入 SFBAudioPlayer：\(url.lastPathComponent)")
            return true
        }

        /// 作废已排入的下一首（队列顺序/成员变化、手动切歌、停止时调用）。
        func clearQueuedGaplessNext() {
            audioPlayer?.clearQueue()
            clearGaplessQueueState()
        }

        private func clearGaplessQueueState() {
            queuedGaplessNextURL = nil
            queuedGaplessNextDecoder = nil
            queuedGaplessNextDuration = 0
        }

        /// nowPlaying 切到预排解码器：把引擎侧时长/采样率/进度对齐，再交给 PlayerEngine 更新 UI 状态。
        private func promoteQueuedGaplessNext(_ decoder: PCMDecoding) {
            currentTime = 0
            duration = queuedGaplessNextDuration
            decoderFrameLength = decoder.length
            decoderSampleRate = decoder.processingFormat.sampleRate
            clearGaplessQueueState()
            isPlaying = true
            onGaplessNextStarted?()
        }

        // MARK: - AudioPlayer.Delegate（无缝切歌）

        nonisolated func audioPlayer(_ audioPlayer: AudioPlayer, nowPlayingChanged nowPlaying: PCMDecoding?) {
            // 跨隔离域只传「身份」：ObjectIdentifier 是 Sendable，解码器本身（PCMDecoding，
            // 非 Sendable）不再被送进主 actor。命中时用主 actor 侧已持有的 queued 对象，
            // 与原判定 (nowPlaying as AnyObject) === (queued as AnyObject) 语义完全等价。
            guard let nowPlaying else { return }
            let nowPlayingID = ObjectIdentifier(nowPlaying as AnyObject)
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let queued = self.queuedGaplessNextDecoder,
                      ObjectIdentifier(queued as AnyObject) == nowPlayingID else { return }
                self.promoteQueuedGaplessNext(queued)
            }
        }

        func seek(to time: TimeInterval) throws {
            guard let player = audioPlayer, let track = currentTrack else {
                throw NSError(domain: "SFBAudioEngineManager", code: 4, userInfo: [
                    NSLocalizedDescriptionKey: "No audio player available",
                ])
            }

            func seekFailed(_ detail: String) -> NSError {
                NSError(domain: "SFBAudioEngineManager", code: 5, userInfo: [
                    NSLocalizedDescriptionKey: "Seek failed",
                    NSLocalizedFailureReasonErrorKey: detail,
                ])
            }

            let useSampleRate = track.sampleRate > 0 ? track.sampleRate : decoderSampleRate
            let useTotalFrames = track.frameLength > 0 ? track.frameLength : decoderFrameLength

            if useSampleRate > 0, duration > 0, time <= duration, useTotalFrames > 0 {
                let framePosition = Int64(time * useSampleRate)
                let safeFramePosition = min(framePosition, max(0, useTotalFrames - 1))
                if player.seek(frame: AVAudioFramePosition(safeFramePosition)) {
                    currentTime = time
                    return
                }
            }

            guard player.seek(time: time) else {
                throw seekFailed("No format info and time-based seeking failed")
            }
            currentTime = time
        }

        // MARK: - Timer Management (macOS)

        private func startUpdateTimer() {
            updateTimer?.invalidate()
            updateTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.updatePlaybackPosition()
                }
            }
        }
    }
#endif
