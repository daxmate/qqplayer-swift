//
//  MacLyricsView.swift
//  TingFi
//
//  macOS lyrics panel: same visual language as the iOS full-screen lyrics
//  page (distance-graded typography, accent active line + glow, vertical
//  centering, edge fades, glass empty-state card, spring scrolling).
//  Karaoke mode keeps speed / single-line loop / AB loop controls
//  (MacKaraokeControlBar, macOS 单行样式). TingFiMac target only — kept
//  out of the iOS target via pbxproj membership exceptions.
//

import AppKit
import SwiftUI

struct MacLyricsView: View {
    /// App 强调色（macOS 上 Color.accentColor 跟随系统而非 App tint，统一读环境值）
    /// 分片：跨文件可见（原 private）
    @Environment(\.appAccentColor) var appAccentColor
    /// 整窗玻璃生效（读顶层注入的环境值：只用来把面板底色改为透明，其余布局不动）
    @Environment(\.macWindowGlassActive) var windowGlassActive
    let lyrics: Lyrics?
    let currentTime: TimeInterval
    /// 静态展示（空闲态「上次播放」）：只铺歌词，不做逐行高亮 / 自动滚动 / karaoke 驱动。
    var isStaticDisplay = false
    let isLoading: Bool
    /// 是否大画面（跟唱或双击放大）：控制跟唱 mic 入口显示（普通态 mic 在播放区控制行）
    let isFullscreen: Bool
    /// 双击歌词：由宿主决定（普通态放大 / 放大态缩回 / 跟唱态退跟唱+缩回）
    let onToggleExpand: () -> Void
    /// 歌词搜索入口（播放页 sheet 弹出 MacLyricsSearchView）
    let onLyricsSearch: () -> Void
    /// 歌词时间轴对齐入口（nil = 不显示；可见性由宿主按「有无当前曲目」决定）
    var onAlignTimeline: (() -> Void)?
    /// 恢复原歌词时间轴（nil = 不显示）
    var onRevertTimeline: (() -> Void)?
    /// 入口不可用原因（非 nil = 图标置灰 + tooltip 说明；菜单项仍可点，点击后由动作层给出准确提示）
    var alignTimelineUnavailableReason: String?
    /// 当前曲目是否已有对齐产物（true = 换带勾图标）
    var hasAlignedTimeline: Bool = false
    /// 面板布局实测（居中日志核对 panelH / availableH 用；nil = 宿主未提供）
    var panelGeometry: LyricsCenterMetrics.PanelGeometry?

    /// 分片：跨文件可见（原 private）
    @Environment(KaraokeController.self) var karaoke

    /// 跟唱歌词区焦点（用户 2026-10-10）：进入跟唱时把焦点交给歌词区，使窗口
    /// firstResponder 离开任何文本输入框——否则 MacKeyboardShortcuts.handle 的
    /// 「文本焦点放行」守卫会挡掉录成字母键（j/k…）的跟唱快捷键。
    /// 决策在此（@FocusState = 谁该有焦点）；AppKit 兜底见 resignTextInputFocusIfNeeded
    /// （同 MacSearchAnythingLayer 先例）。
    @FocusState private var lyricsFocused: Bool

    /// 歌词设置（D3，web 版 lyric 设置对齐）：字号/译文行/整体延迟校准。
    /// 启动与 tingfiSettingsDidChange 时从 DeleteSettings 刷新；offset 同时
    /// 注入 KaraokeController（跟唱 tick/跳句共用同一歌词时间轴）。
    /// 字号（12–22pt，默认 15）语义 = 整体缩放系数：所有字号等比 ×(fontSize / 15)。
    @State private var fontSize: Double = 15
    /// 分片：跨文件可见（原 private）
    @State var showTranslation = true
    /// 分片：跨文件可见（原 private）
    @State var showRoman = true
    /// 分片：跨文件可见（原 private）
    @State var lyricOffset: Double = 0

    /// 「手动滚动 → 暂停自动跟随」状态（用户拍板 2026-10-12）：普通模式用户手动滚动面板后置
    /// false（画面不再被自动拉回），点「回到当前行」/ 点任意歌词行 / 切歌 / 切换跟唱 → 恢复 true。
    /// 跟唱模式的自动滚动语义不受本状态影响。
    /// 分片：跨文件可见（原 private）
    @State var isFollowing = true

