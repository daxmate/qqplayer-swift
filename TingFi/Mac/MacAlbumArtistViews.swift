//
//  MacAlbumArtistViews.swift
//  TingFi
//
//  macOS album grid, artist list, and playlist list (content columns for the
//  专辑 / 艺术家 / 播放列表 sections). TingFiMac target only.
//

import SwiftUI
import UniformTypeIdentifiers

// MARK: - Sheet item identity

/// Album / Artist 的 `id` 就是数据库主键（稳定唯一），补 Identifiable 供 `.sheet(item:)` 驱动弹窗。
/// 白框根因（2026-09-08 存档）：`.sheet(isPresented:)` 的 content 闭包在 present 瞬间读另一个
/// state 存在时序竞态 —— 可能读到 nil ⇒ 空内容 sheet（≈90×70 白框）且 SwiftUI 不自动刷新。
extension Album: Identifiable {}
extension Artist: Identifiable {}

// MARK: - Albums

struct MacAlbumGridView: View {
    let albums: [Album]
    @Binding var selectedAlbum: Album?
    @Binding var albumTracks: [Track]
    let artistNameResolver: (Track) -> String?
    let onPlayAlbum: (Album, [Track]) -> Void
    /// 详情 sheet 开关（父视图持有，支持「右键 → 进专辑」外部触发）
    @Binding var showAlbumSheet: Bool

