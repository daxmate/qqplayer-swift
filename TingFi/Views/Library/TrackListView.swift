import SwiftUI

struct TrackListView: View {
    /// App 强调色（读环境值；根注入见 ContentView / TingFiMacApp）
    @Environment(\.appAccentColor) private var accentColor
    let tracks: [Track]
    let playlist: Playlist?
    let isEditMode: Bool
    let listIdentifier: String?
    let isLikedSongsScreen: Bool

    @Environment(AppCoordinator.self) private var appCoordinator

    // Local State
    /// 排序规则（共享模型；默认按添加时间从新到旧，兼容旧 dateNewest）。
    @State private var sortSpec: TrackSortSpec = .init(field: .dateAdded, direction: .descending)
    /// 单选筛选（nil = 无筛选；共享模型，先筛后排）。
    @State private var filter: TrackFilter?
    /// 播放次数筛选上下文（只在需要时加载，见 TrackPlayCountsProvider）。
    @State private var playCountsByStableId: [String: Int] = [:]
    @State private var recentlyActedTracks: Set<String> = []
    /// 按歌手排序时的歌手名缓存（.task 按需加载，替代 sortedTracks 每次求值全表查询）
    @State private var artistSortCache: [Int64: String] = [:]
    /// 专辑名 / 年份排序缓存（album / year 字段激活时一次批量加载）
    @State private var albumSortCache: [Int64: String] = [:]
    @State private var albumYearSortCache: [Int64: Int] = [:]

    // Bulk selection state
    @State private var isBulkMode = false
    @State private var selectedTracks: Set<String> = []
    @State private var showBulkPlaylistDialog = false
    @State private var showBulkDeleteConfirmation = false
    @State private var settings = DeleteSettings.load()

    /// 定位目标行（mini 播放条长按带入；nil = 普通进入，不滚动）
    let locateTrackId: String?

    init(tracks: [Track], playlist: Playlist? = nil, isEditMode: Bool = false, listIdentifier: String? = nil, isLikedSongsScreen: Bool = false, locateTrackId: String? = nil) {
        self.tracks = tracks
        self.playlist = playlist
        self.isEditMode = isEditMode
        self.listIdentifier = listIdentifier
        self.isLikedSongsScreen = isLikedSongsScreen
        self.locateTrackId = locateTrackId
    }

    // Filtering + sorting（唯一求值入口 = TrackFiltering / TrackSorting；先筛后排）
    private var sortedTracks: [Track] {
        // CarPlay 连接时剔除不兼容格式（名单与判据的唯一入口 = CarPlayTrackFilter）
        let visible = TrackFiltering.filtered(CarPlayTrackFilter.filtered(tracks), filter: filter, context: filterContext)
        return TrackSorting.sorted(visible, by: sortSpec, context: sortContext)
    }

    /// 有筛选且筛到空（底层曲库非空）= 显示筛选空态，而不是「曲库为空」。
    private var isFilteredEmpty: Bool {
        filter != nil && !tracks.isEmpty && sortedTracks.isEmpty
    }

    private var filterContext: TrackFilterContext {
        TrackFilterContext(
            albumYearsById: albumYearSortCache,
            playCountsByStableId: playCountsByStableId
        )
    }

    private var sortContext: TrackSortContext {
        TrackSortContext(
            artistNamesById: artistSortCache,
            albumNamesById: albumSortCache,
            albumYearsById: albumYearSortCache
        )
    }

    /// 菜单字段：手动顺序只在歌单上下文出现。
    private var sortFields: [TrackSortField] {
        playlist == nil ? TrackSortField.menuOrder.filter { $0 != .manualOrder } : TrackSortField.menuOrder
    }

