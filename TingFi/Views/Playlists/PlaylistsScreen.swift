import GRDB
import SwiftUI
import UniformTypeIdentifiers
#if canImport(FoundationModels)
    import FoundationModels
#endif
struct PlaylistsScreen: View {
    /// App 强调色（读环境值；根注入见 ContentView / TingFiMacApp）
    @Environment(\.appAccentColor) private var accentColor
    @Environment(AppCoordinator.self) private var appCoordinator
    @State private var playlists: [Playlist] = []
    /// 歌单 id → 曲目（loadPlaylists 时批量加载一次，替代网格每卡片每次 body 求值查库）
    @State private var playlistTracksCache: [Int64: [Track]] = [:]
    @State private var isEditMode: Bool = false
    @State private var playlistToEdit: Playlist?
    @State private var playlistToDelete: Playlist?
    @State private var showEditDialog = false
    @State private var showDeleteConfirmation = false
    @State private var editPlaylistName = ""
    @State private var showAIPlaylistSheet = false
    @State private var showCreatePlaylist = false
    @State private var newPlaylistName = ""
    @State private var smartCardInfos: [SmartPlaylistCardInfo] = []
    @State private var smartRules: [SmartPlaylistRule] = []
    @State private var smartRuleCounts: [UUID: Int] = [:]
    @State private var ruleEditorPresented = false
    @State private var ruleEditorTarget: SmartPlaylistRule?
    @State private var rulePendingDelete: SmartPlaylistRule?
    @State private var showRuleDeleteConfirm = false
    // M3U 歌单导入（2026-12-01 B3）
    @State private var showM3UImporter = false
    @State private var showM3UAlert = false
    @State private var m3uAlertTitle = ""
    @State private var m3uAlertMessage = ""

