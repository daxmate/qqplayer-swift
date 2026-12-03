//
//  MacLibraryView+Sidebar.swift
//  TingFi
//
//  `MacLibraryView` 的侧栏（2026-09-21 从 `MacLibraryView.swift` 纯搬家）：
//  分区/歌单选择、侧栏搜索框、曲库卡统计行。
//
//  2026-09-27：侧栏在「艺术家」下方直接列出自动歌单（`SmartPlaylistKind` 单一事实源）
//  与用户自建歌单（`Playlist` 表）；选择语义见 `TingFi/Services/MacLibrarySelection.swift`。
//
//  ⚠️ 可见性：被 `body` 或其它分区文件引用的成员为 internal（原 `private`）。
//
import SwiftUI

extension MacLibraryView {
    // MARK: - Sidebar

    /// 侧栏行：选中态自绘，与主列表同一套视觉语言（2026-12-03 方案 C）。
    ///
    /// 系统 `selectionHighlightStyle` 由 `MacSidebarSelectionStyleNone` 探针关掉，
    /// 这里用 `.listRowBackground` 画内缩圆角 accent 块、`.overlay` 画左侧胶囊竖条
    /// （量值全部读 `MacRowSelectionMetrics`，与列表 / 分组同源）。
    private func sidebarRow(_ title: String, systemImage: String, isSelected: Bool) -> some View {
        SidebarRow(
            title: title,
            systemImage: systemImage,
            isSelected: isSelected,
            accent: appAccentColor
        )
    }

    /// 单行视图：只为自带 `colorScheme` 而独立成小结构
    /// （`MacLibraryView.swift` 有 <600 行结构预算，不往里加新成员）。
    /// 图标统一跟 App 强调色：自绘块的浅色底上不再需要反白，也保留原先的强调色表达。
    private struct SidebarRow: View {
        let title: String
        let systemImage: String
        let isSelected: Bool
        let accent: Color

        @Environment(\.colorScheme) private var colorScheme

        var body: some View {
            Label {
                Text(title)
            } icon: {
                Image(systemName: systemImage)
                    .foregroundStyle(accent)
            }
            .listRowBackground(
                RoundedRectangle(cornerRadius: DesignTokens.radius6, style: .continuous)
                    .fill(
                        isSelected
                            ? accent.opacity(MacRowSelectionMetrics.selectedOpacity(for: colorScheme))
                            : Color.clear
                    )
                    .padding(.horizontal, MacRowSelectionMetrics.pillInsetX)
                    .padding(.vertical, MacRowSelectionMetrics.pillInsetY)
            )
            .overlay(alignment: .leading) {
                if isSelected {
                    Capsule()
                        .fill(accent.opacity(MacRowSelectionMetrics.barOpacity))
                        .frame(width: MacRowSelectionMetrics.barWidth)
                        .padding(.leading, 8)
                        .padding(.vertical, 7)
                        .allowsHitTesting(false)
                }
            }
            // 关掉系统选中实色块（表级、异步只设一次；见 MacTableSelectionStyle）
            .background(MacSidebarSelectionStyleNone())
        }
    }

