//
//  TingFiApp.swift
//  TingFi
//
//  Created by CLQ on 28/08/2025.
//

import AVFoundation
import Intents
import SwiftUI

class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handle intent: INIntent, completionHandler: @escaping (INIntentResponse) -> Void) {
        if let playMediaIntent = intent as? INPlayMediaIntent {
            Task { @MainActor in
                await AppCoordinator.shared.handleSiriPlaybackIntent(playMediaIntent, completion: completionHandler)
            }
        } else if let addMediaIntent = intent as? INAddMediaIntent {
            Task { @MainActor in
                await AppCoordinator.shared.handleSiriAddMediaIntent(addMediaIntent, completion: completionHandler)
            }
        } else {
            completionHandler(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
        }
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // 🫥 隐藏布局 v2.1「启动早期抢占一轮」——**必须是本函数首句**：
        // 这是 App 最早的可执行点（早于 `AppCoordinator` / `AppServices` / 各视图 singleton 的
        // 构造，也就早于 `ArtworkManager` 等组件建出 `.qqplayer/artwork` … 隐藏目标目录）。
        // 同步调用是刻意的：异步会与紧随其后的组件构造竞争，「早于组件」就不再成立。
        // 本轮**不置完成门**（启动未走完：v1 之后还会建 `Documents/{Music,Lyrics,Artwork,Logs}`），
        // 收尾与置门在 `AppCoordinator.initialize()`。详见迁移器文件头「启动时机不变量」。
        #if os(iOS)
            _ = LibraryLayoutMigrationV2Migrator.shared.runStartupPrepass()
        #endif
        // 先把本 App 解析出的 UI 语言写进 App Group（Siri 扩展的读点见
        // DisplayScriptLanguageOverride），再建 Siri 词表/上下文。
        recordResolvedDisplayLanguage()
        // Set up Siri vocabulary and media context
        setupSiriIntegration()
        return true
    }

    /// 记录 App 已解析的 UI 语言到 App Group，供 Siri 扩展与 App 用同一门语言
    /// 判定显示字形（扩展包无本地化资源，读不到 per-app 语言）。
    /// **每次启动覆盖写**：per-app 语言变化会重启 App，启动时读到的即最新值。
    private func recordResolvedDisplayLanguage() {
        guard let defaults = DisplayScriptLanguageOverride.sharedDefaults else { return }
        // App 有 5 语本地化，preferredLocalizations 非空；万一为空则写空串 →
        // 扩展侧视为非法值，回退系统语言。
        let resolved = Bundle.main.preferredLocalizations.first ?? ""
        DisplayScriptLanguageOverride.write(resolvedLanguage: resolved, to: defaults)
    }

    private func setupSiriIntegration() {
        // INVocabulary 需要 com.apple.developer.siri entitlement。无该 entitlement
        // 的进程（模拟器、CI 无签名构建 CODE_SIGNING_ALLOWED=NO）调用
        // INVocabulary.shared() 会抛 NSInternalInconsistencyException 直接崩溃
        // （dispatch_once 块内异常无法被 @try/@catch 捕获）。xcodebuild test 环境
        // 与模拟器直接跳过（iOS 无公开 API 校验自身 entitlement，SecTask 系 macOS
        // 专有；真机付费签名构建 entitlement 生效，不受影响）。
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }
        #if !targetEnvironment(simulator)

