//  PlayerEngine+Queue.swift
//  TingFi
//
//  Queue management, playback order modes, shuffle, and loop handling for
//  PlayerEngine.
//
import Foundation

/// 队列手动重排的索引数学（纯函数，可单测——PlayerEngine.shared 单例 + @MainActor
/// 无法在测试里安全实例化，索引修正是最容易回归的部分，抽出来锁定）。
enum QueueReorderMath {
    /// List onMove 落点修正：destination 是移除源项后的插入点。
    /// - source 在 destination 前：移除源项使后续索引整体前移 1 → 插入点 = destination - 1
    /// - source 在 destination 后：不受影响 → 插入点 = destination
    static func insertIndex(sourceIndex: Int, destination: Int) -> Int {
        sourceIndex < destination ? destination - 1 : destination
    }

    /// 移动后 currentIndex 应指向的索引（保持指向同一曲目）。
    /// 规则（均以 sourceIndex 移除前的坐标系讨论）：
    /// - source == current：当前曲被移动 → 新位置即 current 新址
    /// - source < current && insertAt >= current：被移动项插到 current 之后/处 → current 前移 1
    /// - source > current && insertAt <= current：被移动项从 current 后挪到 current 前 → current 后移 1
    /// - 其余：current 不受影响
    static func adjustedCurrentIndexAfterMove(sourceIndex: Int, insertAt: Int, currentIndex: Int) -> Int {
        if sourceIndex == currentIndex {
            return insertAt
        }
        if sourceIndex < currentIndex, insertAt >= currentIndex {
            return currentIndex - 1
        }
        if sourceIndex > currentIndex, insertAt <= currentIndex {
            return currentIndex + 1
        }
        return currentIndex
    }

    /// 移除若干项后 currentIndex 的修正（offsets 应已排除当前项；多选从尾往头删）。
    static func adjustedCurrentIndexAfterRemoval(removedIndices: [Int], currentIndex: Int) -> Int {
        removedIndices.reduce(currentIndex) { acc, removed in
            removed < acc ? acc - 1 : acc
        }
    }

    /// 移除前的下标筛选（单一入口，removeQueueItems / removeQueueItem(stableId:) 共用）：
    /// - 越界下标丢弃：offsets 常来自**渲染期**枚举下标，而 playbackQueue 可被引擎侧异步
    ///   整体替换（restoreOriginalQueue / jumpToQueueIndex），陈旧下标直达 Array.remove(at:)
    ///   是 fatalError（不可捕获崩溃），2026-09-12 审计 P2。
    /// - 当前播放项不可移除（保持旧语义：UI 已过滤，引擎侧再兜一层）。
    static func validRemovalIndices(_ offsets: IndexSet, queueCount: Int, currentIndex: Int) -> [Int] {
        offsets.filter { $0 >= 0 && $0 < queueCount && $0 != currentIndex }
    }
}

extension PlayerEngine {
    // MARK: - Index Normalization Helper

    func normalizeIndexAndTrack() {
        // 决策上收纯函数（PlaybackQueueSelection.normalized，有单测）：这里只把结果落到状态上。
        let result = PlaybackQueueSelection.normalized(
            queueTrackIds: playbackQueue.map(\.stableId),
            currentTrackId: currentTrack?.stableId,
            currentIndex: currentIndex
        )
        currentIndex = result.index
        currentTrack = result.trackId.flatMap { id in playbackQueue.first { $0.stableId == id } }
    }

    // MARK: - Queue Management

