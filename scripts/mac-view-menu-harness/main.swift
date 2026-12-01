//
//  main.swift — MacViewMenuState（「显示」菜单 / 版式模式）的 swiftc 断言
//
//  为什么在这里而不是 QQPlayerTests：仓库**没有 macOS 单测 target**（QQPlayerTests
//  的 SDKROOT=iphoneos），\`QQPlayer/Mac/*\` 不编 iOS。与 \`scripts/mac-column-width-harness\`
//  同策略：swiftc 直编**生产源码**（不复制实现），在 macOS 上真跑断言；
//  CI 由 \`scripts/run-mac-view-menu-tests.sh\` 在 macOS 通道执行。
//
//  覆盖：
//  - 版式模式：默认三栏（false）、切到底部条模式（true）、封面回默认（showPlayerPanel）
//  - 侧栏三种档位在两种模式下的解释与切换（三栏 .all/.doubleColumn；两栏 .all/.detailOnly）
//  - 切模式时的档位归一（不残留旧模式的档位）
//  - 持久化：默认不回写、写盘、新实例读回、显式关回
//

import Foundation
import SwiftUI

var checks = 0
var failures: [String] = []

func expectTrue(_ actual: Bool, _ message: String) {
    checks += 1
    guard actual else {
        failures.append(message)
        print("  ❌ \(message)")
        return
    }
    print("  ✅ \(message)")
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
    checks += 1
    guard actual == expected else {
        failures.append("\(message)：实际 \(actual)，期望 \(expected)")
        print("  ❌ \(message)：实际 \(actual)，期望 \(expected)")
        return
    }
    print("  ✅ \(message)")
}

@MainActor
func runChecks() -> Int {
    let suiteName = "qqplayer.macViewMenuState.harness"
    guard let defaults = UserDefaults(suiteName: suiteName) else {
        print("❌ 无法创建 UserDefaults suite \(suiteName)")
        return 1
    }
    defaults.removePersistentDomain(forName: suiteName)

    print("▶ MacViewMenuState 断言")
    let key = MacViewMenuState.playerBarVisibleKey

    // MARK: 默认 = 三栏

    let state = MacViewMenuState.makeForTesting(defaults: defaults)
    expectEqual(state.isPlayerBarVisible, false, "默认是三栏（底部条模式关闭）")
    expectTrue(defaults.object(forKey: key) == nil, "默认值不回写 UserDefaults")
    expectEqual(state.columnVisibility, .all, "初始分栏可见性 .all（三栏齐全）")
    expectTrue(state.isSidebarVisible, "初始侧栏可见")

    // MARK: 三栏模式的侧栏开关（.all ⇄ .doubleColumn，detail 保持）

    state.toggleSidebar()
    expectEqual(state.columnVisibility, .doubleColumn, "三栏：收起侧栏 = .doubleColumn")
    expectTrue(!state.isSidebarVisible, "三栏 .doubleColumn 侧栏不可见")

    state.toggleSidebar()
    expectEqual(state.columnVisibility, .all, "三栏：展开侧栏回到 .all")
    expectTrue(state.isSidebarVisible, "三栏 .all 侧栏可见")

    // MARK: 切入底部条模式（两栏）

    state.togglePlayerBar()
    expectEqual(state.isPlayerBarVisible, true, "toggle 后进入底部条模式")
    expectEqual(defaults.object(forKey: key) as? Bool, true, "true 已写入 UserDefaults")
    expectEqual(state.columnVisibility, .all, "切模式时侧栏原可见 → 归一为 .all（两栏齐全）")
    expectTrue(state.isSidebarVisible, "两栏 .all 侧栏可见")

    // MARK: 两栏模式的侧栏开关（.all ⇄ .detailOnly）

    state.toggleSidebar()
    expectEqual(state.columnVisibility, .detailOnly, "两栏：收起侧栏 = .detailOnly")
    expectTrue(!state.isSidebarVisible, "两栏 .detailOnly 侧栏不可见")

    state.toggleSidebar()
    expectEqual(state.columnVisibility, .doubleColumn, "两栏：展开侧栏 = .doubleColumn")
    expectTrue(state.isSidebarVisible, "两栏 .doubleColumn 侧栏可见")

    // MARK: 隐藏侧栏时回三栏 → 档位归一为三栏的「侧栏收起」(.doubleColumn)

    state.columnVisibility = .detailOnly
    expectTrue(!state.isSidebarVisible, "两栏 .detailOnly 侧栏不可见（前置）")
    state.showPlayerPanel()
    expectEqual(state.isPlayerBarVisible, false, "封面点击 → 恢复默认三栏")
    expectEqual(state.columnVisibility, .doubleColumn, "回三栏时侧栏原收起 → 归一为 .doubleColumn（内容 + detail）")
    expectTrue(!state.isSidebarVisible, "三栏 .doubleColumn 侧栏不可见")
    expectEqual(defaults.object(forKey: key) as? Bool, false, "false 已写入 UserDefaults")

    // MARK: 持久化：新实例读回

    let reloadedFalse = MacViewMenuState.makeForTesting(defaults: defaults)
    expectEqual(reloadedFalse.isPlayerBarVisible, false, "新实例读回持久化的 false")

    reloadedFalse.togglePlayerBar()
    expectEqual(reloadedFalse.isPlayerBarVisible, true, "再 toggle 变 true")
    let reloadedTrue = MacViewMenuState.makeForTesting(defaults: defaults)
    expectEqual(reloadedTrue.isPlayerBarVisible, true, "新实例读回持久化的 true")

    reloadedTrue.showPlayerPanel()
    expectEqual(reloadedTrue.isPlayerBarVisible, false, "showPlayerPanel 从 true 关回 false")
    expectEqual(defaults.object(forKey: key) as? Bool, false, "关回后 false 已写盘")

    defaults.removePersistentDomain(forName: suiteName)

    print("")
    if failures.isEmpty {
        print("✅ 全部通过（\(checks) 项断言）")
        return 0
    } else {
        print("❌ \(failures.count) / \(checks) 项失败")
        return 1
    }
}

let status: Int = MainActor.assumeIsolated { runChecks() }
exit(Int32(status))
