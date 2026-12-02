//
//  SilenceSkipPolicy.swift
//  TingFi
//
//  切曲起播「跳过开头静音」的纯决策逻辑（不依赖播放引擎、不碰音频会话）。
//
//  口径（第 4 批，用户拍板）：
//  - 只看起播位置：落在静音区间内 → 挪到该区间终点；
//  - 不改变播放中途行为、不碰用户主动 seek、不改 gapless 预排；
//  - 阈值固定用 `SilenceScanParameters.default`，本函数只做区间映射。
//

import Foundation

/// 切曲起播位置决策（纯函数，全部可单测）。
enum SilenceSkipPolicy {
    /// 若 `start` 落在某个静音区间内，返回该区间终点；否则原样返回。
    ///
    /// 区间按半开区间 `[lower, upper)` 判定：`start == upper` 表示已经
    /// 在区间终点（有声处），不再移动。重叠 / 相接 / 乱序输入先归一化。
    /// 负下界按 0 处理；归一化后为空的区间丢弃（不会产生「倒退」）。
    ///
    /// 曲长不在本函数职责内：函数只做区间映射，调用方保证起播点不越界。
    static func adjustedStartPosition(
        start: TimeInterval,
        ranges: [ClosedRange<TimeInterval>]?
    ) -> TimeInterval {
        guard let ranges, !ranges.isEmpty else { return start }
        for range in normalizedRanges(ranges)
            where start >= range.lowerBound && start < range.upperBound {
            return range.upperBound
        }
        return start
    }

    /// 归一化静音区间：下界裁到 0、丢弃空 / 非法区间、按升序排序并合并重叠或相接的区间。
    ///
    /// 合并相接（`next.lower == current.upper`）是刻意的：起播点被挪到上一段终点时，
    /// 若下一段恰好从该点开始，半开判定会落在下一段内——合并后一次跳到最终有声处，
    /// 结果与逐段跳一致，但行为确定、不会出现「跳一段还剩一段」的中间态。
    static func normalizedRanges(
        _ ranges: [ClosedRange<TimeInterval>]
    ) -> [ClosedRange<TimeInterval>] {
        let sanitized = ranges.compactMap { range -> ClosedRange<TimeInterval>? in
            let lower = max(0, range.lowerBound)
            guard range.upperBound > lower else { return nil }
            return lower ... range.upperBound
        }.sorted { lhs, rhs in
            lhs.lowerBound == rhs.lowerBound
                ? lhs.upperBound < rhs.upperBound
                : lhs.lowerBound < rhs.lowerBound
        }

        var merged: [ClosedRange<TimeInterval>] = []
        for range in sanitized {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound ... max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }
}
