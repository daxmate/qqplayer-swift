//
//  MacDesktopWindowsManager.swift
//  QQPlayer
//
//  桌面浮窗管理器（E3→v2；QQPlayerMac target only）：迷你播放器窗 + 桌面歌词窗
//  两个 NSPanel 悬浮窗的生命周期、frame 记忆与显隐收敛。
//
//  v2 语义（用户 2026-09-06 拍板，主窗 ⇄ 迷你模式互斥）：
//  - 主窗态：歌词在主窗内面板，不存在桌面歌词。
//  - 迷你模式：主窗工具栏迷你按钮进入——主窗收起（orderOut），弹迷你窗 +
//    桌面歌词窗（是否带歌词窗看 DeleteSettings.miniLyricsEnabled）。
//  - 迷你窗内：点封面 = 返回主窗（收迷你窗 + 歌词窗，恢复主窗）；歌词按钮
//    toggle miniLyricsEnabled（只影响歌词窗）。
//  - 设置页「显示迷你窗按钮」只决定主窗工具栏入口可见性，不直接开关窗口；
//    窗口显隐是瞬态——启动恒回主窗态，不自动弹窗（去掉 v1 重启恢复弹窗语义）。
//  - 显隐收敛：歌词窗显隐 = 迷你模式激活 && miniLyricsEnabled；迷你窗显隐 =
//    迷你模式激活。设置变化（miniLyricsEnabled）走 .qqplayerSettingsDidChange →
//    reconcile()，与窗内按钮同一条路径，不重复实现。
//
//  形态说明（v1→v2）：原双窗独立共存改为互斥模式切换（web 迷你窗语义对齐：
//  迷你模式是主窗的收起态，桌面歌词是迷你模式的歌词补位）。两窗均为无边框 NSPanel：
//  透明背景、置顶（.floating）、随窗口背景拖动、canJoinAllSpaces +
//  fullScreenAuxiliary（全屏 app 之上也可见）、非激活面板（.nonactivatingPanel，
//  点控件不抢前台 app 焦点）。
//
import AppKit
import Observation
import SwiftUI

//  2026-09-20 批 5b：ObservableObject → @Observable（视图按属性追踪读 isLyricVisible）。
//  浮窗内容由手工 NSHostingView 承载、**不继承场景环境** → 本类同时是浮窗的装配点
//  （见 rootView(for:) 的显式注入），两处装配由 EnvironmentInjectionContractTests 守护。
@MainActor
@Observable
final class DesktopWindowsManager {
    static let shared = DesktopWindowsManager()

    /// 窗种类（frame key / 默认落点 / 内容尺寸按种类区分）
    private enum PanelKind {
        case mini
        case lyric

        var frameKey: String {
            switch self {
            case .mini: return "DesktopWindows.miniFrame"
            case .lyric: return "DesktopWindows.lyricFrame"
            }
        }

        var contentSize: NSSize {
            switch self {
            case .mini: return NSSize(width: 372, height: 140)
            case .lyric: return NSSize(width: 520, height: 170)
            }
        }
    }

    /// 迷你模式激活（迷你窗可见；主窗此时收起）。
    private(set) var isMiniActive = false
    /// 桌面歌词窗显隐（仅迷你模式中可为 true；mini 窗歌词按钮点亮态绑定）。
    private(set) var isLyricVisible = false
    /// 模式状态机（决策单一事实源；isMiniActive/isLyricVisible 与之恒镜像，UI 绑定用）
    @ObservationIgnored private var mode = DesktopWindowModeState()

    @ObservationIgnored private var miniPanel: NSPanel?
    @ObservationIgnored private var lyricPanel: NSPanel?
    /// 各浮窗的 hosting view（强调色设置变化时重建 rootView 刷新）
    @ObservationIgnored private var panelHosts: [PanelKind: NSHostingView<AnyView>] = [:]
    /// 当前已注入浮窗的强调色 key（变化时重建 rootView）
    @ObservationIgnored private var lastInjectedAccentName: String?
    @ObservationIgnored private var settingsObserver: NSObjectProtocol?
    @ObservationIgnored private var moveObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var didStart = false

    private init() {}

    /// 主窗弱引用：由主窗内容根的 `MacMainWindowRegistration` 登记（唯一事实源，不看标题）。
    /// 只服务窗口查找，视图不该因窗口换引用而重算 → `@ObservationIgnored`。
    @ObservationIgnored private(set) weak var registeredMainWindow: NSWindow?