    func playTrack(_ track: Track, queue: [Track] = []) async {
        AppLog.info(.general, "🎵 Playing track: \(track.title)")
        // 显式点播 = 用户换曲：取消「播完当前曲停」（自然曲终走 handleTrackEnd，不经过这里）。
        externalTrackSelectionObserver?()

        // Restore player state on first interaction if not already done
        await ensurePlayerStateRestored()

        playbackQueue = queue.isEmpty ? [track] : queue
        currentIndex = playbackQueue.firstIndex(where: { $0.stableId == track.stableId }) ?? 0

        // Explicitly set the current track to ensure UI synchronization
        currentTrack = track

        // Save original queue for shuffle functionality
        originalQueue = playbackQueue.map { $0.stableId }

        normalizeIndexAndTrack()

        // 开着随机时，新队列也按随机顺序播（锚 = 用户点的那首；`originalQueue` 仍记**列表原顺序**，
        // 关随机可原样恢复）。2026-09-20 审计：此前 `playTrack` 直接覆盖队列、完全不看 `isShuffled`
        // ⇒ 「开着随机从列表点歌 = 顺序播放」——与真机反馈的随机失效同属一条语义。
        if isShuffled {
            shuffleQueue()
        }

        let loaded = await loadTrack(track)
        guard loaded else { return }

        if usingSFBEngine && isPlaying {
            playbackState = .playing
            startPlaybackTimer()
            updateNowPlayingInfoEnhanced()
            updateWidgetData()
        } else {
            play()
        }
    }

    func nextTrack(autoplay: Bool? = nil) async {
        // 队列 ≤ 1 首时「下一首」只会重新加载同一曲（重头播）→ 视为无事可做（判定纯函数，有单测）
        guard PlaybackQueueSelection.canStep(queueCount: playbackQueue.count) else { return }
        normalizeIndexAndTrack()
        externalTrackSelectionObserver?()
        let shouldAutoplay = autoplay ?? isPlaying

        // 手动 next：能淡化就走固定 0.4s 短淡化；任何条件不满足都回退原路径。
        #if os(iOS)
            if shouldAutoplay, await attemptManualCrossfade(targetIndex: (currentIndex + 1) % playbackQueue.count) {
                return
            }
        #endif

        currentIndex = (currentIndex + 1) % playbackQueue.count
        let next = playbackQueue[currentIndex]
        let loaded = await loadTrack(next, preservePlaybackTime: false)
        guard loaded else { return }

        if shouldAutoplay {
            if usingSFBEngine && isPlaying {
                playbackState = .playing
                startPlaybackTimer()
            } else {
                play()
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.cancelPendingCompletions()
                #if os(iOS)
                    self.stopAllCrossfadeDecks()
                #else
                    self.playerNode.stop()
                #endif
                self.isPlaying = false
                self.playbackState = .paused
                self.seekTimeOffset = 0
                self.playbackTime = 0
                self.updateNowPlayingInfoEnhanced()
                self.updateWidgetData()
            }
        }
    }

    func previousTrack(autoplay: Bool? = nil) async {
        // 队列 ≤ 1 首时「上一首」只会回到同一曲 → 直接返回（含 >3s 回开头分支，任务包口径）
        guard PlaybackQueueSelection.canStep(queueCount: playbackQueue.count) else { return }
        normalizeIndexAndTrack()

        let wasPlaying = autoplay ?? isPlaying

        if playbackTime > 3.0 {
            await seek(to: 0)
            if !wasPlaying {
                await MainActor.run {
                    isPlaying = false
                    playbackState = .paused
                    updateNowPlayingInfoEnhanced()
                    updateWidgetData()
                }
            }
            return
        }

        // 回到上一首 = 用户换曲：取消「播完当前曲停」（>3s 回开头不算换曲，见上面的提前返回）。
        externalTrackSelectionObserver?()
        let targetIndex = currentIndex > 0 ? currentIndex - 1 : playbackQueue.count - 1
        #if os(iOS)
            if wasPlaying, await attemptManualCrossfade(targetIndex: targetIndex) {
                return
            }
        #endif
        currentIndex = targetIndex
        let prev = playbackQueue[currentIndex]
        let loaded = await loadTrack(prev, preservePlaybackTime: false)
        guard loaded else { return }

        if wasPlaying {
            await MainActor.run {
                if usingSFBEngine && isPlaying {
                    playbackState = .playing
                    startPlaybackTimer()
                } else {
                    play()
                }
            }
        } else {
            await MainActor.run {
                cancelPendingCompletions()
                #if os(iOS)
                    stopAllCrossfadeDecks()
                #else
                    playerNode.stop()
                #endif
                isPlaying = false
                playbackState = .paused
                seekTimeOffset = 0
                playbackTime = 0
                updateNowPlayingInfoEnhanced()
                updateWidgetData()
            }
        }
    }

