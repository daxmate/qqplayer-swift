//
//  LibraryView.swift
//  TingFi
//
//  音乐库主页面视图壳：stored property 装配 + `body` 分区装配 + 导入面板消费唯一入口
//  （`importMusicFiles`——守卫 `LibraryImportOutcomeTests` 钉住 `processExternalFileOutcome(` 须留本文件）
//  + 桌面端连接状态指示（头部常驻小圆点，无点击交互；状态源 = IOSPassiveSyncCenter）。
//  2026-09-21 拆分（纯搬家，无逻辑变更），同族分片：
//    LibraryView+ImportSupport / +SectionRendering / +SyncFeedback / +SectionRow / +ResponsiveFonts
// target: ios-only（消费端全在 iOS；Mac 侧为 MacLibraryView）
//
import Combine
import GRDB
import SwiftUI

struct LibraryView: View {
    /// App 强调色（读环境值；根注入见 ContentView / TingFiMacApp）
    /// 分片：跨文件可见（原 private）
    @Environment(\.appAccentColor) var accentColor
    let tracks: [Track]
    @Binding var showTutorial: Bool
    @Binding var showPlaylistManagement: Bool
    @Binding var showSettings: Bool
    let onRefresh: () async -> (before: Int, after: Int)
    let onManualSync: (() async -> (before: Int, after: Int))?
    @Environment(AppCoordinator.self) private var appCoordinator
    /// App 级被动同步中心（唯一连接状态源）：头部圆点读连接状态、下拉刷新走它握手。
    /// 组合根注入见 TingFiApp（`.environment(IOSPassiveSyncCenter.shared)`）。
    /// 分片：跨文件可见（+SyncFeedback 的下拉入口也消费）
    @Environment(IOSPassiveSyncCenter.self) var passiveSync
    /// 分片：跨文件可见（原 private）
    @Environment(LibraryIndexer.self) var libraryIndexer
    /// 当前播放曲目（mini 播放条长按定位的判据；组合根已注入 PlayerEngine）
    @Environment(PlayerEngine.self) private var playerEngine
    /// 「定位到当前播放」：每次请求 +1，NavigationStack 换 id 重建 → 任何深度的栈都先回根
    /// （SwiftUI 没有公开的「弹到根」API；重建栈是等价做法）
    @State private var locateNavigationToken = 0
    /// 本轮定位是否等待换栈后入「所有歌曲」（换完栈由 .task 消费，保证只推一次）
    @State private var locateRequestPending = false
    /// 「所有歌曲」入栈开关（仅定位路径使用；首页分区行仍走自己的 NavigationLink）
    @State private var allSongsToNavigate = false
    /// 定位目标行（nil = 普通进入所有歌曲：只入栈，不滚动、不 toast）
    @State private var locateTrackId: String?
    @State private var artistToNavigate: Artist?
    @State private var artistAllTracks: [Track] = []
    @State private var albumToNavigate: Album?
    @State private var albumAllTracks: [Track] = []
    @State private var searchArtistToNavigate: Artist?
    @State private var searchArtistTracks: [Track] = []
    @State private var searchAlbumToNavigate: Album?
    @State private var searchAlbumTracks: [Track] = []
    @State private var searchPlaylistToNavigate: Playlist?
    @State private var playlistToNavigate: Playlist?
    @State private var showSearch = false
    @State private var showStats = false
    @State private var settings = DeleteSettings.load()
    /// 分片：跨文件可见（原 private）
    @State var isRefreshing = false
    /// 分片：跨文件可见（原 private）
    @State var showSyncToast = false
    /// 分片：跨文件可见（原 private）
    @State var syncToastMessage = ""
    /// 分片：跨文件可见（原 private）
    @State var syncToastIcon = "checkmark.circle.fill"
    /// 分片：跨文件可见（原 private）
    @State var syncToastColor = Color.green
    /// 分片：跨文件可见（原 private）
    @State var showMusicPicker = false

