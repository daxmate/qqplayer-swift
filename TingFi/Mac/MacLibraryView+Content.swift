//
//  MacLibraryView+Content.swift
//  TingFi
//
//  `MacLibraryView` 的内容区与播放动作（2026-09-21 从 `MacLibraryView.swift` 纯搬家，零行为/UI 变化）：
//  内容列表四态（歌曲/喜欢/专辑/歌手/歌单）本体，以及列表行点击后的播放与跳转动作
//  （同片理由：这些动作只被本片内容列表的行回调调用）。
//
//  ⚠️ 可见性：被 `body` 或其它分区文件引用的成员为 internal（原 `private`）。
//
import SwiftUI

extension MacLibraryView {
    // MARK: - Content

    @ViewBuilder
    /// 分片：跨文件可见（原 private）
    var contentList: some View {
        if isSearching {
            MacSearchResultsView(
                results: searchResults,
                activeTrackId: player.currentTrack?.stableId,
                isPlaying: player.isPlaying,
                artistNameResolver: resolveArtistName,
                onPlaySong: playSearchSongs,
                onPlayAlbum: playAlbum,
                onPlayArtist: playArtist,
                onOpenPlaylist: openPlaylist,
                // 搜索面歌曲右键菜单与曲库同一套（同一份实现），回调也走同一批入口
                onPlayNext: { player.insertNext($0) },
                onShowArtist: showArtist(for:),
                onShowAlbum: showAlbum(for:)
            )
        } else {
            switch selection {
            case let .section(section):
                sectionContent(section)
            case .recommendations:
                MacRecommendationView()
            case let .smartPlaylist(kind):
                // 自动歌单详情：复用既有 `MacSmartPlaylistDetailView`（不另立第二份实现）
                MacSmartPlaylistDetailView(kind: kind)
            case let .smartPlaylistRule(id):
                // 用户自定义智能歌单：复用 MacSmartPlaylistRuleDetailView（P1-B6 已有实现）；
                // 规则已不存在（如别处删除）→ 空态 + 返回，不留白。
                if let rule = smartRules.first(where: { $0.id == id }) {
                    MacSmartPlaylistRuleDetailView(
                        rule: rule,
                        onExit: { selection = .section(.tracks) }
                    )
                } else {
                    smartRuleMissingView
                }
            case let .userPlaylist(id):
                // 用户歌单详情：复用既有 `MacManualPlaylistDetailView`；
                // 快照里找不到该 id（删除瞬间）时给出空态，不崩、不留白
                if let playlist = playlists.first(where: { $0.id == id }) {
                    MacManualPlaylistDetailView(
                        playlist: playlist,
                        onPlayAll: { openPlaylist(playlist) },
                        onExit: { selection = .section(.tracks) }
                    )
                } else {
                    MacSmartPlaylistEmptyView(message: "playlist_manage_empty".localized, retry: nil)
                }
            }
        }
    }