    /// 按当前字段准备排序上下文（歌手 / 专辑名 / 专辑年份均一次批量加载）。
    private func prepareSortContext(for field: TrackSortField) {
        switch field {
        case .artist:
            artistSortCache = buildArtistCache(for: tracks)
        case .album, .year:
            let albumIds = Array(Set(tracks.compactMap { $0.albumId }))
            do {
                let metadata = try LibraryReads.albumSortMetadata(albumIds: albumIds)
                albumSortCache = metadata.names
                albumYearSortCache = metadata.years
            } catch {
                AppLog.error(.ui, "Failed to build album sort cache: \(error)")
            }
        default:
            break
        }
    }

    private func buildArtistCache(for tracks: [Track]) -> [Int64: String] {
        // Get unique artist IDs
        let artistIds = Set(tracks.compactMap { $0.artistId })

        // Fetch all artists in one query
        var cache: [Int64: String] = [:]
        do {
            let artists = try LibraryReads.artists(ids: Array(artistIds))
            for artist in artists {
                if let id = artist.id {
                    // 简繁归一：同一歌手的繁/简两行归一到同一字形
                    cache[id] = ArtistNameNormalizer.displayName(artist.name)
                }
            }
        } catch {
            AppLog.error(.ui, "Failed to build artist cache: \(error)")
        }
        return cache
    }

    // Bulk Helpers
    private func enterBulkMode(initialSelection: String? = nil) {
        isBulkMode = true
        if let trackId = initialSelection { selectedTracks.insert(trackId) }
    }

    private func exitBulkMode() {
        isBulkMode = false
        selectedTracks.removeAll()
    }

    private func selectAll() {
        selectedTracks = Set(sortedTracks.map { $0.stableId })
    }

    /// 批量收藏：文案即目标状态（「加入喜欢」= 全部设为已喜欢），幂等，不是逐曲取反（审计 B5 · 🔴-1）。
    private func bulkAddToLikedSongs() {
        let desired = FavoriteBatchLogic.desiredState(isLikedContext: isLikedSongsScreen)
        _ = try? appCoordinator.setFavorites(trackStableIds: selectedTracksInListOrder(), isFavorite: desired)
        exitBulkMode()
    }

    /// 选中曲目按列表顺序（selectedTracks 是 Set，顺序不稳定；顺便消灭逐个 O(n) first(where:)）
    private func selectedTracksInListOrder() -> [String] {
        sortedTracks.map(\.stableId).filter { selectedTracks.contains($0) }
    }

    private func bulkDelete() {
        Task {
            // 先建 stableId → Track 字典，避免对每个选中曲目 O(n) first(where:)（总 O(n²)）
            let tracksByStableId = Dictionary(uniqueKeysWithValues: sortedTracks.map { ($0.stableId, $0) })
            let items = selectedTracks.compactMap { tracksByStableId[$0] }.map { TrackDeletionService.Item(track: $0) }
            // 删除仪式（设置分支 / 删文件 / 删 DB 引用 / 一次通知刷新）见 TrackDeletionService
            TrackDeletionService.delete(items: items)
            exitBulkMode()
        }
    }

    // Persistence
    private func loadSortPreference() {
        guard let identifier = listIdentifier else { return }
        sortSpec = TrackSortPreference.load(
            key: "sortPreference_\(identifier)",
            default: TrackSortSpec(field: .dateAdded, direction: .descending)
        )
    }

    private func saveSortPreference() {
        guard let identifier = listIdentifier else { return }
        TrackSortPreference.save(sortSpec, key: "sortPreference_\(identifier)")
    }

    /// 筛选偏好（曲库按 identifier 持久化；歌单由 PlaylistDetailScreen 内存态处理）。
    private func loadFilterPreference() {
        guard let identifier = listIdentifier else { return }
        filter = TrackFilterPreference.loadOptional(key: "filterPreference_\(identifier)")
    }

    private func saveFilterPreference() {
        guard let identifier = listIdentifier else { return }
        TrackFilterPreference.save(filter, key: "filterPreference_\(identifier)")
    }

    /// 菜单展开时按需准备筛选上下文（专辑年份 + 播放次数）。
    private func prepareFilterOptions() {
        prepareSortContext(for: .year)
        loadPlayCounts()
    }

