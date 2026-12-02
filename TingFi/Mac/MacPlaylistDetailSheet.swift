//
//  MacPlaylistDetailSheet.swift
//  TingFi
//
//  macOS manual playlist detail: track list with double-click playback
//  (queue = playlist tracks), play-all, rename (alert), delete (confirmation
//  alert), and per-track context actions (add to playlist / remove from
//  playlist) via MacTrackListView's `playlistId` hook.
//  TingFiMac target only. 2026-09-05: converted from a popup sheet to an
//  in-column content view (list area), per user feedback.
//

import SwiftUI

struct MacManualPlaylistDetailView: View {
    @Environment(AppCoordinator.self) private var appCoordinator
    let playlist: Playlist
    /// Plays the whole playlist (queue = playlist tracks), provided by the host.
    let onPlayAll: () -> Void
    /// Pop back to the playlists page (also called after deleting the playlist).
    let onExit: () -> Void

    @Environment(PlayerEngine.self) private var player

    @State private var currentTitle: String
    @State private var tracks: [Track] = []
    @State private var isLoading = true
    @State private var showRenameAlert = false
    @State private var renameText = ""
    @State private var showDeleteConfirm = false

    init(
        playlist: Playlist,
        onPlayAll: @escaping () -> Void,
        onExit: @escaping () -> Void
    ) {
        self.playlist = playlist
        self.onPlayAll = onPlayAll
        self.onExit = onExit
        _currentTitle = State(initialValue: playlist.title)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space0) {
            header
            Divider()
            content
        }
        .onAppear { loadTracks() }
        // 侧栏切换自建歌单时，宿主在同一位置复用同类型 View → View identity 不变，
        // onAppear 不会再次触发，@State 里的曲目与标题会停在上一份歌单。
        // 因此在 playlist.id 变化时显式重置状态并重新读库。
        .onChange(of: playlist.id) { _, _ in
            currentTitle = playlist.title
            tracks = []
            isLoading = true
            showRenameAlert = false
            showDeleteConfirm = false
            renameText = ""
            loadTracks()
        }
        .onReceive(NotificationCenter.default.publisher(for: .playlistsChanged)) { _ in
            loadTracks()
        }
        // 曲目标签被编辑（刮削保存/批量刮削）后，歌单内曲目标题/歌手等来自 DB，
        // 需重拉才显示新值（2026-09-06 单曲刮削后歌单详情不刷新修复）
        .onReceive(NotificationCenter.default.publisher(for: .libraryNeedsRefresh)) { _ in
            loadTracks()
        }
        .alert("playlist_manage_rename".localized, isPresented: $showRenameAlert) {
            TextField("playlist_name_placeholder".localized, text: $renameText)
            Button("save".localized) { renamePlaylist() }
            Button("cancel".localized, role: .cancel) {}
        }
        .alert("delete_playlist".localized, isPresented: $showDeleteConfirm) {
            Button("delete".localized, role: .destructive) { deletePlaylist() }
            Button("cancel".localized, role: .cancel) {}
        } message: {
            Text(Localized.deletePlaylistConfirmation(currentTitle))
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: DesignTokens.space12) {
            MacArtworkThumbnail(
                track: MacArtworkResolver.representativeTrack(forPlaylist: playlist),
                size: 48,
                cornerRadius: DesignTokens.radius6,
                placeholderIcon: "list.bullet.rectangle"
            )
            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text(currentTitle)
                    .font(.title3)
                    .fontWeight(.bold)
                    .lineLimit(1)
                Text(String(format: "track_count".localized, tracks.count))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            MacActionButton(
                title: "playlist_manage_play_all".localized,
                systemImage: "play.fill"
            ) { onPlayAll() }
            MacActionButton(
                title: Localized.m3uExportMenu,
                systemImage: "square.and.arrow.up"
            ) { MacM3UActions.exportPlaylist(playlist) }
            MacActionButton(
                title: "playlist_manage_rename".localized,
                systemImage: "pencil"
            ) {
                renameText = currentTitle
                showRenameAlert = true
            }
            MacActionButton(
                title: Localized.deletePlaylist,
                systemImage: "trash",
                role: .destructive
            ) {
                showDeleteConfirm = true
            }
        }
        .padding(.horizontal, DesignTokens.space16)
        .padding(.vertical, DesignTokens.space8)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if isLoading {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if tracks.isEmpty {
            MacSmartPlaylistEmptyView(message: "playlist_manage_empty".localized, retry: nil)
        } else {
            MacTrackListView(
                tracks: tracks,
                activeTrackId: player.currentTrack?.stableId,
                isPlaying: player.isPlaying,
                artistNameResolver: resolveArtistName,
                onPlay: { track, queue in play(track, queue: queue) },
                onSelect: { _ in },
                playlistId: playlist.id,
                onPlayNext: { player.insertNext($0) }
            )
        }
    }

    // MARK: - Actions

    private func play(_ track: Track, queue: [Track]) {
        Task {
            await player.playTrack(track, queue: queue)
        }
    }

    private func renamePlaylist() {
        let title = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        do {
            try appCoordinator.renamePlaylist(playlistId: playlist.id ?? 0, newTitle: title)
            currentTitle = title
            NotificationCenter.default.post(name: .playlistsChanged, object: nil)
        } catch {
            AppLog.error(.ui, "❌ renamePlaylist failed: \(error)")
        }
    }

    private func deletePlaylist() {
        do {
            try appCoordinator.deletePlaylist(playlistId: playlist.id ?? 0)
            NotificationCenter.default.post(name: .playlistsChanged, object: nil)
            onExit()
        } catch {
            AppLog.error(.ui, "❌ deletePlaylist failed: \(error)")
        }
    }

    private func loadTracks() {
        // 切歌单期间旧曲目不得留在屏幕上；DB 读是同步的，读完即置回 false
        isLoading = true
        do {
            let items = try LibraryReads.playlistItems(playlistId: playlist.id ?? 0)
            let stableIds = items.map { $0.trackStableId }
            tracks = try LibraryReads.tracksPreservingOrder(stableIds: stableIds)
            isLoading = false
        } catch {
            AppLog.error(.ui, "❌ MacManualPlaylistDetailView loadTracks failed: \(error)")
            isLoading = false
        }
    }

    private func resolveArtistName(for track: Track) -> String? {
        try? LibraryReads.artistDisplayName(
            forTrackStableId: track.stableId,
            fallbackArtistId: track.artistId
        )
    }
}
