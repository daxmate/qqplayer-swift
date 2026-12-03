//
//  MacSearchView.swift
//  TingFi
//
//  macOS search: sidebar-top search field + grouped results view
//  (歌曲 / 专辑 / 艺术家 / 播放列表) for the library content column.
//  TingFiMac target only — kept out of the iOS target via pbxproj
//  membership exceptions.
//

import SwiftUI

// MARK: - 编辑菜单「查找…」⌘F

/// 编辑菜单保留系统默认整组（撤销/重做、剪切/复制/粘贴、全选、自动填充等一律不动），
/// 这里只补「查找…」的落点：把当前窗口的搜索框交成第一响应者。
/// 不替换 Undo/Cut/Copy/Paste/Select All/AutoFill，也不做列表 Delete 键。
@MainActor
enum MacEditFind {
    /// 曲库侧栏搜索框（MacSearchField）的稳定标识
    static let libraryFieldIdentifier = "tingfi.librarySearch.field"
    /// 在线搜索 sheet 搜索框的稳定标识
    static let onlineFieldIdentifier = "tingfi.onlineSearch.field"

    /// 按优先级在当前 key window 里尝试交权：
    /// 1. ⌘K 搜索浮层（已打开时它才是用户眼前的那一个，不能把焦点抢回侧栏）
    /// 2. 在线搜索 sheet
    /// 3. 曲库侧栏搜索框
    /// 都找不到（设置窗在前台、侧栏被收起等）返回 false，不报错、不弹窗。
    @discardableResult
    static func perform() -> Bool {
        // 保留 placeholder 兜底：accessibilityIdentifier 在 SwiftUI TextField 上
        // 会挂到包装视图甚至丢失，按 id 命中不了时只能靠 placeholder 定位。
        if MacTextFieldFocus.makeFirstResponder(
            identifier: MacSearchAnythingLayer.searchFieldIdentifier,
            placeholderFallback: MacSearchAnythingLayer.searchPlaceholder
        ) {
            return true
        }
        if MacTextFieldFocus.makeFirstResponder(
            identifier: onlineFieldIdentifier,
            placeholderFallback: "online_search_placeholder".localized
        ) {
            return true
        }
        return MacTextFieldFocus.makeFirstResponder(
            identifier: libraryFieldIdentifier,
            placeholderFallback: "search_placeholder".localized
        )
    }
}

// MARK: - Search results model

/// Result buckets returned by the shared library search APIs (`LibraryReads`).
struct MacSearchResults {
    var songs: [Track] = []
    var artists: [Artist] = []
    var albums: [Album] = []
    var playlists: [Playlist] = []

    var isEmpty: Bool {
        songs.isEmpty && artists.isEmpty && albums.isEmpty && playlists.isEmpty
    }
}

// MARK: - Search field (sidebar top)

/// macOS-style search field: magnifier icon + text field + clear button.
struct MacSearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: DesignTokens.space6) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.secondary)
            TextField("search_placeholder".localized, text: $text)
                .textFieldStyle(.plain)
                .accessibilityIdentifier(MacEditFind.libraryFieldIdentifier)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .help("search_clear".localized)
            }
        }
        .padding(.horizontal, DesignTokens.space8)
        .padding(.vertical, DesignTokens.space6)
        .background(RoundedRectangle(cornerRadius: DesignTokens.radius6).fill(Color.gray.opacity(0.15)))
        .padding(.horizontal, DesignTokens.space8)
        .padding(.top, DesignTokens.space8)
    }
}

// MARK: - Search results (content column)

/// Grouped search results: 歌曲 / 专辑 / 艺术家 / 播放列表 sections in a List.
struct MacSearchResultsView: View {
    /// App 强调色（歌曲行自绘选中态用）
    @Environment(\.appAccentColor) private var appAccentColor
    let results: MacSearchResults
    let activeTrackId: String?
    let isPlaying: Bool
    let artistNameResolver: (Track) -> String?
    let onPlaySong: (Track, [Track]) -> Void
    let onPlayAlbum: (Album, [Track]) -> Void
    let onPlayArtist: (Artist, [Track]) -> Void
    let onOpenPlaylist: (Playlist) -> Void
    /// 曲目右键「下一首播放 / 进歌手 / 进专辑」：与曲库同一套菜单项，回调由宿主提供
    let onPlayNext: (Track) -> Void
    let onShowArtist: (Track) -> Void
    let onShowAlbum: (Track) -> Void

