//
//  DecodedPlaybackPump.swift
//  TingFi
//
//  交叉淡化批 4 · B1a 复审修复：把 DecodedSchedulePipeline 落到 AVAudioPlayerNode 上的驱动器。
//
// target: ios-only（只服务 iOS 播放路径）

import AVFoundation
import Foundation

/// 把 `DecodedSchedulePipeline` 的状态机落到 `AVAudioPlayerNode` 上（仅 iOS 播放路径使用）。
///
/// 全程 `@MainActor`：`.dataPlayedBack` 回调只投递「播完一块」信号，
/// 取块 / 调度都在主线程循环里做，避免在回调线程碰引擎状态。
@MainActor
final class DecodedPlaybackPump {
    private let node: AVAudioPlayerNode
    private let source: DecodedTrackSource
    private let isPipelineValid: @MainActor () -> Bool
    private let completion: (@Sendable (Bool) -> Void)?

    private var pipeline = DecodedSchedulePipeline()
    /// 已解码、等队列腾位置的下一块。
    private var readyBuffer: AVAudioPCMBuffer?
    private var fetchTask: Task<Void, Never>?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var pendingSignals = 0
    private var finished = false

    init(
        node: AVAudioPlayerNode,
        source: DecodedTrackSource,
        isPipelineValid: @escaping @MainActor () -> Bool,
        completion: (@Sendable (Bool) -> Void)?
    ) {
        self.node = node
        self.source = source
        self.isPipelineValid = isPipelineValid
        self.completion = completion
    }

    /// 主循环：保持流水线满，直到源结束且队列播完（`true`）或校验失败（`false`）。
    func run() async {
        while !finished {
            guard isPipelineValid() else {
                finish(success: false)
                return
            }
            if pipeline.shouldStartFetch {
                startFetch()
            }
            if pipeline.shouldSchedulePrefetched, let buffer = readyBuffer {
                readyBuffer = nil
                pipeline.commitPrefetch()
                scheduleOnNode(buffer)
            }
            if pipeline.canFinishNaturally {
                finish(success: true)
                return
            }
            await waitForSignal()
        }
    }

    /// seek 失败等外部收尾：保证完成回调只触发一次。
    func abort() {
        finish(success: false)
    }

    // MARK: - 解码预取

    private func startFetch() {
        pipeline.beginFetch()
        fetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if let decoded = try await self.source.nextBuffer() {
                    self.readyBuffer = decoded.buffer
                    self.pipeline.finishFetch(hasBuffer: true)
                } else {
                    self.pipeline.finishFetch(hasBuffer: false)
                }
            } catch {
                AppLog.error(.general, "❌ Decoded source read failed: \(error.localizedDescription)")
                self.pipeline.failFetch()
            }
            self.fetchTask = nil
            self.signal()
        }
    }

    // MARK: - 播放调度

    private func scheduleOnNode(_ buffer: AVAudioPCMBuffer) {
        node.scheduleBuffer(
            buffer,
            at: nil,
            options: [],
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.handlePlayedBack()
            }
        }
    }

    private func handlePlayedBack() {
        guard !finished else { return }
        pipeline.didPlayBack()
        signal()
    }

    // MARK: - 信号

    private func signal() {
        if waiters.isEmpty {
            pendingSignals += 1
        } else {
            waiters.removeFirst().resume()
        }
    }

    private func waitForSignal() async {
        if pendingSignals > 0 {
            pendingSignals -= 1
            return
        }
        if finished { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters.append(continuation)
        }
    }

    // MARK: - 收尾

    private func finish(success: Bool) {
        guard !finished else { return }
        finished = true
        pipeline.stop()
        fetchTask?.cancel()
        fetchTask = nil
        readyBuffer = nil
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
        completion?(success)
    }
}
