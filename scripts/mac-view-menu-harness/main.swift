//
//  main.swift — MacViewMenuState（「显示」菜单状态）的 swiftc 断言
//
//  为什么在这里而不是 QQPlayerTests：仓库**没有 macOS 单测 target**（QQPlayerTests
//  的 SDKROOT=iphoneos），\`QQPlayer/Mac/*\` 不编 iOS。与 \`scripts/mac-column-width-harness\`
//  同策略：swiftc 直编**生产源码**（不复制实现），在 macOS 上真跑断言；
//  CI 由 \`scripts/run-mac-view-menu-tests.sh\` 在 macOS 通道执行。
//
//  覆盖：侧栏三态（.all → .detailOnly → .doubleColumn）、播放条默认值与
//  显隐持久化（UserDefaults 写入 / 新实例读回 / 未写过键时回落默认 true）。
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

    // MARK: 默认值

    let initial = MacViewMenuState.makeForTesting(defaults: defaults)
    expectEqual(initial.isPlayerBarVisible, true, "未写过键时播放条默认显示")
    expectTrue(defaults.object(forKey: MacViewMenuState.playerBarVisibleKey) == nil, "默认值不回写 UserDefaults")
    expectEqual(initial.columnVisibility, .all, "初始分栏可见性 .all")
    expectTrue(initial.isSidebarVisible, "初始侧栏可见")

    // MARK: 侧栏三态切换

    initial.toggleSidebar()
    expectEqual(initial.columnVisibility, .detailOnly, "可见 → 收起（.detailOnly）")
    expectTrue(!initial.isSidebarVisible, "收起态 isSidebarVisible = false")

    initial.toggleSidebar()
    expectEqual(initial.columnVisibility, .doubleColumn, "收起 → 展开（.doubleColumn）")
    expectTrue(initial.isSidebarVisible, "展开态 isSidebarVisible = true")

    initial.toggleSidebar()
    expectEqual(initial.columnVisibility, .detailOnly, "再次收起回到 .detailOnly（三态闭环）")

    // MARK: 播放条显隐持久化

    initial.togglePlayerBar()
    expectEqual(initial.isPlayerBarVisible, false, "toggle 后变 false")
    expectEqual(defaults.object(forKey: MacViewMenuState.playerBarVisibleKey) as? Bool, false, "false 已写入 UserDefaults")

    let reloaded = MacViewMenuState.makeForTesting(defaults: defaults)
    expectEqual(reloaded.isPlayerBarVisible, false, "新实例读回持久化的 false")

    reloaded.togglePlayerBar()
    expectEqual(reloaded.isPlayerBarVisible, true, "再 toggle 变 true")
    expectEqual(defaults.object(forKey: MacViewMenuState.playerBarVisibleKey) as? Bool, true, "true 已写入 UserDefaults")

    let reloadedAgain = MacViewMenuState.makeForTesting(defaults: defaults)
    expectEqual(reloadedAgain.isPlayerBarVisible, true, "新实例读回持久化的 true")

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