    /// 「用户正在手动滚动」状态（用户拍板 2026-10-12）：普通模式用户开始滚动置 true、
    /// 滚动停止（didEndLiveScrollNotification）置 false；配合 isFollowing 决定
    /// 「停止滚动后到下一句才回中」（判据唯一事实源 LyricsFollowPolicy）。跟唱模式不介入。
    /// 分片：跨文件可见（原 private）
    @State var isScrollActive = false
    /// 「已跟到行号基线」：滚动停止时同步为当时当前行，此后仅当再换句才回中（严格口径，
    /// 见 LyricsFollowPolicy）。iOS 端等价物为 lastScrolledIndex。
    /// 分片：跨文件可见（原 private）
    @State var lastFollowedIndex: Int?
    /// 高亮行居中探针（引用类型：几何回调写、滚动回调读，避免 View 值捕获读到旧值）。
    /// ① 「落定后重锚」只在真的偏了（|delta| > 0.5pt）时才补滚，避免可见二次位移；
    /// ② 居中诊断日志两种模式（docked / fullscreen）共用同一来源。
    /// 分片：跨文件可见（原 private）
    @State var centerProbe = LyricsCenterMetrics.Probe()
    /// 高亮行实测高度推出的占位（pt）；nil = 首次测量前（回落档位公式）。
    /// 只在落定重锚前刷新，且 |新占位 − 当前值| > 0.5pt 才写入（避免逐帧抖动）。
    /// 分片：跨文件可见（原 private）
    @State var measuredInset: CGFloat?

    /// 面板底色（对齐 iOS 的 systemBackground）
    /// 分片：跨文件可见（原 private）
    var baseColor: Color { Color(nsColor: .windowBackgroundColor) }
    /// 字号整体缩放系数（对齐 iOS LyricsView 的固定字号体系）
    /// 分片：跨文件可见（原 private）
    var fontScale: CGFloat { CGFloat(fontSize / 15.0) }

    /// 切句过渡动画：行强调与滚屏共用同一条曲线。
    /// 改前是两条响应不同的 spring（行 ≈0.31s / 滚屏 ≈0.48s）→ 文字先变完、屏才开始滚，
    /// 观感是二次突变；统一成一条 0.55s / 阻尼 0.92 的柔和曲线（2026-09-13 用户反馈）。
    /// 分片：跨文件可见（原 private）
    static let lyricAnimation = Animation.spring(response: 0.55, dampingFraction: 0.92)

    var body: some View {
        VStack(spacing: DesignTokens.space0) {
            header
            // 玻璃生效时分隔线不可见（只用 opacity 隐藏、不改结构 / 高度 / 间距），
            // 否则会在整窗一块的玻璃上切出一条缝，歌词区看起来仍是一块独立面板。
            Divider().opacity(windowGlassActive ? 0 : 1)
            content
                // 仅跟唱模式下歌词区可聚焦（普通态键盘/焦点行为不变）
                .focusable(karaoke.isKaraokeOn)
                .focused($lyricsFocused)
                // 只去掉视觉焦点环，焦点本身保留（跟唱键盘 ↑/↓ 操作依赖）
                .focusEffectDisabled()
            // 对齐 iOS LyricsView：跟唱控制条常驻底部，无论歌词状态（加载中/纯文本/无歌词）都显示
            if karaoke.isKaraokeOn {
                // 同上：玻璃生效时跟唱控制条上方不画分隔线（布局不变）
                Divider().opacity(windowGlassActive ? 0 : 1)
                MacKaraokeControlBar(accentColor: appAccentColor)
                    .padding(.vertical, DesignTokens.space8)
            }
        }
        .background(panelBackground)
        .onAppear {
            applyLyricSettings()
        }
        .onReceive(NotificationCenter.default.publisher(for: .tingfiSettingsDidChange)) { _ in
            applyLyricSettings()
        }
        // 进 / 出跟唱 → 歌词区焦点（用户 2026-10-10；只在进入这一刻发生一次）
        .onChange(of: karaoke.isKaraokeOn) { _, isOn in
            applyKaraokeFocus(isOn)
            isFollowing = true // 模式切换：恢复自动跟随（跟唱自动滚动语义本身不变）
        }
        // 页面级双击：纯放大/缩回切换（2026-09-06 用户拍板：双击 ≠ 跟唱，跟唱经 mic 按钮）。
        // highPriority 双击优先，行单击等双击判定失败后才触发；快速双击不触发行跳转。
        .highPriorityGesture(
            TapGesture(count: 2)
                .onEnded {
                    onToggleExpand()
                }
        )
    }