    private func loadPlayCounts() {
        Task {
            let counts = await TrackPlayCountsProvider.shared.playCounts()
            playCountsByStableId = counts
        }
    }

    var body: some View {
        // We pass the sorted tracks and state bindings to the Inner View.
        // The Inner View observes PlayerEngine, so IT updates, but THIS view (and the Toolbar) remains stable.
        TrackListContentView(
            tracks: sortedTracks,
            playlist: playlist,
            isEditMode: isEditMode,
            isBulkMode: $isBulkMode,
            selectedTracks: $selectedTracks,
            recentlyActedTracks: $recentlyActedTracks,
            locateTrackId: locateTrackId,
            onEnterBulkMode: { id in enterBulkMode(initialSelection: id) },
            isFilteredEmpty: isFilteredEmpty,
            onClearFilter: {
                filter = nil
                saveFilterPreference()
            }
        )
        // MARK: - TOOLBAR
        // Since PlayerEngine is not observed in this view, this Toolbar will not rebuild on every frame.
        .toolbar {
            if isBulkMode {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(Localized.cancel) { exitBulkMode() }
                        .foregroundColor(accentColor)
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button(action: { selectAll() }) {
                            Label(Localized.selectAll, systemImage: "checkmark.circle")
                        }
                        Divider()
                        Button(action: { bulkAddToLikedSongs() }) {
                            Label(isLikedSongsScreen ? Localized.removeFromLiked : Localized.addToLiked, systemImage: "heart.fill")
                        }
                        .disabled(selectedTracks.isEmpty)

                        Button(action: { showBulkPlaylistDialog = true }) {
                            Label(Localized.addToPlaylist, systemImage: "music.note.list")
                        }
                        .disabled(selectedTracks.isEmpty)
                        Divider()
                        Button(role: .destructive, action: { showBulkDeleteConfirmation = true }) {
                            Label(Localized.deleteFiles, systemImage: "trash")
                        }
                        .disabled(selectedTracks.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.title3)
                            .foregroundColor(accentColor)
                            // Increase hit area
                            .padding(DesignTokens.space4)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                }
            } else {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        TrackFilterMenuContent(
                            filter: $filter,
                            options: { field in
                                TrackFiltering.options(field: field, tracks: tracks, context: filterContext)
                            },
                            onChange: saveFilterPreference,
                            onPrepare: prepareFilterOptions
                        )
                    } label: {
                        Image(
                            systemName: filter == nil
                                ? "line.3.horizontal.decrease.circle"
                                : "line.3.horizontal.decrease.circle.fill"
                        )
                        .font(.title3)
                        .foregroundColor(accentColor)
                        .padding(DesignTokens.space4)
                        .contentShape(Rectangle())
                        .simultaneousGesture(TapGesture().onEnded { prepareFilterOptions() })
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        TrackSortMenuContent(fields: sortFields, spec: $sortSpec, onSelect: saveSortPreference)
                    } label: {
                        Image(systemName: "arrow.up.arrow.down.circle")
                            .font(.title3)
                            .foregroundColor(accentColor)
                            .padding(DesignTokens.space4)
                            .contentShape(Rectangle())
                    }
                }
            }
        }
        .sheet(isPresented: $showBulkPlaylistDialog) {
            BulkPlaylistSelectionView(trackIds: Array(selectedTracks), onComplete: { exitBulkMode() })
                .accentColor(accentColor)
        }
        .alert(Localized.deleteFilesConfirmation, isPresented: $showBulkDeleteConfirmation) {
            Button(Localized.delete, role: .destructive) { bulkDelete() }
            Button(Localized.cancel, role: .cancel) { }
        } message: {
            Text(Localized.deleteFilesConfirmationMessage(selectedTracks.count))
        }
        .onAppear {
            loadSortPreference()
            loadFilterPreference()
        }
        // 排序上下文按需加载：仅当前字段需要时构建一次（替代 sortedTracks 每次求值查库）
        .task(id: sortSpec.field) {
            prepareSortContext(for: sortSpec.field)
        }
        // 筛选上下文按需加载：年份用专辑缓存；播放次数从 Provider 取（已缓存则不重复拉全表）
        .task(id: filter?.storageValue) {
            guard let filter else { return }
            switch filter.field {
            case .year:
                prepareSortContext(for: .year)
            case .playCount:
                loadPlayCounts()
            default:
                break
            }
        }
        .task(id: tracks.count) {
            prepareSortContext(for: sortSpec.field)
        }
    }
}