    /// 分片：跨文件可见（原 private）
    var sidebar: some View {
        VStack(spacing: DesignTokens.space0) {
            MacSearchField(text: $searchText)
            List(selection: $selection) {
                // 一级分区（歌曲 / 我喜欢 / 专辑 / 艺术家）
                ForEach(MacLibrarySection.allCases) { item in
                    sidebarRow(
                        item.title,
                        systemImage: item.icon,
                        isSelected: selection == .section(item)
                    )
                    .tag(MacLibrarySelection.section(item))
                }
                // 本地 AI 推荐（P1）：规则推荐页，入口放在一级分区之下
                sidebarRow(
                    "recommendations".localized,
                    systemImage: "sparkles",
                    isSelected: selection == .recommendations
                )
                .tag(MacLibrarySelection.recommendations)
                // 智能歌单（自动歌单）：内置条目与顺序来自 `SmartPlaylistKind` 单一事实源；
                // 其后追加用户自定义规则（P1-B6 补漏：Mac 侧可新建 / 编辑 / 删除 / 查看）。
                Section {
                    ForEach(SmartPlaylistKind.allCases) { kind in
                        sidebarRow(
                            Localized.smartPlaylistTitle(kind),
                            systemImage: MacSmartPlaylistUILogic.iconName(for: kind),
                            isSelected: selection == .smartPlaylist(kind)
                        )
                        .tag(MacLibrarySelection.smartPlaylist(kind))
                    }
                    ForEach(smartRules) { rule in
                        sidebarRow(
                            rule.trimmedName.isEmpty ? Localized.smartRuleUntitled : rule.trimmedName,
                            systemImage: "line.3.horizontal.decrease.circle",
                            isSelected: selection == .smartPlaylistRule(rule.id)
                        )
                        .tag(MacLibrarySelection.smartPlaylistRule(rule.id))
                        .contextMenu {
                            Button {
                                smartRuleEditorTarget = MacSmartRuleEditorTarget(rule: rule)
                            } label: {
                                Label(Localized.smartRuleEdit, systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                smartRulePendingDelete = rule
                            } label: {
                                Label(Localized.smartRuleDelete, systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    HStack(spacing: DesignTokens.space4) {
                        Text("mac_sidebar_smart_playlists".localized)
                        Spacer()
                        Button {
                            smartRuleEditorTarget = MacSmartRuleEditorTarget(rule: nil)
                        } label: {
                            Image(systemName: "plus")
                        }
                        .buttonStyle(.borderless)
                        .help(Localized.smartRuleNew)
                        .accessibilityLabel(Localized.smartRuleNew)
                    }
                }
                // 我的列表（用户自建歌单）：标题行带「+ 新建」
                Section {
                    ForEach(playlists, id: \.id) { playlist in
                        if let id = playlist.id {
                            sidebarRow(
                                playlist.title,
                                systemImage: "list.bullet.rectangle",
                                isSelected: selection == .userPlaylist(id)
                            )
                            .tag(MacLibrarySelection.userPlaylist(id))
                        }
                    }
                } header: {
                    HStack(spacing: DesignTokens.space4) {
                        Text("mac_sidebar_my_playlists".localized)
                        Spacer()
                        Button {
                            newPlaylistName = ""
                            showNewPlaylistAlert = true
                        } label: {
                            Image(systemName: "plus")
                        }
                        .buttonStyle(.borderless)
                        .help(Localized.createNewPlaylist)
                        .accessibilityLabel(Localized.createNewPlaylist)
                    }
                }
            }
            .listStyle(.sidebar)
            // 玻璃生效时让窗底透出（关闭时恢复系统列表底色）；选中 / 悬停态不变
            .scrollContentBackground(isWindowGlassActive ? .hidden : .automatic)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: DesignTokens.space6) {
                if indexer.isIndexing {
                    ProgressView(value: indexer.indexingProgress)
                        .progressViewStyle(.linear)
                        .frame(maxWidth: .infinity)
                    Text(String(format: "indexing_progress".localized, indexer.tracksFound))
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    Button {
                        // 手动刷新语义收紧（2026-09-03 复查 A4 反馈）：先立即用 DB
                        // 真值重载列表，再排队/启动扫描。之前只 start()——扫描被占用
                        // 或启动被吞时列表不重读 DB，用户观感"点刷新没反应"；若曲库
                        // 数据已被其它路径改掉（删除/回收站/iCloud），点一下立刻对齐。
                        reloadLibrary()
                        // 2026-11-30 文件菜单 v1：排队语义下沉到 LibraryIndexer.requestScan()
                        // （唯一入口：空闲开扫、扫描中排队补扫；视图不再维护第二份排队状态）。
                        indexer.requestScan()
                    } label: {
                        MacActionLabel(title: "refresh_library".localized, systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .help("refresh_library".localized)
                    .accessibilityLabel("refresh_library".localized)
                }
            }
            .padding(DesignTokens.space8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .alert("create_new_playlist".localized, isPresented: $showNewPlaylistAlert) {
            TextField("playlist_name_placeholder".localized, text: $newPlaylistName)
            Button("create".localized) { createPlaylistFromSidebar() }
            Button("cancel".localized, role: .cancel) {}
        }
        .alert("error".localized, isPresented: sidebarCreateErrorBinding) {
            Button(Localized.ok, role: .cancel) { sidebarCreateError = nil }
        } message: {
            Text(sidebarCreateError ?? "")
        }
        .sheet(item: $smartRuleEditorTarget) { target in
            MacSmartPlaylistRuleEditorSheet(rule: target.rule) { saved in
                saveSmartRule(saved)
            }
        }
        .alert(Localized.smartRuleDeleteConfirmTitle, isPresented: smartRuleDeleteConfirmBinding) {
            Button(Localized.smartRuleDelete, role: .destructive) {
                if let rule = smartRulePendingDelete {
                    deleteSmartRule(rule)
                }
                smartRulePendingDelete = nil
            }
            Button(Localized.smartRuleCancel, role: .cancel) {
                smartRulePendingDelete = nil
            }
        }
        .onAppear { reloadSmartRules() }
        // 玻璃生效时剥离侧栏列自带的系统背板（见 MacSidebarMaterialStripper）：
        // macOS 26+ 整列由 `NSGlassEffectView` 包住内容（盖在整窗玻璃上就是米白面板 + 圆角硬边），
        // 隐藏无效、删了会带走内容 → 做法是「**摘玻璃、不换列**」：把内容搬进铺满列的普通容器，
        // 再把玻璃本体移进一个隐藏的 1×1 容器，玻璃不再参与绘制，而列仍是同一个
        // `NSSplitViewItem`（`.sidebar` behavior 不变——换列会让工具栏右侧分区垮掉、按钮跑到中间）。
        // macOS 15- 则是 `.sidebar` 材质的 `NSVisualEffectView`，直接隐藏。
        // 挂在整个侧栏外侧；关闭开关即还原并移除。
        .background {
            if isWindowGlassActive {
                MacSidebarMaterialStripper()
            }
        }
    }

    // MARK: - 新建歌单（复用既有创建流程与唯一写入口）

    /// 侧栏「+ 新建」：唯一写入口仍是 `AppCoordinator.createPlaylist`
    /// （与 MacPlaylistListView / MacTrackListView / iOS 侧同一条路径，不另起一套）。
    private func createPlaylistFromSidebar() {
        let title = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        do {
            let playlist = try appCoordinator.createPlaylist(title: title)
            NotificationCenter.default.post(name: .playlistsChanged, object: nil)
            // 新建后直接选中它（playlists 由 .playlistsChanged → reloadLibrary 刷新）
            if let id = playlist.id {
                selection = .userPlaylist(id)
            }
        } catch {
            sidebarCreateError = "playlist_create_failed".localized(with: error.localizedDescription)
            AppLog.error(.ui, "❌ MacLibraryView sidebar createPlaylist failed: \(error)")
        }
    }

    /// 新建失败弹窗开关（与 MacPlaylistListView 同款：不再静默关闭）
    private var sidebarCreateErrorBinding: Binding<Bool> {
        Binding(
            get: { sidebarCreateError != nil },
            set: { if !$0 { sidebarCreateError = nil } }
        )
    }

    // MARK: - 自定义智能歌单规则（P1-B6 补漏）

    /// 规则删除确认弹窗开关（smartRulePendingDelete 非 nil = 显示）。
    private var smartRuleDeleteConfirmBinding: Binding<Bool> {
        Binding(
            get: { smartRulePendingDelete != nil },
            set: { if !$0 { smartRulePendingDelete = nil } }
        )
    }

    /// 规则唯一读写路径：SmartPlaylistRuleStore（App Support JSON，不建表）。
    /// 与 MacPlaylistListView.reloadSmartRules() 同一条路径；加载后按同一口径回退选中项。
    private func reloadSmartRules() {
        let rules = SmartPlaylistRuleStore.load(from: SmartPlaylistRuleStore.defaultURL())
        smartRules = rules
        selection = MacLibrarySelection.resolved(
            selection,
            availableUserPlaylistIds: Set(playlists.compactMap { $0.id }),
            availableSmartRuleIds: Set(rules.map { $0.id })
        )
    }

    /// 保存规则（新建 / 编辑共用 upserting）：成功立即刷新并选中；失败提示，不静默。
    private func saveSmartRule(_ rule: SmartPlaylistRule) {
        let url = SmartPlaylistRuleStore.defaultURL()
        let updated = SmartPlaylistRuleStore.upserting(rule, into: SmartPlaylistRuleStore.load(from: url))
        guard SmartPlaylistRuleStore.save(updated, to: url) else {
            sidebarCreateError = "failed_to_save".localized
            return
        }
        smartRules = updated
        selection = .smartPlaylistRule(rule.id)
    }

    /// 删除规则：成功立即刷新；被删规则正被选中时回退到 fallback（不崩、不留白）。
    private func deleteSmartRule(_ rule: SmartPlaylistRule) {
        let url = SmartPlaylistRuleStore.defaultURL()
        let updated = SmartPlaylistRuleStore.removing(id: rule.id, from: SmartPlaylistRuleStore.load(from: url))
        guard SmartPlaylistRuleStore.save(updated, to: url) else {
            sidebarCreateError = "failed_to_save".localized
            return
        }
        smartRules = updated
        if case let .smartPlaylistRule(id) = selection, id == rule.id {
            selection = .fallback
        }
    }
}
