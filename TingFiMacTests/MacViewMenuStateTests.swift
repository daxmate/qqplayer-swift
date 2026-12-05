//
//  MacViewMenuStateTests.swift
//  TingFiMacTests
//
//  迁移自 scripts/mac-view-menu-harness（26 项断言）：侧栏三态 + 播放条显隐持久化。
//  生产逻辑仍来自 TingFi/Mac/MacViewMenuState.swift（不复制实现）。
//

import SwiftUI
import XCTest

@MainActor
final class MacViewMenuStateTests: XCTestCase {
    private func makeState(_ name: String) -> (MacViewMenuState, UserDefaults) {
        let defaults = MacTestSupport.freshDefaults(name)
        return (MacViewMenuState.makeForTesting(defaults: defaults), defaults)
    }

    func testDefaultIsThreeColumn() {
        let (state, defaults) = makeState("view-menu-default")
        let key = MacViewMenuState.playerBarVisibleKey

        XCTAssertEqual(state.isPlayerBarVisible, false, "默认是三栏（底部条模式关闭）")
        XCTAssertNil(defaults.object(forKey: key), "默认值不回写 UserDefaults")
        XCTAssertEqual(state.columnVisibility, .all, "初始分栏可见性 .all（三栏齐全）")
        XCTAssertTrue(state.isSidebarVisible, "初始侧栏可见")
    }

    func testSidebarToggleInThreeColumnMode() {
        let (state, _) = makeState("view-menu-three-column")

        state.toggleSidebar()
        XCTAssertEqual(state.columnVisibility, .doubleColumn, "三栏：收起侧栏 = .doubleColumn")
        XCTAssertFalse(state.isSidebarVisible, "三栏 .doubleColumn 侧栏不可见")

        state.toggleSidebar()
        XCTAssertEqual(state.columnVisibility, .all, "三栏：展开侧栏回到 .all")
        XCTAssertTrue(state.isSidebarVisible, "三栏 .all 侧栏可见")
    }

    func testSwitchToPlayerBarMode() {
        let (state, defaults) = makeState("view-menu-player-bar")
        let key = MacViewMenuState.playerBarVisibleKey

        state.togglePlayerBar()
        XCTAssertTrue(state.isPlayerBarVisible, "toggle 后进入底部条模式")
        XCTAssertEqual(defaults.object(forKey: key) as? Bool, true, "true 已写入 UserDefaults")
        XCTAssertEqual(state.columnVisibility, .all, "切模式时侧栏原可见 → 归一为 .all（两栏齐全）")
        XCTAssertTrue(state.isSidebarVisible, "两栏 .all 侧栏可见")
    }

    func testSidebarToggleInPlayerBarMode() {
        let (state, _) = makeState("view-menu-two-column")
        state.togglePlayerBar()

        state.toggleSidebar()
        XCTAssertEqual(state.columnVisibility, .detailOnly, "两栏：收起侧栏 = .detailOnly")
        XCTAssertFalse(state.isSidebarVisible, "两栏 .detailOnly 侧栏不可见")

        state.toggleSidebar()
        XCTAssertEqual(state.columnVisibility, .doubleColumn, "两栏：展开侧栏 = .doubleColumn")
        XCTAssertTrue(state.isSidebarVisible, "两栏 .doubleColumn 侧栏可见")
    }

    func testShowPlayerPanelNormalizesHiddenSidebar() {
        let (state, defaults) = makeState("view-menu-normalize")
        let key = MacViewMenuState.playerBarVisibleKey
        state.togglePlayerBar()
        state.columnVisibility = .detailOnly
        XCTAssertFalse(state.isSidebarVisible, "两栏 .detailOnly 侧栏不可见（前置）")

        state.showPlayerPanel()
        XCTAssertEqual(state.isPlayerBarVisible, false, "封面点击 → 恢复默认三栏")
        XCTAssertEqual(state.columnVisibility, .doubleColumn, "回三栏时侧栏原收起 → 归一为 .doubleColumn（内容 + detail）")
        XCTAssertFalse(state.isSidebarVisible, "三栏 .doubleColumn 侧栏不可见")
        XCTAssertEqual(defaults.object(forKey: key) as? Bool, false, "false 已写入 UserDefaults")
    }

    func testPersistenceRoundTrip() {
        let (state, defaults) = makeState("view-menu-persist")
        let key = MacViewMenuState.playerBarVisibleKey
        state.togglePlayerBar()
        state.showPlayerPanel()

        let reloadedFalse = MacViewMenuState.makeForTesting(defaults: defaults)
        XCTAssertEqual(reloadedFalse.isPlayerBarVisible, false, "新实例读回持久化的 false")

        reloadedFalse.togglePlayerBar()
        XCTAssertTrue(reloadedFalse.isPlayerBarVisible, "再 toggle 变 true")
        let reloadedTrue = MacViewMenuState.makeForTesting(defaults: defaults)
        XCTAssertTrue(reloadedTrue.isPlayerBarVisible, "新实例读回持久化的 true")

        reloadedTrue.showPlayerPanel()
        XCTAssertFalse(reloadedTrue.isPlayerBarVisible, "showPlayerPanel 从 true 关回 false")
        XCTAssertEqual(defaults.object(forKey: key) as? Bool, false, "关回后 false 已写盘")
    }
}