            // Donate vocabulary on every OS version: Siri keeps routing by-name
            // media requests through the legacy SiriKit extension even on iOS 27
            // with assistant schemas registered, so the old recognizer still
            // needs playlist/artist names.
            DispatchQueue.global(qos: .userInitiated).async {
                // Set up vocabulary for playlists, artists, and albums
                Task { @MainActor in
                    do {
                        // Playlist vocabulary
                        let playlists = try AppCoordinator.shared.databaseManager.getAllPlaylists()
                        var playlistVocabulary = playlists.map { $0.title }

                        // Add French playlist generic terms to help recognition
                        playlistVocabulary.append(contentsOf: [
                            "ma playlist", "ma liste de lecture", "mes playlists",
                            "liste de lecture", "playlist", "playlists",
                            "Liked Songs", "Favorites", "Favourites", "Favoris",
                        ])

                        let playlistNames = NSOrderedSet(array: playlistVocabulary)
                        INVocabulary.shared().setVocabularyStrings(playlistNames, of: .mediaPlaylistTitle)
                        AppLog.info(.general, "✅ Set up vocabulary for \(playlistNames.count) playlist terms")

                    } catch {
                        AppLog.error(.general, "❌ Failed to set up vocabulary: \\(error)")
                    }
                }

                // Create media user context
                let context = INMediaUserContext()
                Task { @MainActor in
                    do {
                        let trackCount = try AppCoordinator.shared.databaseManager.getAllTracks().count
                        context.numberOfLibraryItems = trackCount
                        context.subscriptionStatus = .notSubscribed // Since this is a local music app
                        context.becomeCurrent()
                    } catch {
                        AppLog.error(.general, "❌ Failed to set up media context: \\(error)")
                    }
                }
            }
        #endif
    }
}