    /// 自定义智能歌单的规则已不存在（如另一窗口删除）：空态 + 返回按钮，不留白。
    private var smartRuleMissingView: some View {
        VStack(spacing: DesignTokens.space12) {
            Image(systemName: "questionmark.circle")
                .font(.system(size: DesignTokens.font40))
                .foregroundColor(.secondary)
            Text(Localized.smartRuleMissing)
                .font(.callout)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button(Localized.back) { selection = .section(.tracks) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 一级分区内容（原五态去掉 playlists：该入口已从侧栏移除）
    @ViewBuilder
    private func sectionContent(_ section: MacLibrarySection) -> some View {
        switch section {
        case .tracks:
            MacTrackListView(
                tracks: tracks,
                activeTrackId: player.currentTrack?.stableId,
                isPlaying: player.isPlaying,
                artistNameResolver: resolveArtistName,
                onPlay: playFromTrackList,
                onSelect: { selectedTrackId = $0.stableId },
                playlistId: nil,
                onPlayNext: { player.insertNext($0) },
                onShowArtist: showArtist(for:),
                onShowAlbum: showAlbum(for:)
            )
        case .likedSongs:
            MacTrackListView(
                tracks: likedTracks,
                activeTrackId: player.currentTrack?.stableId,
                isPlaying: player.isPlaying,
                artistNameResolver: resolveArtistName,
                onPlay: playLikedTracks,
                onSelect: { selectedTrackId = $0.stableId },
                playlistId: nil,
                onPlayNext: { player.insertNext($0) },
                onShowArtist: showArtist(for:),
                onShowAlbum: showAlbum(for:)
            )
        case .albums:
            MacAlbumGridView(
                albums: albums,
                selectedAlbum: $selectedAlbum,
                albumTracks: $albumTracks,
                artistNameResolver: resolveArtistName,
                onPlayAlbum: playAlbum,
                showAlbumSheet: $showAlbumSheet
            )
        case .artists:
            MacArtistListView(
                artists: artists,
                selectedArtist: $selectedArtist,
                artistTracks: $artistTracks,
                artistNameResolver: resolveArtistName,
                onPlayArtist: playArtist,
                showArtistSheet: $showArtistSheet
            )
        case .stats:
            ListeningStatsView()
        }
    }

    // MARK: - Playback actions

    private func playFromTrackList(_ track: Track, queue: [Track]) {
        Task {
            await player.playTrack(track, queue: queue)
        }
    }

    private func playLikedTracks(_ track: Track, queue: [Track]) {
        Task {
            await player.playTrack(track, queue: queue)
        }
    }

    /// search anything 设置行：打开设置窗口并定位到分类（有项时滚到该项 + 高亮）
    /// 分片：跨文件可见（原 private）
    func openSettingsRow(_ match: MacSettingsCatalog.Match) {
        // 先开窗再投递定位请求：窗口没建好时通知没有订阅者，由 MacSettingsRouter.pending 兜底
        openSettings()
        MacSettingsRouter.open(.init(category: match.category, itemID: match.itemID))
    }

    /// 分片：跨文件可见（原 private）
    func playSearchSongs(_ track: Track, queue: [Track]) {
        Task {
            await player.playTrack(track, queue: queue)
        }
    }

    /// 分片：跨文件可见（原 private）
    func performSearch(query: String) {
        searchTask?.cancel()

        // 空查询判据在 trim 之后（只有空格的输入 → 和空串一样置空结果，不是整库）
        guard !SearchQuery.isEmpty(query) else {
            searchResults = MacSearchResults()
            return
        }

        searchTask = Task {
            // 归一唯一入口（与 iOS SearchView 同一份实现）：trim → 大小写 / 变音折叠
            let normalizedQuery = SearchQuery.normalized(query)

            // Run database queries off the main thread.
            let results = await Task.detached(priority: .userInitiated) {
                var songs: [Track] = []
                var artists: [Artist] = []
                var albums: [Album] = []
                var playlists: [Playlist] = []

                do {
                    songs = try LibraryReads.searchTracks(query: normalizedQuery, limit: 50)
                    artists = try LibraryReads.searchArtists(query: normalizedQuery, limit: 20)
                    albums = try LibraryReads.searchAlbums(query: normalizedQuery, limit: 30)
                    playlists = try LibraryReads.searchPlaylists(query: normalizedQuery, limit: 15)
                } catch {
                    AppLog.error(.ui, "❌ macOS search failed: \(error)")
                }

                return MacSearchResults(songs: songs, artists: artists, albums: albums, playlists: playlists)
            }.value

            guard !Task.isCancelled else { return }

            // 渲染期只读（MacSearchAlbumRow / MacArtistRow / MacPlaylistRow 的 body 只查缓存）
            // → 快照覆盖不到的 id 在**结果产出后**（非渲染期）显式补齐，补齐后再发布结果，不闪 0。
            // 2026-09-25：旧的「缓存未命中就同步写被观察状态」已删除（渲染期写入 → 表格重入更新死循环）。
            let facts = libraryFacts
            await facts.ensureFacts(
                albumIds: results.albums.compactMap(\.id),
                artistIds: results.artists.compactMap(\.id),
                playlistIds: results.playlists.compactMap(\.id)
            )
            guard !Task.isCancelled else { return }

            await MainActor.run {
                self.searchResults = results
            }
        }
    }

    /// 歌曲右键「进歌手」：切到歌手分组并打开对应歌手详情
    /// 分片：跨文件可见（原 private）——搜索面右键菜单与曲库共用同一批动作入口
    func showArtist(for track: Track) {
        guard let artistId = track.artistId else { return }
        do {
            artistTracks = try LibraryReads.tracks(artistId: artistId)
        } catch {
            AppLog.error(.ui, "❌ showArtist tracks failed: \(error)")
        }
        selectedArtist = artists.first { $0.id == artistId }
        guard selectedArtist != nil else { return }
        selection = .section(.artists)
        showArtistSheet = true
    }

    /// 歌曲右键「进专辑」：切到专辑分组并打开对应专辑详情
    /// 分片：跨文件可见（原 private）
    func showAlbum(for track: Track) {
        guard let albumId = track.albumId else { return }
        do {
            albumTracks = try LibraryReads.tracks(albumId: albumId)
        } catch {
            AppLog.error(.ui, "❌ showAlbum tracks failed: \(error)")
        }
        selectedAlbum = albums.first { $0.id == albumId }
        guard selectedAlbum != nil else { return }
        selection = .section(.albums)
        showAlbumSheet = true
    }

    /// 分片：跨文件可见（原 private）
    func playAlbum(_ album: Album, tracks albumTracks: [Track]) {
        guard let first = albumTracks.first else { return }
        Task {
            await player.playTrack(first, queue: albumTracks)
        }
    }

    /// 分片：跨文件可见（原 private）
    func playArtist(_ artist: Artist, tracks artistTracks: [Track]) {
        guard let first = artistTracks.first else { return }
        Task {
            await player.playTrack(first, queue: artistTracks)
        }
    }

    private func openPlaylist(_ playlist: Playlist) {
        do {
            let items = try LibraryReads.playlistItems(playlistId: playlist.id ?? 0)
            let stableIds = items.map { $0.trackStableId }
            let tracks = try LibraryReads.tracksPreservingOrder(stableIds: stableIds)
            guard let first = tracks.first else { return }
            Task {
                await player.playTrack(first, queue: tracks)
            }
        } catch {
            AppLog.error(.ui, "❌ openPlaylist failed: \(error)")
        }
    }

    /// 分片：跨文件可见（原 private）
    func togglePlayPause() {
        player.togglePlayPause()
    }
}
