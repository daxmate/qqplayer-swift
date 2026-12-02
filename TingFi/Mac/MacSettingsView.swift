//
//  MacSettingsView.swift
//  TingFi
//
//  macOS settings（对齐 web 版「左侧分类导航 + 右侧内容区」布局；macOS
//  13+ Settings scene 内的 TabView 自动渲染成系统设置式左侧导航）。
//  分类：播放（EQ/睡眠定时器按钮）、界面（主题三态/强调色）、关于。
//  TingFiMac target only。
//

import AppKit
import SwiftUI

struct MacSettingsView: View {
    /// 分类图标的上色来源（根场景已由 AccentInjector 注入，换色即时生效）
    @Environment(\.appAccentColor) private var appAccentColor
    /// 设置窗玻璃是否生效（设置窗作用域环境值，见 `MacSettingsWindowGlass`）
    @Environment(\.macSettingsGlassActive) private var settingsGlassActive

    @State private var selectedCategory: MacSettingsCatalog.Category = .playback
    @State private var deleteSettings = DeleteSettings.load()
    @State private var showEQSettings = false
    /// 语言选择（设置 → 外观 → 语言）：变化时重建右侧内容区
    @AppStorage(AppLanguage.storageKey) private var appLanguageRaw = ""
    /// ⌘K 深链待滚动锚点（切分类后内容才建好 → 延后一次布局再滚）
    @State private var pendingScrollID: String?
    /// 当前短暂高亮的锚点 id（约 1.5s 后自动熄灭；环境值注入给 .settingsAnchor）
    @State private var highlightedID: String?
    @State private var highlightTask: Task<Void, Never>?

