//  MacLibraryView.swift
//  QQPlayer
//
//  macOS main window: NavigationSplitView with a library sidebar, a track
//  list (or album/artist/playlist grid), and the player detail page.
//  QQPlayerMac target only — kept out of the iOS target via pbxproj
//  membership exceptions.
//

import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct MacLibraryView: View {
    /// 分片：跨文件可见（原 private）
    @Environment(AppCoordinator.self) var appCoordinator
    /// App 强调色（macOS 上 Color.accentColor 跟随系统而非 App tint，统一读环境值）。
    /// 分片：跨文件可见（侧栏图标着色在 `MacLibraryView+Sidebar.swift`）。
    @Environment(\.appAccentColor) var appAccentColor
    /// 官方打开设置窗口的入口（macOS 14+ `OpenSettingsAction`；替代已失效的私有 selector）。
    /// 分片：跨文件可见（原 private）
    @Environment(\.openSettings) var openSettings
    /// 分片：跨文件可见（原 private）
    @Environment(PlayerEngine.self) var player
    /// 「显示」菜单共享状态（侧栏 / 播放条显隐；组合根注入，视图不直连 .shared）
    @Environment(MacViewMenuState.self) var viewMenuState
    /// 分片：跨文件可见（原 private）
    @Environment(LibraryIndexer.self) var indexer
    /// search anything 开关（⌘K 命令；2026-09-19 批 3a 起由 Mac 组合根注入，读 `isOpen` 按属性追踪）
    @Environment(MacSearchAnythingState.self) private var searchAnythingState
    /// 曲库卡事实（批 3a：同上，由 Mac 组合根注入）
    /// 分片：跨文件可见（原 private）
    @Environment(MacLibraryFactsStore.self) var libraryFacts
    /// 分片：跨文件可见（原 private）
    @Environment(AppServices.self) var services
    /// 桌面浮窗管理器（批 5b：Mac 组合根注入；迷你模式入口按钮直调方法，不读属性）
    @Environment(DesktopWindowsManager.self) private var desktopWindows
    /// 整窗玻璃判定结果的上送通道（窗口内容根据此切工具栏背景可见性）
    @Environment(MacWindowGlassChromeState.self) private var glassChromeState

    /// 侧栏选中项（分区 / 自动歌单 / 用户歌单）；语义与回退口径见 `MacLibrarySelection`
    /// 分片：跨文件可见（原 private）
    @State var selection: MacLibrarySelection = .section(.tracks)
    /// 分片：跨文件可见（原 private）
    @State var tracks: [Track] = []
    /// 分片：跨文件可见（原 private）
    @State var likedTracks: [Track] = []
    /// 外观三态（工具栏月亮按钮循环切换，初值含旧 forceDarkMode 迁移推导）
    /// 分片：跨文件可见（原 private）
    @State var theme: AppearanceTheme = AppearanceTheme.resolved(
        raw: DeleteSettings.load().appearanceTheme,
        forceDarkMode: DeleteSettings.load().forceDarkMode
    )
    /// 设置（工具栏迷你按钮可见性 = showMiniWindowButton，设置改动即时刷新）
    @State private var deleteSettings = DeleteSettings.load()
    /// 分片：跨文件可见（原 private）
    @State var albums: [Album] = []
    /// 分片：跨文件可见（原 private）
    @State var artists: [Artist] = []
    /// 分片：跨文件可见（原 private）
    @State var playlists: [Playlist] = []
    /// 分片：跨文件可见（原 private）
    @State var loadError: String?
    /// 分片：跨文件可见（原 private）
    @State var selectedAlbum: Album?
    /// 分片：跨文件可见（原 private）
    @State var selectedArtist: Artist?
    /// 分片：跨文件可见（原 private）
    @State var albumTracks: [Track] = []
    /// 分片：跨文件可见（原 private）
    @State var artistTracks: [Track] = []
    /// 分片：跨文件可见（原 private）
    @State var selectedTrackId: String?
    /// 专辑/歌手详情 sheet 开关（上收自 MacAlbumGridView/MacArtistListView；支持歌曲右键「进专辑/进歌手」触发）
    /// 分片：跨文件可见（原 private）
    @State var showAlbumSheet = false
    /// 分片：跨文件可见（原 private）
    @State var showArtistSheet = false
    /// 新功能通告（启动时版本变化弹一次，对齐 iOS ContentView 挂载）
    @State private var showWhatsNew = false
    /// 在线搜索下载面板（C 组①：web 版 /api/online/* 对齐，sheet 形态）
    @State private var showOnlineSearch = false

    /// 同步面板（主窗口工具栏入口；同步只能由桌面端发起——用户 2026-09-11 拍板）
    @State private var showSyncPanel = false
    /// 侧栏「+ 新建」歌单：命名弹窗开关与输入（复用 `AppCoordinator.createPlaylist`）
    @State var showNewPlaylistAlert = false
    /// 分片：跨文件可见（原 private）
    @State var newPlaylistName = ""
    /// 新建歌单失败提示（与 MacPlaylistListView 同款）
    @State var sidebarCreateError: String?
    /// 索引中增量刷新任务（防抖）
    @State private var libraryRefreshTask: Task<Void, Never>?
    /// 曲库全量重载任务句柄（审计 M2：四表读移出主线程，prev 同名任务作废）
    /// 分片：跨文件可见（原 private）
    @State var libraryLoadTask: Task<Void, Never>?
    /// 文件拖入导入（web 版拖拽对齐，B 组）：拖拽悬停高亮 + 完成后 toast
    @State private var isDropTargeted = false
    @State private var importToast: String?
    @State private var importToastTask: Task<Void, Never>?

    // Search state (sidebar search field + grouped results)
    /// 分片：跨文件可见（原 private）
    @State var searchText = ""
    /// 分片：跨文件可见（原 private）
    @State var debouncedSearchText = ""
    /// 是否处于搜索态（唯一判据：**trim 后**非空，与 `performSearch` 的 `SearchQuery.isEmpty`
    /// 同口径）。原先用原始串判空：只输入一个空白字符 → 中栏切到搜索结果视图，但结果是空集
    /// ⇒ 稳定显示「未找到结果」空态。
    var isSearching: Bool {
        !SearchQuery.isEmpty(debouncedSearchText)
    }
    /// 分片：跨文件可见（原 private）
    @State var searchResults = MacSearchResults()
    @State private var debounceTask: Task<Void, Never>?
    /// 分片：跨文件可见（原 private）
    @State var searchTask: Task<Void, Never>?
    /// 歌词覆盖层显隐（主窗内浮层；开关不重建 NavigationSplitView）
    @State private var isLyricsOverlayPresented = false

    // MARK: - 整窗玻璃（最小实现：只铺窗口底 + 让底色透出）

    /// 「封面毛玻璃背景」开关（键与默认值的唯一来源见 `PlayerGlassBackground`）
    @AppStorage(PlayerGlassBackground.storageKey) var glassBackgroundEnabled = PlayerGlassBackground.enabledByDefault
    /// 系统「降低透明度」：开启时回落原纯色窗口
    @Environment(\.accessibilityReduceTransparency) var reduceTransparency
    /// 当前曲目封面（窗口底的来源）
    @State var windowArtwork: ArtworkImage?
    @State var windowArtworkTrackId: String?

    /// 整窗玻璃是否生效（开关 / 有封面 / 未开「降低透明度」；判定唯一实现见 `PlayerGlassBackground`）
    var isWindowGlassActive: Bool {
        PlayerGlassBackground.isActive(
            isEnabled: glassBackgroundEnabled,
            hasArtwork: windowArtwork != nil,
            reduceTransparency: reduceTransparency
        )
    }

    // MARK: - 工具栏

    /// 工具栏 4 个按钮（迷你模式 / 外观主题 / 在线搜索 / 局域网同步）的单一真相源；
    /// 抽出来只为在外面套一层「共享背景可见性」，按钮定义不重复。
    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        // 迷你模式入口（v2：主窗 ⇄ 迷你互斥，仅主窗态可见此按钮；
        // 可见性 = 设置「迷你窗与桌面歌词」分类开关）
        ToolbarItem {
            if deleteSettings.showMiniWindowButton {
                Button {
                    desktopWindows.enterMiniMode()
                } label: {
                    Image(systemName: "pip.enter")
                }
                .help("enter_mini_mode".localized)
            }
        }
        ToolbarItem {
            Button {
                cycleTheme()
            } label: {
                Image(systemName: themeIconName)
            }
            .help(Localized.appearanceTheme)
        }
        ToolbarItem {
            Button {
                showOnlineSearch = true
            } label: {
                Image(systemName: "icloud.and.arrow.down")
            }
            .help("online_search_title".localized)
        }
        // 局域网同步入口（重要功能常驻主界面；同步只能由桌面端发起）
        ToolbarItem {
            Button {
                showSyncPanel = true
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
            }
            .help("sync_run_panel_title".localized)
        }
    }

    /// 整窗玻璃生效时，macOS 26 会给工具栏 item 自动套一层系统玻璃胶囊
    /// （层级里的 `NSToolbarPlatterView` / `NSGlassEffectView`）：图标不贴合、还压在分隔线上。
    /// 这里按玻璃判定只隐藏 **item 的共享背景**；工具栏条带背景由
    /// `MacWindowChromeToolbarBackground` 管（.windowToolbar 的 .hidden），两件事互不替代。
    /// ⚠️ 玻璃关闭时必须还原成 .visible（系统默认胶囊保留），否则外观会与改动前不一致。
    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if #available(macOS 26.0, *) {
            toolbarItems.sharedBackgroundVisibility(isWindowGlassActive ? .hidden : .visible)
        } else {
            toolbarItems
        }
    }

    /// 拉取当前曲目封面（切歌后旧结果丢弃），并打一条安全区诊断日志（真机核对用）
    func loadWindowArtwork() async {
        guard let track = player.currentTrack else {
            windowArtwork = nil
            windowArtworkTrackId = nil
            return
        }
        let trackId = track.stableId
        let image = await services.artworkManager.getArtwork(for: track)
        guard player.currentTrack?.stableId == trackId else { return }
        windowArtwork = image
        windowArtworkTrackId = trackId
    }

    /// NavigationSplitView 的可见性绑定：真相源在 MacViewMenuState（菜单与视图共用一份）
    private var columnVisibilityBinding: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { viewMenuState.columnVisibility },
            set: { viewMenuState.columnVisibility = $0 }
        )
    }

    /// 主窗版式：两种模式只切换分栏子树，玻璃 / 工具栏 / sheet / 通知等修饰器都留在外层
    /// 共用链上；@State 全在 MacLibraryView 上 —— 切模式不会丢列表选中（滚动位置由列表
    /// 内部维护，分栏子树重建时会回到顶部）。
    @ViewBuilder
    private var splitLayout: some View {
        if viewMenuState.isPlayerBarVisible {
            playerBarLayout
        } else {
            threeColumnLayout
        }
    }

    /// 默认版式（改版前）：三栏 —— 侧栏 + 列表 + 右栏播放区（上控制、下歌词）。
    private var threeColumnLayout: some View {
        NavigationSplitView(columnVisibility: columnVisibilityBinding) {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
        } content: {
            contentColumn
                // 三栏时 detail（播放区）吸收多余宽度，内容列保留 600 上限
                .navigationSplitViewColumnWidth(min: 320, ideal: 420, max: 600)
        } detail: {
            MacPlayerView(
                track: player.currentTrack,
                artistName: currentArtistName,
                isPlaying: player.isPlaying,
                duration: player.duration,
                playbackTime: player.progress.playbackTime,
                onPlayPause: togglePlayPause,
                onNext: { Task { await player.nextTrack(autoplay: true) } },
                onPrevious: { Task { await player.previousTrack(autoplay: true) } },
                onSeek: { time in
                    Task { await player.seek(to: time) }
                }
            )
        }
    }

    /// 底部条版式：两栏 —— 侧栏 + 列表（吃满剩余宽度）+ 底部 MacPlayerBar；
    /// 右栏让给列表，歌词改由主窗内覆盖层提供。
    private var playerBarLayout: some View {
        NavigationSplitView(columnVisibility: columnVisibilityBinding) {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
        } detail: {
            contentColumn
                // 两栏时内容列是唯一弹性列：不给上限，否则整组被卡在 ~880 并居中，
                // 两侧露出窗口背景（玻璃背景跟随分栏尺寸 → 透明边）。
                .navigationSplitViewColumnWidth(min: 320, ideal: 700)
        }
        // 播放条挂整窗 safeAreaInset（不是某一栏），列表/网格自动给它让出高度。
        .safeAreaInset(edge: .bottom, spacing: DesignTokens.space0) {
            MacPlayerBar(
                artistName: currentArtistName,
                isGlassActive: isWindowGlassActive,
                onShowLyrics: { isLyricsOverlayPresented = true },
                onShowPlayerPanel: { viewMenuState.showPlayerPanel() }
            )
        }
        // 歌词覆盖层：主窗内浮层（只叠加图层，不重建分栏，列表选中/滚动不受影响）
        .overlay {
            if isLyricsOverlayPresented {
                MacLyricsOverlay(artistName: currentArtistName) {
                    isLyricsOverlayPresented = false
                }
            }
        }
    }

    /// 两种版式共用的内容列（列表 / 网格）：玻璃底与交替行底色口径一致。
    private var contentColumn: some View {
        contentList
            .scrollContentBackground(isWindowGlassActive ? .hidden : .automatic)
            .alternatingRowBackgrounds(isWindowGlassActive ? .disabled : .automatic)
    }

    var body: some View {
        Group {
            splitLayout
        }
        // 显式铺满窗口：分栏内容宽可能小于窗口宽（用户拉宽窗口时），不铺满则整组居中；
        // 玻璃层是 background 贴在 NavigationSplitView 上、尺寸跟随它，必须让它等于
        // 窗口内容尺寸，才能保证任何宽度下都没有空白/透明边（2026-12-01 真机回归）。
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 回默认三栏时收掉歌词覆盖层（右栏已有歌词，覆盖层不该残留到下次切模式）
        .onChange(of: viewMenuState.isPlayerBarVisible) { _, isBarMode in
            if !isBarMode { isLyricsOverlayPresented = false }
        }
        // 玻璃只铺内容区（两种版式共用同一条修饰器链）：`.background` 跟随 NavigationSplitView 尺寸，安全区链路不断。
        // 三层修饰器收进 `MacWindowGlassLayer`（逐条平铺会顶到类型检查上限而 timeout），
        // 每层效果一一对应、逐条不变。
        .modifier(MacWindowGlassLayer(
            isActive: isWindowGlassActive,
            artwork: windowArtwork,
            cacheKey: windowArtworkTrackId,
            trackId: player.currentTrack?.stableId,
            loadArtwork: { await loadWindowArtwork() }
        ))
        .navigationTitle(Localized.qqplayerName)
        // 玻璃判定结果上送（工具栏背景由窗口内容根读，见 MacWindowGlassChromeState）：
        // 判定点只有 isWindowGlassActive 一处，这里只搬运，不重复判定。
        .onChange(of: isWindowGlassActive, initial: true) { _, active in
            glassChromeState.isActive = active
        }
        // 两栏主界面的最小尺寸走单一事实源（见 MacMainWindowMetrics）：窗口能缩到多小
        // 由这里决定，scene 侧配 `.windowResizability(.contentMinSize)` 才生效。
        .frame(minWidth: MacMainWindowMetrics.minWidth, minHeight: MacMainWindowMetrics.minHeight)
        .toolbar {
            toolbarContent
        }
        .onReceive(NotificationCenter.default.publisher(for: .qqplayerSettingsDidChange)) { _ in
            deleteSettings = DeleteSettings.load()
        }
        .sheet(isPresented: $showWhatsNew) {
            WhatsNewView(onClose: {
                services.whatsNew.markSeen(WhatsNewContent.currentVersion)
                showWhatsNew = false
            })
        }
        .sheet(isPresented: $showOnlineSearch) {
            MacOnlineSearchView()
        }
        // ⚠️ 尺寸在 MacSyncPanel 内部受控（高度必须放得下屏幕，否则关面板会把主窗下移）
        .sheet(isPresented: $showSyncPanel) {
            MacSyncPanel()
        }
        // search anything（C 组②）：⌘K/菜单唤起的主窗内全屏搜索浮层（与侧栏搜索共存）
        .overlay {
            if searchAnythingState.isOpen {
                MacSearchAnythingLayer(
                    onPlayLocal: { playSearchSongs($0, queue: $1) },
                    onPlayArtist: playArtist,
                    onPlayAlbum: playAlbum,
                    onOpenSettings: openSettingsRow,
                    artistNameResolver: { resolveArtistName(for: $0) },
                    // 曲目右键菜单与曲库同一套（同一份实现），回调也走同一批入口
                    onPlayNext: { player.insertNext($0) },
                    onShowArtist: showArtist(for:),
                    onShowAlbum: showAlbum(for:)
                )
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.12), value: searchAnythingState.isOpen)
        .task {
            reloadLibrary()
            if !indexer.isIndexing {
                indexer.start()
            }
            player.ensureRemoteCommandsSetup()
            // 启动即应用全局外观（NSApp.appearance，设置窗口等所有窗口跟随）
            applyMacAppearance()
            // 新功能通告：当前版本未读过则弹（升级场景）；全新安装也会弹一次
            if services.whatsNew.shouldShowCurrent() {
                showWhatsNew = true
            }
            // FSEvents 实时监控（web 版 watchdog 对齐，2026-09-03 B 组）：
            // 曲库文件夹内容变化（增删改/改名）→ 去抖 2s → 自动重扫。
            // 监控根 = 当前配置文件夹集合；设置页增删文件夹后重启（下方通知）。
            startFolderMonitoring()
            // 恢复上次播放状态（队列顺序 + 当前曲目，不自动播放）——B 组
            // 队列持久化闭环：moveQueueItems/remove 后 savePlayerState 落盘
            // queueTrackIds，冷启动经 restoreUIStateOnly 按键匹配还原队列顺序。
            // 放在 reloadLibrary 之后保证 DB 曲目可查（restore 只认已入库 stableId）。
            await player.restoreUIStateOnly()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name.libraryFolderContentChanged)) { _ in
            // FSEvents 事件（已 2s 去抖，main 线程投递）→ 与 LibraryFoldersChanged
            // 同款语义：reload 立即对齐 DB + 启动/排队重扫
            MacScanLogger.log("LibraryFolderContentChanged received, isIndexing=\(indexer.isIndexing)")
            reloadLibrary()
            // 排队/启动统一走唯一入口（扫描中自动补扫，不再各自记 rescanWhenIdle）
            indexer.requestScan()
        }
        .onChange(of: indexer.isIndexing) { _, isIndexing in
            if !isIndexing {
                reloadLibrary()
                if !debouncedSearchText.isEmpty {
                    performSearch(query: debouncedSearchText)
                }
            }
        }
        .onChange(of: indexer.tracksFound) { _, _ in
            // 索引中增量刷新：新解析完成的歌陆续出现在列表，不让用户干等
            // （防抖 1.5s，避免每首歌都全量 reload）
            libraryRefreshTask?.cancel()
            guard indexer.isIndexing else { return }
            libraryRefreshTask = Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled else { return }
                reloadLibrary()
            }
        }
        .onChange(of: searchText) { _, newValue in
            debounceTask?.cancel()
            debounceTask = Task {
                try? await Task.sleep(nanoseconds: 300_000_000) // 300ms
                guard !Task.isCancelled else { return }
                debouncedSearchText = newValue
                performSearch(query: newValue)
            }
        }
        .onDisappear {
            debounceTask?.cancel()
            searchTask?.cancel()
            libraryRefreshTask?.cancel()
            libraryLoadTask?.cancel()
            services.folderMonitor.stop()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name.favoritesChanged)) { _ in
            // 收藏变化后刷新“我喜欢的音乐”列表（含正在展示时的实时移除）
            reloadLikedTracks()
        }
        .onReceive(NotificationCenter.default.publisher(for: .qqplayerSettingsDidChange)) { _ in
            // 设置页改了主题/强调色后同步工具栏按钮状态（双向同步）
            let settings = DeleteSettings.load()
            theme = AppearanceTheme.resolved(
                raw: settings.appearanceTheme,
                forceDarkMode: settings.forceDarkMode
            )
            applyMacAppearance()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name.playlistsChanged)) { _ in
            // 歌单管理（新建/重命名/删除/增删曲目）后刷新歌单列表与自动歌单计数
            reloadLibrary()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name.libraryNeedsRefresh)) { _ in
            // iOS 同款标准通知：曲目删除/移动后整库重载（与 PlaylistsChanged 双通道，
            // 2026-09-02 A4 用户反馈删除后曲库不刷新——deleteTrack 后必须重拉 tracks）
            reloadLibrary()
            // 搜索结果也是库数据快照：删除/改名后正在搜索就重跑，避免结果里留下已删曲目
            // （2026-11-14 搜索面接入右键菜单后，需要与曲库同样的刷新语义）
            if !debouncedSearchText.isEmpty {
                performSearch(query: debouncedSearchText)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name.libraryFoldersChanged)) { _ in
            // 设置页「音乐库」添加/移除文件夹后重扫曲库（reconcile 自动清理旧目录曲目）。
            // 若正在扫描，start() 会被 guard 吞掉 → 标记等索引结束自动补扫。
            MacScanLogger.log("LibraryFoldersChanged received, isIndexing=\(indexer.isIndexing)")
            // 监控根变化 → 重启 FSEvents（旧根目录已不在监听集合）
            startFolderMonitoring()
            reloadLibrary()
            // 排队/启动统一走唯一入口（扫描中自动补扫，不再各自记 rescanWhenIdle）
            indexer.requestScan()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name.libraryScanCriteriaChanged)) { _ in
            // 设置页「文件类型」改动后重扫曲库（取消的格式由 reconcile 收尾移除，
            // 与 LibraryFoldersChanged 同款排队语义：扫描中则标记等索引结束补扫）。
            MacScanLogger.log("libraryScanCriteriaChanged received, isIndexing=\(indexer.isIndexing)")
            reloadLibrary()
            // 排队/启动统一走唯一入口（扫描中自动补扫，不再各自记 rescanWhenIdle）
            indexer.requestScan()
        }
        // 文件拖入导入（web 版拖拽对齐，B 组）：
        // 全窗口 drop 目标——Finder 音频文件拖进窗口任意位置 → 复制入曲库
        .onDrop(
            of: [UTType.fileURL],
            isTargeted: $isDropTargeted
        ) { providers in
            handleDroppedFiles(providers)
            return true
        }
        .overlay {
            if isDropTargeted {
                dropTargetHint
            } else if let importToast {
                importToastLabel(importToast)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name.libraryImportFinished)) { note in
            // 导入完成 toast（web 版 toast 对齐；歌单行 drop 复用同一通知）。
            // 抽成方法：body 表达式已到类型检查上限（加玻璃背景后报 timeout），行为不变。
            handleLibraryImportFinished(note)
        }
        // 曲库加载失败上屏（审计 M6：loadError 以前只写不读 → 用户只看到空曲库）
        .alert("error".localized, isPresented: libraryLoadErrorBinding) {
            Button(Localized.ok, role: .cancel) { loadError = nil }
        } message: {
            Text(loadError ?? "")
        }
    }

    // MARK: - 文件拖入导入（B 组）

    /// 拖拽悬停提示（web 版遮罩语义的轻量版）。
    private var dropTargetHint: some View {
        RoundedRectangle(cornerRadius: DesignTokens.radius12)
            .strokeBorder(appAccentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
            .padding(DesignTokens.space12)
            .overlay {
                Text(Localized.dragImportHint)
                    .font(.title3)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, DesignTokens.space16)
                    .padding(.vertical, DesignTokens.space10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DesignTokens.radius8))
            }
            .allowsHitTesting(false)
    }

    private func importToastLabel(_ message: String) -> some View {
        Text(message)
            .font(.callout)
            .padding(.horizontal, DesignTokens.space12)
            .padding(.vertical, DesignTokens.space8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.gray.opacity(0.3), lineWidth: 1))
            .padding(.bottom, DesignTokens.space40)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .allowsHitTesting(false)
            .transition(.opacity)
    }

    /// 曲库导入完成通知 → toast（原 body 内联实现，行为逐行不变）
    private func handleLibraryImportFinished(_ note: Notification) {
        let count: Int = (note.userInfo?["count"] as? Int) ?? 0
        let skipped: Int = (note.userInfo?["skipped"] as? Int) ?? 0
        // 审计 D2：跳过数以前写而不读（用户只看到「已导入 0 首」）→ 上屏
        if count > 0, skipped > 0 {
            showImportToast(Localized.dragImportPartial(imported: count, skipped: skipped))
        } else {
            showImportToast(Localized.dragImportSuccess(count: count))
        }
    }

    /// 分片：跨文件可见（原 private）
    func showImportToast(_ message: String) {
        importToastTask?.cancel()
        withAnimation { importToast = message }
        importToastTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation { importToast = nil }
        }
    }

}