    func addToQueue(_ track: Track) {
        playbackQueue.append(track)
        invalidatePreloadedNextAfterQueueChange()
    }

    func insertNext(_ track: Track) {
        let insertIndex = currentIndex + 1
        playbackQueue.insert(track, at: min(insertIndex, playbackQueue.count))
        // 插到当前曲目之后 = 「下一首」换了 ⇒ 已预载/已排段的无缝下一首必须作废
        invalidatePreloadedNextAfterQueueChange()
    }

    /// 队列顺序 / 成员变化后作废「已预载（可能已排入 playerNode）的无缝下一首」（跨平台入口）。
    ///
    /// 为什么必须有（2026-09-20 真机 bug）：预载状态机在 iOS 分支（`PlayerEngine+AudioScheduling.swift`），
    /// 而改动队列的入口全在本文件（跨平台）。此前两者没有连接 —— 点「随机」只重排了 `playbackQueue`，
    /// 已排入 `playerNode` 的旧邻居段仍在，曲终 `promoteGaplessNextIfAvailable()` 直接提升旧 index ⇒
    /// 用户听到的是「随机开着，自动播的下一首还是原顺序」。
    /// macOS 的 SFB 预排同样必须作废（否则下一首仍是旧邻居）。
    private func invalidatePreloadedNextAfterQueueChange() {
        #if os(iOS)
            invalidatePreloadedNextForOrderChange()
        #elseif os(macOS)
            sfbAudioManager.clearQueuedGaplessNext()
            sfbPendingGaplessNext = nil
            sfbGaplessWatchdogDeadline = nil
        #endif
    }

    // MARK: - Queue 手动重排（macOS 队列面板，2026-09-03 B 组对齐 web 队列持久化）

    /// 移动队列一段（List onMove 语义）。修正 currentIndex 指向同一曲目；
    /// 随机模式下禁止重排（队列顺序会被 shuffle 覆盖，UI 层 isQueueReorderable 拦截）。
    /// 重排后立即 savePlayerState()——否则顺序只在 pause/stop 时才落盘，重启丢序。
    func moveQueueItems(from source: IndexSet, to destination: Int) {
        guard isQueueReorderable, let sourceIndex = source.first,
              playbackQueue.indices.contains(sourceIndex) else { return }

        let insertAt = QueueReorderMath.insertIndex(sourceIndex: sourceIndex, destination: destination)
        guard insertAt >= 0, insertAt < playbackQueue.count, insertAt != sourceIndex else { return }

        let moved = playbackQueue.remove(at: sourceIndex)
        playbackQueue.insert(moved, at: insertAt)

        currentIndex = QueueReorderMath.adjustedCurrentIndexAfterMove(
            sourceIndex: sourceIndex,
            insertAt: insertAt,
            currentIndex: currentIndex
        )
        AppLog.info(.general, "🔀 Queue reordered: \(moved.title) to \(insertAt), currentIndex=\(currentIndex)")
        invalidatePreloadedNextAfterQueueChange()
        savePlayerState()
    }

    /// 从队列移除若干项（当前播放项不可移除——UI 已过滤，这里再兜底）。
    /// 移除后立即持久化。
    func removeQueueItems(at offsets: IndexSet) {
        let removable = QueueReorderMath.validRemovalIndices(
            offsets,
            queueCount: playbackQueue.count,
            currentIndex: currentIndex
        )
        guard !removable.isEmpty else { return }
        applyQueueRemoval(removable)
    }