    var body: some View {
        // 左侧分类导航 + 右侧内容区（web 版布局；分类多了比顶部 tab 更合理）
        // 分类名单 = MacSettingsCatalog.Category（唯一注册表，⌘K 搜同一份）
        HStack(spacing: DesignTokens.space0) {
            List(MacSettingsCatalog.Category.allCases, id: \.self, selection: $selectedCategory) { category in
                // `Label(_:systemImage:)` 的图标不吃 `.tint`（恒为系统强调色＝蓝），
                // 故与曲库侧栏同一做法：未选中行图标显式跟 App 强调色，选中行交给系统高亮
                // （不覆盖前景色，否则选中态的对比色会被强调色顶掉）。
                Label {
                    Text(category.title)
                } icon: {
                    if category == selectedCategory {
                        Image(systemName: category.icon)
                    } else {
                        Image(systemName: category.icon)
                            .foregroundStyle(appAccentColor)
                    }
                }
                .tag(category)
            }
            .listStyle(.sidebar)
            .frame(width: 220)
            // 玻璃生效时 List 自己让路（右侧内容页同一入口 `.macSettingsGlassListBackground()`）：
            // 实测 `.listStyle(.sidebar)` 的背板来自 NSTableView 的 `_sourceListBackgroundColor`
            // + 兄弟层 `.sidebar` NSVisualEffectView；`.scrollContentBackground(.hidden)` 会同时
            // 把表格底清成透明、并让 SwiftUI 摘掉那层 `.sidebar` 效果视图（见任务验证记录）。
            .macSettingsGlassListBackground()

            Divider()

            // ScrollViewReader 提供锚点滚动（锚点 id 只能来自目录条目常量）
            ScrollViewReader { proxy in
                Group {
                    switch selectedCategory {
                    case .playback:
                        MacPlaybackSettingsView(showEQSettings: $showEQSettings)
                    case .lyrics:
                        MacLyricsSettingsView()
                    case .desktopWindows:
                        MacDesktopWindowsSettingsView()
                    case .library:
                        MacLibrarySettingsView()
                    case .download:
                        MacOnlineSettingsView()
                    case .scraping:
                        MacScrapeSettingsView()
                    case .shortcuts:
                        MacShortcutsSettingsView()
                    case .sync:
                        MacSyncSettingsView()
                    case .appearance:
                        MacAppearanceSettingsView()
                    case .recommendations:
                        MacRecommendationSettingsView()
                    case .notifications:
                        MacNotificationSettingsView()
                    case .about:
                        MacAboutSettingsView()
                    }
                }
                // 语言热切换：只重建右侧内容区（左侧分类选中态保留），并同步日期/数字 Locale
                .id(appLanguageRaw.isEmpty ? "system" : appLanguageRaw)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .environment(\.macSettingsHighlightedID, highlightedID)
                .onChange(of: pendingScrollID) { _, anchorID in
                    guard let anchorID else { return }
                    pendingScrollID = nil
                    Task { @MainActor in
                        // 切分类后的首帧目标行还没建好；等一次布局再滚（失败也不报错，
                        // 仅高亮仍生效）
                        try? await Task.sleep(nanoseconds: 150_000_000)
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo(anchorID, anchor: .center)
                        }
                        highlight(anchorID)
                    }
                }
            }
        }
        .frame(minWidth: 620, minHeight: 420)
        // 整窗玻璃原型（开关 + 未开「降低透明度」才生效；关闭逐项还原，见 `MacSettingsWindowGlass`）
        .macSettingsGlassScene()
        // 侧栏 / 标题栏的 AppKit 背板兜底剥离（只减色；生效条件与玻璃同源，失效严格还原）
        .background { MacSettingsBackdropStripper(active: settingsGlassActive, page: selectedCategory) }
        // 切页定因（A/B 对齐用）：切换时刻（epoch ms）与 settings.perf.* 同一时间基准
        .onChange(of: selectedCategory) { oldCategory, newCategory in
            AppLog.info(
                .ui,
                String(
                    format: "settings.perf.category from=%@ to=%@ t=%.0f",
                    oldCategory.rawValue,
                    newCategory.rawValue,
                    Date().timeIntervalSince1970 * 1000
                )
            )
        }
        .sheet(isPresented: $showEQSettings) {
            MacEQSettingsView()
                // sheet 是独立窗口：同样按设置窗作用域装配（随设置窗开关即时生效）
                .macSettingsGlassScene()
        }
        // 与 MacLibraryView 双向同步：任何一处写入 DeleteSettings 都会发
        // .tingfiSettingsDidChange，这里重读。
        .onReceive(NotificationCenter.default.publisher(for: .tingfiSettingsDidChange)) { _ in
            deleteSettings = DeleteSettings.load()
        }
        // search anything 设置行：定位分类 + 项（通知路径：窗口已开时命中）
        .onReceive(NotificationCenter.default.publisher(for: .macSettingsOpenCategory)) { note in
            guard let request = MacSettingsRouter.request(from: note) else { return }
            apply(request)
        }
        // 窗口后建路径：通知没订阅者会丢，这里消费 pending 兜底（⌘K 首次唤起常见）
        .onAppear {
            guard let request = MacSettingsRouter.consumePending() else { return }
            apply(request)
        }
    }

    /// 应用一次定位请求：切到分类；带项时排队滚动 + 高亮。
    private func apply(_ request: MacSettingsRouter.Request) {
        selectedCategory = request.category
        guard let itemID = request.itemID else { return }
        pendingScrollID = itemID
    }

    /// 短暂高亮目标项（约 1.5s 自动熄灭；同一项连续请求重置计时）。
    private func highlight(_ anchorID: String) {
        highlightTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) { highlightedID = anchorID }
        highlightTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) { highlightedID = nil }
        }
    }
}

// MARK: - 播放

/// 播放分类：音频（EQ 入口）、播放控制（睡眠定时按钮开关）。
private struct MacPlaybackSettingsView: View {
    @Binding var showEQSettings: Bool
    @Environment(\.appAccentColor) private var appAccentColor

    @State private var deleteSettings = DeleteSettings.load()