    var body: some View {
        ZStack {
            VStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: DesignTokens.space24) {
                        // 智能歌单：内置列表 + 自定义规则 + 新建入口
                        VStack(alignment: .leading, spacing: DesignTokens.space12) {
                            Text(Localized.playlistsSectionSmart)
                                .font(.title3.weight(.semibold))

                            LazyVGrid(columns: playlistGridColumns, spacing: DesignTokens.space16) {
                                // Pinned automatic playlists — always visible (even with
                                // an empty library), never editable.
                                ForEach(smartCardInfos, id: \.kind) { info in
                                    NavigationLink {
                                        SmartPlaylistDetailScreen(kind: info.kind)
                                    } label: {
                                        SmartPlaylistCardView(info: info)
                                    }
                                    .buttonStyle(PlainButtonStyle())
                                }

                                ForEach(smartRules, id: \.id) { rule in
                                    NavigationLink {
                                        SmartPlaylistRuleDetailScreen(rule: rule)
                                    } label: {
                                        SmartPlaylistRuleCardView(rule: rule, count: smartRuleCounts[rule.id] ?? 0)
                                    }
                                    .buttonStyle(PlainButtonStyle())
                                    .contextMenu {
                                        Button {
                                            ruleEditorTarget = rule
                                            ruleEditorPresented = true
                                        } label: {
                                            Label(Localized.smartRuleEdit, systemImage: "pencil")
                                        }
                                        Button(role: .destructive) {
                                            rulePendingDelete = rule
                                            showRuleDeleteConfirm = true
                                        } label: {
                                            Label(Localized.smartRuleDelete, systemImage: "trash")
                                        }
                                    }
                                }
                                Button {
                                    ruleEditorTarget = nil
                                    ruleEditorPresented = true
                                } label: {
                                    NewSmartPlaylistRuleCardView()
                                }
                                .buttonStyle(PlainButtonStyle())
                            }
                        }

                        // 我的歌单：新建入口恒显（0 个歌单时也能建）
                        VStack(alignment: .leading, spacing: DesignTokens.space12) {
                            Text(Localized.playlistsSectionMine)
                                .font(.title3.weight(.semibold))

                            LazyVGrid(columns: playlistGridColumns, spacing: DesignTokens.space16) {
                                ForEach(playlists, id: \.id) { playlist in
                                    if isEditMode {
                                        PlaylistCardView(playlist: playlist, allTracks: playlistTracksCache[playlist.id ?? 0] ?? [], isEditMode: true, onEdit: {
                                            playlistToEdit = playlist
                                            editPlaylistName = playlist.title
                                            showEditDialog = true
                                        }, onDelete: {
                                            playlistToDelete = playlist
                                            showDeleteConfirmation = true
                                        })
                                    } else {
                                        NavigationLink {
                                            PlaylistDetailScreen(playlist: playlist)
                                        } label: {
                                            PlaylistCardView(playlist: playlist, allTracks: playlistTracksCache[playlist.id ?? 0] ?? [])
                                        }
                                        .buttonStyle(PlainButtonStyle())
                                    }
                                }

                                Button {
                                    newPlaylistName = ""
                                    showCreatePlaylist = true
                                } label: {
                                    NewPlaylistCardView()
                                }
                                .buttonStyle(PlainButtonStyle())
                            }

                            if playlists.isEmpty {
                                VStack(spacing: DesignTokens.space16) {
                                    Image(systemName: "music.note.list")
                                        .font(.system(size: DesignTokens.font40))
                                        .foregroundColor(.secondary)

                                    Text(Localized.noPlaylistsYet)
                                        .font(.headline)

                                    Text(Localized.createPlaylistsInstruction)
                                        .font(.subheadline)
                                        .foregroundColor(.secondary)
                                        .multilineTextAlignment(.center)
                                        .padding(.horizontal)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.top, DesignTokens.space12)
                            }
                        }
                    }
                    .padding(DesignTokens.space16)
                    .padding(.bottom, DesignTokens.space100) // Add padding for mini player
                }
            }
            // 封面毛玻璃底：必须走「背景修饰器」接法 —— 作为 ZStack 子节点会参与布局尺寸，
            // `scaledToFill` 的超额理想尺寸会把整页撑宽后居中裁切（2026-11-23 真机回归）。
            // 装饰底节点原地保留，玻璃生效时由容器隐藏（见 ArtworkGlassScreenBackground）。
            .background {
                ArtworkGlassScreenBackground {
                    ScreenSpecificBackgroundView(screen: .playlists)
                }
            }
            .navigationTitle(Localized.playlists)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showM3UImporter = true
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                    }
                    .accessibilityLabel(Localized.m3uImportMenu)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(isEditMode ? Localized.done : Localized.edit) {
                        withAnimation {
                            isEditMode.toggle()
                        }
                    }
                    .disabled(playlists.isEmpty)
                }
            }
            .fileImporter(
                isPresented: $showM3UImporter,
                allowedContentTypes: M3UFileTypes.all,
                allowsMultipleSelection: false
            ) { result in
                handleM3UImport(result)
            }
            .alert(m3uAlertTitle, isPresented: $showM3UAlert) {
                Button(Localized.ok, role: .cancel) { }
            } message: {
                Text(m3uAlertMessage)
            }
            .alert(Localized.editPlaylist, isPresented: $showEditDialog) {
                TextField(Localized.playlistNamePlaceholder, text: $editPlaylistName)
                Button(Localized.save) {
                    if let playlist = playlistToEdit, !editPlaylistName.isEmpty {
                        editPlaylist(playlist, newName: editPlaylistName)
                    }
                }
                .disabled(editPlaylistName.isEmpty)
                Button(Localized.cancel, role: .cancel) { }
            } message: {
                Text(Localized.enterNewName)
            }
            .alert(Localized.createPlaylist, isPresented: $showCreatePlaylist) {
                TextField(Localized.playlistNamePlaceholder, text: $newPlaylistName)
                Button(Localized.create) {
                    createPlaylist()
                }
                .disabled(newPlaylistName.isEmpty)
                Button(Localized.cancel, role: .cancel) { }
            } message: {
                Text(Localized.enterPlaylistName)
            }
            .alert(Localized.deletePlaylist, isPresented: $showDeleteConfirmation) {
                Button(Localized.delete, role: .destructive) {
                    if let playlist = playlistToDelete {
                        deletePlaylist(playlist)
                    }
                }
                Button(Localized.cancel, role: .cancel) { }
            } message: {
                if let playlist = playlistToDelete {
                    Text(Localized.deletePlaylistConfirmation(playlist.title))
                }
            }
            .onAppear {
                loadPlaylists()
            }
            .onReceive(NotificationCenter.default.publisher(for: .libraryNeedsRefresh)) { _ in
                loadPlaylists()
            }

            #if canImport(FoundationModels)
                if isAIAvailable {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Button {
                                showAIPlaylistSheet = true
                            } label: {
                                Image(systemName: "wand.and.stars")
                                    .font(.title2)
                                    .fontWeight(.semibold)
                                    .foregroundColor(.white)
                                    .frame(width: 56, height: 56)
                                    .background(Circle().fill(accentColor))
                                    .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
                            }
                            .accessibilityLabel(Localized.aiPlaylistButton)
                            .padding(.trailing, DesignTokens.space20)
                            .padding(.bottom, DesignTokens.space110) // clear the mini player
                        }
                    }
                }
            #endif
        }
        .sheet(isPresented: $ruleEditorPresented) {
            SmartPlaylistRuleEditorSheet(rule: ruleEditorTarget) { saved in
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
        .sheet(isPresented: $showAIPlaylistSheet) {
            #if canImport(FoundationModels)
                if #available(iOS 26.0, *) {
                    AIPlaylistSheet {
                        loadPlaylists()
                    }
                    .environment(appCoordinator)
                }
            #endif
        }
    }

    /// 歌单网格：两列等宽（「智能歌单」与「我的歌单」两段共用）。
    private var playlistGridColumns: [GridItem] {
        [
            GridItem(.flexible(), spacing: DesignTokens.space8),
            GridItem(.flexible(), spacing: DesignTokens.space8),
        ]
    }

    /// Only offer the AI playlist button when Apple Intelligence is actually
    /// usable on this device (model downloaded and enabled), not merely when
    /// the OS version supports it.
    private var isAIAvailable: Bool {
        #if canImport(FoundationModels)
            if #available(iOS 26.0, *) {
                if case .available = SystemLanguageModel.default.availability {
                    return true
                }
            }
        #endif
        return false
    }

    private func getAllPlaylistTracks(_ playlist: Playlist) -> [Track] {
        guard let playlistId = playlist.id else { return [] }
        do {
            let playlistItems = try appCoordinator.databaseManager.getPlaylistItems(playlistId: playlistId)
            let trackIds = playlistItems.map { $0.trackStableId }
            return try appCoordinator.databaseManager.getTracksByStableIdsPreservingOrder(trackIds)
        } catch {
            AppLog.error(.ui, "Failed to get playlist tracks: \(error)")
            return []
        }
    }

    private func loadPlaylists() {
        do {
            playlists = try appCoordinator.databaseManager.getAllPlaylists()
            // 批量取所有歌单的 tracks（替代网格里每张卡片各查两次 DB，且每次 body 求值重跑）
            var cache: [Int64: [Track]] = [:]
            for playlist in playlists {
                if let playlistId = playlist.id {
                    cache[playlistId] = getAllPlaylistTracks(playlist)
                }
            }
            playlistTracksCache = cache
        } catch {
            AppLog.error(.ui, "Failed to load playlists: \(error)")
        }
        // Pinned smart cards: keep showing entries even if the query fails
        // (count 0 placeholder), so the grid always has the four fixed cards.
        smartCardInfos = (try? SmartPlaylistStore.cardInfos()) ?? SmartPlaylistKind.allCases.map {
            SmartPlaylistCardInfo(kind: $0, title: $0.rawValue, count: 0)
        }
        loadSmartRules()
    }

    private func loadSmartRules() {
        smartRules = SmartPlaylistRuleStore.load(from: SmartPlaylistRuleStore.defaultURL())
        smartRuleCounts = (try? SmartPlaylistRuleEngine.counts(for: smartRules)) ?? [:]
    }

    private func saveSmartRule(_ rule: SmartPlaylistRule) {
        let url = SmartPlaylistRuleStore.defaultURL()
        let updated = SmartPlaylistRuleStore.upserting(rule, into: SmartPlaylistRuleStore.load(from: url))
        _ = SmartPlaylistRuleStore.save(updated, to: url)
        loadSmartRules()
    }

    private func deleteSmartRule(_ rule: SmartPlaylistRule) {
        let url = SmartPlaylistRuleStore.defaultURL()
        let updated = SmartPlaylistRuleStore.removing(id: rule.id, from: SmartPlaylistRuleStore.load(from: url))
        _ = SmartPlaylistRuleStore.save(updated, to: url)
        loadSmartRules()
    }

    private func createPlaylist() {
        let title = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        do {
            _ = try appCoordinator.createPlaylist(title: title)
            loadPlaylists()
            newPlaylistName = ""
        } catch {
            AppLog.error(.ui, "Failed to create playlist: \(error)")
        }
    }

    private func editPlaylist(_ playlist: Playlist, newName: String) {
        guard let playlistId = playlist.id else { return }
        do {
            try appCoordinator.renamePlaylist(playlistId: playlistId, newTitle: newName)
            loadPlaylists()
            playlistToEdit = nil
            editPlaylistName = ""
        } catch {
            AppLog.error(.ui, "Failed to rename playlist: \(error)")
        }
    }

    private func deletePlaylist(_ playlist: Playlist) {
        guard let playlistId = playlist.id else { return }
        do {
            try appCoordinator.deletePlaylist(playlistId: playlistId)
            loadPlaylists()
            playlistToDelete = nil
        } catch {
            AppLog.error(.ui, "Failed to delete playlist: \(error)")
        }
    }

    // MARK: - M3U 歌单导入（2026-12-01 B3）

    private func handleM3UImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            do {
                let outcome = try appCoordinator.importM3UPlaylist(from: url)
                m3uAlertTitle = Localized.m3uImportSuccessTitle
                m3uAlertMessage = Localized.m3uImportSummary(
                    playlist: outcome.playlist.title,
                    total: outcome.totalEntries,
                    matched: outcome.matchedCount,
                    unmatched: outcome.unmatchedCount,
                    duplicates: outcome.duplicateCount
                )
                showM3UAlert = true
                // 导入走的是 DB 直写 + .playlistsChanged；本页不订阅通知，显式重拉。
                loadPlaylists()
            } catch {
                if let m3uError = error as? M3UPlaylistError, case .allUnmatched = m3uError {
                    m3uAlertTitle = Localized.m3uImportNothingTitle
                } else {
                    m3uAlertTitle = Localized.m3uImportFailedTitle
                }
                m3uAlertMessage = M3UPlaylistError.message(for: error)
                showM3UAlert = true
            }
        case .failure:
            // 用户取消或系统取消：静默（取消是常态，不弹错）。
            break
        }
    }
}