// MARK: - 整窗玻璃层（三层修饰器，作用于两栏内容区）

/// 把「封面毛玻璃底 + 安全区诊断 + 环境值 + 封面拉取」收成一个修饰器：
/// 与逐条平铺写法效果一一对应，只为准入编译器的类型检查预算（body 已在上限附近）。
/// - 玻璃底用 `background` 贴在 `NavigationSplitView` 上：尺寸跟随两栏内容区，安全区链路不断；
/// - 环境值供歌词面板把底色改为透明；
/// - `.task(id:)` 跟随曲目切歌拉封面（切歌后旧结果丢弃见 `loadArtwork`）。
private struct MacWindowGlassLayer: ViewModifier {
    let isActive: Bool
    let artwork: ArtworkImage?
    let cacheKey: String?
    let trackId: String?
    let loadArtwork: () async -> Void

    func body(content: Content) -> some View {
        content
            .background {
                if isActive {
                    // 玻璃只铺在 background 内容上、只允许**它**越界到安全区（标题栏），
                    // 正文仍由系统安全区决定位置：不 padding、不 safeAreaInset、不包 ZStack。
                    MacWindowGlass(artwork: artwork, cacheKey: cacheKey)
                        .ignoresSafeArea()
                }
            }
            .background { MacWindowGlassSafeAreaProbe(isActive: isActive) }
            // 窗口 chrome（标题栏透明 + 内容铺满整窗）：与玻璃同条件生效，关闭逐项还原
            .background { MacWindowGlassChrome(active: isActive) }
            .environment(\.macWindowGlassActive, isActive)
            .task(id: trackId) {
                await loadArtwork()
            }
    }
}