    /// 分片：跨文件可见（原 private）
    func importMusicFiles(_ urls: [URL]) {
        Task {
            var tally = ImportOutcomeTally()

            for url in urls {
                // 网络 URL 不在这里自行判定：唯一判定入口是 LibraryIndexer
                // （它会返回 .failed(.unsupportedLocation)）。
                // 安全作用域打不开 = 真的导入不了，计入失败（以前是 print 完静默丢弃）。
                guard url.startAccessingSecurityScopedResource() else {
                    AppLog.error(.ui, "❌ Cannot read file (security scope denied): \(url.lastPathComponent)")
                    tally.failed += 1
                    continue
                }

                defer {
                    url.stopAccessingSecurityScopedResource()
                }

                do {
                    // Create bookmark data for persistent access
                    let bookmarkData = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)

                    // Store bookmark data for this file
                    await storeBookmarkData(bookmarkData, for: url)

                    // Process the file directly from its original location
                    let outcome = await libraryIndexer.processExternalFileOutcome(
                        url,
                        allowExcludedReimport: true
                    )
                    tally.record(outcome)
                    if AppLog.isEnabled(.debug, .ui) { AppLog.debug(.ui, "📥 Import outcome for \(url.lastPathComponent): \(outcome)") }

                } catch {
                    // 书签建不出来：文件以后可能打不开。以前这条只 print 就吞了 → 计入 failed。
                    AppLog.error(.ui, "❌ Failed to create bookmark for \(url.lastPathComponent): \(error)")
                    tally.failed += 1

                    // Still try to process the file even if bookmark creation fails
                    let outcome = await libraryIndexer.processExternalFileOutcome(
                        url,
                        allowExcludedReimport: true
                    )
                    tally.record(outcome)
                    if AppLog.isEnabled(.debug, .ui) { AppLog.debug(.ui, "📥 Import outcome for \(url.lastPathComponent) (no bookmark): \(outcome)") }
                }
            }

            // Show feedback
            await MainActor.run {
                guard !tally.isEmpty else { return }

                syncToastIcon = tally.icon
                syncToastColor = tally.color
                syncToastMessage = tally.summary

                withAnimation(.easeInOut(duration: 0.2)) {
                    showSyncToast = true
                }

                // Auto-hide toast after 3 seconds
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    withAnimation(.easeInOut(duration: 0.3)) {
                        showSyncToast = false
                    }
                }
            }

