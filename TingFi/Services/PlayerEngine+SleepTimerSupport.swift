//
//  PlayerEngine+SleepTimerSupport.swift
//  TingFi
//
//  睡眠定时的**引擎侧唯一实现**（双端共用）：
//    1. 淡出增益落地（AV 路径 → mainMixerNode；SFB 路径 → SFB 处理图主混音器）；
//    2. 「播完当前曲停」的曲尾收尾（丢弃已排的无缝下一首 → 暂停）。
//
//  用户音量不被改写：macOS 的基准是 volumeModel.volume（持久化值不动），
//  iOS 基准恒为 1.0（系统音量由系统控制）。增益只乘在输出混音器上。
//

import AVFoundation
import Foundation

extension PlayerEngine {
    /// 睡眠定时淡出增益（0...1）。可重复调用（ticker 每 tick 一次）；不改 volumeModel / UserDefaults。
    func applySleepFadeGain(_ gain: Double) {
        let clamped = Float(min(max(gain, 0), 1))
        if usingSFBEngine {
            sfbAudioManager.applySleepFadeGain(clamped)
            return
        }
        #if os(macOS)
            audioEngine.mainMixerNode.outputVolume = Float(volumeModel.volume) * clamped
        #else
            audioEngine.mainMixerNode.outputVolume = clamped
        #endif
    }

    /// 「播完当前曲停」的曲尾收尾：丢掉已预载/已排入播放节点的下一首，停在曲尾并进入暂停态。
    /// 只由 `handleTrackEnd` 在拦截返回 true 后调用。
    func finishPlaybackAtSleepTimerTrackEnd() {
        cancelPendingCompletions()
        nextAudioFile = nil
        nextTrack = nil
        nextTrackIndex = nil
        nextTimelineStartSampleTime = nil
        gaplessScheduled = false
        // 节点里可能已有排好的下一首段（无缝预载）：stop 才能真正清掉，仅 pause 会在
        // 下次播放时直接续播下一首。SFB 路径不走 playerNode（与既有 branches 同口径）。
        if usingSFBEngine {
            sfbAudioManager.stop()
        } else {
            #if os(iOS)
                stopAllCrossfadeDecks()
            #else
                playerNode.stop()
            #endif
        }
        pause()
        AppLog.info(.general, "🌙 睡眠定时：停在曲尾（不续播）")
    }
}