// MARK: - 玻璃安全区诊断（真机核对「安全区链路没丢」）

/// 玻璃生效时 `onAppear` / 开关切换各打**一条**日志（不逐帧、不重复）。
/// 统一坐标系：**y 向下、原点 = 窗口顶边**（SwiftUI `.global` 的口径）。
/// - `safeTop` = 窗口高度 − 内容布局高度（= 标题栏高度；铺满整窗时为 0，属正常）
/// - `windowH` = 窗口高度
/// - `sidebarMinY` = 两栏根视图顶边在窗口里的 y
/// - `trafficBottom` = 三个交通灯按钮的下沿（同样 y 向下）——判据：`sidebarMinY >= trafficBottom`
///   为正常（两栏内容没钻到红绿灯底下或与之重叠）
///
/// 只做观测：`Color.clear` 不画任何东西，不改布局、不占尺寸。
private struct MacWindowGlassSafeAreaProbe: View {
    let isActive: Bool

    var body: some View {
        GeometryReader { proxy in
            let rootTop = proxy.frame(in: .global).minY
            Color.clear
                .onAppear { log(sidebarMinY: rootTop) }
                // 开关（含「降低透明度」/ 切歌后有无封面）变化时补一条，仍不逐帧
                .onChange(of: isActive) { _, _ in log(sidebarMinY: rootTop) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func log(sidebarMinY: CGFloat) {
        guard isActive, let window = glassProbeWindow() else { return }
        let safeTop = window.frame.height - window.contentLayoutRect.height
        AppLog.info(.ui, String(
            format: "[glass] active safeTop=%.1f windowH=%.1f sidebarMinY=%.1f trafficBottom=%.1f",
            safeTop, window.frame.height, sidebarMinY, trafficLightBottom(in: window)
        ))
    }

    /// 主窗（设置窗 / 浮窗是 NSPanel 或独立窗口，量它们没有意义）
    private func glassProbeWindow() -> NSWindow? {
        for candidate in [NSApp.keyWindow, NSApp.mainWindow] {
            guard let candidate, !(candidate is NSPanel) else { continue }
            return candidate
        }
        return nil
    }

    /// 交通灯下沿：窗口底向左为原点时取 `frame.minY`，再换算成 **y 向下** 的窗口坐标
    /// （`windowH − minY`），三个按钮里取最低的那个；取不到按钮时返回 0。
    private func trafficLightBottom(in window: NSWindow) -> CGFloat {
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap { window.standardWindowButton($0) }
            .filter { !$0.isHidden }
        let bottoms = buttons.map { window.frame.height - $0.convert($0.bounds, to: nil).minY }
        return bottoms.max() ?? 0
    }
}
