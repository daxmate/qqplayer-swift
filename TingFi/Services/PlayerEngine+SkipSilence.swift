//
//  PlayerEngine+SkipSilence.swift
//  TingFi
//
//  切曲起播「跳过开头静音」的播放接线（第 4 批，默认关）。
//
//  行为口径：
//  - 只在切曲起播（`preservePlaybackTime == false`、非 SFB 引擎）时生效；
//  - 只改本曲起播位置（`playbackTime`），不碰用户 seek、播放中途、gapless 预排；
//  - 起播不等待扫描：命中已有缓存就调整，未命中先按原位置起播，扫完也不回头跳；
//    未命中的曲目在后台预热扫描，供下次播放命中。
//

import Foundation

extension PlayerEngine {
    /// 切曲起播时按设置调整起播位置。
    ///
    /// 调用方保证：只在「换曲」（`preservePlaybackTime == false`）且 native 引擎时调用。
    /// 扫描未命中时**只做后台预热、不阻塞起播**——解码整曲可能耗时数秒，
    /// 任何「等扫描再播」都会把点击到出声的延迟变成不可预期。
    func applySkipSilenceStartIfNeeded(track: Track, url: URL) async {
        guard DeleteSettings.load().skipSilenceEnabled else { return }

        if let ranges = await SilenceProfileScanner.shared.cachedProfile(for: url, trackId: track.stableId) {
            let adjusted = SilenceSkipPolicy.adjustedStartPosition(start: playbackTime, ranges: ranges)
            guard adjusted > playbackTime else { return }
            AppLog.info(
                .general,
                "⏭️ 跳过开头静音：\(track.title) \(playbackTime)s → \(adjusted)s"
            )
            playbackTime = adjusted
            return
        }

        prewarmSilenceProfile(track: track, url: url)
    }

    /// 后台预热：同一曲不重复扫；最多同时挂 2 个（长曲解码较慢，避免切歌时堆积）。
    private func prewarmSilenceProfile(track: Track, url: URL) {
        let trackId = track.stableId
        guard skipSilencePrewarmTasks[trackId] == nil,
              skipSilencePrewarmTasks.count < 2 else { return }

        skipSilencePrewarmTasks[trackId] = Task { @MainActor [weak self] in
            _ = try? await SilenceProfileScanner.shared.profile(for: url, trackId: trackId)
            self?.skipSilencePrewarmTasks[trackId] = nil
        }
    }
}
