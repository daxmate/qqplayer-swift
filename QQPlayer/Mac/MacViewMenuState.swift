//
//  MacViewMenuState.swift
//  QQPlayer
//
//  macOS「显示」菜单与两栏主窗的共享版式状态（QQPlayerMac target only，2026-12-01）。
//
//  为什么需要单独一份状态：侧栏显隐由主窗 NavigationSplitView 绑定、由「显示」菜单切换；
//  播放条显隐由主窗布局决定、同样由菜单切换。菜单（`.commands`）不在视图环境树里，
//  读不到 `@Environment` —— 两处必须共享同一实例，故在此做**唯一事实源**：
//  视图侧仍走 `@Environment` 注入（见 ViewSharedSingletonContractTests 的「视图不直连 .shared」口径），
//  组合根只有 `.environment(MacViewMenuState.shared)` 一处装配。
//

import SwiftUI

@MainActor
@Observable
final class MacViewMenuState {
    /// 组合根唯一装配点（`QQPlayerMacApp` 场景根 `.environment(...)`）。
    static let shared = MacViewMenuState(defaults: .standard)

    /// 播放条显隐的 UserDefaults 键（**唯一事实源**，读写都走这里）。
    static let playerBarVisibleKey = "QQPlayer.macPlayerBarVisible"

    /// 主窗分栏可见性（两栏：sidebar + detail）。
    /// `.all` / `.doubleColumn` = 侧栏展开；`.detailOnly` = 侧栏收起。
    var columnVisibility: NavigationSplitViewVisibility = .all

    /// 播放条是否显示（默认显示；用户切换后持久化）。
    var isPlayerBarVisible: Bool {
        didSet {
            guard isPlayerBarVisible != oldValue else { return }
            defaults.set(isPlayerBarVisible, forKey: Self.playerBarVisibleKey)
        }
    }

    /// 侧栏当前是否可见：两栏版式下只有 `.detailOnly` 是收起态。
    var isSidebarVisible: Bool {
        columnVisibility != .detailOnly
    }

    /// `defaults` 可注入：断言脚本用独立 suite，生产只走 `shared`（`.standard`）。
    @ObservationIgnored private let defaults: UserDefaults

    private init(defaults: UserDefaults) {
        self.defaults = defaults
        // 未写过键 → 默认显示（属性观察器在 init 期不触发，不会回写）。
        self.isPlayerBarVisible = defaults.object(forKey: Self.playerBarVisibleKey) as? Bool ?? true
    }

    /// 断言脚本专用：独立 UserDefaults suite 的实例（不触碰生产 `.standard`）。
    static func makeForTesting(defaults: UserDefaults) -> MacViewMenuState {
        MacViewMenuState(defaults: defaults)
    }

    /// 「显示 → 侧栏」：可见 → 收起；收起 → 展开成双栏。
    func toggleSidebar() {
        columnVisibility = isSidebarVisible ? .detailOnly : .doubleColumn
    }

    /// 「显示 → 播放器栏」：翻转并持久化。
    func togglePlayerBar() {
        isPlayerBarVisible.toggle()
    }
}