    var body: some View {
        Form {
            Section(Localized.audioSettings) {
                Button {
                    showEQSettings = true
                } label: {
                    HStack {
                        Image(systemName: "slider.horizontal.3")
                            .foregroundColor(appAccentColor)
                            .font(.system(size: DesignTokens.font16))
                        Text(Localized.graphicEqualizer)
                            .foregroundColor(.primary)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .settingsAnchor(MacSettingsCatalog.playbackEqualizer)
            }

            // ReplayGain（音量归一化）：设置 → 播放 → 音频
            ReplayGainSettingsControls()

            Section(Localized.playerControls) {
                Toggle(Localized.showSleepTimerButton, isOn: $deleteSettings.showSleepTimerButton)
                    .onChange(of: deleteSettings.showSleepTimerButton) { _, _ in
                        deleteSettings.save()
                    }
                    .settingsAnchor(MacSettingsCatalog.playbackSleepTimerButton)
                Toggle(Localized.visualizerEnabled, isOn: $deleteSettings.visualizerEnabled)
                    .onChange(of: deleteSettings.visualizerEnabled) { _, _ in
                        deleteSettings.save()
                    }
                    .settingsAnchor(MacSettingsCatalog.playbackVisualizer)
                Toggle(Localized.skipSilenceEnabled, isOn: $deleteSettings.skipSilenceEnabled)
                    .onChange(of: deleteSettings.skipSilenceEnabled) { _, _ in
                        deleteSettings.save()
                    }
                    .settingsAnchor(MacSettingsCatalog.playbackSkipSilence)
                Text(Localized.skipSilenceEnabledDescription)
                    .font(.caption)
                    .foregroundColor(.secondary)

                Toggle(Localized.crossfadeEnabled, isOn: $deleteSettings.crossfadeEnabled)
                    .onChange(of: deleteSettings.crossfadeEnabled) { _, _ in
                        deleteSettings.save()
                    }
                    .settingsAnchor(MacSettingsCatalog.playbackCrossfade)

                Text(Localized.crossfadeEnabledDescription)
                    .font(.caption)
                    .foregroundColor(.secondary)

                if deleteSettings.crossfadeEnabled {
                    Picker(Localized.crossfadeDuration, selection: $deleteSettings.crossfadeSeconds) {
                        ForEach(CrossfadePolicy.durationOptions, id: \.self) { seconds in
                            Text(String(format: Localized.crossfadeDurationSeconds, Int(seconds)))
                                .tag(seconds)
                        }
                    }
                    .pickerStyle(.menu)
                    .onChange(of: deleteSettings.crossfadeSeconds) { _, _ in
                        deleteSettings.save()
                    }
                    .settingsAnchor(MacSettingsCatalog.playbackCrossfadeDuration)
                }
            }
        }
        .formStyle(.grouped)
        .macSettingsGlassListBackground()
        .onReceive(NotificationCenter.default.publisher(for: .tingfiSettingsDidChange)) { _ in
            deleteSettings = DeleteSettings.load()
        }
    }
}

// MARK: - 歌词

/// 歌词分类（D3，web 版 lyric 设置对齐，平台裁剪）：字号 / 译文行 / 整体延迟校准。
/// 改动即 save() → .tingfiSettingsDidChange → MacLyricsView.applyLyricSettings() 生效。
private struct MacLyricsSettingsView: View {
    @State private var deleteSettings = DeleteSettings.load()

    var body: some View {
        Form {
            Section(Localized.lyricsDisplay) {
                VStack(alignment: .leading, spacing: DesignTokens.space8) {
                    HStack {
                        Text(Localized.lyricsFontSize)
                        Spacer()
                        Text("\(Int(deleteSettings.lyricFontSize))pt")
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $deleteSettings.lyricFontSize, in: 12 ... 22, step: 1)
                        .onChange(of: deleteSettings.lyricFontSize) { _, _ in
                            deleteSettings.save()
                        }
                }
                .settingsAnchor(MacSettingsCatalog.lyricsFontSize)
                Toggle(Localized.lyricsShowTranslation, isOn: $deleteSettings.lyricShowTranslation)
                    .onChange(of: deleteSettings.lyricShowTranslation) { _, _ in
                        deleteSettings.save()
                    }
                    .settingsAnchor(MacSettingsCatalog.lyricsShowTranslation)
                Toggle(Localized.lyricsShowRoman, isOn: $deleteSettings.lyricShowRoman)
                    .onChange(of: deleteSettings.lyricShowRoman) { _, _ in
                        deleteSettings.save()
                    }
                    .settingsAnchor(MacSettingsCatalog.lyricsShowRoman)
            }

            Section {
                VStack(alignment: .leading, spacing: DesignTokens.space8) {
                    HStack {
                        Text(Localized.lyricsOffset)
                        Spacer()
                        Text(String(format: "%+.1f s", deleteSettings.lyricOffset))
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                        Button(Localized.lyricsOffsetReset) {
                            deleteSettings.lyricOffset = 0
                            deleteSettings.save()
                        }
                        .disabled(deleteSettings.lyricOffset == 0)
                    }
                    Slider(value: $deleteSettings.lyricOffset, in: -5 ... 5, step: 0.1)
                        .onChange(of: deleteSettings.lyricOffset) { _, _ in
                            deleteSettings.save()
                        }
                }
                .settingsAnchor(MacSettingsCatalog.lyricsOffset)
            } header: {
                Text(Localized.lyricsCalibration)
            } footer: {
                Text(Localized.lyricsOffsetHint)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
        .macSettingsGlassListBackground()
        .onReceive(NotificationCenter.default.publisher(for: .tingfiSettingsDidChange)) { _ in
            deleteSettings = DeleteSettings.load()
        }
    }
}

// MARK: - 界面

/// 界面分类：外观主题三态（跟随系统/深色/浅色）+ 强调色 6 预设。
private struct MacAppearanceSettingsView: View {
    /// App 强调色（macOS 上 Color.accentColor 跟随系统而非 App tint，统一读环境值）
    @Environment(\.appAccentColor) private var appAccentColor
    /// 动作条按钮外观的持久值（String；与 MacActionButton 同一个键 → 改完即时生效）
    @AppStorage(ActionButtonStyle.storageKey) private var actionButtonStyleRaw = ActionButtonStyle.defaultStyle.rawValue
    @State private var deleteSettings = DeleteSettings.load()
    /// 语言选择（App 内热切换；跟随系统 = 空字符串）
    @AppStorage(AppLanguage.storageKey) private var appLanguageRaw = ""
    /// 播放页封面毛玻璃背景（与 iOS 同一个键 / 默认值）
    @AppStorage(PlayerGlassBackground.storageKey) private var playerGlassBackground = PlayerGlassBackground.enabledByDefault

    /// 当前生效主题（含旧数据迁移推导），Picker 绑定。
    private var theme: AppearanceTheme {
        AppearanceTheme.resolved(
            raw: deleteSettings.appearanceTheme,
            forceDarkMode: deleteSettings.forceDarkMode
        )
    }

    var body: some View {
        Form {
            Section(Localized.language) {
                Picker(Localized.language, selection: languageBinding) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.displayName).tag(language)
                    }
                }
                .pickerStyle(.menu)
                .settingsAnchor(MacSettingsCatalog.appearanceLanguage)
            }

            Section(Localized.appearanceTheme) {
                Picker(Localized.appearanceTheme, selection: themeBinding) {
                    Text(Localized.themeSystem).tag(AppearanceTheme.system)
                    Text(Localized.themeDark).tag(AppearanceTheme.dark)
                    Text(Localized.themeLight).tag(AppearanceTheme.light)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .settingsAnchor(MacSettingsCatalog.appearanceTheme)
            }

            // 页面动作条按钮外观（2026-12-02）：图标（默认）/ 文字 / 图标+文字。
            Section(Localized.buttonStyleTitle) {
                Picker(Localized.buttonStyleTitle, selection: actionButtonStyleBinding) {
                    ForEach(ActionButtonStyle.allCases) { style in
                        Text(style.localizedTitle).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .settingsAnchor(MacSettingsCatalog.appearanceActionButtonStyle)
            }

            Section(Localized.accentColor) {
                HStack(spacing: DesignTokens.space12) {
                    ForEach(MacAppearance.accentPresets, id: \.key) { preset in
                        accentSwatch(preset)
                    }
                }
                .padding(.vertical, DesignTokens.space4)
                .settingsAnchor(MacSettingsCatalog.appearanceAccentColor)
            }

            Section(Localized.playerGlassBackground) {
                Toggle(Localized.playerGlassBackground, isOn: $playerGlassBackground)
                    .settingsAnchor(MacSettingsCatalog.appearancePlayerGlassBackground)

                Text(Localized.playerGlassBackgroundFootnote)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
        .macSettingsGlassListBackground()
        .onReceive(NotificationCenter.default.publisher(for: .tingfiSettingsDidChange)) { _ in
            deleteSettings = DeleteSettings.load()
        }
    }

    /// 语言选择绑定：写持久化（含 AppleLanguages），AppStorage 触发本页重绘。
    private var languageBinding: Binding<AppLanguage> {
        Binding(
            get: { AppLanguage(rawValue: appLanguageRaw) ?? .system },
            set: { language in
                AppLanguage.apply(language)
                appLanguageRaw = language.storageValue
            }
        )
    }

    /// 动作条按钮外观绑定：@AppStorage 存 String，Picker 读写枚举。
    private var actionButtonStyleBinding: Binding<ActionButtonStyle> {
        Binding(
            get: { ActionButtonStyle.resolved(from: actionButtonStyleRaw) },
            set: { actionButtonStyleRaw = $0.rawValue }
        )
    }

    private var themeBinding: Binding<AppearanceTheme> {
        Binding(
            get: { theme },
            set: { newTheme in
                var settings = deleteSettings
                settings.appearanceTheme = newTheme.rawValue
                settings.forceDarkMode = newTheme == .dark
                settings.save()
                deleteSettings = settings
            }
        )
    }

    private func accentSwatch(_ preset: (key: String, color: Color)) -> some View {
        let isSelected = deleteSettings.accentColorName == preset.key
        return Button {
            var settings = deleteSettings
            settings.accentColorName = preset.key
            settings.save()
            deleteSettings = settings
        } label: {
            ZStack {
                Circle()
                    .fill(preset.color)
                    .frame(width: 30, height: 30)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isSelected ? appAccentColor : Color.gray.opacity(0.3),
                                lineWidth: isSelected ? 3 : 1
                            )
                    )
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: DesignTokens.font12, weight: .bold))
                        .foregroundColor(.white)
                }
            }
        }
        .buttonStyle(.plain)
        .help(Localized.accentName(preset.key))
    }
}

// MARK: - 关于

/// 关于分类：版本 / 检查更新 / 应用名 / GitHub。
private struct MacAboutSettingsView: View {
    /// App 级更新状态机（组合根注入见 TingFiMacApp；本视图只读状态 + 触发检查）。
    @Environment(MacUpdateController.self) private var updateController

