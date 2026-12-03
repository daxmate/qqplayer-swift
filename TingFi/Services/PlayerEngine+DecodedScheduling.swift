//
//  PlayerEngine+DecodedScheduling.swift
//  TingFi
//
// target: ios-only
//
//  B1a 解码源调度：scheduleDecoded 与解码播放流水线驱动；
//  从 PlayerEngine+AudioScheduling.swift 拆出以守住 600 行结构预算，行为零变化。
//

#if os(iOS)
    import AVFoundation
    import Foundation

    extension PlayerEngine {
        // MARK: - Decoded Source Scheduling（B1a）

        // swiftlint:disable:next todo
        // TODO(b1b): 暂停 / 恢复的补排门控（暂停时停止补排、恢复时按已播位置重排）。
        /// 用解码源（`DecodedTrackSource`）排一段并持续供块（交叉淡化批 4 · B1a）。
        ///
        /// 流水线时序（`DecodedSchedulePipeline`）：预灌 2 块 → 之后每收到一块
        /// `.dataPlayedBack`，立刻把**已解码待命块**交给 playerNode，再补解下一块。
        /// 队列里始终「1 块在播 + 1 块待播」，不再出现「等播完才去解码」的周期性空隙。
        ///
        /// 完成回调每代次恰好一次：`true` = 源正常播完；`false` = 代次失效 / 引擎停止 /
        /// 解码失败 / 调度被拒。
        ///
        /// B1b 必须补 pause/resume 语义：暂停时停止补排、恢复时按已播位置重排
        /// （当前实现假定一次连续播放，暂停即整段停止）。
        @discardableResult
        func scheduleDecoded(
            start: TimeInterval,
            source: DecodedTrackSource,
            completion: (@Sendable (Bool) -> Void)? = nil
        ) -> Bool {
            guard audioEngine.isRunning else {
                AppLog.error(.general, "❌ Cannot schedule decoded source: audio engine is not running")
                completion?(false)
                return false
            }

            let node = crossfadeActivePlayerNode
            let generation = scheduleGeneration.current
            let pump = DecodedPlaybackPump(
                node: node,
                source: source,
                isPipelineValid: { [weak self] in
                    guard let self else { return false }
                    return self.scheduleGeneration.canCommit(generation, isCancelled: false)
                        && self.audioEngine.isRunning
                },
                completion: completion
            )

            Task { @MainActor in
                do {
                    try await source.seek(to: start)
                } catch {
                    AppLog.error(.general, "❌ Decoded source seek failed: \(error.localizedDescription)")
                    pump.abort()
                    return
                }
                await pump.run()
            }

            startBackgroundMonitoring()
            return true
        }
    }
#endif
