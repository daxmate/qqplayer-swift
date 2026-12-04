//
//  PlaybackPositionMath.swift
//  TingFi
//
//  交叉淡化批 4 · B1b：播放位置换算是**纯函数**（无 AVFoundation / 无 UI 依赖，可单测）。
//
//  native（AVAudioFile）与 decoded（DecodedTrackSource）共用同一公式：
//      time = seekTimeOffset + 相对节点采样时间 / 采样率
//  再按 [0, duration] clamp。两条路径唯一的差别是分母：native 用文件采样率，
//  decoded 用引擎目标格式采样率（解码源已把音频转成该格式）。
//
// target: ios-only

import Foundation

enum PlaybackPositionMath {
    /// 相对节点采样时间 → 播放秒数。
    ///
    /// - Parameters:
    ///   - seekOffset: 本次排段对应的起始秒数。
    ///   - relativeSampleTime: 节点采样时间减去排段起点（负值按 0 处理，
    ///     与既有实现 `max(0, …)` 一致）。
    ///   - sampleRate: 排段内容的采样率（必须 > 0；非法时只返回 clamp 后的 seekOffset，
    ///     不产生 NaN / inf）。
    ///   - duration: 当前曲目时长；<= 0 时上限按 0 处理（与既有
    ///     `min(max(time,0), duration)` 在 duration == 0 时一致）。
    static func playbackSeconds(
        seekOffset: TimeInterval,
        relativeSampleTime: Int64,
        sampleRate: Double,
        duration: TimeInterval
    ) -> TimeInterval {
        let base = clamp(seekOffset, duration: duration)
        guard sampleRate > 0, sampleRate.isFinite else { return base }
        let relative = max(0, relativeSampleTime)
        return clamp(base + Double(relative) / sampleRate, duration: duration)
    }

    /// 按 [0, duration] 收敛；NaN / inf 归 0。
    static func clamp(_ seconds: TimeInterval, duration: TimeInterval) -> TimeInterval {
        guard seconds.isFinite else { return 0 }
        let lower = max(0, seconds)
        let upper = duration.isFinite ? max(0, duration) : 0
        return min(lower, upper)
    }
}