    /// 按 stableId 移除队列项（UI 调用入口，2026-09-12 审计 P2）：
    /// macOS 队列面板此前把 ForEach 的渲染期下标直接传回引擎（MacPlayerView），
    /// 渲染快照与引擎数组不一致时下标可能越界/错位；stableId 定位把不确定性消在入口。
    func removeQueueItem(stableId: String) {
        guard let index = playbackQueue.firstIndex(where: { $0.stableId == stableId }) else { return }
        let removable = QueueReorderMath.validRemovalIndices(
            IndexSet(integer: index),
            queueCount: playbackQueue.count,
            currentIndex: currentIndex
        )
        guard !removable.isEmpty else { return }
        applyQueueRemoval(removable)
    }

    /// 移除的单一实现（下标已过校验，见 QueueReorderMath.validRemovalIndices）。
    private func applyQueueRemoval(_ removable: [Int]) {
        var newQueue = playbackQueue
        for index in removable.sorted().reversed() where newQueue.indices.contains(index) {
            newQueue.remove(at: index)
        }
        currentIndex = QueueReorderMath.adjustedCurrentIndexAfterRemoval(
            removedIndices: removable,
            currentIndex: currentIndex
        )
        currentIndex = max(0, min(currentIndex, newQueue.count - 1))

        playbackQueue = newQueue
        normalizeIndexAndTrack()
        invalidatePreloadedNextAfterQueueChange()
        AppLog.info(.general, "🗑️ Queue items removed, remaining \(playbackQueue.count)")
        savePlayerState()
    }

    /// 停止播放并清空整个播放队列（唯一入口，2026-10-12；删除队列中「仅剩的当前项」收尾用）。
    /// 存在理由：当前播放项被 `QueueReorderMath.validRemovalIndices` 明确排除（保持旧语义），
    /// 故队列只剩这一首时 `removeQueueItem(stableId:)` 是无操作，视图侧**没有第二入口**。
    /// 清空复用唯一移除实现 `applyQueueRemoval`（传全部下标）；`normalizeIndexAndTrack` 已把
    /// 空队列收敛为「索引 0 + 当前曲 nil」（纯函数 `PlaybackQueueSelection`，有单测）。
    /// 先 `stop()` 收尾播放（结算播放历史 / 停 timer / 更新 Now Playing）。
    #if os(iOS)
        func stopAndClearQueue() {
            stop()
            applyQueueRemoval(Array(playbackQueue.indices))
        }
    #endif

    /// 跳到队列指定项播放（队列面板点行）。等价 iOS QueueManagementView.jumpToTrack。
    func jumpToQueueIndex(_ index: Int) async {
        guard index >= 0, index < playbackQueue.count else { return }
        currentIndex = index
        let track = playbackQueue[index]
        await loadTrack(track, preservePlaybackTime: false)
        if usingSFBEngine && isPlaying {
            playbackState = .playing
            startPlaybackTimer()
        } else {
            play()
        }
        savePlayerState()
    }

    /// 队列可否手动重排：非空 + 非随机。随机模式下播放顺序由 shuffle 决定，
    /// 手动重排无意义且会被 toggleShuffle 覆盖（web 版 canReorder 语义对齐）。
    var isQueueReorderable: Bool {
        !playbackQueue.isEmpty && !isShuffled
    }

    // MARK: - Playback Order Mode

    func cyclePlaybackOrderMode() {
        let nextRaw = (playbackOrderMode.rawValue + 1) % PlaybackOrderMode.allCases.count
        applyPlaybackOrderMode(PlaybackOrderMode(rawValue: nextRaw) ?? .sequential)
    }