    /// 面板底色：系统窗口底色铺满 + 主题色低透明径向辉光（对齐 iOS 的媒体库背景光晕）。
    /// 玻璃生效时整层让位（`Color.clear`），否则面板实底会把窗底那块玻璃盖住、看起来像拼贴。
    @ViewBuilder
    private var panelBackground: some View {
        if windowGlassActive {
            Color.clear
        } else {
            legacyPanelBackground
        }
    }

    /// 非玻璃模式的面板底色（与玻璃改造前逐像素一致）
    private var legacyPanelBackground: some View {
        ZStack {
            baseColor

            RadialGradient(
                colors: [appAccentColor.opacity(0.18), .clear],
                center: .center,
                startRadius: 0,
                endRadius: 320
            )
            .blur(radius: 40)
            .allowsHitTesting(false)
        }
    }

    /// 读取歌词设置并应用：字号/译文行显示 + offset 注入 KaraokeController。
    private func applyLyricSettings() {
        let settings = DeleteSettings.load()
        fontSize = settings.lyricFontSize
        showTranslation = settings.lyricShowTranslation
        showRoman = settings.lyricShowRoman
        lyricOffset = settings.lyricOffset
        karaoke.lyricOffset = settings.lyricOffset
    }

    // MARK: - 跟唱焦点（用户 2026-10-10）

