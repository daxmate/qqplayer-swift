//
//  PlayerEngine+StatePersistence.swift
//  TingFi
//
//  播放器状态的持久化与周期性保存（2026-12-05 Q7 第二阶段纯搬家：从 PlayerEngine.swift
//  原样移出，为 DI init 腾出 600 行结构预算余量；行为零变化）。
//

import Foundation

/// 持久化时队列的最大条数（超出时以当前曲目为中心取窗口）。
private let maxPersistedQueueSize = 2000

extension PlayerEngine {
    func savePlayerState() {
        guard let currentTrack = currentTrack else {
            AppLog.warn(.general, "🚫 No current track to save state for")
            return
        }

        let playbackQueueTrackIds = playbackQueue.map { $0.stableId }
        let (cappedQueueTrackIds, cappedCurrentIndex) = cappedTrackIdsForPersistence(
            playbackQueueTrackIds,
            currentIndex: currentIndex
        )
        let originalQueueCurrentIndex = originalQueue.firstIndex(of: currentTrack.stableId) ?? 0
        let (cappedOriginalQueueTrackIds, _) = cappedTrackIdsForPersistence(
            originalQueue,
            currentIndex: originalQueueCurrentIndex
        )

        // Same reason as the interruption handler: playbackTime is only
        // refreshed by the foreground UI timer, so while backgrounded it goes
        // stale. Persist the live render position instead, or a track playing
        // with the screen locked is restored minutes behind where it actually is.
        let positionToPersist = isPlaying ? nowPlayingElapsedTime() : playbackTime

        let playerState: [String: Any] = [
            "currentTrackStableId": currentTrack.stableId,
            "playbackTime": positionToPersist,
            "isPlaying": false, // Always save as paused to prevent auto-play on launch
            "queueTrackIds": cappedQueueTrackIds,
            "currentIndex": cappedCurrentIndex,
            "isRepeating": isRepeating,
            "isShuffled": isShuffled,
            "isLoopingSong": isLoopingSong,
            "originalQueueTrackIds": cappedOriginalQueueTrackIds,
            "lastSavedAt": Date(),
        ]

        UserDefaults.standard.set(playerState, forKey: "TingFiState")
        UserDefaults.standard.synchronize()
        AppLog.info(.general, "✅ Player state saved to UserDefaults (offline, per-device)")

        // S2-T12+（2026-09-15）：跨端续播（同步面板开关；2026-11-25 起默认开）。
        // 关 = `recordIfEnabled` 直接 return：不读设置外的任何东西、不碰 DB、不写 outbox。
        PlaybackPositionCapture.recordIfEnabled(
            trackStableId: currentTrack.stableId,
            positionMs: Int64(positionToPersist * 1000),
            enabled: DeleteSettings.load().syncPlaybackPositionEnabled
        )
    }

    private func cappedTrackIdsForPersistence(_ trackIds: [String], currentIndex: Int) -> ([String], Int) {
        guard !trackIds.isEmpty else { return ([], 0) }
        guard trackIds.count > maxPersistedQueueSize else {
            let safeIndex = max(0, min(currentIndex, trackIds.count - 1))
            return (trackIds, safeIndex)
        }

        let halfWindow = maxPersistedQueueSize / 2
        var start = max(0, currentIndex - halfWindow)
        let end = min(trackIds.count, start + maxPersistedQueueSize)
        start = max(0, end - maxPersistedQueueSize)

        let cappedTrackIds = Array(trackIds[start ..< end])
        let adjustedIndex = max(0, min(currentIndex - start, cappedTrackIds.count - 1))
        return (cappedTrackIds, adjustedIndex)
    }

    func setupPeriodicStateSaving() {
        // Save state every 30 seconds while playing, and on important events
        Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                if self?.isPlaying == true && self?.currentTrack != nil {
                    self?.savePlayerState()
                }
            }
        }
    }
}