            // Trigger library refresh to update UI
            if tally.changedLibrary, let onManualSync = onManualSync {
                _ = await onManualSync()
            }
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                VStack(spacing: DesignTokens.space0) {
                    // Compact processing status at the top of library
                    if libraryIndexer.isIndexing && !libraryIndexer.currentlyProcessing.isEmpty {
                        HStack(spacing: DesignTokens.space8) {
                            ProgressView()
                                .scaleEffect(0.6)
                                .frame(width: 12, height: 12)

                            Text("\(Localized.processing): \(libraryIndexer.currentlyProcessing)")
                                .font(.caption2)
                                .foregroundColor(accentColor)
                                .lineLimit(1)

                            Spacer()
                        }
                        .padding(.horizontal, DesignTokens.space16)
                        .padding(.vertical, DesignTokens.space6)
                        .background(accentColor.opacity(0.05))
                    }

                    // Large section rows
                    ScrollView {
                        VStack(spacing: DesignTokens.space16) {
                            // Library title with icons that scrolls with content
                            HStack(alignment: .center) {
                                HStack(spacing: DesignTokens.space10) {
                                    Image("AppLogo")
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 32, height: 32)
                                        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius8))

                                    Text(Localized.library)
                                        .responsiveLibraryTitleFont()
                                        .foregroundColor(.primary)
                                }

                                Spacer()

                                HStack(spacing: DesignTokens.space20) {
                                    // 桌面端连接状态指示（常驻；无点击交互）
                                    // 亮绿 = 已连接；转圈 = 连接中；灰 = 未连接。
                                    // 取色口径与 SyncSettingsView 一致（isConnected ? .green : .secondary）；
                                    // 状态→文案映射的唯一实现是 IOSPassiveSyncPresenter（此处不落文案）。
                                    Group {
                                        if passiveSync.state.isConnecting {
                                            ProgressView()
                                                .scaleEffect(0.7)
                                                .progressViewStyle(CircularProgressViewStyle(tint: accentColor))
                                        } else {
                                            Circle()
                                                .fill(passiveSync.state.isConnected ? Color.green : Color.secondary)
                                                .frame(width: 10, height: 10)
                                        }
                                    }
                                    .frame(width: DesignTokens.font26, height: DesignTokens.font26)
                                    .padding(.bottom, DesignTokens.space4)

                                    // Search button (center)
                                    Button(action: {
                                        showSearch = true
                                    }) {
                                        Image(systemName: "magnifyingglass")
                                            .font(.system(size: DesignTokens.font26, weight: .medium))
                                            .foregroundColor(accentColor)
                                    }

                                    // Statistics button
                                    Button(action: {
                                        showStats = true
                                    }) {
                                        Image(systemName: "chart.bar.xaxis")
                                            .font(.system(size: DesignTokens.font26, weight: .medium))
                                            .foregroundColor(accentColor)
                                    }

                                    // Settings button
                                    Button(action: {
                                        showSettings = true
                                    }) {
                                        Image(systemName: "gearshape")
                                            .font(.system(size: DesignTokens.font26, weight: .medium))
                                            .foregroundColor(accentColor)
                                    }
                                }
                            }
                            .padding(.leading, DesignTokens.space4)
                            .padding(.trailing, DesignTokens.space4)
                            ForEach(settings.homeSections.filter(\.isVisible)) { section in
                                homeSectionView(for: section.id)
                            }
                        }
                        .padding(DesignTokens.space16)
                        .padding(.bottom, DesignTokens.space100) // Add padding for mini player
                    }
                }
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.large)
                .refreshable {
                    // 并发互斥：进行中的刷新 / 握手未结束前不重入。
                    guard !isRefreshing else { return }

                    // Provide haptic feedback for pull-to-refresh
                    let impactFeedback = UIImpactFeedbackGenerator(style: .light)
                    impactFeedback.impactOccurred()

                    isRefreshing = true
                    await runPullToRefresh()
                }

            }
            .navigationDestination(isPresented: Binding(
                get: { searchArtistToNavigate != nil },
                set: { if !$0 { searchArtistToNavigate = nil } }
            )) {
                if let artist = searchArtistToNavigate {
                    ArtistDetailScreenWrapper(artistName: artist.name, allTracks: searchArtistTracks)
                }
            }
            .navigationDestination(isPresented: Binding(
                get: { searchAlbumToNavigate != nil },
                set: { if !$0 { searchAlbumToNavigate = nil } }
            )) {
                if let album = searchAlbumToNavigate {
                    AlbumDetailScreen(album: album, allTracks: searchAlbumTracks)
                }
            }
            .navigationDestination(isPresented: Binding(
                get: { searchPlaylistToNavigate != nil },
                set: { if !$0 { searchPlaylistToNavigate = nil } }
            )) {
                if let playlist = searchPlaylistToNavigate {
                    PlaylistDetailScreen(playlist: playlist)
                }
            }
            .navigationDestination(isPresented: Binding(
                get: { playlistToNavigate != nil },
                set: { if !$0 { playlistToNavigate = nil } }
            )) {
                if let playlist = playlistToNavigate {
                    PlaylistDetailScreen(playlist: playlist)
                }
            }
            // 播放器通知驱动的导航：与上面四个 navigationDestination(isPresented:) 统一
            // （原实现为两个隐藏 NavigationLink(isActive:)，iOS 16 起已废弃）
            .navigationDestination(isPresented: Binding(
                get: { artistToNavigate != nil },
                set: { if !$0 { artistToNavigate = nil } }
            )) {
                if let artist = artistToNavigate {
                    ArtistDetailScreenWrapper(artistName: artist.name, allTracks: artistAllTracks)
                }
            }
            .navigationDestination(isPresented: Binding(
                get: { albumToNavigate != nil },
                set: { if !$0 { albumToNavigate = nil } }
            )) {
                if let album = albumToNavigate {
                    AlbumDetailScreen(album: album, allTracks: albumAllTracks)
                }
            }
            // 定位当前播放：mini 播放条长按 → 入「所有歌曲」并滚到当前行
            .navigationDestination(isPresented: $allSongsToNavigate) {
                AllSongsScreen(tracks: tracks, locateTrackId: locateTrackId)
            }
            .navigationDestination(isPresented: $showStats) {
                ListeningStatsView(database: appCoordinator.databaseManager)
            }
            // 封面毛玻璃底：走「背景修饰器」接法 —— 作为 ZStack 子节点会参与布局尺寸，
            // `scaledToFill` 的超额理想尺寸会把整页撑宽后居中裁切（2026-11-23 真机回归，见 f21a109）。
            // 位置必须在 NavigationStack **内部**的根容器上：挂在外层会被导航容器自身的视图底
            // 整个盖住（2026-11-23 真机：主界面「没做」，其余页面正常，即为这一处）。
            // 装饰底节点原地保留，玻璃生效时由容器隐藏（见 ArtworkGlassScreenBackground）。
            .background {
                ArtworkGlassScreenBackground {
                    ScreenSpecificBackgroundView(screen: .library)
                }
            }
        }
        .background(.clear)
        .toolbarBackground(.clear, for: .navigationBar)
        .toolbarBackground(.clear, for: .automatic)
        .onReceive(NotificationCenter.default.publisher(for: .tingfiSettingsDidChange)) { _ in
            settings = DeleteSettings.load()
        }
        .onReceive(NotificationCenter.default.publisher(for: .navigateToArtistFromPlayer)) { notification in
            if let userInfo = notification.userInfo,
               let artist = userInfo["artist"] as? Artist,
               let allTracks = userInfo["allTracks"] as? [Track] {
                artistToNavigate = artist
                artistAllTracks = allTracks
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .navigateToAlbumFromPlayer)) { notification in
            if let userInfo = notification.userInfo,
               let album = userInfo["album"] as? Album,
               let allTracks = userInfo["allTracks"] as? [Track] {
                albumToNavigate = album
                albumAllTracks = allTracks
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .navigateToPlaylist)) { notification in
            if let userInfo = notification.userInfo,
               let playlistId = userInfo["playlistId"] as? Int64 {
                do {
                    let playlists = try appCoordinator.databaseManager.getAllPlaylists()
                    if let playlist = playlists.first(where: { $0.id == playlistId }) {
                        playlistToNavigate = playlist
                        AppLog.info(.ui, "✅ LibraryView: Navigating to playlist \(playlist.title)")
                    }
                } catch {
                    AppLog.error(.ui, "❌ LibraryView: Failed to find playlist: \(error)")
                }
            }
        }
        .overlay(
            // Sync result toast notification
            Group {
                if showSyncToast {
                    VStack {
                        Spacer()
                        HStack {
                            Image(systemName: syncToastIcon)
                                .foregroundColor(syncToastColor)
                                .font(.system(size: DesignTokens.font16, weight: .medium))
                            Text(syncToastMessage)
                                .font(.system(size: DesignTokens.font14, weight: .medium))
                                .foregroundColor(.primary)
                        }
                        .padding(.horizontal, DesignTokens.space16)
                        .padding(.vertical, DesignTokens.space12)
                        .background(
                            RoundedRectangle(cornerRadius: DesignTokens.radius12)
                                .fill(.regularMaterial)
                                .shadow(color: .black.opacity(0.2), radius: 12, x: 0, y: 6)
                        )
                        .padding(.horizontal, DesignTokens.space20)
                        .padding(.bottom, DesignTokens.space120) // Space above mini player
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }
            .animation(.easeInOut(duration: 0.3), value: showSyncToast)
        )
        .sheet(isPresented: $showSearch) {
            SearchView(
                allTracks: tracks,
                onNavigateToArtist: { artist, tracks in
                    searchArtistToNavigate = artist
                    searchArtistTracks = tracks
                },
                onNavigateToAlbum: { album, tracks in
                    searchAlbumToNavigate = album
                    searchAlbumTracks = tracks
                },
                onNavigateToPlaylist: { playlist in
                    searchPlaylistToNavigate = playlist
                }
            )
            .accentColor(accentColor)
        }
        .sheet(isPresented: $showMusicPicker) {
            MusicFilePicker { urls in
                importMusicFiles(urls)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .locateCurrentTrack)) { _ in
            handleLocateCurrentTrack()
        }
        // 换 id 重建 NavigationStack = 先回到曲库根（深栈也适用），随后由 .task 推入「所有歌曲」
        .id(locateNavigationToken)
        .task(id: locateNavigationToken) {
            guard locateRequestPending else { return }
            locateRequestPending = false
            allSongsToNavigate = true
            AppLog.info(.ui, "✅ LibraryView: 定位请求入栈「所有歌曲」 token=\(locateNavigationToken)")
        }
    }

    /// mini 播放条长按 → 定位当前播放行（A 需求唯一消费点）。
    private func handleLocateCurrentTrack() {
        let currentStableId = playerEngine.currentTrack?.stableId
        guard LocateCurrentTrackPlan.shouldHandle(currentTrackStableId: currentStableId),
              let currentStableId else {
            AppLog.warn(.ui, "⚠️ LibraryView: 收到定位请求但没有在播曲目，忽略")
            return
        }
        AppLog.info(.ui, "✅ LibraryView: 收到定位请求 stableId=\(currentStableId)")
        locateTrackId = currentStableId
        allSongsToNavigate = false // 先复位，避免沿用上一次的入栈状态
        locateRequestPending = true
        locateNavigationToken += 1
    }

}