    func applyPlaybackOrderMode(_ mode: PlaybackOrderMode) {
        // 这两个 @Published 无副作用，先直接置位
        isRepeating = false
        isLoopingSong = false

        switch mode {
        case .sequential:
            // 关随机 → 恢复原队列
            if isShuffled {
                toggleShuffle()
            }
        case .shuffle:
            // 开随机 → 保存原队列 + 重排
            if !isShuffled {
                toggleShuffle()
            }
        case .repeatAll:
            if isShuffled {
                toggleShuffle()
            }
            isRepeating = true
        case .repeatOne:
            if isShuffled {
                toggleShuffle()
            }
            isLoopingSong = true
        }
    }

    var playbackOrderMode: PlaybackOrderMode {
        if isShuffled {
            return .shuffle
        }
        if isLoopingSong {
            return .repeatOne
        }
        if isRepeating {
            return .repeatAll
        }
        return .sequential
    }

    func cycleLoopMode() {
        if !isRepeating && !isLoopingSong {
            // Off → Queue Loop
            isRepeating = true
            isLoopingSong = false
            AppLog.info(.general, "🔁 Queue loop mode: ON")
        } else if isRepeating && !isLoopingSong {
            // Queue Loop → Song Loop
            isRepeating = false
            isLoopingSong = true
            AppLog.info(.general, "🔂 Song loop mode: ON")
        } else {
            // Song Loop → Off
            isRepeating = false
            isLoopingSong = false
            AppLog.info(.general, "🚫 Loop mode: OFF")
        }
    }

    func toggleShuffle() {
        isShuffled.toggle()
        AppLog.info(.general, "🔀 Shuffle mode: \(isShuffled ? "ON" : "OFF")")

        if isShuffled {
            // Save original order and shuffle the queue
            originalQueue = playbackQueue.map { $0.stableId }
            shuffleQueue()
        } else {
            // Restore original order
            restoreOriginalQueue()
        }

        normalizeIndexAndTrack()

        // 顺序变了：作废陈旧的无缝预载。否则曲终 `handleTrackEnd()`/完成回调会先提升
        // 重排前的邻居（`nextTrackIndex` 已指向别的歌）⇒ 用户看到「随机开着却按原顺序播」。
        invalidatePreloadedNextAfterQueueChange()
    }

    private func shuffleQueue() {
        guard !playbackQueue.isEmpty else { return }
        normalizeIndexAndTrack()
        let anchor = playbackQueue[currentIndex]
        var rest = playbackQueue
        rest.remove(at: currentIndex)
        rest.shuffle()
        playbackQueue = [anchor] + rest
        currentIndex = 0

        AppLog.info(.general, "🔀 Queue shuffled, current track remains at index 0")
    }

    private func restoreOriginalQueue() {
        guard !originalQueue.isEmpty else { return }

        do {
            let restoredQueue = try databaseManager.getTracksByStableIdsPreservingOrder(originalQueue)
            guard !restoredQueue.isEmpty else { return }

            // 随机期间增删队列（addToQueue/insertNext 只改 playbackQueue）的曲目
            // 按 stableId 差集补回队尾，否则关闭随机时这些曲目消失
            // （2026-08-29 审计 #5）。
            let restoredIds = Set(restoredQueue.map { $0.stableId })
            let additions = playbackQueue.filter { !restoredIds.contains($0.stableId) }
            let mergedQueue = restoredQueue + additions

            // Find current track in merged queue
            if let currentTrack = self.currentTrack,
               let mergedIndex = mergedQueue.firstIndex(where: { $0.stableId == currentTrack.stableId }) {
                playbackQueue = mergedQueue
                currentIndex = mergedIndex
                AppLog.info(.general, "🔀 Original queue restored, current track at index \(mergedIndex)" +
                    (additions.isEmpty ? "" : ", \(additions.count) shuffled-era additions kept"))
            } else {
                playbackQueue = mergedQueue
                currentIndex = min(currentIndex, max(0, mergedQueue.count - 1))
            }
        } catch {
            AppLog.error(.general, "❌ Failed to restore original queue: \(error)")
        }

        normalizeIndexAndTrack()
    }
}
