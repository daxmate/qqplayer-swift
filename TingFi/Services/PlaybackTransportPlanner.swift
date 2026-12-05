//
//  PlaybackTransportPlanner.swift
//  TingFi
//
//  iOS 播放传输决策层（质量分析 Q7 第一阶段）：把 PlayerEngine.play() 里的分支判定
//  上收为纯函数。输入一份「当前状态快照」，输出下一步动作；不读引擎、不做副作用。
//
//  判定顺序与 PlayerEngine+PlaybackControl+Transport.swift 的 play() 逐条对齐：
//    1. guard currentTrack != nil（pending 时静默返回 / 否则补冷启动）
//    2. if usingSFBEngine
//    3. if decodedSource != nil, audioFile == nil
//    4. if audioFile == nil && currentTrack != nil && !isLoadingTrack
//    5. guard audioFile, playbackState != .loading, !isLoadingTrack
//    6. if playbackState == .paused
//    7. audioFile.length > 0 且时长 <= 24h
//
//  说明：SFB 运行时失败（try/catch）无法由快照预判，plan 只负责路由到 .playViaSFB；
//  失败后调用方复位状态并重新取快照再 plan，等价于旧代码落入 native 路径。
//
// target: ios-only

import Foundation

/// play() 快照 → 动作。纯枚举，便于表驱动单测。
enum TransportAction: Equatable {
    /// 无当前曲目且没有在途冷启动：补冷启动装配 + 状态恢复，恢复出曲目后重入 play()。
    case ensureColdStartAndRestore
    /// 无当前曲目但冷启动已在途：与旧 guard 一致，静默返回（不重复装配）。
    case rejectNoTrack
    /// 当前曲目由 SFBAudioEngine 接管：尝试 SFB 起播。
    case playViaSFB
    /// 解码路由（ogg / opus / vorbis …）：有解码源且没有 audioFile。
    case playDecoded
    /// audioFile 为空但已有当前曲目：按 hasRestoredState 决定保位重载或首次恢复后重播。
    case reloadThenPlayPreservingPosition
    /// 暂停恢复：重新排段并从 playbackTime 继续。
    case resumeFromPause
    /// 从头/当前有效位置起播（含 1s 内回零路径）。
    case startFresh
    /// audioFile 缺失 / 加载中 / 状态 loading：旧 guard 的 warn + return。
    case rejectLoading
    /// 帧数 <= 0 或时长 > 24h：旧长度守卫的 error + return。
    case rejectInvalidFileLength
}

enum PlaybackTransportPlanner {
    /// play() 决策所需的全部输入（全部为值类型，取快照后不再变化）。
    struct Snapshot: Equatable {
        let hasCurrentTrack: Bool
        let isColdStartPlayPending: Bool
        let usingSFBEngine: Bool
        let hasDecodedSource: Bool
        let hasAudioFile: Bool
        let isLoadingTrack: Bool
        let playbackState: PlayerEngine.PlaybackState
        let hasRestoredState: Bool
        let audioFileFrames: Int64
        let sampleRate: Double
    }

    /// 纯函数：按 play() 的原判定顺序给出动作。
    static func plan(_ snapshot: Snapshot) -> TransportAction {
        // 1. guard currentTrack != nil else { handlePlayWithoutCurrentTrack(); return }
        guard snapshot.hasCurrentTrack else {
            // handlePlayWithoutCurrentTrack() 内部先 guard !isColdStartPlayPending else { return }
            return snapshot.isColdStartPlayPending ? .rejectNoTrack : .ensureColdStartAndRestore
        }

        // 2. if usingSFBEngine { … }
        if snapshot.usingSFBEngine {
            return .playViaSFB
        }

        // 3. if decodedSource != nil, audioFile == nil { playDecoded(); return }
        if snapshot.hasDecodedSource, !snapshot.hasAudioFile {
            return .playDecoded
        }

        // 4. if audioFile == nil && currentTrack != nil && !isLoadingTrack { …; return }
        if !snapshot.hasAudioFile, !snapshot.isLoadingTrack {
            return .reloadThenPlayPreservingPosition
        }

        // 5. guard let audioFile, playbackState != .loading, !isLoadingTrack else { warn; return }
        if !snapshot.hasAudioFile || snapshot.playbackState == .loading || snapshot.isLoadingTrack {
            return .rejectLoading
        }

        // 6. if playbackState == .paused { …; return }
        if snapshot.playbackState == .paused {
            return .resumeFromPause
        }

        // 7. 长度守卫：固定 1e9 帧上限会误杀长高解析度曲目，按采样率换算小时数（2026-08-29 审计 #3）。
        let durationHours = Double(snapshot.audioFileFrames) / snapshot.sampleRate / 3600.0
        guard snapshot.audioFileFrames > 0, durationHours <= 24.0 else {
            return .rejectInvalidFileLength
        }

        return .startFresh
    }
}
