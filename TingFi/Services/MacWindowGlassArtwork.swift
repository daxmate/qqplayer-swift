//
//  MacWindowGlassArtwork.swift
//  TingFi
//
//  主窗毛玻璃底图的展示曲目选择（展示态纯逻辑，2026-12-01）。
//
//  背景：macOS 主窗玻璃原先只跟 player.currentTrack 走，空闲态（没有正在播放）
//  虽然右栏已经显示「上次播放」占位，玻璃却退回普通底。这里给出统一的取图口径：
//  真实播放曲目优先 → 空闲回退「上次播放」占位 → 都没有则无封面。
//
//  ⚠️ 只做选择，不写 TingFiState、不加载音频，不代表引擎在播。
//  放在 Services 共享目录：iOS target 也会编译（未使用的纯值类型，零行为变化），
//  这样才能在 TingFiTests 里直接跑编译期单测。
//

import Foundation

/// 整窗玻璃底图的展示曲目选择（纯逻辑，单测见 `MacWindowGlassArtworkTests`）。
enum MacWindowGlassArtwork {
    /// 底图来源：真实播放曲目 / 空闲「上次播放」占位。
    enum Source: String {
        case current
        case idle
    }

    struct Selection: Equatable {
        let track: Track
        let source: Source
    }

    /// 取图口径：currentTrack 优先；否则用占位曲目；都没有返回 nil。
    static func select(currentTrack: Track?, idleTrack: Track?) -> Selection? {
        if let currentTrack {
            return Selection(track: currentTrack, source: .current)
        }
        if let idleTrack {
            return Selection(track: idleTrack, source: .idle)
        }
        return nil
    }
}
