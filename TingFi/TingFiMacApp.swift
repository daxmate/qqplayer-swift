//  TingFiMacApp.swift
//  TingFi
//
//  macOS app entry point (TingFiMac target only). The iOS app uses
//  TingFiApp.swift as its @main; this file must stay out of the iOS
//  TingFi target to avoid duplicate @main declarations.
//
import AppKit
import SwiftUI

/// Mac 主窗尺寸的唯一事实源（**只此一处**）。
///
/// 为什么集中：最小尺寸原先散在三处且互相打架 —— `MacLibraryView` 要 1000×640、
/// `MacLibraryAccessGate` 外层却给整窗 760×520，而 scene 上既无 `.windowResizability`
/// 也无 `.defaultSize`。外层 flexible frame 把窗口最小尺寸压到 760，内层三栏溢出后被
/// 窗口裁掉（左栏标签、右栏播放器控制条被切）——「设了 1000 却不生效」的形态。
enum MacMainWindowMetrics {
    /// 已授权的最小内容尺寸（默认三栏 = 侧栏 180 + 内容 320 + 右栏播放区，
    /// 播放页要放得下封面/控制条、toolbar 也不能开始挤叠）。
    /// 底部条模式（两栏）本身 900 就够，但两种版式**共用**一个最小尺寸 ——
    /// 否则「两栏缩到 900 再切回三栏」会被系统按新最小值强制放大，
    /// 正是 MacMainWindowFrameWatch 记录的那类窗口帧跳动。
    static let minWidth: CGFloat = 1100
    static let minHeight: CGFloat = 720
    /// 首次启动（无历史 frame）时的窗口尺寸：比最小尺寸留出余量。
    static let defaultWidth: CGFloat = 1280
    static let defaultHeight: CGFloat = 800
    /// 未授权引导页的最小尺寸：只有单列内容，不需要按三栏宽度占屏。
    static let setupMinWidth: CGFloat = 820
    static let setupMinHeight: CGFloat = 560
}

/// 迷你模式点 Dock 图标 → 回主窗（收起迷你窗/歌词窗；主窗态下幂等无副作用）。
@MainActor
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // 启动兜底：AppKit 会按上次保存的 frame 恢复窗口，历史上被拖到过小的用户会
        // 一直「继承」那个小窗；`.windowResizability(.contentMinSize)` 只约束之后的
        // 拖拽，管不到已恢复的 frame，所以这里主动撑一次。
        Self.clampLaunchMainWindowIfNeeded()

        // 主窗帧变化诊断（只读观察器，全生命周期只注册一次）：复现「关掉设置窗后主窗上跳」时，
        // 由它把携带调用栈的那一行打进日志 —— 谁 post 的通知一目了然（详见 MacMainWindowFrameWatch）。
        MacMainWindowFrameWatch.shared.start()
        // 更新：启动后延迟约 5s 静默检查（24h 一次；失败只记日志，不打扰用户）
        MacUpdateController.shared.scheduleAutomaticCheckIfNeeded()

        // 启动瞬间 SwiftUI 常常还没把主窗建出来（WindowGroup 异步装配），直接取窗口会落空；
        // 所以主路径是「窗口成为 key」时再兜一次 —— 幂等：尺寸够大就直接返回。
        NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                MacAppDelegate.clampMainWindowIfNeeded(window)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        DesktopWindowsManager.shared.showMainWindow()
        return true
    }

    /// 启动时的主窗兜底：此刻视图侧探针可能还没登记（主窗内容树异步装配）
    /// → 走与运行期**同一个解析入口**（登记 → identifier → canBecomeMain 兜底，兜底会打日志）。
    /// 迷你窗 / 歌词窗 / 桌面浮窗都是 `NSPanel`，天然排除。
    private static func clampLaunchMainWindowIfNeeded() {
        guard let hit = MacMainWindowResolver.resolve(
            registered: DesktopWindowsManager.shared.registeredMainWindow
        ) else { return }
        clampToMinimumSize(hit.window)
    }

    /// became-key 路径：只认**登记过的主窗**（弱引用 / identifier），不看窗口标题。
    /// 不能退化到 `canBecomeMain` —— 设置窗也是普通窗口、也能成为 key，
    /// 退化会把它撑到三栏主界面的最小尺寸。
    private static func clampMainWindowIfNeeded(_ window: NSWindow) {
        guard MacMainWindowResolver.isMainWindow(
            window,
            registered: DesktopWindowsManager.shared.registeredMainWindow
        ) else { return }
        clampToMinimumSize(window)
    }

    /// 只放大不缩小：内容小于 `MacMainWindowMetrics.minWidth/minHeight` 时撑到最小尺寸；
    /// 已够大直接返回（重复触发无副作用）。
    private static func clampToMinimumSize(_ window: NSWindow) {
        let minContentSize = NSSize(
            width: MacMainWindowMetrics.minWidth,
            height: MacMainWindowMetrics.minHeight
        )
        let contentRect = window.contentRect(forFrameRect: window.frame)
        guard contentRect.width < minContentSize.width || contentRect.height < minContentSize.height else {
            return
        }

        let targetContentSize = NSSize(
            width: max(contentRect.width, minContentSize.width),
            height: max(contentRect.height, minContentSize.height)
        )
        var targetFrame = window.frameRect(forContentRect: NSRect(origin: .zero, size: targetContentSize))
        // 锚点：保持左上角不动（标题栏位置不跳），只向右下扩。
        targetFrame.origin.x = window.frame.minX
        targetFrame.origin.y = window.frame.maxY - targetFrame.height
        window.setFrame(targetFrame, display: true)
    }
}

