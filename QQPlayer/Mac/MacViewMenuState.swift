//
//  MacViewMenuState.swift
//  QQPlayer
//
//  macOS「显示」菜单与主窗版式的共享状态（QQPlayerMac target only，2026-12-01）。
//
//  **两种版式**（「显示 → 播放器栏」勾选 = 底部条模式，默认关闭 = 改版前的三栏）：
//  - 默认（false）：侧栏 + 列表 + 右栏 MacPlayerView（上控制、下歌词），没有底部条；
//  - 勾选（true）：侧栏 + 列表（全宽）+ 底部 MacPlayerBar，歌词改由覆盖层提供。
//
//  为什么需要单独一份状态：分栏可见性与版式模式既要被主窗 NavigationSplitView 绑定，
//  又要被「显示」菜单切换，而菜单（.commands）不在视图环境树里、读不到 @Environment。
//  视图侧仍走 @Environment 注入（见 ViewSharedSingletonContractTests 的「视图不直连 .shared」），
//  组合根只有 .environment(MacViewMenuState.shared) 一处装配。
//

import SwiftUI

@MainActor
@Observable
final class MacViewMenuState {
    /// 组合根唯一装配点（`QQPlayerMacApp` 场景根 `.environment(...)`）。
    static let shared = MacViewMenuState(defaults: .standard)

    /// 版式模式的 UserDefaults 键：**默认 false = 默认三栏**；
    /// 老版本存过 true 的（用户主动切过底部条）保持 true。
    static let playerBarVisibleKey = "QQPlayer.macPlayerBarVisible"

    /// 分栏可见性：三栏时 `.all` 三列齐全；两栏时 `.all` = 侧栏 + 列表。
    var columnVisibility: NavigationSplitViewVisibility = .all

    /// 版式模式：true = 底部播放条（两栏 + MacPlayerBar）；false = 默认三栏（右栏播放区）。
    var isPlayerBarVisible: Bool {
        didSet {
            guard isPlayerBarVisible != oldValue else { return }
            defaults.set(isPlayerBarVisible, forKey: Self.playerBarVisibleKey)
        }
    }

    /// 侧栏是否可见（按当前模式解释 `columnVisibility`）。
    var isSidebarVisible: Bool {
        if isPlayerBarVisible {
            // 两栏：只有 .detailOnly 是收起态
            return columnVisibility != .detailOnly
        }
        // 三栏：.doubleColumn（内容 + detail）与 .detailOnly 都是收起态
        return columnVisibility != .detailOnly && columnVisibility != .doubleColumn
    }

    /// `defaults` 可注入：断言脚本用独立 suite，生产只走 `shared`（`.standard`）。
    @ObservationIgnored private let defaults: UserDefaults

    private init(defaults: UserDefaults) {
        self.defaults = defaults
        // 未写过键 → 默认三栏；init 期不触发 didSet，不会回写。
        self.isPlayerBarVisible = defaults.object(forKey: Self.playerBarVisibleKey) as? Bool ?? false
    }

    /// 断言脚本专用：独立 UserDefaults suite 的实例（不触碰生产 `.standard`）。
    static func makeForTesting(defaults: UserDefaults) -> MacViewMenuState {
        MacViewMenuState(defaults: defaults)
    }

    /// 「显示 → 侧栏」：按当前模式收起 / 展开。
    func toggleSidebar() {
        if isSidebarVisible {
            columnVisibility = isPlayerBarVisible ? .detailOnly : .doubleColumn
        } else {
            columnVisibility = isPlayerBarVisible ? .doubleColumn : .all
        }
    }

    /// 「显示 → 播放器栏」：在两种版式之间切换。
    func togglePlayerBar() {
        setPlayerBarMode(!isPlayerBarVisible)
    }

    /// 底部条封面点击 → 恢复默认三栏（右栏播放区）。
    func showPlayerPanel() {
        setPlayerBarMode(false)
    }

    /// 切模式时把「侧栏开 / 关」映射到新模式的等价档位：否则旧模式才成立的档位会残留
    /// （例如三栏下的 `.detailOnly` 只剩播放区、列表直接看不见）。
    private func setPlayerBarMode(_ enabled: Bool) {
        guard enabled != isPlayerBarVisible else { return }
        // 必须先按旧模式取值，再翻模式位。
        let sidebarWasVisible = isSidebarVisible
        isPlayerBarVisible = enabled
        columnVisibility = sidebarWasVisible ? .all : (enabled ? .detailOnly : .doubleColumn)
    }
}