    var body: some View {
        Form {
            Section(Localized.information) {
                HStack {
                    Text(Localized.version)
                    Spacer()
                    Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown")
                        .foregroundColor(.secondary)
                }
                .settingsAnchor(MacSettingsCatalog.aboutVersion)

                HStack(spacing: DesignTokens.space8) {
                    Button("update.check_now".localized) {
                        updateController.checkManually()
                    }
                    .controlSize(.small)
                    Spacer(minLength: DesignTokens.space8)
                    Text(updateStatusText)
                        .font(.system(size: DesignTokens.font12))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                .settingsAnchor(MacSettingsCatalog.aboutCheckUpdate)

                HStack {
                    Text(Localized.appName)
                    Spacer()
                    Text(Localized.tingfiName)
                        .foregroundColor(.secondary)
                }
                .settingsAnchor(MacSettingsCatalog.aboutAppName)

                Button {
                    if let url = URL(string: "https://github.com/daxmate/tingfi") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    HStack {
                        Text(Localized.githubRepository)
                            .foregroundColor(.primary)
                        Spacer()
                        Image(systemName: "arrow.up.right.square")
                            .foregroundColor(.secondary)
                            .font(.system(size: DesignTokens.font14))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .settingsAnchor(MacSettingsCatalog.aboutGitHub)
            }
        }
        .formStyle(.grouped)
        .macSettingsGlassListBackground()
    }

    /// 关于页的更新状态文案（手动检查的失败也在这里可见，可再点按钮重试）。
    private var updateStatusText: String {
        switch updateController.phase {
        case .idle:
            return "update.not_checked".localized
        case .checking:
            return "update.checking".localized
        case .upToDate:
            return "update.up_to_date".localized
        case .available(let release):
            return "update.available_short_format".localized(with: release.version.displayString)
        case .downloading:
            return "update.downloading".localized
        case .verifying:
            return "update.verifying_checksum".localized
        case .ready:
            return "update.ready_title".localized
        case .failed:
            return "update.check_failed".localized
        }
    }
}

#Preview {
    MacSettingsView()
}