    @State private var selectedAlbum: Album?
    @State private var selectedArtist: Artist?
    @State private var albumTracks: [Track] = []
    @State private var artistTracks: [Track] = []
    @State private var showAlbumSheet = false
    @State private var showArtistSheet = false
    /// 歌曲行的选中态：macOS 惯例「单击选中高亮、双击播放」（List 原生 selection + primaryAction）
    @State private var selectedSongIds = Set<String>()
    /// 曲目右键菜单状态（与曲库 / ⌘K 浮层同一份实现，见 MacTrackContextMenu.swift）
    @State private var menu = MacTrackMenuModel()

    /// 详情 sheet 由 item 非空驱动（同 MacAlbumArtistViews：isPresented + 内容判空在 present
    /// 瞬间可能读到 nil ⇒ 空内容白框且卡住；Bool 仍保留，供右键「进歌手 / 进专辑」置真）
    private var albumSheetItem: Binding<Album?> {
        Binding(
            get: { showAlbumSheet ? selectedAlbum : nil },
            set: { newValue in
                guard newValue == nil else { return }
                showAlbumSheet = false
            }
        )
    }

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
        Group {
            if results.isEmpty {
                emptyView
            } else {
                List(selection: $selectedSongIds) {
                    if !results.songs.isEmpty {
                        Section("search_section_songs".localized) {
                            ForEach(results.songs, id: \.stableId) { track in
                                MacSearchSongRow(
                                    track: track,
                                    artistName: artistNameResolver(track),
                                    isActive: track.stableId == activeTrackId,
                                    isPlaying: isPlaying
                                )
                                // 只有歌曲行有 `.tag`：选中态走统一入口，多选（⌘/Shift）
                                // 语义由 List 原生 selection 提供，探针关掉系统实色块
                                .macRowSelection(
                                    isSelected: selectedSongIds.contains(track.stableId),
                                    accent: appAccentColor
                                )
                                .tag(track.stableId)
                            }
                        }
                    }

                    if !results.albums.isEmpty {
                        Section("search_section_albums".localized) {
                            ForEach(results.albums, id: \.id) { album in
                                MacSearchAlbumRow(album: album) { openAlbum(album) }
                            }
                        }
                    }

                    if !results.artists.isEmpty {
                        Section("search_section_artists".localized) {
                            ForEach(results.artists, id: \.id) { artist in
                                MacSearchArtistRow(artist: artist) { openArtist(artist) }
                            }
                        }
                    }

                    if !results.playlists.isEmpty {
                        Section("search_section_playlists".localized) {
                            ForEach(results.playlists, id: \.id) { playlist in
                                MacSearchPlaylistRow(playlist: playlist) { onOpenPlaylist(playlist) }
                            }
                        }
                    }
                }
                // 歌曲行：单击选中高亮（List 原生 selection），双击播放（primaryAction）；
                // 右键菜单与曲库同一份实现（菜单项 / 动作语义完全一致）
                .contextMenu(forSelectionType: String.self) { selectedIDs in
                    if let id = selectedIDs.first,
                       let track = results.songs.first(where: { $0.stableId == id }) {
                        MacTrackContextMenuContent(
                            track: track,
                            model: menu,
                            onPlay: { onPlaySong(track, results.songs) },
                            onPlayNext: onPlayNext,
                            onShowArtist: onShowArtist,
                            onShowAlbum: onShowAlbum
                        )
                    }
                } primaryAction: { selectedIDs in
                    if let id = selectedIDs.first,
                       let track = results.songs.first(where: { $0.stableId == id }) {
                        onPlaySong(track, results.songs)
                    }
                }
                .macTrackMenu(menu)
                .macGlassListBackground()
            }
        }
        .sheet(item: albumSheetItem) { album in
            MacAlbumDetailSheet(
                album: album,
                tracks: albumTracks,
                artistNameResolver: artistNameResolver,
                onPlay: { onPlayAlbum(album, albumTracks) }
            )
        }
        .sheet(item: artistSheetItem) { artist in
            MacArtistDetailSheet(
                artist: artist,
                tracks: artistTracks,
                artistNameResolver: artistNameResolver,
                onPlay: { onPlayArtist(artist, artistTracks) }
            )
        }
    }

    private var emptyView: some View {
        VStack(spacing: DesignTokens.space12) {
            Image(systemName: "magnifyingglass.circle")
                .font(.system(size: DesignTokens.font44))
                .foregroundColor(.secondary)
            Text("search_no_results".localized)
                .font(.title3)
            Text("search_no_results_hint".localized)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func openAlbum(_ album: Album) {
        do {
            albumTracks = try LibraryReads.tracks(albumId: album.id ?? 0)
            selectedAlbum = album
            showAlbumSheet = true
        } catch {
            AppLog.error(.ui, "❌ macOS search openAlbum failed: \(error)")
        }
    }

    private func openArtist(_ artist: Artist) {
        do {
            artistTracks = try LibraryReads.tracks(artistId: artist.id ?? 0)
            selectedArtist = artist
            showArtistSheet = true
        } catch {
            AppLog.error(.ui, "❌ macOS search openArtist failed: \(error)")
        }
    }
}

// MARK: - Result rows

private struct MacSearchSongRow: View {
    /// App 强调色（macOS 上 Color.accentColor 跟随系统而非 App tint，统一读环境值）
    @Environment(\.appAccentColor) private var appAccentColor
    let track: Track
    let artistName: String?
    let isActive: Bool
    let isPlaying: Bool

    // 单击选中 / 双击播放交给 List 原生 selection + primaryAction；
    // 行内不再是 Button（否则点击会直接播放，且吞掉选中手势）
    var body: some View {
        HStack(spacing: DesignTokens.space8) {
            // 行内封面：复用全项目唯一入口 MacArtworkThumbnail（与曲库列表 / ⌘K 浮层对齐）。
            // 正在播放的行在封面右下角叠一个小喇叭角标，替代原来的整列图标。
            MacArtworkThumbnail(track: track, size: 28, cornerRadius: DesignTokens.radius4)
                .overlay(alignment: .bottomTrailing) {
                    if isActive {
                        Image(systemName: isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                            .font(.system(size: DesignTokens.font9, weight: .semibold))
                            .foregroundColor(appAccentColor)
                            .padding(DesignTokens.space2)
                            .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                            .offset(x: 3, y: 3)
                    }
                }
                .frame(width: 28)

            Text(track.displayTitle)
                .lineLimit(1)
                .fontWeight(isActive ? .semibold : .regular)

            Spacer()

            if let artistName, !artistName.isEmpty {
                Text(artistName)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Text(MacTimeFormat.format(duration(for: track)))
                .foregroundColor(.secondary)
                .monospacedDigit()
        }
        .contentShape(Rectangle())
        // 去掉 Button 后仍保留可读语义：标题 + 歌手 + 时长合并成一行朗读
        .accessibilityElement(children: .combine)
    }

    private func duration(for track: Track) -> TimeInterval {
        guard let ms = track.durationMs else { return 0 }
        return Double(ms) / 1000.0
    }
}

private struct MacSearchAlbumRow: View {
    let album: Album
    let onOpen: () -> Void

    /// 卡片事实缓存（审计 M2：以前每行每帧一次整表查询）
    @Environment(MacLibraryFactsStore.self) private var facts

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: DesignTokens.space8) {
                MacArtworkThumbnail(
                    track: facts.albumFacts(for: album).representativeTrack,
                    size: 28,
                    cornerRadius: DesignTokens.radius4,
                    placeholderIcon: "square.stack"
                )

                Text(album.displayTitle)
                    .lineLimit(1)

                Spacer()

                if let albumArtist = album.albumArtist, !albumArtist.isEmpty {
                    Text(ArtistNameNormalizer.displayName(albumArtist))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct MacSearchArtistRow: View {
    let artist: Artist
    let onOpen: () -> Void

    /// 歌手曲目数缓存（审计 M2）
    @Environment(MacLibraryFactsStore.self) private var facts

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: DesignTokens.space8) {
                Image(systemName: "music.mic")
                    .foregroundColor(.secondary)
                    .frame(width: 16)

                Text(ArtistNameNormalizer.displayName(artist.name))
                    .lineLimit(1)

                Spacer()

                Text(String(format: "track_count".localized, facts.artistTrackCount(for: artist)))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct MacSearchPlaylistRow: View {
    let playlist: Playlist
    let onOpen: () -> Void

    /// 歌单事实缓存（审计 M2）
    @Environment(MacLibraryFactsStore.self) private var facts

    var body: some View {
        let playlistFacts = facts.playlistFacts(for: playlist)
        Button(action: onOpen) {
            HStack(spacing: DesignTokens.space8) {
                MacArtworkThumbnail(
                    track: playlistFacts.representativeTrack,
                    size: 28,
                    cornerRadius: DesignTokens.radius4,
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
    }
}
