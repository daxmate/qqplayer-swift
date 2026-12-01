//
//  MacIdleLastPlayed.swift
//  TingFi
//
//  空闲态「上次播放」展示曲目（macOS 播放区兜底）。
//
//  背景（2026-12-01 用户实测）：升级覆盖安装后打开 App，右栏播放区只剩空态
//  （「未在播放」+「暂无可用的歌词」），但 UserDefaults 里的 TingFiState 明明
//  存着上次播放的 stableId。用户拍板：没有正在播放时展示最后播放那首歌的
//  封面 + 静态歌词，播放键可续播。
//
//  设计约束（为什么不在 PlayerEngine 里造假 currentTrack）：
//    - 这里只产出**展示态**，不写 TingFiState、不触发 savePlayerState、
//      不加载音频、不激活音频会话；播放键由视图层显式调用 playTrack。
//    - 这样 playbackState / isPlaying / 进度条语义不会被污染，真空态与
//      占位态的边界仍然由 player.currentTrack 决定。
//
//  选择优先级（自上而下，取第一个可用的）：
//    1. player.currentTrack（现状，调用方只在本类型不参与时走它）
//    2. TingFiState.currentTrackStableId（仅当能按 stableId 从曲库查到）
//    3. play_history 里最近播放的一条（JOIN track，已删除曲目自动跳过）
//    4. 都没有 → nil（调用方保持原有空态）
//

import Foundation

enum MacIdleLastPlayed {
    /// 展示来源（写日志 / 测试断言用）
    enum Source: String, Equatable {
        case current
        case savedState = "saved_state"
        case history
    }

    struct Selection: Equatable {
        let track: Track
        let source: Source
    }

    struct Display: Equatable {
        let track: Track
        let artistName: String?
        let source: Source
    }

    /// TingFiState 的 UserDefaults key（与 PlayerEngine.savePlayerState 同源）
    static let stateDefaultsKey = "TingFiState"
    static let currentTrackStableIdKey = "currentTrackStableId"

    /// 纯选择逻辑：单测直接调，不碰数据库 / UserDefaults。
    ///
    /// `lookupSavedTrack` 只在 TingFiState 命中时调用一次；返回 nil 表示曲目已从
    /// 曲库删除，此时按优先级继续降到播放历史（而不是停在一条失效记录上）。
    static func select(
        currentTrack: Track?,
        savedStableId: String?,
        lookupSavedTrack: (String) -> Track?,
        history: [Track]
    ) -> Selection? {
        if let currentTrack {
            return Selection(track: currentTrack, source: .current)
        }
        if let savedStableId, let saved = lookupSavedTrack(savedStableId) {
            return Selection(track: saved, source: .savedState)
        }
        if let recent = history.first {
            return Selection(track: recent, source: .history)
        }
        return nil
    }

    /// 续播时沿用的队列：队列已恢复且包含该曲 → 原队列；否则空数组 = 单曲播放。
    ///
    /// 纯函数（不碰 PlayerEngine）：MacPlayerView 与 MacPlayerBar 共用的展示 store
    /// 都调它，避免两套「续播用哪个队列」的判断漂移。
    static func preservedQueue(for track: Track, from queue: [Track]) -> [Track] {
        queue.contains { $0.stableId == track.stableId } ? queue : []
    }

    /// 读取真实数据源并组装展示态（macOS 播放区调用；失败返回 nil 由调用方保持空态）。
    ///
    /// 注意：只读。不写 UserDefaults，不调用 savePlayerState，不 loadTrack。
    static func loadDisplay(
        userDefaults: UserDefaults = .standard
    ) -> Display? {
        let savedStableId = userDefaults
            .dictionary(forKey: stateDefaultsKey)?[currentTrackStableIdKey] as? String

        // 复用「最近播放」唯一查询（SmartPlaylistStore → play_history JOIN track，
        // 已删除曲目不会出现）；不在视图层再写一套 SQL。
        let history = (try? SmartPlaylistStore.recentPlayedTracks()) ?? []

        guard let selection = select(
            currentTrack: nil,
            savedStableId: savedStableId,
            lookupSavedTrack: { stableId in (try? LibraryReads.track(stableId: stableId)) ?? nil },
            history: history
        ) else {
            return nil
        }

        let artistName = (try? LibraryReads.artistDisplayName(
            forTrackStableId: selection.track.stableId,
            fallbackArtistId: selection.track.artistId
        )) ?? nil

        return Display(track: selection.track, artistName: artistName, source: selection.source)
    }
}