#if canImport(FoundationModels)
    /// Bottom sheet behind the playlists screen's floating AI button: describe a
    /// playlist, the on-device model picks tracks (MixGenerator), and the result
    /// is saved as a regular playlist.
    @available(iOS 26.0, *)
    struct AIPlaylistSheet: View {
        @Environment(AppCoordinator.self) private var appCoordinator
        @Environment(\.dismiss) private var dismiss

        @State private var prompt = ""
        @State private var isGenerating = false
        @State private var showError = false
        @State private var showCreated = false
        @State private var createdTitle = ""
        @State private var createdTracks: [Track] = []
        @FocusState private var promptFocused: Bool

        var onCreated: () -> Void

        var body: some View {
            NavigationStack {
                VStack(alignment: .leading, spacing: DesignTokens.space20) {
                    Text(Localized.aiPlaylistDescription)
                        .font(.subheadline)
                        .foregroundColor(.secondary)

                    TextField(Localized.aiPlaylistPlaceholder, text: $prompt, axis: .vertical)
                        .lineLimit(2 ... 4)
                        .textFieldStyle(.roundedBorder)
                        .focused($promptFocused)
                        .disabled(isGenerating)
                        .onSubmit(generate)

                    if showError {
                        Text(Localized.aiPlaylistFailed)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }

                    Button(action: generate) {
                        HStack {
                            if isGenerating {
                                ProgressView()
                                    .tint(.white)
                                Text(Localized.aiPlaylistGenerating)
                            } else {
                                Image(systemName: "wand.and.stars")
                                Text(Localized.aiPlaylistGenerate)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, DesignTokens.space6)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isGenerating || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Spacer()
                }
                .padding(DesignTokens.space20)
                .navigationTitle(Localized.aiPlaylistTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(Localized.cancel) { dismiss() }
                            .disabled(isGenerating)
                    }
                }
                .onAppear { promptFocused = true }
                .alert(Localized.aiPlaylistCreatedTitle, isPresented: $showCreated) {
                    Button(Localized.play) {
                        let tracks = createdTracks
                        Task { @MainActor in
                            if let first = tracks.first {
                                await appCoordinator.playTrack(first, queue: tracks)
                            }
                            dismiss()
                        }
                    }
                    Button(Localized.done, role: .cancel) { dismiss() }
                } message: {
                    Text(Localized.aiPlaylistCreatedMessage(createdTitle, createdTracks.count))
                }
            }
            .presentationDetents([.medium])
        }

        private func generate() {
            let request = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !request.isEmpty, !isGenerating else { return }
            isGenerating = true
            showError = false

            Task { @MainActor in
                do {
                    let mix = try await MixGenerator().generate(matching: request)
                    guard !mix.tracks.isEmpty else { throw MixGenerationError.emptyLibrary }

                    let playlist = try appCoordinator.createPlaylist(title: mix.title)
                    if let playlistId = playlist.id {
                        for track in mix.tracks {
                            try appCoordinator.addToPlaylist(playlistId: playlistId, trackStableId: track.stableId)
                        }
                    }
                    onCreated()
                    createdTitle = playlist.title
                    createdTracks = mix.tracks
                    isGenerating = false
                    showCreated = true
                } catch {
                    AppLog.error(.ui, "❌ AI playlist generation failed: \(error)")
                    showError = true
                    isGenerating = false
                }
            }
        }
    }
#endif // canImport(FoundationModels)

/// Trailing tile in the playlists grid, shown only while editing. Mirrors
/// PlaylistCardView's geometry (square artwork area plus two text lines) so the
/// grid rows stay aligned alongside real playlist cards.
struct NewPlaylistCardView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space8) {
            ZStack {
                RoundedRectangle(cornerRadius: DesignTokens.radius12)
                    .fill(Color.gray.opacity(0.2))
                    .aspectRatio(1, contentMode: .fit)

                RoundedRectangle(cornerRadius: DesignTokens.radius12)
                    .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .foregroundColor(.secondary.opacity(0.5))
                    .aspectRatio(1, contentMode: .fit)

                Image(systemName: "plus")
                    .font(.system(size: DesignTokens.font40, weight: .light))
                    .foregroundColor(.secondary)
            }
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius12))
            .contentShape(RoundedRectangle(cornerRadius: DesignTokens.radius12))

            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text(Localized.createPlaylist)
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)

                // Keeps this tile the same height as the playlist cards, which
                // carry a song-count caption on their second line.
                Text(" ")
                    .font(.caption)
                    .hidden()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Localized.createPlaylist)
        .accessibilityAddTraits(.isButton)
    }
}