    /// 进 / 出跟唱 → 歌词区焦点。
    /// 进入：把焦点交给歌词区（@FocusState 决策），并做一次 AppKit 校验兜底——
    /// 若文本输入框仍持 AppKit first responder，则交权（让 MacKeyboardShortcuts.handle
    /// 的「文本焦点放行」守卫放行录成字母键的跟唱快捷键）。
    /// 退出：清歌词区焦点（普通态键盘行为不变）。只在进入这一刻发生一次，不持续抢焦点。
    private func applyKaraokeFocus(_ isOn: Bool) {
        guard isOn else {
            lyricsFocused = false
            return
        }
        lyricsFocused = true
        // 等一帧让 SwiftUI 焦点生效，再校验 AppKit 第一响应者是否需要交权。
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 50_000_000)
            _ = Self.resignTextInputFocusIfNeeded()
        }
    }

    /// AppKit 兜底（执行层）：若窗口第一响应者仍是文本输入框，则交权给窗口本身
    /// （`makeFirstResponder(nil)`），使 MacKeyboardShortcuts 的文本守卫不再挡快捷键。
    /// 决策仍在 @FocusState，本方法只在它没落地时执行「交权」这一动作（同 SearchAnything 先例）。
    /// 返回 true = 已不在输入框（无需交权 / 交权成功）。
    @MainActor
    static func resignTextInputFocusIfNeeded() -> Bool {
        guard let window = NSApp.keyWindow else { return false }
        guard let responder = window.firstResponder else { return true }
        let isTextInput = (responder as? NSTextView)?.isEditable == true || responder is NSTextField
        guard isTextInput else { return true }
        return window.makeFirstResponder(nil)
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            Label("lyrics".localized, systemImage: "quote.bubble")
                .font(.headline)
            Spacer()
            // 跟唱开关（2026-09-06 用户拍板：双击=放大不绑跟唱，跟唱入口放歌词区）。
            // 大画面（跟唱/放大）时显示：普通态 mic 在播放区控制行，避免重复。
            if isFullscreen {
                Button {
                    karaoke.toggleKaraokeMode()
                } label: {
                    Image(systemName: karaoke.isKaraokeOn ? "mic.fill" : "mic")
                        .font(.system(size: DesignTokens.font14, weight: .semibold))
                        .foregroundColor(karaoke.isKaraokeOn ? appAccentColor : .secondary)
                }
                .buttonStyle(.plain)
                .help("karaoke_mode_help".localized)
            }
            Button(action: onLyricsSearch) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: DesignTokens.font14, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundColor(.secondary)
            .help("lyrics_search_title".localized)

            // 歌词时间轴对齐：与搜索入口同排，进度 sheet 由播放页宿主统一弹。
            // 能力不足（系统 < macOS 26 / 文件缺失 / 时长未知）时仍显示，只置灰 + tooltip。
            if onAlignTimeline != nil || onRevertTimeline != nil {
                Menu {
                    if let onAlignTimeline {
                        Button(action: onAlignTimeline) {
                            Label("lyrics.align.action".localized, systemImage: "waveform.badge.magnifyingglass")
                        }
                    }
                    if let onRevertTimeline {
                        Button(role: .destructive, action: onRevertTimeline) {
                            Label("lyrics.align.revert".localized, systemImage: "arrow.uturn.backward")
                        }
                    }
                } label: {
                    // 图标与 iOS 同款：已对齐带勾，否则波形 + 放大镜（符号可用性回退见 alignIconName）。
                    Image(systemName: alignIconName)
                        .font(.system(size: DesignTokens.font14, weight: .semibold))
                        // 显式中性色：borderless Menu 的 label 会被系统按 tint（默认强调色）重染，
                        // 只在 Menu 上盖 .foregroundColor 不生效 → 两处都要给。
                        // 不可用时两处都降到 40% 不透明度（明显置灰）。
                        .foregroundStyle(alignIconColor)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .foregroundColor(.secondary)
                .tint(alignIconColor)
                .help(alignTimelineUnavailableReason ?? "lyrics.align.action".localized)
            }
            // 无关闭按钮：歌词常驻显示（2026-09-02 用户拍板：歌词是本 APP 第一重要功能）
        }
        .padding(.horizontal, DesignTokens.space16)
        .padding(.vertical, DesignTokens.space8)
    }

    /// 对齐入口图标名：已对齐时带勾符号，但 `waveform.badge.checkmark` 需要 macOS 15.1+，
    /// 部署目标 14.0 的老系统会渲染成空图标 → 14.x 回退到基础 waveform。
    private var alignIconName: String {
        guard hasAlignedTimeline else { return "waveform.badge.magnifyingglass" }
        if #available(macOS 15.1, *) { return "waveform.badge.checkmark" }
        return "waveform"
    }

    /// 对齐入口图标色：可用 = secondary；不可用 = secondary 的 40%（明显置灰）。
    private var alignIconColor: Color {
        alignTimelineUnavailableReason == nil ? .secondary : .secondary.opacity(0.4)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if isLoading {
            emptyState(.loading)
        } else if let lyrics {
            if lyrics.isInstrumental {
                emptyState(.instrumental)
            } else if !lyrics.syncedLyrics.isEmpty {
                syncedView(lyrics.syncedLyrics)
            } else if !lyrics.plainLyrics.isEmpty {
                // 无时间轴歌词同样是「渲染出来的歌词文本」→ 按 UI 语言归一字形
                plainView(DisplayScriptNormalizer.display(lyrics.plainLyrics))
            } else {
                emptyState(.notFound)
            }
        } else {
            emptyState(.notFound)
        }
    }

    // MARK: - Plain lyrics（无时间轴）

    private func plainView(_ text: String) -> some View {
        ScrollView(showsIndicators: false) {
            Text(text)
                .font(.system(size: DesignTokens.font17 * fontScale, weight: .medium))
                .foregroundColor(.primary.opacity(0.9))
                .lineSpacing(10)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, DesignTokens.space32)
                .padding(.vertical, DesignTokens.space16)
        }
    }
}

// MARK: - 玻璃模式边缘淡出（歌词滚动区）

/// 边缘渐隐高度（面板可矮到 140pt → 随面板收缩；与改前同一口径）
/// 分片：跨文件可见（`MacLyricsView+SyncedLyrics` 在玻璃模式下用它做遮罩）
extension MacLyricsView {
    func fadeHeight(_ viewportHeight: CGFloat) -> CGFloat {
        min(150, viewportHeight * 0.22)
    }
}

/// 整窗玻璃下的上下边缘淡出：把滚动内容**本身**按透明度遮罩淡出，不铺任何颜色
/// （旧实现用 baseColor 渐变带，盖在玻璃上会显示成顶部/底部白带）。
/// 关闭玻璃时原样返回内容——旧外观逐像素不变，也不多一次离屏渲染。
struct LyricsGlassEdgeFade: ViewModifier {
    let active: Bool
    let height: CGFloat

    func body(content: Content) -> some View {
        if active {
            content.mask {
                VStack(spacing: DesignTokens.space0) {
                    LinearGradient(
                        colors: [.clear, .black.opacity(0.55), .black.opacity(0.92), .black],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: height)

                    Color.black

                    LinearGradient(
                        colors: [.black, .black.opacity(0.92), .black.opacity(0.55), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: height)
                }
            }
        } else {
            content
        }
    }
}
