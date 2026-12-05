//
//  PlayerEngineTransportServices.swift
//  TingFi
//
//  Q7 第二阶段：PlayerEngine.play() 传输路径的依赖注入层（唯一注入入口）。
//
//  为什么：+PlaybackControl+Transport 的分支判定已上收为纯函数
//  PlaybackTransportPlanner（Q7-1），但执行侧仍直接调 AVAudioEngine /
//  AVAudioSession / 定时器 / Now Playing / 播放历史。测试机（CI 模拟器）没有
//  真实音频设备，也无法构造 actor 级解码源 —— 把「副作用出口」抽成协议后，
//  测试可注入替身，在无音频设备的环境里真实执行 play() 的每个分支。
//
//  设计口径：
//    - 只抽传输路径**真实用到**的出口；不提前为 pause/stop/持久化造接口。
//    - 生产默认实现 = PlayerEngine 自身（见 +PlaybackControl+Transport 的
//      conformance），逐字转调原有方法 → 行为与注入前完全等价。
//    - 协议方法名尽量与既有方法同名，让生产 conformance 保持零胶水。
//
// target: ios-only
//
#if os(iOS)
    import AVFoundation
    import Foundation

    /// AVAudioEngine 音频图：装配、起停、排段、deck 播放。
    @MainActor
    protocol PlaybackAudioGraphControlling: AnyObject {
        /// 按格式装配引擎（首播 / 采样率变化时重建）。
        func ensureAudioEngineSetup(with format: AVAudioFormat?)
        /// 引擎是否在运行（不启动引擎，只读）。
        var isAudioEngineRunning: Bool { get }
        /// 启动引擎；失败由调用方记录并决定（不改变原有失败语义）。
        func startAudioEngine() throws
        /// 停掉两个 deck 并复位交叉淡化状态。
        func stopAllCrossfadeDecks()
        /// 从指定帧排一段（返回值语义与引擎原方法一致）。
        @discardableResult
        func scheduleSegment(
            from startFrame: AVAudioFramePosition,
            file: AVAudioFile,
            track: Track?,
            trackIndex: Int?
        ) -> Bool
        /// 播放当前 deck 的节点。
        func playActivePlayerNode()
    }

    /// AVAudioSession 装配与激活。
    @MainActor
    protocol PlaybackAudioSessionControlling: AnyObject {
        /// 会话 category / mode / options（幂等，带既有 hasSetup 门闸）。
        func ensureAudioSessionSetup()
        /// 激活会话；失败由调用方记录并继续（原有语义）。
        func activateAudioSession() throws
    }

    /// 播放侧可观测输出：时钟、定时器、播放历史、Now Playing、小组件、后台监控、预载。
    @MainActor
    protocol PlaybackTelemetryPublishing: AnyObject {
        /// 当前实时播放位置（SFB / 原生各自口径）。
        func nowPlayingElapsedTime() -> TimeInterval
        func startPlaybackTimer()
        func stopPlaybackTimer()
        func recordPlaybackBegan(track: Track?, at position: TimeInterval)
        func updateNowPlayingInfoEnhanced()
        func updateWidgetData()
        func startBackgroundMonitoring()
        func endBackgroundMonitoring()
        func stopSilentPlaybackForPause()
        func preloadAndScheduleNextIfNeeded()
        func ensureAudioSessionNotificationsSetup()
        func ensureRemoteCommandsSetup()
    }

    /// 播放路由：SFB / 解码 / 保位重载 / 冷启动装配与状态恢复。
    @MainActor
    protocol PlaybackRoutingControlling: AnyObject {
        /// 「play() 冷启动补装配」是否在途（防连点）。
        var isColdStartPlayPending: Bool { get set }
        /// 补冷启动装配（幂等）。
        func ensureColdStartPlayback(reason: String)
        /// 用持久化状态补出曲目；true = 恢复出了曲目。
        func restorePlaybackStateIfNeeded(reason: String) async -> Bool
        /// SFBAudioEngine 起播；失败抛错，由调用方回退 native 路径。
        func playViaSFB() throws
        /// 解码路由起播（ogg / opus / vorbis …）。
        func playDecoded()
        /// audioFile 为空但已有曲目：保位重载或首次恢复后重播。
        func reloadCurrentTrackThenReplay()
    }

    /// PlayerEngine 的依赖集合（Q7 第二阶段唯一注入入口）。
    /// 生产实例永远使用 `.live(for:)`；测试通过 `PlayerEngine(dependencies:)` 注入替身。
    struct PlayerEngineDependencies {
        var audioGraph: any PlaybackAudioGraphControlling
        var audioSession: any PlaybackAudioSessionControlling
        var telemetry: any PlaybackTelemetryPublishing
        var routing: any PlaybackRoutingControlling

        /// 生产默认实现：四个面全部落回引擎自身（转调原方法，行为零变化）。
        @MainActor
        static func live(for engine: PlayerEngine) -> PlayerEngineDependencies {
            PlayerEngineDependencies(
                audioGraph: engine,
                audioSession: engine,
                telemetry: engine,
                routing: engine
            )
        }
    }
#endif