    /// 登记主窗（视图侧探针调用）：打稳定 identifier + 保存弱引用。
    func registerMainWindow(_ window: NSWindow) {
        window.identifier = MacMainWindowResolver.windowIdentifier
        // 禁标签化（2026-12-01）：单主窗架构下「显示标签页栏 / 显示所有标签页」对用户
        // 无意义 —— tabbingMode = .disallowed 后 AppKit 不再往系统「显示」菜单生成这两项。
        window.tabbingMode = .disallowed
        registeredMainWindow = window
        AppLog.info(.ui, "ℹ️ 主窗已登记 id=\(window.identifier?.rawValue ?? "-")")
    }

    /// 主窗卸载（窗口销毁 / 内容树重建）时清引用，避免留下即将销毁的窗口。
    func unregisterMainWindow(_ window: NSWindow) {
        guard registeredMainWindow === window else { return }
        registeredMainWindow = nil
        AppLog.info(.ui, "ℹ️ 主窗已注销")
    }

    // MARK: - 生命周期

    /// App 启动调用一次：监听设置变化并收敛歌词窗显隐。
    /// （v2：启动恒回主窗态，不自动弹迷你窗/歌词窗——显隐是瞬态操作。）
    func start() {
        guard !didStart else { return }
        didStart = true
        lastInjectedAccentName = MacAppearance.currentAccentKey
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .qqplayerSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.reconcile()
            }
        }
    }

    // MARK: - 模式切换（主窗 ⇄ 迷你）

    /// 进入迷你模式：收起主窗，弹迷你窗 + 桌面歌词窗（看 miniLyricsEnabled）。
    func enterMiniMode() {
        guard mode.enterMini() else { return }
        isMiniActive = mode.isMiniActive
        hideMainWindow()
        show(.mini)
        reconcile()
    }

    /// 返回主窗（迷你窗封面/标题点击、Dock 重开）：收迷你窗 + 歌词窗，恢复主窗。
    /// 幂等：主窗态调用仅激活 + 前置主窗，无副作用。
    func showMainWindow() {
        // 入口留现场：迷你窗可见但主窗没回来时，这条日志决定「点击到没到 / 窗口找到没」。
        AppLog.info(.ui, "ℹ️ showMainWindow 入口: isMiniActive=\(mode.isMiniActive) miniPanelVisible=\(panel(.mini)?.isVisible ?? false) lyricPanelVisible=\(panel(.lyric)?.isVisible ?? false)")
        if mode.showMainWindow() {
            isMiniActive = false
            isLyricVisible = false
            panel(.mini)?.orderOut(nil)
            panel(.lyric)?.orderOut(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        guard let window = findMainWindow(context: "showMainWindow") else { return }
        window.makeKeyAndOrderFront(nil)
    }

    /// 迷你模式内桌面歌词开关（mini 窗歌词按钮 / 设置页开关共用：只写设置，收敛交给 reconcile）。
    func setMiniLyricsEnabled(_ enabled: Bool) {
        var settings = DeleteSettings.load()
        guard settings.miniLyricsEnabled != enabled else { return }
        settings.miniLyricsEnabled = enabled
        settings.save()
    }

    // MARK: - 窗口菜单入口（2026-11-30）
    //
    // 系统「窗口」菜单里的两个切换项。与主窗工具栏迷你按钮 / 迷你窗封面 /
    // 迷你窗歌词按钮 / 设置页开关**共用同一入口与同一设置键**（miniLyricsEnabled），
    // 不引入第二套状态；窗口副作用仍只在本类落地。

    /// 「迷你播放器」菜单项：切换迷你模式。
    /// 迷你态 → 返回主窗；主窗态 → 进入迷你模式（复用 enterMiniMode / showMainWindow）。
    func toggleMiniPlayer() {
        if isMiniActive {
            showMainWindow()
        } else {
            enterMiniMode()
        }
    }

    /// 「桌面歌词」菜单项：切换桌面歌词显隐。
    /// 主窗态（此时不存在桌面歌词）→ 先确保 miniLyricsEnabled = true，再进入迷你模式；
    /// 迷你态 → 直接翻转现有开关——setMiniLyricsEnabled 内 save() 会 post
    /// .qqplayerSettingsDidChange，reconcile() 负责收敛歌词窗，与迷你窗按钮同一条路径。
    func toggleDesktopLyrics() {
        guard isMiniActive else {
            var settings = DeleteSettings.load()
            if !settings.miniLyricsEnabled {
                settings.miniLyricsEnabled = true
                settings.save()
            }
            enterMiniMode()
            return
        }
        setMiniLyricsEnabled(!DeleteSettings.load().miniLyricsEnabled)
    }

    // MARK: - 收敛（歌词窗显隐 = 迷你模式激活 && miniLyricsEnabled）

    private func reconcile() {
        refreshPanelRootViews()
        let settings = DeleteSettings.load()
        guard mode.reconcile(miniLyricsEnabled: settings.miniLyricsEnabled) else { return }
        isLyricVisible = mode.isLyricVisible
        if isLyricVisible {
            show(.lyric)
        } else {
            panel(.lyric)?.orderOut(nil)
        }
    }

    /// 浮窗是手动 NSHostingView，不继承 App 场景（WindowGroup/Settings）的
    /// .environment(\\.appAccentColor)/.tint 注入 → 强调色需在此显式注入；
    /// **重建条件只有强调色**（2026-09-12 审计 L3：原注释写「设置变化重建 rootView」
    /// 与实现不符——其余设置项由浮窗内部自订阅 .qqplayerSettingsDidChange 刷新，
    /// 不需要重建整个 rootView；这里只负责强调色。
    private func refreshPanelRootViews() {
        let accentName = MacAppearance.currentAccentKey
        guard accentName != lastInjectedAccentName else { return }
        lastInjectedAccentName = accentName
        for (kind, host) in panelHosts {
            host.rootView = AnyView(rootView(for: kind))
        }
    }

    private func show(_ kind: PanelKind) {
        let panel = ensurePanel(kind)
        let frame = usableFrame(for: kind)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
    }

    // MARK: - Panel 创建

    private func panel(_ kind: PanelKind) -> NSPanel? {
        switch kind {
        case .mini: return miniPanel
        case .lyric: return lyricPanel
        }
    }

    private func ensurePanel(_ kind: PanelKind) -> NSPanel {
        if let existing = panel(kind) { return existing }
        let host = NSHostingView(rootView: AnyView(rootView(for: kind)))
        panelHosts[kind] = host
        let panel = Self.makePanel(content: host, contentSize: kind.contentSize)
        switch kind {
        case .mini: miniPanel = panel
        case .lyric: lyricPanel = panel
        }
        let token = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: panel,
            queue: .main
        ) { [weak panel] _ in
            Task { @MainActor in
                guard let panel else { return }
                UserDefaults.standard.set(NSStringFromRect(panel.frame), forKey: kind.frameKey)
            }
        }
        // 观察者从不显式移除（2026-09-12 审计 L3 核实）：面板 isReleasedWhenClosed=false
        // 且 ensurePanel 每 kind 只建一次 → 观察者与面板同生共死，数量有界，无泄漏。
        moveObservers.append(token)
        return panel
    }

    @ViewBuilder
    private func rootView(for kind: PanelKind) -> some View {
        switch kind {
        case .mini:
            // 迷你窗控件（播放键/歌词点亮态）跟随 App 强调色：NSPanel 内容不继承
            // App 场景注入 → 用与主窗同一个 `AccentInjector`（同源 store，换色即时跟随）。
            AccentInjector {
                MacMiniPlayerView()
                    // 本类是浮窗的装配点：手工 NSHostingView 不继承 App 场景环境（与上方强调色同因），
                    // 视图读的 `@Environment(DesktopWindowsManager.self)` 必须在此显式注入，
                    // 否则进迷你模式即运行时致命错（编译与单测都发现不了）。
                    .environment(self)
                    // 播放引擎（批 6-6）：浮窗视图读 `@Environment(PlayerEngine.self)`，
                    // 手工 hosting 不继承场景环境 ⇒ 必须在此显式注入。
                    .environment(PlayerEngine.shared)
                    // App 级无状态入口容器（2026-10-10 修复）：迷你窗封面 `MacArtworkThumbnail`
                    // 读 `@Environment(AppServices.self)`（批 6-5 起），它由 `MacMiniPlayerView`
                    // 承载 ⇒ 手工 hosting 不继承场景环境、子视图的依赖同样到不了这里，必须显式注入，
                    // 否则点迷你按钮即 EXC_BREAKPOINT（运行时致命错，编译与单测都发现不了）。
                    // 装配写法与主窗/Settings 场景根一致（`QQPlayerMacApp.swift`）。
                    .environment(AppServices.live)
            }
        case .lyric:
            MacDesktopLyricView()
                // 批 6-6：桌面歌词窗读 `@Environment(PlayerEngine.self)`（playbackTime 驱动行定位）
                .environment(PlayerEngine.shared)
                // 批 6-7：桌面歌词窗读 `@Environment(KaraokeController.self)`（跟唱行/AB 态）
                .environment(KaraokeController.shared)
        }
    }

    /// 无边框透明置顶非激活面板（web 双窗壳语义：不抢焦点、全空间可见、背景拖动）。
    private static func makePanel(content: NSView, contentSize: NSSize) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = ""
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        // 旧系统（< macOS 15）与正常版本仍走这条隐式背景拖动；macOS 27.2.1 上它
        // 实测失效（浮窗拖不动），因此内容根另叠了 SwiftUI WindowDragGesture
        // （见 MacDesktopWindowViews.swift 的 macWindowDragGesture）。两者叠加不冲突。
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        // 同上：迷你窗 / 桌面歌词窗也不参与标签化，否则「显示标签页栏」会随它们复活。
        panel.tabbingMode = .disallowed
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        content.frame = NSRect(origin: .zero, size: contentSize)
        content.autoresizingMask = [.width, .height]
        panel.contentView = content
        return panel
    }

    // MARK: - Frame 恢复（多屏安全）

    private func savedFrame(_ kind: PanelKind) -> CGRect? {
        guard let string = UserDefaults.standard.string(forKey: kind.frameKey) else { return nil }
        let frame = NSRectFromString(string)
        return frame == .zero ? nil : frame
    }

    /// 已存 frame 须在当前屏幕组可见（拔掉外接屏后不把窗口丢到看不见的地方）：
    /// 与任一屏幕可见区相交 ≥ 80x60 才算可用，否则回落默认位置；最后钳回锚点屏。
    private func usableFrame(for kind: PanelKind) -> CGRect {
        let anchor = anchorScreen()
        let visible = anchor.visibleFrame
        var frame: CGRect
        if let saved = savedFrame(kind), Self.isUsableOnCurrentScreens(saved) {
            frame = saved
        } else {
            frame = Self.defaultFrame(for: kind, on: visible)
        }
        frame.origin.x = min(max(frame.origin.x, visible.minX), max(visible.minX, visible.maxX - frame.width))
        frame.origin.y = min(max(frame.origin.y, visible.minY), max(visible.minY, visible.maxY - frame.height))
        return frame
    }

    private static func isUsableOnCurrentScreens(_ frame: CGRect) -> Bool {
        NSScreen.screens.contains { screen in
            let intersection = screen.visibleFrame.intersection(frame)
            return intersection.width >= 80 && intersection.height >= 60
        }
    }

    private static func defaultFrame(for kind: PanelKind, on visible: NSRect) -> CGRect {
        let origin: NSPoint
        switch kind {
        case .mini:
            // 迷你窗：锚点屏右下角（Dock 上方）
            origin = NSPoint(x: visible.maxX - kind.contentSize.width - 24, y: visible.minY + 24)
        case .lyric:
            // 歌词窗：锚点屏顶部居中（菜单栏下方）
            origin = NSPoint(x: visible.midX - kind.contentSize.width / 2, y: visible.maxY - kind.contentSize.height - 60)
        }
        return NSRect(origin: origin, size: kind.contentSize)
    }

    /// 锚点屏：优先主窗口所在屏，其次 NSScreen.main（解析失败走兜底，这里不重复打日志）
    private func anchorScreen() -> NSScreen {
        if let window = MacMainWindowResolver.resolve(registered: registeredMainWindow)?.window,
           let screen = window.screen {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens.first ?? NSScreen()
    }

    /// 收起主窗（进入迷你模式时；orderOut 非 close，SwiftUI WindowGroup 状态保留）
    private func hideMainWindow() {
        guard let window = findMainWindow(context: "hideMainWindow") else { return }
        window.orderOut(nil)
    }

    /// 主窗定位（**全仓唯一入口**，不看窗口标题）：
    /// ① 视图侧登记的弱引用 → ② identifier 命中 → ③ 非 panel + canBecomeMain 兜底（打日志）。
    /// 解析失败打 error + 窗口清单 —— 历史缺陷就是这里完全静默。
    private func findMainWindow(context: String) -> NSWindow? {
        guard let hit = MacMainWindowResolver.resolve(registered: registeredMainWindow) else {
            let registration = registeredMainWindow == nil ? "nil" : "set"
            AppLog.error(.ui, "❌ \(context): 找不到主窗（registered=\(registration)）\n" + MacMainWindowResolver.windowDump())
            return nil
        }
        if hit.source == .canBecomeMain {
            AppLog.info(.ui, "⚠️ \(context): 主窗走了兜底判据 canBecomeMain（登记 / identifier 都未命中）")
        } else {
            AppLog.info(.ui, "ℹ️ \(context): 主窗命中（判据=\(hit.source.rawValue)）")
        }
        return hit.window
    }
}
