//
//  PlayerEngineTransportTests.swift
//  TingFiTests
//
//  Q7 第二阶段：PlayerEngine.play() 传输执行层（+PlaybackControl+Transport）的分支回归。
//
//  为什么需要：Q7-1 已把「快照 → 动作」上收为纯函数（PlaybackTransportPlannerTests），
//  但执行侧仍直接调 AVAudioEngine / AVAudioSession / 定时器 / Now Playing / 播放历史。
//  这里通过 PlayerEngine(dependencies:) 注入 fake 依赖，在**无真实音频设备**的
//  单元测试里真实执行 play() 的每条分支（CI 模拟器上跑；本地只做编译验证）。
//
//  覆盖面（分支 → 用例见各 @Test 名称）：
//    .ensureColdStartAndRestore / .rejectNoTrack / .playViaSFB（成功 + 失败回退）/
//    .playDecoded / .reloadThenPlayPreservingPosition / .rejectLoading /
//    .resumeFromPause / .startFresh / .rejectInvalidFileLength
//
//  行为等价性：生产路径的 deps = PlayerEngine 自身（conformance 转调原方法）；
//  本文件的断言只锁「分支走到了哪个出口 + 引擎状态」，不复制播放实现。
//
// target: ios-only
//
import AVFoundation
import Foundation
import Testing

@testable import TingFi

/// 传输依赖替身：记录调用顺序，按需注入失败 / 返回值。
@MainActor
private final class RecordingTransportDependencies: PlaybackAudioGraphControlling,
    PlaybackAudioSessionControlling, PlaybackTelemetryPublishing, PlaybackRoutingControlling {
    private(set) var calls: [String] = []
    private(set) var scheduledFrames: [AVAudioFramePosition] = []

    var isAudioEngineRunning = false
    var isColdStartPlayPending = false
    var restoreResult = false
    var playViaSFBError: (any Error)?
    var startEngineError: (any Error)?
    var playbackTime: TimeInterval = 0

    func reset() {
        calls.removeAll()
        scheduledFrames.removeAll()
        isAudioEngineRunning = false
        isColdStartPlayPending = false
        restoreResult = false
        playViaSFBError = nil
        startEngineError = nil
        playbackTime = 0
    }

    // MARK: - PlaybackAudioGraphControlling

    func ensureAudioEngineSetup(with _: AVAudioFormat?) { calls.append("ensureEngine") }

    func startAudioEngine() throws {
        calls.append("startEngine")
        if let startEngineError { throw startEngineError }
    }

    func stopAllCrossfadeDecks() { calls.append("stopDecks") }

    func scheduleSegment(
        from startFrame: AVAudioFramePosition,
        file _: AVAudioFile,
        track _: Track?,
        trackIndex _: Int?
    ) -> Bool {
        calls.append("scheduleSegment")
        scheduledFrames.append(startFrame)
        return true
    }

    func playActivePlayerNode() { calls.append("playNode") }

    // MARK: - PlaybackAudioSessionControlling

    func ensureAudioSessionSetup() { calls.append("ensureSession") }

    func activateAudioSession() throws { calls.append("activateSession") }

    // MARK: - PlaybackTelemetryPublishing

    func nowPlayingElapsedTime() -> TimeInterval { playbackTime }
    func startPlaybackTimer() { calls.append("startTimer") }
    func stopPlaybackTimer() { calls.append("stopTimer") }
    func recordPlaybackBegan(track _: Track?, at _: TimeInterval) { calls.append("historyBegan") }
    func updateNowPlayingInfoEnhanced() { calls.append("nowPlaying") }
    func updateWidgetData() { calls.append("widget") }
    func startBackgroundMonitoring() { calls.append("startBackground") }
    func endBackgroundMonitoring() { calls.append("endBackground") }
    func stopSilentPlaybackForPause() { calls.append("stopSilent") }
    func preloadAndScheduleNextIfNeeded() { calls.append("preloadNext") }
    func ensureAudioSessionNotificationsSetup() { calls.append("sessionNotifications") }
    func ensureRemoteCommandsSetup() { calls.append("remoteCommands") }

    // MARK: - PlaybackRoutingControlling

    func ensureColdStartPlayback(reason _: String) { calls.append("ensureColdStart") }

    func restorePlaybackStateIfNeeded(reason _: String) async -> Bool {
        calls.append("restoreState")
        return restoreResult
    }

    func playViaSFB() throws {
        calls.append("playViaSFB")
        if let playViaSFBError { throw playViaSFBError }
    }

    func playDecoded() { calls.append("playDecoded") }

    func reloadCurrentTrackThenReplay() { calls.append("reload") }
}