struct TrackListContentView: View {
    @Environment(AppServices.self) private var services
    /// App 强调色（读环境值；根注入见 ContentView / TingFiMacApp）
    @Environment(\.appAccentColor) private var accentColor
    let tracks: [Track]
    let playlist: Playlist?
    let isEditMode: Bool

    // Bindings to parent state
    @Binding var isBulkMode: Bool
    @Binding var selectedTracks: Set<String>
    @Binding var recentlyActedTracks: Set<String>
    /// 定位目标行（nil = 不滚动）
    let locateTrackId: String?
    let onEnterBulkMode: (String?) -> Void
    /// 有筛选且筛到空（底层曲库非空）→ 显示筛选空态。
    var isFilteredEmpty: Bool = false
    /// 筛选空态的「清除筛选」动作。
    var onClearFilter: () -> Void = {}

    // Only THIS view updates when the song progresses
    @Environment(PlayerEngine.self) private var playerEngine
    @Environment(AppCoordinator.self) private var appCoordinator
    /// 曲目行滑动操作的即时反馈（轻震 + 顶部提示条；唯一入口见 Views/Shared/ActionFeedback.swift）
    @Environment(ActionFeedbackCenter.self) private var actionFeedback
    @State private var settings = DeleteSettings.load()
    @State private var displayLimit = 50
    /// 待定位目标行：扩窗口后靠 `.onChange(of: displayLimit)` 接着滚（见 revealPendingRowIfPossible）
    @State private var pendingRevealId: String?
    @State private var artistNameCache: [Int64: String] = [:]
    @State private var artistDisplayNameCache: [String: String] = [:]
    private let pageSize = 50
    private let largeQueueCap = 5000

    private var displayedTracks: [Track] {
        Array(tracks.prefix(displayLimit))
    }

    private var trackDisplaySignature: String {
        "\(tracks.count)-\(tracks.first?.stableId ?? "")-\(tracks.last?.stableId ?? "")"
    }

    private func toggleSelection(for track: Track) {
        if selectedTracks.contains(track.stableId) {
            selectedTracks.remove(track.stableId)
        } else {
            selectedTracks.insert(track.stableId)
        }
    }