/// 「定位到当前播放」的纯决策（视图只负责触发，规则集中在此，可单测）。
enum LocateCurrentTrackPlan {
    /// 没有在播曲目（或 stableId 为空）→ 长按无效：不导航、不 toast、不崩溃。
    static func shouldHandle(currentTrackStableId: String?) -> Bool {
        guard let stableId = currentTrackStableId else { return false }
        return !stableId.isEmpty
    }

    /// 目标行在「所有歌曲」里的下标（按当前列表顺序）；不在列表 → nil（只入栈，不滚动）。
    static func targetRowIndex(stableId: String, in trackIds: [String]) -> Int? {
        trackIds.firstIndex(of: stableId)
    }

    /// 定位滚动的下一步。**必须先把目标行扩进数据源、再滚**：同一 runloop 里
    /// 「扩分页窗口 + scrollTo」时 List 的数据源还没含目标行，scrollTo 静默落空，
    /// 表现就是「进了所有歌曲页却停在顶部」（2026-11-20 回归的根因）。
    enum RevealStep: Equatable {
        /// 目标行不在本列表（队列来自别的列表 / 已被过滤）→ 什么都不做
        case skip
        /// 目标行还在分页窗口外 → 先把窗口扩到含它，等数据提交后再滚
        case expandLimit(Int)
        /// 目标行已在数据源里 → 可以直接滚
        case scroll
    }

    static func revealStep(stableId: String, in trackIds: [String], displayLimit: Int) -> RevealStep {
        guard let index = targetRowIndex(stableId: stableId, in: trackIds) else { return .skip }
        let requiredLimit = index + 1
        return requiredLimit > displayLimit ? .expandLimit(requiredLimit) : .scroll
    }
}