    private let gridColumns = [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: DesignTokens.space16)]

    /// 专辑卡事实缓存（审计 M2：以前每张卡每帧 2 次整表查询）
    @Environment(MacLibraryFactsStore.self) private var facts
    /// 进专辑失败提示（审计 L7：以前只 print）
    @State private var openError: String?

    /// 专辑详情 sheet 由 item 非空驱动；`showAlbumSheet` 只保留给父层「右键 → 进专辑」外部触发。
    /// 不用 isPresented + 内容判空：present 瞬间读到 nil 会弹出空内容 sheet（白框）且卡住。
    private var albumSheetItem: Binding<Album?> {
        Binding(
            get: { showAlbumSheet ? selectedAlbum : nil },
            set: { newValue in
                guard newValue == nil else { return }
                showAlbumSheet = false
            }
        )
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: gridColumns, spacing: DesignTokens.space16) {
                ForEach(albums, id: \.id) { album in
                    let albumFacts = facts.albumFacts(for: album)
                    Button {
                        openAlbum(album)
                    } label: {
                        VStack(alignment: .leading, spacing: DesignTokens.space6) {
                            MacArtworkThumbnailFill(
                                track: albumFacts.representativeTrack,
                                cornerRadius: DesignTokens.radius8,
                                placeholderIcon: "square.stack"
                            )
                            Text(album.displayTitle)
                                .font(.callout)
                                .fontWeight(.medium)
                                .lineLimit(1)
                            Text(album.albumArtist.map(ArtistNameNormalizer.displayName) ?? String(format: "track_count".localized, albumFacts.trackCount))
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(DesignTokens.space16)
        }
        .alert("error".localized, isPresented: openErrorBinding) {
            Button(Localized.ok, role: .cancel) { openError = nil }
        } message: {
            Text(openError ?? "")
        }
        .sheet(item: albumSheetItem) { album in
            MacAlbumDetailSheet(
                album: album,
                tracks: albumTracks,
                artistNameResolver: artistNameResolver,
                onPlay: { onPlayAlbum(album, albumTracks) }
            )
        }
    }

    /// 失败弹窗开关（审计 L7）
    private var openErrorBinding: Binding<Bool> {
        Binding(
            get: { openError != nil },
            set: { if !$0 { openError = nil } }
        )
    }

    private func openAlbum(_ album: Album) {
        do {
            let tracks = try LibraryReads.tracks(albumId: album.id ?? 0)
            albumTracks = tracks
            selectedAlbum = album
            showAlbumSheet = true
        } catch {
            // 审计 L7：不再只 print（用户点卡无任何反应）
            openError = "album_load_failed".localized(with: error.localizedDescription)
            AppLog.error(.ui, "❌ openAlbum failed: \(error)")
        }
    }
}

struct MacAlbumDetailSheet: View {
    let album: Album
    let tracks: [Track]
    let artistNameResolver: (Track) -> String?
    let onPlay: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space12) {
            HStack(spacing: DesignTokens.space12) {
                MacArtworkThumbnail(
                    track: MacArtworkResolver.representativeTrack(forAlbum: album),
                    size: 120,
                    cornerRadius: DesignTokens.radius10,
                    placeholderIcon: "square.stack"
                )
                VStack(alignment: .leading, spacing: DesignTokens.space4) {
                    Text(album.displayTitle)
                        .font(.title2)
                        .fontWeight(.bold)
                    if let albumArtist = album.albumArtist, !albumArtist.isEmpty {
                        Text(ArtistNameNormalizer.displayName(albumArtist))
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                MacActionButton(title: "play".localized, systemImage: "play.fill") { onPlay() }
                    .keyboardShortcut(.return)
                MacActionButton(title: "close".localized, systemImage: "xmark") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()

            List(tracks, id: \.stableId) { track in
                HStack {
                    Text(track.displayTitle)
                        .lineLimit(1)
                    Spacer()
                    Text(artistNameResolver(track) ?? "")
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Text(MacTimeFormat.format(duration(for: track)))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            }
            .frame(minWidth: 480, minHeight: 360)
            .macSheetGlassListBackground()
        }
        .padding()
        .macSheetGlass()
    }

    private func duration(for track: Track) -> TimeInterval {
        guard let ms = track.durationMs else { return 0 }
        return Double(ms) / 1000.0
    }
}

// MARK: - Artists

struct MacArtistListView: View {
    let artists: [Artist]
    @Binding var selectedArtist: Artist?
    @Binding var artistTracks: [Track]
    let artistNameResolver: (Track) -> String?
    let onPlayArtist: (Artist, [Track]) -> Void
    /// 详情 sheet 开关（父视图持有，支持「右键 → 进歌手」外部触发）
    @Binding var showArtistSheet: Bool

    /// 歌手行曲目数缓存（审计 M2：以前每行每帧 1 次整表查询）
    @Environment(MacLibraryFactsStore.self) private var facts
    /// 进歌手失败提示（审计 L7）
    @State private var openError: String?

    /// 歌手详情 sheet 由 item 非空驱动（同 `albumSheetItem` 注释：规避 isPresented 判空白框竞态）。
    private var artistSheetItem: Binding<Artist?> {
        Binding(
            get: { showArtistSheet ? selectedArtist : nil },
            set: { newValue in
                guard newValue == nil else { return }
                showArtistSheet = false
            }
        )
    }

    var body: some View {
        List(artists, id: \.id) { artist in
            Button {
                openArtist(artist)
            } label: {
                HStack(spacing: DesignTokens.space12) {
                    // 三级回退头像：本地照片 → 代表曲目拼贴 → 首字符色块
                    MacArtistAvatar(
                        artistName: artist.name,
                        tracks: facts.artistArtworkTracks(for: artist),
                        size: 40
                    )
                    Text(ArtistNameNormalizer.displayName(artist.name))
                        .lineLimit(1)
                    Spacer()
                    Text(String(format: "track_count".localized, facts.artistTrackCount(for: artist)))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .macGlassListBackground()
        .task {
            // 头像代表曲目：一次批量预取（审计 M2：禁止逐行查库）；已查过的 id 不重取
            await facts.prefetchArtistArtworkTracks(artistIds: artists.compactMap(\.id))
        }
        .alert("error".localized, isPresented: openErrorBinding) {
            Button(Localized.ok, role: .cancel) { openError = nil }
        } message: {
            Text(openError ?? "")
        }
        .sheet(item: artistSheetItem) { artist in
            MacArtistDetailSheet(
                artist: artist,
                tracks: artistTracks,
                avatarTracks: facts.artistArtworkTracks(for: artist),
                artistNameResolver: artistNameResolver,
                onPlay: { onPlayArtist(artist, artistTracks) }
            )
        }
    }

    /// 失败弹窗开关（审计 L7）
    private var openErrorBinding: Binding<Bool> {
        Binding(
            get: { openError != nil },
            set: { if !$0 { openError = nil } }
        )
    }

    private func openArtist(_ artist: Artist) {
        do {
            let tracks = try LibraryReads.tracks(artistId: artist.id ?? 0)
            artistTracks = tracks
            selectedArtist = artist
            showArtistSheet = true
        } catch {
            // 审计 L7：不再只 print（用户点行无任何反应）
            openError = "artist_load_failed".localized(with: error.localizedDescription)
            AppLog.error(.ui, "❌ openArtist failed: \(error)")
        }
    }
}

struct MacArtistDetailSheet: View {
    let artist: Artist
    let tracks: [Track]
    /// 头像拼贴用的代表曲目（≤4 条有封面曲目；空 → 头像走首字符色块）
    var avatarTracks: [Track] = []
    let artistNameResolver: (Track) -> String?
    let onPlay: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space12) {
            HStack(spacing: DesignTokens.space12) {
                MacArtistAvatar(
                    artistName: artist.name,
                    tracks: avatarTracks,
                    size: 96
                )
                Text(ArtistNameNormalizer.displayName(artist.name))
                    .font(.title2)
                    .fontWeight(.bold)
                Spacer()
                MacActionButton(title: "play".localized, systemImage: "play.fill") { onPlay() }
                    .keyboardShortcut(.return)
                MacActionButton(title: "close".localized, systemImage: "xmark") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()

            List(tracks, id: \.stableId) { track in
                HStack {
                    Text(track.displayTitle)
                        .lineLimit(1)
                    Spacer()
                    Text(albumTitle(for: track))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Text(MacTimeFormat.format(duration(for: track)))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            }
            .frame(minWidth: 480, minHeight: 360)
            .macSheetGlassListBackground()
        }
        .padding()
        .macSheetGlass()
    }

    private func albumTitle(for track: Track) -> String {
        guard let albumId = track.albumId,
              let album = try? LibraryReads.album(id: albumId) else {
            return ""
        }
        return album.displayTitle
    }

    private func duration(for track: Track) -> TimeInterval {
        guard let ms = track.durationMs else { return 0 }
        return Double(ms) / 1000.0
    }
}

// MARK: - Playlists

/// 播放列表页详情目标：自动歌单（smart）或普通歌单（manual）。详情直接在
/// 内容区展示（2026-09-05 用户反馈：不应弹 sheet，而应像其他列表一样显示在
/// 列表/内容区），主页与详情在同一内容列内切换，返回按钮回到歌单主页。
private enum MacPlaylistDetailTarget {
    case smart(SmartPlaylistKind)
    case manual(Playlist)
    case customRule(SmartPlaylistRule)
}

struct MacPlaylistListView: View {
    @Environment(AppCoordinator.self) private var appCoordinator
    let playlists: [Playlist]
    /// Plays the whole playlist (queue = playlist tracks), used by the manual detail.
    let onPlay: (Playlist) -> Void

    @State private var smartCards: [SmartPlaylistCardInfo] = []
    @State private var smartRules: [SmartPlaylistRule] = []
    @State private var smartRuleCounts: [UUID: Int] = [:]
    @State private var ruleEditorPresented = false
    @State private var ruleEditorTarget: SmartPlaylistRule?
    @State private var rulePendingDelete: SmartPlaylistRule?
    @State private var showRuleDeleteConfirm = false
    @State private var smartCoverTracks: [SmartPlaylistKind: [Track]] = [:]
    @State private var detailTarget: MacPlaylistDetailTarget?
    @State private var showNewPlaylistAlert = false
    @State private var newPlaylistName = ""
    /// 歌单行事实缓存（审计 M2：以前每行每帧 2–3 次查询）
    @Environment(MacLibraryFactsStore.self) private var facts
    /// 卡片条重算任务句柄（审计 M2）
    @State private var smartTask: Task<Void, Never>?
    /// 新建歌单失败提示（审计 L7：以前弹窗静默关闭）
    @State private var createError: String?

    var body: some View {
        Group {
            if let detailTarget {
                detail(for: detailTarget)
            } else {
                home
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .playlistsChanged)) { _ in
            // 歌单变化 → 详情内重载（MacManualPlaylistDetailView 内部也监听），
            // 主页可见时重算卡片计数/封面
            reloadSmartCards()
        }
        // 刮削保存/批量刮削/重扫后：自动歌单卡片计数与封面可能变化（如年代分组），
        // 主页可见时一并重算（2026-09-06 单曲刮削后不刷新修复）
        .onReceive(NotificationCenter.default.publisher(for: .libraryNeedsRefresh)) { _ in
            reloadSmartCards()
        }
        .onAppear { reloadSmartRules() }
        .sheet(isPresented: $ruleEditorPresented) {
            MacSmartPlaylistRuleEditorSheet(rule: ruleEditorTarget) { saved in
                saveSmartRule(saved)
            }
        }
        .alert(Localized.smartRuleDeleteConfirmTitle, isPresented: $showRuleDeleteConfirm) {
            Button(Localized.smartRuleDelete, role: .destructive) {
                if let rule = rulePendingDelete {
                    deleteSmartRule(rule)
                }
                rulePendingDelete = nil
            }
            Button(Localized.smartRuleCancel, role: .cancel) {
                rulePendingDelete = nil
            }
        }
    }

    // MARK: 主页（自动歌单卡片 + 普通歌单列表）

    private var home: some View {
        // 2026-09-14 用户反馈：「垂直方向超出屏幕，要可以上下滚动」——原先卡片条钉在
        // List **上方**（VStack{条; Divider; List}）：卡片不参与滚动，2 行卡片（≈450pt）
        // 一占位，下面歌单只剩一小条，窗口一矮整页也滚不动。改为把卡片条搬进 List
        // 当第一段 → 整页（卡片 + 歌单）同一滚动容器，与 iOS `PlaylistsScreen`
        // （卡片与歌单同处一个 ScrollView）同一做法。
        List {
            Section {
                MacSmartPlaylistCardStrip(cards: smartCards, coverTracks: smartCoverTracks) { kind in
                    detailTarget = .smart(kind)
                }
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
            Section {
                MacSmartPlaylistRuleSection(
                    rules: smartRules,
                    counts: smartRuleCounts,
                    onOpen: { rule in
                        detailTarget = .customRule(rule)
                    },
                    onEdit: { rule in
                        ruleEditorTarget = rule
                        ruleEditorPresented = true
                    },
                    onDelete: { rule in
                        rulePendingDelete = rule
                        showRuleDeleteConfirm = true
                    },
                    onNew: {
                        ruleEditorTarget = nil
                        ruleEditorPresented = true
                    }
                )
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
            Section {
                Button {
                    newPlaylistName = ""
                    showNewPlaylistAlert = true
                } label: {
                    Label("create_new_playlist".localized, systemImage: "plus")
                }
            }

            Section {
                ForEach(playlists, id: \.id) { playlist in
                    let playlistFacts = facts.playlistFacts(for: playlist)
                    Button {
                        detailTarget = .manual(playlist)
                    } label: {
                        HStack(spacing: DesignTokens.space10) {
                            MacArtworkThumbnail(
                                track: playlistFacts.representativeTrack,
                                size: 36,
                                cornerRadius: DesignTokens.radius6,
                                placeholderIcon: "list.bullet.rectangle"
                            )
                            Text(playlist.title)
                                .lineLimit(1)
                            Spacer()
                            Text(String(format: "track_count".localized, playlistFacts.itemCount))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // 文件拖到歌单行 → 导入并加入该歌单（web 侧栏 drop 的
                    // 等价物；B 组，2026-09-03）。行级 drop 优先于窗口级。
                    .onDrop(
                        of: [UTType.fileURL],
                        isTargeted: nil
                    ) { providers in
                        guard let playlistId = playlist.id else { return false }
                        handleDrop(on: providers, playlistId: playlistId)
                        return true
                    }
                }
            }
        }
        .alert("create_new_playlist".localized, isPresented: $showNewPlaylistAlert) {
            TextField("playlist_name_placeholder".localized, text: $newPlaylistName)
            Button("create".localized) { createPlaylist() }
            Button("cancel".localized, role: .cancel) {}
        }
        .alert("error".localized, isPresented: createErrorBinding) {
            Button(Localized.ok, role: .cancel) { createError = nil }
        } message: {
            Text(createError ?? "")
        }
        .onAppear { reloadSmartCards() }
        .onDisappear { smartTask?.cancel() }
    }

    /// 失败弹窗开关（审计 L7）
    private var createErrorBinding: Binding<Bool> {
        Binding(
            get: { createError != nil },
            set: { if !$0 { createError = nil } }
        )
    }

    // MARK: 详情（内容区直接展示，2026-09-05 起不再弹 sheet）

    @ViewBuilder
    private func detail(for target: MacPlaylistDetailTarget) -> some View {
        switch target {
        case .smart(let kind):
            MacSmartPlaylistDetailView(kind: kind)
        case .manual(let playlist):
            MacManualPlaylistDetailView(
                playlist: playlist,
                onPlayAll: { onPlay(playlist) },
                onExit: { detailTarget = nil }
            )
        case .customRule(let rule):
            MacSmartPlaylistRuleDetailView(rule: rule, onExit: { detailTarget = nil })
        }
    }

    /// 文件拖到歌单行：复制入曲库并加入该歌单（web 侧栏 drop 等价物）。
    private func handleDrop(on providers: [NSItemProvider], playlistId: Int64) {
        guard !providers.isEmpty else { return }
        Task {
            var urls: [URL] = []
            for provider in providers {
                if let url = await provider.loadFileURL() {
                    urls.append(url)
                }
            }
            guard !urls.isEmpty else { return }
            await MacImportService.importFiles(urls, intoPlaylistId: playlistId)
        }
    }

    private func createPlaylist() {
        let title = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        do {
            _ = try appCoordinator.createPlaylist(title: title)
            NotificationCenter.default.post(name: .playlistsChanged, object: nil)
        } catch {
            // 审计 L7：不再弹窗静默关闭——用户至少知道没建成
            createError = "playlist_create_failed".localized(with: error.localizedDescription)
            AppLog.error(.ui, "❌ MacPlaylistListView createPlaylist failed: \(error)")
        }
    }

    /// 卡片条取数（审计 M2：一次 5 次查询，以前同步跑在 onAppear / 通知回调里）
    private func reloadSmartCards() {
        smartTask?.cancel()
        smartTask = Task { @MainActor in
            let payload = await MacSmartPlaylistLoader.cardStrip()
            guard !Task.isCancelled else { return }
            guard let payload else {
                // Keep the four cards visible with zero counts on failure.
                smartCards = SmartPlaylistKind.allCases.map {
                    SmartPlaylistCardInfo(kind: $0, title: $0.rawValue, count: 0)
                }
                smartCoverTracks = [:]
                AppLog.error(.ui, "❌ MacPlaylistListView smart cardInfos failed")
                return
            }
            smartCards = payload.cards
            smartCoverTracks = payload.covers
        }
    }

    private func reloadSmartRules() {
        smartRules = SmartPlaylistRuleStore.load(from: SmartPlaylistRuleStore.defaultURL())
        smartRuleCounts = (try? SmartPlaylistRuleEngine.counts(for: smartRules)) ?? [:]
    }

    private func saveSmartRule(_ rule: SmartPlaylistRule) {
        let url = SmartPlaylistRuleStore.defaultURL()
        let updated = SmartPlaylistRuleStore.upserting(rule, into: SmartPlaylistRuleStore.load(from: url))
        _ = SmartPlaylistRuleStore.save(updated, to: url)
        reloadSmartRules()
    }

    private func deleteSmartRule(_ rule: SmartPlaylistRule) {
        let url = SmartPlaylistRuleStore.defaultURL()
        let updated = SmartPlaylistRuleStore.removing(id: rule.id, from: SmartPlaylistRuleStore.load(from: url))
        _ = SmartPlaylistRuleStore.save(updated, to: url)
        reloadSmartRules()
    }
}