@main
struct TingFiMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
    @State private var deleteSettings = DeleteSettings.load()
    /// 动作条按钮外观（图标 / 文字 / 图标+文字）。主窗与设置窗两个场景根各注入一次，
    /// 设置页 Picker 改它 → 已打开的主窗立即重绘（同一实例、@Observable 追踪）。
    @State private var actionButtonStyle = ActionButtonStyleStore()
    /// 文件菜单「导出曲库备份…」的进行中状态（菜单项据 isExporting 禁用并换文案）。
    @State private var libraryBackupController = MacLibraryBackupController()
    /// 侧栏当前选中的自建歌单镜像（「文件 → 导出当前歌单为 M3U…」据此置灰）。
    @State private var librarySelection = MacLibrarySelectionStore()
    /// 语言选择（设置 → 外观 → 语言）：变化时主窗内容重建、菜单文案随 body 重算
    @AppStorage(AppLanguage.storageKey) private var appLanguageRaw = ""
    /// 语言切换用的视图标识（空字符串 = 跟随系统）
    private var appLanguageIdentity: String {
        appLanguageRaw.isEmpty ? "system" : appLanguageRaw
    }

    /// 打开设置场景的唯一支持入口（macOS 14+）：字符串 selector showSettingsWindow:
    /// 在 macOS 26 实测静默失效，仓库契约测试明令禁止（MacSettingsSearchContractTests）。
    @Environment(\.openSettings) private var openSettings

    /// 「静音」菜单项的勾选状态 ⇄ 引擎：勾选即静音，动作走与播放条/快捷键同一个 toggleMute 入口。
    /// 「播放顺序」子菜单的勾选状态 ⇄ 引擎：四态互斥，只由当前计算出的模式决定。
    /// 取消勾选不切走（总有一态生效），所以 set 里只在 isOn == true 时应用。
    @MainActor
    private static func orderBinding(_ mode: PlaybackOrderMode) -> Binding<Bool> {
        Binding(
            get: { PlayerEngine.shared.playbackOrderMode == mode },
            set: { isOn in
                guard isOn, PlayerEngine.shared.playbackOrderMode != mode else { return }
                PlayerEngine.shared.applyPlaybackOrderMode(mode)
            }
        )
    }

    /// 播放顺序四态的菜单文案：复用设置/播放条同一批本地化 key，不新造文案。
    @MainActor
    private static func playOrderLabel(_ mode: PlaybackOrderMode) -> String {
        switch mode {
        case .sequential: return Localized.playOrderSequential
        case .shuffle: return Localized.playOrderShuffle
        case .repeatAll: return Localized.playOrderRepeatAll
        case .repeatOne: return Localized.playOrderRepeatOne
        }
    }

    @MainActor
    private static var muteBinding: Binding<Bool> {
        Binding(
            get: { PlayerEngine.shared.isMuted },
            set: { isMuted in
                guard isMuted != PlayerEngine.shared.isMuted else { return }
                PlayerEngine.shared.toggleMute()
            }
        )
    }

    init() {
        // 更名一次性迁移：旧前缀 qqplayer. / QQPlayer. → tingfi.（必须早于下面任何设置读取）
        UserDefaultsKeyMigrator.migrateIfNeeded()
        // 「封面毛玻璃背景」默认开：未写过该键的用户读到 true（两端同一份默认值）
        PlayerGlassBackground.registerDefaults()
        // 跨端续播默认开（2026-11-25）：老用户显式落盘的「关」一次性翻成「开」
        DeleteSettings.migratePlaybackPositionDefaultOnIfNeeded()
        // 诊断基建：stderr + stdout 重定向落盘（print 走 stdout，Swift fatal 走 stderr），
        // 运行时报错/业务日志可离线读取（~/Library/Logs/TingFiMac/{stdout,stderr}.log）
        MacScanLogger.redirectStderr()
        MacScanLogger.redirectStdout()
        // 2026-10-10：macOS App 数据一次性迁出 ~/Documents → Application Support/TingFiMac。
        // **必须早于任何按旧 Documents 位置初始化的数据层**（ArtworkManager / StateManager /
        // 歌词缓存等；此刻各视图 singleton / AppServices 尚未构造）。
        // 只搬不删、冲突不覆盖、失败保留源下次重试；完成门置位后幂等跳过。
        // 放在 init 里「redirect 之后的第一件事」，早于本 init 里其余所有初始化。
        MacDocumentsStorageRelocation.run(
            dryRun: MacDocumentsStorageRelocation.dryRunRequested()
        )
        // 退出兑底保存：播放状态周期 30s 落盘一次，⌘Q 距上次保存不足 30s 会丢
        // 断点进度（web 版"页面关闭兑底"对齐，D 组恢复播放）——willTerminate 同步存一次。
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { _ in
            // willTerminate 在主线程回调且必须同步写完（Task 异步可能来不及落盘）
            MainActor.assumeIsolated {
                PlayerEngine.shared.savePlayerState()
                // MAS 批 2B：退出时释放曲库根安全作用域（书签保留，下次启动再恢复）。
                MacLibraryRootAccess.shared.releaseAccess()
            }
        }
        // D 组键盘快捷键（web shortcuts.ts 对齐）：App 内全局监听，启动即装。
        MacKeyboardShortcuts.install()
        // E3 桌面浮窗：监听设置变化并恢复上次显隐状态（默认关不弹；开启过则重启恢复）。
        DesktopWindowsManager.shared.start()
        // 曲库唯一地址（用户 2026-09-28 拍板）：启动时先确保曲库根存在。**必须早于
        // `SyncHostCenter.start()`** —— 监听一开就可能接会话，晚了的第一条连接会走
        // `handleSessionPhase(.ready)` → `MacSyncLibraryHost.attach` →
        // `SyncLocalLibraryProvider.attach` 首行 `fileExists(libraryRoot)` 判假 ⇒ 不接线
        // ⇒ `activeSession` 恒 nil ⇒ UI「设备在线，但同步面板报尚未连接」。
        // 放在这里（App init）而不是 `AppCoordinator.initialize()`：后者是 async、晚于本处，
        // 赶不上启动即监听的首条连接。
        // MAS 批 2B（2026-10-29）：沙盒下容器外曲库根默认不可读，必须先解析
        // security-scoped 书签开启作用域，再 ensureRootExists（否则 createDirectory 必失败，
        // 且后续扫描把「无权限」当「空库」）。状态由 `MacLibraryRootAccess` 唯一维护，
        // 门视图 `MacLibraryAccessGate` 读同一份。
        MacLibraryRootAccess.shared.refreshState()
        MacLibraryRoot.ensureRootExists()
        // M6 T1：局域网同步 Host 常驻监听——App 启动即开始（设置页只做控制面，
        // 生命周期归 SyncHostCenter）。“允许局域网设备连接”关掉时不启动。
        MainActor.assumeIsolated {
            SyncHostCenter.shared.start()
        }
    }

    var body: some Scene {
        WindowGroup {
            // MAS 批 2B：未授权曲库根时整窗换成授权引导（不进空库主页）。
            // 强调色：`AccentInjector` 在被观察的 body 内求值注入 `.tint` 与
            // `\.appAccentColor`（旧写法在 App body 里读静态值，换色后不重新求值 ——
            // 是「只有部分 UI 变色」的根因，2026-11-13 修复）。
            AccentInjector {
                MacLibraryAccessGate {
                    MacLibraryView(librarySelection: librarySelection)
                        // 语言热切换：重建主窗内容 + 同步日期/数字 Locale（播放态在 PlayerEngine 单例，不受影响）
                        .id(appLanguageIdentity)
                        .environment(\.locale, AppLanguage.locale(forStoredCode: appLanguageRaw))
                }
            }
            // 主窗身份登记：把所在 NSWindow 交给 DesktopWindowsManager（弱引用 + 稳定 identifier）。
            // 窗口标题随产品显示名变（2026-11-24 改「婷听 / TingFi」），不再参与主窗查找。
            .background { MacMainWindowRegistration() }
            // 工具栏背景跟随整窗玻璃（唯一落点仍在这里，只是值由条件给出）：
            //   玻璃生效 → .hidden：窗底模糊封面一直铺到标题栏背后（整窗一块）；
            //   否则     → .visible：macOS 26 (Tahoe) 上 unified 工具栏默认透明，sidebar
            //              内容会延伸到标题栏区域、第一行与交通灯重叠 —— 改前正靠这条
            //              不透明背景压住，关玻璃时必须原样保留。
            // 「玻璃是否生效」由 MacLibraryView 判定（只有它知道有没有封面）后上送，
            // 见 MacWindowGlassChromeState。
            .modifier(MacWindowChromeToolbarBackground())
            // 整窗玻璃的生效判定结果（判定点唯一：MacLibraryView；这里只是装配点）
            .environment(MacWindowGlassChromeState.shared)
            // 视图层单例收口（「下降预算」批 3a）：App 级叶子 store 的**唯一装配点**。
            // 纪律：视图层不得直连 `.shared`（棘轮 `ViewSharedSingletonContractTests`）；
            // 新增一个对象 = 在此与 `Settings` 根各登记一行。
            .environment(MacSearchAnythingState.shared)
            // 「显示」菜单的侧栏 / 播放条开关（菜单与主窗共用的唯一状态源）
            .environment(MacViewMenuState.shared)
            .environment(MacLibraryFactsStore.shared)
            // 侧栏选中歌单镜像（2026-12-02）：组合根持有，显式传入主窗（菜单直接读）。
            // 不走环境注入：环境注入契约要求 `.environment(<Type>.xxx)` 形态，显式参数更直白。
            // 桌面浮窗管理器（批 5b）；浮窗内容另由管理器手工 hosting 装配（见 MacDesktopWindowsManager）
            .environment(DesktopWindowsManager.shared)
            .environment(EQManager.shared)
            // 频谱分析器（批 6-1）：播放页视觉条按属性追踪驱动重绘
            .environment(MacSpectrumAnalyzer.shared)
            // 曲库索引器（批 6-2）：MacLibraryView 读 isIndexing/tracksFound 按属性追踪
            .environment(LibraryIndexer.shared)
            // 全局协调器（批 6-4）：Mac 视图的方法调用入口（收藏/歌单写操作）
            .environment(AppCoordinator.shared)
            // App 级无状态入口容器（批 3b・方案 A）：WhatsNewStore / StateManager / MacFolderMonitor
            .environment(AppServices.live)
            // 播放引擎（批 6-6）：Mac 视图（播放页 / 列表高亮 / 浮窗 / 卡拉OK 条）按属性追踪
            .environment(PlayerEngine.shared)
            .environment(KaraokeController.shared)
            // ReplayGain（音量归一化）：设置页 / 播放增益的唯一运行时状态源
            .environment(ReplayGainManager.shared)
            .environment(ReplayGainAnalysisQueue.shared)
            // 同步三件（批 6-8）：`SyncHostCenter` / 装配自检事实 / 歌词补发事实迁 `@Observable`
            // ⇒ 同步面板（设置页与工具栏面板）、相关视图改环境注入。新增一个对象 = 三处都登记。
            .environment(SyncHostCenter.shared)
            .environment(SyncWiringFactsStore.shared)
            .environment(MacLyricsResendFactsStore.shared)
            // 更新状态机（App 级）：主窗与设置窗两个场景根都要显式装配（独立场景不继承）
            .environment(MacUpdateController.shared)
            // MAS 批 2B：曲库根授权状态（门视图 + 设置页读同一份）。
            .environment(MacLibraryRootAccess.shared)
            // 动作条按钮外观（App 级）：主窗动作条按钮读同一份。
            .environment(actionButtonStyle)
            .onReceive(NotificationCenter.default.publisher(for: .tingfiSettingsDidChange)) { _ in
                deleteSettings = DeleteSettings.load()
            }
            // 改名 TingFi 后的一次性迁移辅助：主窗出现后异步检查旧版 QQPlayer.app，
            // 同版本只提示一次（见 MacLegacyAppCleanup.swift），不阻塞启动关键路径。
            .modifier(MacLegacyAppCleanupPrompt())
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        // 窗口最小尺寸由内容决定（默认三栏 = MacMainWindowMetrics.minWidth×minHeight）。
        // 少了这条，macOS 只在首次给 defaultSize，之后用户能一路拖到内容被裁。
        .windowResizability(.contentMinSize)
        // 首次启动（无历史 frame）的窗口尺寸；有历史 frame 时由 MacAppDelegate 启动兜底修正。
        .defaultSize(width: MacMainWindowMetrics.defaultWidth, height: MacMainWindowMetrics.defaultHeight)
        // 设置：系统 Settings scene → App 菜单自动出现「Settings…」(⌘,)，
        // 打开独立设置窗口（macOS 惯例；主窗口 toolbar 不放设置按钮）
        Settings {
            // 强调色同主窗：走 `AccentInjector`（在可观察 body 内注入，换色即时生效）。
            AccentInjector {
                MacSettingsView()
                    // 设置窗独立场景：同样按语言重建（分类选中态在 MacSettingsView 内部保留，见其 .id 位置）
                    .environment(\.locale, AppLanguage.locale(forStoredCode: appLanguageRaw))
            }
            // MAS 批 2B：设置页要读曲库根授权状态（独立场景，不继承主窗环境）。
            .environment(MacLibraryRootAccess.shared)
            // 同 WindowGroup 根：Settings 是独立场景，不继承主窗环境（批 3a）。
            .environment(MacSearchAnythingState.shared)
            .environment(MacLibraryFactsStore.shared)
            .environment(DesktopWindowsManager.shared)
            .environment(EQManager.shared)
            .environment(MacSpectrumAnalyzer.shared)
            .environment(LibraryIndexer.shared)
            .environment(AppCoordinator.shared)
            .environment(AppServices.live)
            // 播放引擎（批 6-6）：Settings 是独立场景，不继承主窗环境
            .environment(PlayerEngine.shared)
            // ReplayGain：Settings 是独立场景，同样需要显式注入
            .environment(ReplayGainManager.shared)
            .environment(ReplayGainAnalysisQueue.shared)
            .environment(KaraokeController.shared)
            // 同步三件（批 6-8）：Settings 是独立场景，不继承主窗环境（同上一行原因）
            .environment(SyncHostCenter.shared)
            .environment(SyncWiringFactsStore.shared)
            .environment(MacLyricsResendFactsStore.shared)
            .environment(MacUpdateController.shared)
            // 动作条按钮外观：Settings 是独立场景，同样需要显式注入（设置页 Picker 写它）。
            .environment(actionButtonStyle)
        }
        // search anything（C 组②）：⌘K 唤起全屏搜索层（web SearchAnything 快捷键同键）
        .commands {
            // 文件菜单 v1（2026-11-30）：单主窗架构下多开主窗没有意义 → 整组替换默认项。
            // 导入 / 新建播放列表占 .newItem 位（File 菜单顶部）；「刷新音乐库」单独一组
            // 跟在后面（前加分隔线）。「关闭 ⌘W」由系统默认提供，这里不重复添加。
            CommandGroup(replacing: .newItem) {
                Button {
                    MacFileMenuCommands.importMusicFiles()
                } label: {
                    Text("file_menu_import_music".localized)
                }
                .keyboardShortcut("o", modifiers: .command)

                Button {
                    MacFileMenuCommands.newPlaylist()
                } label: {
                    Text("file_menu_new_playlist".localized)
                }
                .keyboardShortcut("n", modifiers: .command)

                // M3U 歌单导入（2026-12-01 B3）：与「新建歌单」同组，选文件后建新歌单。
                Button {
                    MacM3UActions.importPlaylist()
                } label: {
                    Text(Localized.m3uImportMenu)
                }

                // M3U 当前歌单导出（2026-12-02）：跟随侧栏选中的自建歌单，非自建歌单置灰。
                Button {
                    MacM3UActions.exportCurrentPlaylist(selectedPlaylistId: librarySelection.selectedUserPlaylistId)
                } label: {
                    Text(Localized.m3uExportCurrentMenu)
                }
                .disabled(librarySelection.selectedUserPlaylistId == nil)
            }
            CommandGroup(after: .newItem) {
                Divider()
                Button {
                    MacFileMenuCommands.refreshLibrary()
                } label: {
                    Text("refresh_library".localized)
                }

                Divider()
                Button {
                    libraryBackupController.exportBackup()
                } label: {
                    Text(
                        libraryBackupController.isExporting
                            ? "library_backup_exporting".localized
                            : "library_backup_entry".localized
                    )
                }
                .disabled(libraryBackupController.isExporting)
            }
            // 编辑菜单保留系统默认（撤销/剪切/复制/粘贴/全选/自动填充）。
            // 只补「查找…」：把当前窗口搜索框交成第一焦点。
            CommandGroup(after: .pasteboard) {
                Button("menu_find".localized) {
                    _ = MacEditFind.perform()
                }
                .keyboardShortcut("f", modifiers: .command)
            }
            // 更新：App 菜单 → 检查更新…（手动检查忽略 24h 与跳过记录）
            CommandGroup(after: .appInfo) {
                Button {
                    MacUpdateController.shared.checkManually()
                } label: {
                    Text("update.check_now".localized)
                }
            }
            CommandGroup(after: .toolbar) {
                Button {
                    MacSearchAnythingState.shared.isOpen.toggle()
                } label: {
                    Text("search_any_menu".localized)
                }
                .keyboardShortcut("k", modifiers: .command)

                Divider()

                // 显示菜单 C 版（2026-12-01）：两栏主窗的侧栏 / 播放器栏开关。
                // 状态源是 MacViewMenuState（@Observable 单例）：菜单不在视图环境树里，
                // 与主窗读同一实例；视图侧仍走 @Environment 注入。
                // ⌃⌘S / ⌥⌘P 不在 MacKeyboardShortcuts 的 NSEvent 表里，不会双触发。
                Toggle(isOn: Binding(
                    get: { MacViewMenuState.shared.isSidebarVisible },
                    set: { _ in MacViewMenuState.shared.toggleSidebar() }
                )) {
                    Text("view_menu_sidebar".localized)
                }
                .keyboardShortcut("s", modifiers: [.control, .command])

                Toggle(isOn: Binding(
                    get: { MacViewMenuState.shared.isPlayerBarVisible },
                    set: { _ in MacViewMenuState.shared.togglePlayerBar() }
                )) {
                    Text("view_menu_player_bar".localized)
                }
                .keyboardShortcut("p", modifiers: [.option, .command])
            }
            // 窗口菜单（2026-11-30）：追加到系统自带「窗口」菜单内（最小化 / 缩放 /
            // 前置全部窗口 / 窗口列表都由系统提供，这里只补两项切换）。
            // 不新建第二个「窗口」菜单 —— CommandMenu("窗口") 会出现重名菜单。
            CommandGroup(after: .windowArrangement) {
                Divider()
                Button {
                    DesktopWindowsManager.shared.toggleMiniPlayer()
                } label: {
                    Text("window_menu_mini_player".localized)
                }
                .keyboardShortcut("m", modifiers: [.command, .option])

                Button {
                    DesktopWindowsManager.shared.toggleDesktopLyrics()
                } label: {
                    Text("window_menu_desktop_lyrics".localized)
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            }
            // 播放菜单（2026-12-01 v1）：动作全部走 PlayerEngine / 设置路由的唯一入口。
            // 菜单项故意**不挂**已被 MacKeyboardShortcuts NSEvent 消费的组合键
            // （Space / ⌘←→ / ⌘↑↓ / M / R / ←→）——匹配即 return nil，两处都挂会一次触发两次。
            // 仅 ⌥⌘← / ⌥⌘→ 是本次新增、NSEvent 未消费（flags 精确比较，⌥⌘≠无修饰），由菜单独占。
            CommandMenu("playback_menu".localized) {
                Button("shortcut_play_pause".localized) {
                    PlayerEngine.shared.togglePlayPause()
                }
                Button("shortcut_prev_track".localized) {
                    Task { @MainActor in await PlayerEngine.shared.previousTrack() }
                }
                Button("shortcut_next_track".localized) {
                    Task { @MainActor in await PlayerEngine.shared.nextTrack() }
                }
                Divider()
                Button("shortcut_seek_back".localized) {
                    Task { @MainActor in await PlayerEngine.shared.seek(by: -10) }
                }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                Button("shortcut_seek_forward".localized) {
                    Task { @MainActor in await PlayerEngine.shared.seek(by: 10) }
                }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                Divider()
                Button("volume_up".localized) {
                    PlayerEngine.shared.adjustVolume(by: PlayerVolumeModel.step)
                }
                Button("volume_down".localized) {
                    PlayerEngine.shared.adjustVolume(by: -PlayerVolumeModel.step)
                }
                Toggle("mute".localized, isOn: Self.muteBinding)
                Divider()
                Menu("playback_order".localized) {
                    ForEach(PlaybackOrderMode.allCases, id: \.rawValue) { mode in
                        Toggle(Self.playOrderLabel(mode), isOn: Self.orderBinding(mode))
                    }
                }
                Button("playback_equalizer".localized) {
                    // 先开窗再投递定位请求（与 ⌘K 同一路径）：窗口没建好时通知无订阅者，
                    // 由 MacSettingsRouter.pending 在设置页 onAppear 兜底。
                    openSettings()
                    MacSettingsRouter.open(.init(category: .playback, itemID: "settings.playback.equalizer"))
                }
            }
        }
    }
}
