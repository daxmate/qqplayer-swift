//
//  DecodedSchedulePipeline.swift
//  TingFi
//
//  交叉淡化批 4 · B1a 复审修复：解码播放调度的纯状态机（无 AVFoundation 依赖，可单测）。
//
// target: ios-only（只服务 iOS 播放路径）

import Foundation

/// 解码播放流水线的纯状态机：只回答「现在要不要取块 / 要不要补排」，不碰播放器。
///
/// 目标时序（`targetDepth = 2`、`lookahead = 1`）：
/// 1. 预灌：解 2 块并立刻排入 → 队列里 1 块在播 + 1 块待播；
/// 2. 再预解 1 块待命（lookahead），此时流水线深度 3；
/// 3. 每收到一块 `.dataPlayedBack`，把待命块立即交给 playerNode，再补解 1 块；
/// 4. 播放期间「已排未播」恒定在 `targetDepth`，不会出现「等一块播完才去解码」的空窗。
///
/// 停止 / 代次失效由调用方 `stop()`；解码失败 `failFetch()` 后不再取块。
/// 单测用假调度器驱动（`TingFiTests/DecodedTrackSourceTests.swift`）。
struct DecodedSchedulePipeline {
    /// 「已排未播」目标块数（默认 2 = 1 块在播 + 1 块待播）。
    let targetDepth: Int
    /// 允许额外解码预取的块数（默认 1：始终提前解好下一块）。
    let lookahead: Int

    /// 已交给 playerNode、尚未播完的块数。
    private(set) var scheduledCount = 0
    /// 已解码、尚未交给 playerNode 的块数（最多 `lookahead`）。
    private(set) var prefetchedCount = 0
    /// 是否有一块正在解码。
    private(set) var isFetching = false
    /// 解码器已到文件末尾。
    private(set) var reachedEnd = false
    /// 已停止（代次失效 / 播放器停止 / 解码失败）。
    private(set) var isStopped = false

    init(targetDepth: Int = 2, lookahead: Int = 1) {
        self.targetDepth = max(1, targetDepth)
        self.lookahead = max(0, lookahead)
    }

    /// 流水线里现有的块数（已排 + 已解码待排 + 解码中）。
    var depth: Int {
        scheduledCount + prefetchedCount + (isFetching ? 1 : 0)
    }

    /// 现在应当开始解码下一块（同一时刻最多一块在解）。
    var shouldStartFetch: Bool {
        !isStopped && !reachedEnd && !isFetching
            && prefetchedCount == 0
            && depth < targetDepth + lookahead
    }

    /// 已解码的块应当立刻排入 playerNode（队列未满）。
    var shouldSchedulePrefetched: Bool {
        !isStopped && prefetchedCount > 0 && scheduledCount < targetDepth
    }

    /// 开始一块解码（调用前 `shouldStartFetch` 必须为真）。
    mutating func beginFetch() {
        precondition(shouldStartFetch, "beginFetch() 前 shouldStartFetch 必须为真")
        isFetching = true
    }

    /// 解码收尾：`hasBuffer == false` 表示源已到末尾。
    mutating func finishFetch(hasBuffer: Bool) {
        isFetching = false
        if hasBuffer {
            prefetchedCount += 1
        } else {
            reachedEnd = true
        }
    }

    /// 解码失败：终止流水线，不再取块。
    mutating func failFetch() {
        isFetching = false
        isStopped = true
    }

    /// 把预取块交给 playerNode。
    mutating func commitPrefetch() {
        precondition(prefetchedCount > 0, "commitPrefetch() 前必须有预取块")
        prefetchedCount -= 1
        scheduledCount += 1
    }

    /// 一块播放完成（`.dataPlayedBack`）：返回是否应立即补排 / 补解。
    @discardableResult
    mutating func didPlayBack() -> Bool {
        scheduledCount = max(0, scheduledCount - 1)
        return shouldStartFetch || shouldSchedulePrefetched
    }

    /// 停止补排（代次失效 / 播放器停止）。
    mutating func stop() {
        isStopped = true
    }

    /// 流水线已空（没有在排、没有待排、没有在解）。
    var isDrained: Bool {
        scheduledCount == 0 && prefetchedCount == 0 && !isFetching
    }

    /// 源已播完且流水线排空 → 正常结束。
    var canFinishNaturally: Bool {
        reachedEnd && isDrained && !isStopped
    }
}