@main
struct TingFiApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var appCoordinator = AppCoordinator.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // 更名一次性迁移：旧前缀 qqplayer. / QQPlayer. → tingfi.（必须早于下面任何设置读取）
        UserDefaultsKeyMigrator.migrateIfNeeded()
        // 「封面毛玻璃背景」默认开：未写过该键的用户读到 true（两端同一份默认值）
        PlayerGlassBackground.registerDefaults()
        // 跨端续播默认开（2026-11-25）：老用户显式落盘的「关」一次性翻成「开」
        DeleteSettings.migratePlaybackPositionDefaultOnIfNeeded()

        // 小组件播控（上一首/播放暂停/下一首）：handler 与 App Intents 可用性无关，
        // 部署下限（iOS 18.5）起点击即生效；AudioPlaybackIntent 让 Intent 在 App 进程
        // 后台执行（不弹 UI、不切前台，App 未运行则由系统后台拉起）。
        let intentPlayback = IntentPlaybackService()
        WidgetPlaybackCommandCenter.shared.handler = { action in
            await intentPlayback.performWidgetPlayback(action)
        }

        if #available(iOS 26.0, *) {
            AppIntentsDependencies.register(playback: intentPlayback)
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(AppCoordinator.shared)
                // 视图层 App 级对象的**唯一装配点**（组合根，2026-09-19「下降预算」批 2）。
                // 纪律：视图层不得直连 `.shared`（棘轮 `ViewSharedSingletonContractTests`）；
                // 需要这些对象的视图一律 `@Environment(T.self)` 从这里继承。新增一个对象 = 在此登记一行。
                .environment(IOSPassiveSyncCenter.shared)
                // 装配自检事实 store（批 6-8）：迁 `@Observable` ⇒ `SyncSettingsView` 改环境注入
                .environment(SyncWiringFactsStore.shared)
                .environment(PlaylistCoverLoadFailuresStore.shared)
                .environment(LyricOffsetStore.shared)
                .environment(EQManager.shared)
                // ReplayGain（音量归一化）：设置页 / 播放增益的唯一运行时状态源
                .environment(ReplayGainManager.shared)
                .environment(ReplayGainAnalysisQueue.shared)
                // 曲库索引器（批 6-2）：ContentView / LibraryView 读 isIndexing 按属性追踪
                .environment(LibraryIndexer.shared)
                // App 级无状态入口容器（方案 A；批 4 起 iOS 侧视图也用 `@Environment(AppServices.self)` 取
                // HybridMusicAPIService / LocalDeviceNameStore / LyricsSearchProvider / …）。
                // ⚠️ 漏了这一行的后果：视图 `@Environment(AppServices.self)` 在**运行时**致命错
                // （编译期与单测都发现不了），`SyncSettingsView.onAppear` 这种必读点会一进页就崩。
                .environment(AppServices.live)
                // 播放引擎（批 6-6）：视图按属性追踪驱动重绘（播放状态 / 队列 / 进度）
                .environment(PlayerEngine.shared)
                // 跟唱控制器（批 6-7）：歌词页 / 控制条按属性追踪跟唱态与速度
                .environment(KaraokeController.shared)
                // 曲目行滑动操作反馈中心（2026-10-12）：轻震 + 顶部提示条的唯一入口。
                // 顶部提示条的**唯一呈现点**在根挂一次（actionFeedbackToast()），
                // 三处滑动消费点只调 didPlayNext() / didAddToQueue()。
                // ⚠️ 顺序不变量：actionFeedbackToast() 的修饰器消费 @Environment(ActionFeedbackCenter.self)，
                // 必须排在该 .environment **之内**（链条更早）—— SwiftUI 里外层 modifier 读不到内层 .environment
                // （.environment(X) 只对更早 apply 的内层视图生效），排到外面会在 App 启动时致命错
                // （No Observable object of type ActionFeedbackCenter found）。勿再调回（2026-10-12 CI 启动崩溃根因）。
                .actionFeedbackToast()
                .environment(ActionFeedbackCenter.shared)
                .task {
                    DatabaseSuspensionCoordinator.shared.start()
                    await appCoordinator.initialize()
                    #if canImport(MediaIntents)
                        if #available(iOS 27.0, *) {
                            SpotlightLibraryIndexer.shared.activate()
                        }
                    #endif
                }
                .onReceive(NotificationCenter.default.publisher(for: UIScene.didEnterBackgroundNotification)) { _ in
                    handleDidEnterBackground()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIScene.willEnterForegroundNotification)) { _ in
                    handleWillEnterForeground()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)) { _ in
                    handleWillResignActive()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { notification in
                    // iOS 26 已知问题：CarPlay 场景连接/断开等 scene 切换后，主窗口
                    // 的 safe area insets 可能不刷新（需旋转或后台切换才恢复），导致
                    // safeAreaInset(edge: .bottom) 内容（迷你播放条）残留在错误 y 位置
                    // （如屏幕中部）。延迟强制主窗口重新布局以纠正几何。
                    // 仅处理 UIWindowScene（排除 CarPlay 模板场景自身）。
                    guard notification.object is UIWindowScene else { return }
                    refreshLayoutAfterSceneChange()
                }
                .onReceive(NotificationCenter.default.publisher(for: .carPlaySceneDidDisconnect)) { _ in
                    // CarPlay 断开但手机场景未重新激活时（didActivate 可能不触发）的兜底
                    refreshLayoutAfterSceneChange()
                }
                .onOpenURL { url in
                    handleOpenURL(url)
                }
                // 局域网同步（M6·T4）：Mac 是唯一发起方，本端只在前台保持回连
                // 并应答/接收（App 级被动同步中心，与扫码流程无关）。
                .onChange(of: scenePhase) { _, phase in
                    handleScenePhase(phase)
                }
                .onContinueUserActivity("com.daxmate.qqplayer.play") { userActivity in
                    handleSiriIntent(userActivity)
                }
        }
    }

    /// iOS 26 scene 切换后 safe-area 不刷新的 workaround：延迟强制主窗口重新布局。
    /// CarPlay 连接/断开会触发 scene 激活状态变化，SwiftUI 的 safeAreaInset 内容
    /// （迷你播放条）可能因此残留在错误位置（如屏幕中部）。等 scene 几何稳定后
    /// 强制 layout 一次即可纠正；幂等、无动画副作用。
    @MainActor
    private func refreshLayoutAfterSceneChange() {
        Task { @MainActor in
            // 等 scene 激活完成、窗口几何/safe area 最终确定后再刷（实测即时刷会过早）
            try? await Task.sleep(nanoseconds: 300_000_000) // 0.3s
            guard !Task.isCancelled else { return }
            AppLog.info(.general, "🔄 Scene change detected - forcing main window layout refresh (safe-area workaround)")
            for scene in UIApplication.shared.connectedScenes {
                guard let windowScene = scene as? UIWindowScene,
                      windowScene.activationState == .foregroundActive else { continue }
                for window in windowScene.windows {
                    window.setNeedsLayout()
                    window.layoutIfNeeded()
                    window.rootViewController?.view.setNeedsLayout()
                    window.rootViewController?.view.layoutIfNeeded()
                }
            }
        }
    }

    /// 局域网同步被动端跟随 App 前后台：前台回连、后台断开（唯一生命周期入口，
    /// 不依赖扫码流程）。
    private func handleScenePhase(_ phase: ScenePhase) {
        MemoryDiagnostics.log("scenePhase: \(String(describing: phase))")
        // 映射到被动同步中心的回前台决策（bg→fg 立即补试 / inactive→fg 去抖；
        // 逻辑抽在 IOSPassiveForegroundGate，不塞在这一层）。
        let gatePhase: IOSPassiveForegroundGate.Phase
        switch phase {
        case .active:
            gatePhase = .active
        case .background:
            gatePhase = .background
        case .inactive:
            gatePhase = .inactive
        @unknown default:
            return
        }
        IOSPassiveSyncCenter.shared.handleScenePhase(gatePhase)
    }

    private func handleDidEnterBackground() {
        AppLog.info(.general, "🔍 DIAGNOSTIC - backgroundTimeRemaining: \(UIApplication.shared.backgroundTimeRemaining)")

        // Configure audio for background playback - critical for SFBAudioEngine stability
        Task { @MainActor in
            // Don't touch audio session if interrupted by alarm/call
            guard !PlayerEngine.shared.isAudioSessionInterrupted else {
                AppLog.info(.general, "🎧 Audio session interrupted - skipping background optimization")
                return
            }

            // Optimize SFBAudioEngine for lock screen stability.
            // Only when SFB is actually in use - on CarPlay / native playback,
            // reconfiguring the session here stops AVAudioEngine mid-playback.
            if PlayerEngine.shared.isPlaying && PlayerEngine.shared.isUsingSFBEngine {
                await optimizeSFBAudioForBackground()
            }

            // Stop ALL high-frequency UI timers when backgrounded to prevent
            // SwiftUI redraws from spiking CPU and triggering the iOS watchdog kill.
            PlayerEngine.shared.suspendUITimersForBackground()
        }
    }

    private func handleWillEnterForeground() {
        // Restart timers when foregrounding
        Task { @MainActor in
            // Restore audio configuration and all UI timers
            if PlayerEngine.shared.isPlaying && PlayerEngine.shared.isUsingSFBEngine {
                await optimizeSFBAudioForForeground()
            }
            PlayerEngine.shared.resumeUITimersForForeground()

            // Check for new shared files and refresh library
            await LibraryIndexer.shared.copyFilesFromSharedContainer()

            // Only auto-scan if it's been a long time since last scan
            // 2026-09-23（Task D）：决策收口到 `LibraryScanGate`（与 `AppCoordinator.initialize`
            // 同一实现、同一文案）——「曲库为空 ⇒ 无条件扫」在这里同样生效（回前台也补扫）。
            if !LibraryIndexer.shared.isIndexing {
                let settings = DeleteSettings.load()
                let decision = LibraryScanGate.decision(
                    lastScanDate: settings.lastLibraryScanDate,
                    trackCount: libraryTrackCountForScanDecision(),
                    now: Date()
                )
                LibraryScanGate.log(decision)
                if decision.shouldScan {
                    AppLog.info(.general, "🔄 Foreground: Starting library scan (been a while since last scan)")
                    LibraryIndexer.shared.start()
                } else {
                    AppLog.warn(.general, "⏭️ Foreground: Skipping auto-scan (use manual sync button)")
                }
            }
        }
    }

    /// 曲库行数（`track` 计数）——决策输入的唯一取数点；读失败返回哨兵
    /// `LibraryScanGate.unknownTrackCount`（**不**折成 0，避免把「读不到」当「空库」）。
    private func libraryTrackCountForScanDecision() -> Int {
        (try? DatabaseManager.shared.getTrackCount()) ?? LibraryScanGate.unknownTrackCount
    }

    private func handleWillResignActive() {
        guard PlayerEngine.shared.isPlaying else {
            releaseAudioSessionIfIdle()
            AppLog.info(.general, "🎧 TingFi is not playing - leaving audio focus with the current app")
            return
        }

        // Don't re-grab the audio session if we're being interrupted by an alarm or call
        guard !PlayerEngine.shared.isAudioSessionInterrupted else {
            AppLog.info(.general, "🎧 Audio session interrupted (alarm/call) - skipping session keepalive")
            return
        }

        // Re-assert the session as we background. Do NOT call setCategory here:
        // changing category/options on a live session forces an audio hardware
        // reconfiguration that stops AVAudioEngine mid-playback (CarPlay pauses
        // every time the phone locks).
        do {
            try AVAudioSession.sharedInstance().setActive(true, options: [])
            AppLog.info(.general, "🎧 Session keepalive on resign active - success")
        } catch {
            AppLog.error(.general, "❌ Session keepalive fail: \(error)")
        }
    }

    private func releaseAudioSessionIfIdle() {
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            AppLog.info(.general, "ℹ️ Audio session was already inactive or could not be released: \(error)")
        }
    }

    private func handleOpenURL(_ url: URL) {
        AppLog.info(.general, "🔗 Received URL: \(url.absoluteString)")

        guard url.scheme == "tingfi" else {
            AppLog.error(.general, "❌ Unknown URL scheme: \(url.scheme ?? "nil")")
            return
        }

        Task { @MainActor in
            switch url.host {
            case "refresh":
                AppLog.info(.general, "📁 URL triggered library refresh - this is a manual refresh so always scan")
                await LibraryIndexer.shared.copyFilesFromSharedContainer()
                if !LibraryIndexer.shared.isIndexing {
                    LibraryIndexer.shared.start()
                }

            case "playlist":
                // Extract playlist ID from path
                let playlistId = url.pathComponents.dropFirst().joined(separator: "/")
                AppLog.info(.general, "📋 Widget: Opening playlist - \(playlistId)")

                // Navigate to playlist
                if let playlistIdInt = Int64(playlistId) {
                    do {
                        let playlists = try appCoordinator.databaseManager.getAllPlaylists()
                        if let playlist = playlists.first(where: { $0.id == playlistIdInt }) {
                            // Post notification to navigate to playlist
                            NotificationCenter.default.post(
                                name: .navigateToPlaylist,
                                object: nil,
                                userInfo: ["playlistId": playlistIdInt]
                            )
                            AppLog.info(.general, "✅ Widget: Navigating to playlist \(playlist.title)")
                        }
                    } catch {
                        AppLog.error(.general, "❌ Widget: Failed to find playlist: \(error)")
                    }
                }

            default:
                AppLog.warn(.general, "⚠️ Unknown URL host: \(url.host ?? "nil")")
            }
        }
    }

    private func handleSiriIntent(_ userActivity: NSUserActivity) {
        AppLog.info(.general, "🎤 Received Siri intent: \(userActivity.activityType)")
        Task { @MainActor in
            await appCoordinator.handleSiriPlayIntent(userActivity: userActivity)
        }
    }

    // MARK: - SFBAudioEngine Background Optimization

    private func optimizeSFBAudioForBackground() async {
        AppLog.info(.general, "🔒 Optimizing SFBAudioEngine for background/lock screen")

        // Increase buffer size significantly for background stability.
        // Do NOT call setCategory here - changing category/options on a live
        // session forces a hardware reconfiguration that stops playback.
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setPreferredIOBufferDuration(0.100) // 100ms buffer for lock screen
            AppLog.info(.general, "✅ Increased buffer to 100ms for lock screen stability")
        } catch {
            AppLog.warn(.general, "⚠️ Failed to increase buffer for background: \(error)")
        }
    }

    private func optimizeSFBAudioForForeground() async {
        AppLog.info(.general, "🔓 Restoring SFBAudioEngine for foreground")

        // Restore normal buffer size.
        // Do NOT call setCategory here - changing category/options on a live
        // session forces a hardware reconfiguration that stops playback.
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setPreferredIOBufferDuration(0.040) // Back to 40ms
            AppLog.info(.general, "✅ Restored buffer to 40ms for foreground")
        } catch {
            AppLog.warn(.general, "⚠️ Failed to restore buffer for foreground: \(error)")
        }
    }
}
