//
//  MacSpectrumAnalyzer.swift
//  TingFi
//
//  Real-time spectrum analyzer for the macOS player visualizer (D4, web 版
//  Visualizer 对齐——频谱 bars 起步，样式子集后续再扩). TingFiMac target
//  only: taps the main mixer of the native AVAudioEngine, FFTs the signal
//  (Accelerate/vDSP) and publishes ~32 log-spaced level bins (0...1).
//
//  Constraints:
//  - SFBAudioEngine tracks (Opus/OGG/DSD) run inside SFBAudioEngine's own
//    AudioPlayer, which does not expose an installTap — no data available,
//    the visualizer simply stays inactive for those tracks.
//  - The tap callback runs on the audio thread: DSP happens there, only the
//    final levels snapshot hops onto the main actor (~30 fps throttle).
//
//  2026-09-12 审计 B4 · M3 修复：DSP 状态（FFT setup / smoothed / 节流时间戳）
//  原封在 @MainActor 类型里却被音频线程直接读写（只靠 Swift 5 宽松并发检查放行）。
//  现在全部收进无隔离的 `MacSpectrumDSP`（内部一把锁），本类只剩主 actor 状态
//  （levels / isActive / installedEngine）——单一隔离域，音频线程不再触碰主 actor。
//

import AVFoundation
import Foundation
import Observation

/// 主混音器实时频谱（TingFiMac target only）。
/// 2026-09-20 批 6-1：`ObservableObject` → `@Observable`（两个原 `@Published` 保持被追踪，其余存储属性
/// 迁移前即不发通知 ⇒ 全部 `@ObservationIgnored`；视图侧改由 Mac 组合根注入，按属性追踪驱动重绘）。
@MainActor
@Observable
final class MacSpectrumAnalyzer {
    static let shared = MacSpectrumAnalyzer()

    /// 频段能量（0...1，对数频率分布，视觉条高度用；主线程只读）
    private(set) var levels: [Float] = []
    /// 是否有实时数据（播放中且 tap 已装；false = 视觉化应隐藏/静止）
    private(set) var isActive = false
    /// 暂停冻结（2026-10-07 spectrum-pause-freeze）：tap 已摘但保留最后一帧 levels，
    /// 视图继续绘制（`isActive || isFrozen` 决定是否绘制）。
    private(set) var isFrozen = false

    /// 主线程发布节流：2026-12-05 由 ~30fps 降到 15fps。
    /// 依据（Instruments heap/采样，Release 2.7.6）：频谱 Canvas 与歌词同在主线程，
    /// 30fps 的重绘与逐帧字体/路径分配叠加；15fps（66ms/帧）仍是视觉平滑下限，
    /// 发布次数减半即少一半 SwiftUI 重绘。DSP 侧 30fps 节流保留为音频线程上限，
    /// 不改其语义（`MacSpectrumDSP.mainUpdateInterval`）。
    static let publishInterval: TimeInterval = 1.0 / 15.0

    /// DSP 核（无隔离；音频线程只碰它）
    @ObservationIgnored private let dsp = MacSpectrumDSP()
    /// 上次主线程发布时刻（`publishInterval` 节流用）
    @ObservationIgnored private var lastPublish = Date.distantPast
    /// 是否有可见的绘制方（MacVisualizerView onAppear/onDisappear 置位）：
    /// 无观察者时不发布新帧（DSP 照算），避免不可见时仍驱动 SwiftUI 失效。
    @ObservationIgnored private var isObserved = false
    /// 迁移前即非 `@Published`（不发通知）⇒ 保持不被追踪（批 6-1）
    @ObservationIgnored private weak var installedEngine: AVAudioEngine?

    private init() {
        levels = Array(repeating: 0, count: MacSpectrumDSP.binCount)
    }

    // MARK: - 可见性 / 发布（主线程）

    /// 绘制方出现 / 消失（onAppear / onDisappear 成对调用；置位幂等）。
    func setObserved(_ observed: Bool) {
        isObserved = observed
    }

    /// 主线程发布一帧：无观察者或未到 15fps 节拍则丢弃（数据已在 DSP 算完）。
    private func publish(_ snapshot: [Float]) {
        guard isObserved else { return }
        let now = Date()
        guard now.timeIntervalSince(lastPublish) >= Self.publishInterval else { return }
        lastPublish = now
        levels = snapshot
    }

    // MARK: - Tap 生命周期（主线程）

    /// 幂等安装 mainMixer tap（engine 运行中调用；同引擎已装 / 引擎未跑则跳过）。
    func ensureTap(engine: AVAudioEngine) {
        if installedEngine === engine { return }
        if installedEngine != nil { removeTap() }
        guard engine.isRunning else { return }
        installedEngine = engine
        // 音频线程闭包只捕获 dsp（@unchecked Sendable）与 weak self——
        // 不再从音频线程读写任何主 actor 状态。
        let dsp = self.dsp
        engine.mainMixerNode.installTap(
            onBus: 0,
            bufferSize: AVAudioFrameCount(MacSpectrumDSP.fftSize),
            format: nil
        ) { [weak self, dsp] buffer, _ in
            guard let snapshot = dsp.process(buffer: buffer) else { return }
            Task { @MainActor in
                self?.publish(snapshot)
            }
        }
        isActive = true
        isFrozen = false
    }

    /// 暂停冻结：摘掉 tap（省 CPU），但**保留最后一帧 levels**，视图继续绘制。
    /// 无可摘 tap（如已冻结）→ 保持现状，已有冻结帧继续保留。
    func freeze() {
        guard let engine = installedEngine else { return }
        engine.mainMixerNode.removeTap(onBus: 0)
        installedEngine = nil
        isActive = false
        dsp.reset()
        isFrozen = true
    }

    /// 完全清空并隐藏（切歌/关闭频谱/SFB 曲目时调用）：即使当前处于冻结态
    /// （无已装 tap）也要清掉 levels 与 isFrozen，避免挂旧频谱。
    func removeTap() {
        if let engine = installedEngine {
            engine.mainMixerNode.removeTap(onBus: 0)
            installedEngine = nil
        }
        isActive = false
        isFrozen = false
        dsp.reset()
        levels = Array(repeating: 0, count: MacSpectrumDSP.binCount)
    }
}