private struct TransportTestError: Error {}

@MainActor
@Suite(.serialized)
struct PlayerEngineTransportTests {
    private func makeEngine(_ dependencies: RecordingTransportDependencies) -> PlayerEngine {
        PlayerEngine(dependencies: PlayerEngineDependencies(
            audioGraph: dependencies,
            audioSession: dependencies,
            telemetry: dependencies,
            routing: dependencies
        ))
    }

    private func makeTrack() -> Track {
        Track(stableId: "transport-test", title: "transport-test", path: "/tmp/transport-test.flac")
    }

    /// 临时 PCM WAV：不碰音频硬件，只做文件读写（CI 模拟器可用）。
    private func makeAudioFile(frames: AVAudioFrameCount) throws -> AVAudioFile {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tingfi-transport-\(UUID().uuidString).wav")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 44_100.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        // 0 帧：直接返回「只写未落帧」的句柄（length == 0），避免空 WAV 回读的平台差异。
        if frames == 0 {
            return try AVAudioFile(forWriting: url, settings: settings)
        }
        var writer: AVAudioFile? = try AVAudioFile(forWriting: url, settings: settings)
        let processingFormat = try #require(writer?.processingFormat)
        let buffer = try #require(AVAudioPCMBuffer(
            pcmFormat: processingFormat,
            frameCapacity: frames
        ))
        buffer.frameLength = frames
        try writer?.write(from: buffer)
        writer = nil // 关闭写句柄后再回读（AVAudioFile 无显式 close）
        return try AVAudioFile(forReading: url)
    }

    // MARK: - 1/2. 冷启动与「冷启动在途」静默返回

    @Test("无当前曲目：补冷启动装配 + 状态恢复，恢复失败给可见错误")
    func coldStartWithoutTrackRequestsBootstrap() async {
        let deps = RecordingTransportDependencies()
        deps.restoreResult = false
        let engine = makeEngine(deps)

        engine.play()

        // 同一 turn 内：置「在途」标志并起 Task，不重复装配。
        #expect(deps.isColdStartPlayPending)
        #expect(deps.calls.isEmpty)

        try? await Task.sleep(for: .milliseconds(100))

        #expect(deps.calls == ["ensureColdStart", "restoreState"])
        #expect(!deps.isColdStartPlayPending)
        #expect(engine.playbackErrorMessage != nil)
    }

    @Test("冷启动已在途：不重复装配（静默返回）")
    func coldStartInFlightIsSilent() {
        let deps = RecordingTransportDependencies()
        deps.isColdStartPlayPending = true
        let engine = makeEngine(deps)

        engine.play()

        #expect(deps.calls.isEmpty)
        #expect(deps.isColdStartPlayPending)
        #expect(engine.playbackErrorMessage == nil)
    }

    // MARK: - 3. SFB 起播（成功 / 失败回退）

    @Test("SFB 路由：起播成功走 telemetry 出口并置播放态")
    func playViaSFBSucceeds() {
        let deps = RecordingTransportDependencies()
        let engine = makeEngine(deps)
        engine.currentTrack = makeTrack()
        engine.usingSFBEngine = true

        engine.play()

        #expect(deps.calls == [
            "playViaSFB", "startTimer", "historyBegan", "nowPlaying", "widget",
        ])
        #expect(engine.isPlaying)
        #expect(engine.playbackState == .playing)
        #expect(engine.isUsingSFBEngine)
    }

    @Test("SFB 路由：起播失败复位标志并回退到保位重载（不静默哑播）")
    func playViaSFBFailureFallsBackToReload() {
        let deps = RecordingTransportDependencies()
        deps.playViaSFBError = TransportTestError()
        let engine = makeEngine(deps)
        engine.currentTrack = makeTrack()
        engine.usingSFBEngine = true
        let staleFile = try? makeAudioFile(frames: 1000)
        engine.audioFile = staleFile

        engine.play()

        #expect(deps.calls == ["playViaSFB", "stopTimer", "reload"])
        #expect(!engine.isUsingSFBEngine)
        #expect(engine.isPlaying == false)
        #expect(engine.playbackState == .paused)
        #expect(engine.audioFile == nil, "必须丢弃上一首残留文件，强制重载")
    }

    // MARK: - 4. 解码路由

    @Test("解码路由动作：转交 playDecoded 出口")
    func playDecodedRoutesToDecodedPlayback() {
        let deps = RecordingTransportDependencies()
        let engine = makeEngine(deps)
        engine.currentTrack = makeTrack()

        // decodedSource 是 actor（需要真实解码器），测试里无法构造；
        // 快照 → .playDecoded 的映射由 PlaybackTransportPlannerTests 锁定，
        // 这里直接驱动执行层，确认动作落到解码出口。
        engine.perform(.playDecoded)

        #expect(deps.calls == ["playDecoded"])
    }

    // MARK: - 5. audioFile 缺失：保位重载

    @Test("有曲目但 audioFile 为空：走保位重载")
    func missingAudioFileReloads() {
        let deps = RecordingTransportDependencies()
        let engine = makeEngine(deps)
        engine.currentTrack = makeTrack()
        engine.audioFile = nil

        engine.play()

        #expect(deps.calls == ["reload"])
        #expect(engine.isPlaying == false)
    }

    // MARK: - 6. 载入中：拒绝

    @Test("载入中：拒绝起播（不碰会话 / 不排段）")
    func loadingTrackIsRejected() throws {
        let deps = RecordingTransportDependencies()
        let engine = makeEngine(deps)
        engine.currentTrack = makeTrack()
        engine.audioFile = try makeAudioFile(frames: 44_100)
        engine.isLoadingTrack = true

        engine.play()

        #expect(deps.calls.isEmpty)
        #expect(engine.isPlaying == false)
    }

    // MARK: - 7. 暂停恢复

    @Test("暂停恢复：按 playbackTime 重排段并接续播放态")
    func resumeFromPauseSchedulesFromStoredPosition() throws {
        let deps = RecordingTransportDependencies()
        let engine = makeEngine(deps)
        engine.currentTrack = makeTrack()
        engine.audioFile = try makeAudioFile(frames: 88_200)
        engine.playbackState = .paused
        engine.playbackTime = 10

        engine.play()

        #expect(deps.calls == [
            "ensureEngine", "ensureSession", "activateSession", "stopDecks",
            "startEngine", "scheduleSegment", "playNode", "startTimer",
            "historyBegan", "stopSilent", "endBackground", "startBackground",
            "nowPlaying", "widget", "preloadNext",
        ])
        #expect(deps.scheduledFrames == [441_000])
        #expect(engine.seekTimeOffset == 10)
        #expect(engine.isPlaying)
        #expect(engine.playbackState == .playing)
    }

    // MARK: - 8. 从头起播

    @Test("从头起播：playbackTime <= 1 时排 0 帧并从 0 开始")
    func startFreshBeginsAtZero() throws {
        let deps = RecordingTransportDependencies()
        let engine = makeEngine(deps)
        engine.currentTrack = makeTrack()
        engine.audioFile = try makeAudioFile(frames: 44_100)
        engine.playbackTime = 0

        engine.play()

        #expect(deps.scheduledFrames == [0])
        #expect(deps.calls.contains("sessionNotifications"))
        #expect(deps.calls.contains("remoteCommands"))
        #expect(deps.calls.contains("preloadNext"))
        #expect(engine.playbackTime == 0)
        #expect(engine.isPlaying)
        #expect(engine.playbackState == .playing)
    }

    @Test("中途起播：playbackTime > 1 时保留当前位置排段")
    func startFreshKeepsCurrentPosition() throws {
        let deps = RecordingTransportDependencies()
        let engine = makeEngine(deps)
        engine.currentTrack = makeTrack()
        engine.audioFile = try makeAudioFile(frames: 441_000)
        engine.playbackTime = 5

        engine.play()

        #expect(deps.scheduledFrames == [220_500])
        #expect(engine.seekTimeOffset == 5)
        #expect(engine.playbackTime == 5)
        #expect(engine.isPlaying)
    }

    // MARK: - 9. 无效长度

    @Test("帧数为 0：报无效长度，不排段、不改播放态")
    func zeroLengthFileIsRejected() throws {
        let deps = RecordingTransportDependencies()
        let engine = makeEngine(deps)
        engine.currentTrack = makeTrack()
        engine.audioFile = try makeAudioFile(frames: 0)

        engine.play()

        #expect(deps.calls == [
            "ensureEngine", "ensureSession", "activateSession", "stopDecks",
        ])
        #expect(!deps.calls.contains("scheduleSegment"))
        #expect(engine.isPlaying == false)
        #expect(engine.playbackState == .stopped)
    }
}