    private func markAsActed(_ trackId: String) {
        recentlyActedTracks.insert(trackId)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            recentlyActedTracks.remove(trackId)
        }
    }

    private func queueForPlayback(startingAt selectedTrack: Track) -> [Track] {
        guard tracks.count > largeQueueCap,
              let selectedIndex = tracks.firstIndex(where: { $0.stableId == selectedTrack.stableId }) else {
            return tracks
        }

        let endIndex = min(selectedIndex + largeQueueCap, tracks.count)
        return Array(tracks[selectedIndex ..< endIndex])
    }

    private func loadArtistNameCache() {
        do {
            artistNameCache = try LibraryReads.artistNamesById()
            let fallbackArtistIds = tracks.reduce(into: [String: Int64]()) { result, track in
                if let artistId = track.artistId {
                    result[track.stableId] = artistId
                }
            }
            artistDisplayNameCache = try LibraryReads.artistDisplayNames(
                forTrackStableIds: tracks.map(\.stableId),
                fallbackArtistIdsByStableId: fallbackArtistIds
            )
        } catch {
            AppLog.error(.ui, "Failed to load artist name cache: \(error)")
        }
    }

    private func updateArtworkWindow() {
        let visibleWindowIds = Array(displayedTracks.suffix(120)).map { $0.stableId }
        let prefetchIds = Array(tracks.dropFirst(displayLimit).prefix(20)).map { $0.stableId }
        services.artworkManager.updateVisibleArtworkWindow(
            visibleTrackIds: visibleWindowIds,
            prefetchTrackIds: prefetchIds
        )
    }

    /// 定位播放行：目标行不在分页窗口里时，先扩窗口，把「滚动」推迟到数据提交之后。
    /// 反例（2026-11-20 回归）：过去在同一个 runloop 里先 `displayLimit = n` 再 `scrollTo`，
    /// 此时 List 的数据源还没含目标行 → scrollTo 静默落空，页面停在顶部。
    /// 现在由 `.onChange(of: displayLimit)` 回收一步，扩窗口与滚动分属两次已提交的更新。
    private func revealTrack(_ stableId: String, using proxy: ScrollViewProxy) {
        pendingRevealId = stableId
        revealPendingRowIfPossible(using: proxy)
    }

    /// 按「List 数据源是否已包含目标行」决定扩窗口还是滚动（规则唯一实现在 `LocateCurrentTrackPlan`）。
    private func revealPendingRowIfPossible(using proxy: ScrollViewProxy) {
        guard let stableId = pendingRevealId else { return }

        switch LocateCurrentTrackPlan.revealStep(
            stableId: stableId,
            in: tracks.map(\.stableId),
            displayLimit: displayLimit
        ) {
        case .skip:
            // 目标不在本列表（队列来自别的列表 / 已被过滤）：不滚、不留悬挂状态
            AppLog.warn(.ui, "⚠️ TrackList: 定位目标不在列表 stableId=\(stableId)")
            pendingRevealId = nil
        case .expandLimit(let limit):
            // 先把行扩进数据源；滚动留到 onChange(of: displayLimit)（那时数据已提交）
            AppLog.info(.ui, "✅ TrackList: 定位行在分页窗口外，扩容 displayLimit \(displayLimit) → \(limit)")
            displayLimit = min(limit, tracks.count)
        case .scroll:
            // 走到这里时数据源已含目标行（由 revealStep 保证）；两个 runloop 只等 List 完成
            // 本次布局，不再依赖「数据恰好在这一跳提交」这种运气。
            pendingRevealId = nil
            AppLog.info(.ui, "✅ TrackList: 滚动到定位行 stableId=\(stableId)")
            DispatchQueue.main.async {
                DispatchQueue.main.async {
                    withAnimation { proxy.scrollTo(stableId, anchor: .center) }
                }
            }
        }
    }

    /// 有定位目标时才滚动（普通进入「所有歌曲」不会多滚一次）。
    private func revealTrackIfRequested(using proxy: ScrollViewProxy) {
        guard let locateTrackId else { return }
        revealTrack(locateTrackId, using: proxy)
    }

    private func loadNextPageIfNeeded() {
        guard displayLimit < tracks.count else { return }

        // Scroll geometry only reaches this point when the user is actually
        // near the bottom. Unlike a List row's onAppear, it is not fired by
        // UICollectionView prefetching every newly appended page.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            displayLimit = min(displayLimit + pageSize, tracks.count)
        }
    }

    var body: some View {
        if tracks.isEmpty {
            VStack(spacing: DesignTokens.space16) {
                Image(systemName: isFilteredEmpty ? "line.3.horizontal.decrease.circle" : "music.note")
                    .font(.system(size: DesignTokens.font40))
                    .foregroundColor(.secondary)
                Text(isFilteredEmpty ? "filter_empty_title".localized : Localized.noSongsFound)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                if isFilteredEmpty {
                    Button("filter_empty_action".localized, action: onClearFilter)
                        .font(.subheadline)
                        .foregroundColor(accentColor)
                } else {
                    Text(Localized.yourMusicWillAppearHere).font(.subheadline).foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, DesignTokens.space24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                List {
                    ForEach(displayedTracks, id: \.stableId) { track in
                        ZStack(alignment: .leading) {
                            HStack(spacing: DesignTokens.space0) {
                                if isBulkMode {
                                    Image(systemName: selectedTracks.contains(track.stableId) ? "checkmark.circle.fill" : "circle")
                                        .font(.title2)
                                        .foregroundColor(selectedTracks.contains(track.stableId) ? accentColor : .secondary)
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                        .onTapGesture { toggleSelection(for: track) }
                                }

                                TrackRowView(
                                    track: track,
                                    activeTrackId: playerEngine.currentTrack?.stableId,
                                    isAudioPlaying: playerEngine.isPlaying,
                                    artistName: artistDisplayNameCache[track.stableId] ?? track.artistId.flatMap { artistNameCache[$0] },
                                    onTap: {
                                        if isBulkMode {
                                            toggleSelection(for: track)
                                        } else {
                                            Task {
                                                if let playlist = playlist, let playlistId = playlist.id {
                                                    try? appCoordinator.updatePlaylistAccessed(playlistId: playlistId)
                                                    try? appCoordinator.updatePlaylistLastPlayed(playlistId: playlistId)
                                                }
                                                await appCoordinator.playTrack(track, queue: queueForPlayback(startingAt: track))
                                            }
                                        }
                                    },
                                    playlist: playlist,
                                    showDirectDeleteButton: playlist != nil && isEditMode,
                                    onEnterBulkMode: { onEnterBulkMode(track.stableId) }
                                )
                                .equatable() // Crucial for performance
                                .onLongPressGesture(minimumDuration: 0.5) {
                                    if !isBulkMode { onEnterBulkMode(track.stableId) }
                                }
                            }
                        }
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            if !isBulkMode && !recentlyActedTracks.contains(track.stableId) {
                                Button {
                                    playerEngine.insertNext(track)
                                    markAsActed(track.stableId)
                                    actionFeedback.didPlayNext()
                                } label: { Label(Localized.playNext, systemImage: "text.line.first.and.arrowtriangle.forward") }
                                    .tint(accentColor)
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            if !isBulkMode && !recentlyActedTracks.contains(track.stableId) {
                                Button {
                                    playerEngine.addToQueue(track)
                                    markAsActed(track.stableId)
                                    actionFeedback.didAddToQueue()
                                } label: { Label(Localized.addToQueue, systemImage: "text.append") }
                                    .tint(.blue)
                            }
                        }
                        .background(RoundedRectangle(cornerRadius: DesignTokens.radius12).fill(.ultraThinMaterial).opacity(0.7))
                        .padding(.horizontal, DesignTokens.space8).padding(.vertical, DesignTokens.space4)
                        .listRowSeparator(.hidden).listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    }
                }
                .listStyle(PlainListStyle())
                .scrollContentBackground(.hidden)
                .contentMargins(.bottom, 100, for: .scrollContent)
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    guard displayLimit < tracks.count,
                          geometry.containerSize.height > 0,
                          geometry.contentSize.height > geometry.containerSize.height else {
                        return false
                    }

                    let visibleBottom = max(0, geometry.contentOffset.y) + geometry.containerSize.height
                    return visibleBottom >= geometry.contentSize.height - 500
                } action: { wasNearBottom, isNearBottom in
                    guard isNearBottom, !wasNearBottom else { return }
                    loadNextPageIfNeeded()
                }
                .onAppear {
                    displayLimit = min(pageSize, tracks.count)
                    if artistNameCache.isEmpty {
                        loadArtistNameCache()
                    }
                    updateArtworkWindow()
                }
                .onChange(of: trackDisplaySignature) { _, _ in
                    displayLimit = min(pageSize, tracks.count)
                    loadArtistNameCache()
                    updateArtworkWindow()
                }
                .onChange(of: displayLimit) { _, _ in
                    updateArtworkWindow()
                    // 扩容后的下一次已提交更新：数据源此时才含目标行，再滚才不会落空
                    revealPendingRowIfPossible(using: proxy)
                }
                .onAppear { revealTrackIfRequested(using: proxy) }
                .onChange(of: locateTrackId) { _, _ in revealTrackIfRequested(using: proxy) }
            }
        }
    }
}
