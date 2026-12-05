//
//  MacGlassScrollerStyleTests.swift
//  TingFiMacTests
//
//  迁移自 scripts/mac-chrome-harness/main.swift（玻璃滚动条段 S1–S13）：
//  legacy 白槽位 ⇒ 强制 overlay，含重复 apply 幂等 / 还原 / 所有权守卫 / window=nil。
//  生产实现：TingFi/Mac/MacGlassBackdropSupport.swift（不复制逻辑）。
//

import AppKit
import XCTest

@MainActor
final class MacGlassScrollerStyleTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
    }

    private struct ScrollerStyleFixture {
        let window: NSWindow
        let scrollView: NSScrollView
    }

    private func makeFixture(style: NSScroller.Style, includeHorizontal: Bool = true) -> ScrollerStyleFixture {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 240),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 360, height: 240))
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = includeHorizontal
        scrollView.scrollerStyle = style
        scrollView.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 1600))
        window.contentView = scrollView
        window.orderFront(nil)
        pump(0.1)
        return ScrollerStyleFixture(window: window, scrollView: scrollView)
    }

    func testLegacyBecomesOverlayAndReverts() {
        let fixture = makeFixture(style: .legacy)
        let scrollView = fixture.scrollView
        XCTAssertEqual(scrollView.scrollerStyle, .legacy, "S1 legacy 夹具已生效（显式 style 未被系统改写）")
        let frameBefore = scrollView.frame
        let knobsBefore = (scrollView.hasVerticalScroller, scrollView.autohidesScrollers, scrollView.verticalScroller?.knobStyle)

        let adjustments = MacGlassBackdropAdjustments()
        let first = adjustments.applyScrollerOverlay(to: scrollView)
        pump(0.05)
        XCTAssertEqual(scrollView.scrollerStyle, .overlay, "S2 legacy → overlay 生效")
        XCTAssertTrue(first.views == 1 && first.applied == 1, "S2b 首轮记 apply（views=1 applied=1）")
        XCTAssertEqual(MacGlassBackdropAdjustments.scrollerStyleRecordCount, 1, "S2c 记录一条原值")
        let knobsAfter = (scrollView.hasVerticalScroller, scrollView.autohidesScrollers, scrollView.verticalScroller?.knobStyle)
        XCTAssertEqual(scrollView.frame, frameBefore, "S2d 不改滚动容器 frame")
        XCTAssertTrue(knobsAfter == knobsBefore, "S2e 不改 hasVerticalScroller / autohidesScrollers / knobStyle")

        let second = adjustments.applyScrollerOverlay(to: scrollView)
        XCTAssertTrue(second.views == 1 && second.applied == 0, "S3 重复 apply 幂等（applied=0）")
        XCTAssertEqual(MacGlassBackdropAdjustments.scrollerStyleRecordCount, 1, "S3b 不重复记录")

        // 系统 / 窗口激活把风格改回去 → 下一轮复查要补写
        scrollView.scrollerStyle = .legacy
        let third = adjustments.applyScrollerOverlay(to: scrollView)
        XCTAssertTrue(scrollView.scrollerStyle == .overlay && third.applied == 1, "S4 系统改回 legacy 后下一轮重新接管")

        let restored = adjustments.revert()
        XCTAssertEqual(scrollView.scrollerStyle, .legacy, "S5 revert 还原 legacy")
        XCTAssertTrue(restored.restored == 1 && restored.skipped == 0, "S5b 还原条数 = 1")
        XCTAssertEqual(MacGlassBackdropAdjustments.scrollerStyleRecordCount, 0, "S5c 记录清空无残留")
        let again = adjustments.revert()
        XCTAssertTrue(
            again.restored == 0 && again.skipped == 0 && scrollView.scrollerStyle == .legacy,
            "S5d 二次 revert 是 no-op"
        )

        fixture.window.orderOut(nil)
        pump(0.05)
    }

    func testOwnershipGuardOnRebuild() {
        let fixture = makeFixture(style: .legacy)
        let scrollView = fixture.scrollView
        let oldHost = MacGlassBackdropAdjustments()
        let newHost = MacGlassBackdropAdjustments()

        oldHost.applyScrollerOverlay(to: scrollView)
        let taken = newHost.applyScrollerOverlay(to: scrollView)
        XCTAssertEqual(scrollView.scrollerStyle, .overlay, "S6 新宿主接管时仍是 overlay")
        XCTAssertTrue(taken.views == 1 && taken.applied == 0, "S6b 新宿主只接所有权，不重记原值")
        XCTAssertEqual(MacGlassBackdropAdjustments.scrollerStyleRecordCount, 1, "S6c 注册表仍只有一条")

        let stale = oldHost.revert()
        XCTAssertEqual(scrollView.scrollerStyle, .overlay, "S7 旧宿主 revert 不覆盖新宿主（仍是 overlay）")
        XCTAssertTrue(stale.restored == 0 && stale.skipped == 1, "S7b 旧宿主记 skip-owner")
        XCTAssertEqual(MacGlassBackdropAdjustments.scrollerStyleRecordCount, 1, "S7c 新宿主的记录未被删")

        let final = newHost.revert()
        XCTAssertEqual(scrollView.scrollerStyle, .legacy, "S8 新宿主 revert 才还原 legacy")
        XCTAssertTrue(final.restored == 1 && final.skipped == 0, "S8b 新宿主还原条数 = 1")
        XCTAssertEqual(MacGlassBackdropAdjustments.scrollerStyleRecordCount, 0, "S8c 无残留")

        fixture.window.orderOut(nil)
        pump(0.05)
    }

    func testReverseOrderRevertThenApply() {
        let fixture = makeFixture(style: .legacy)
        let scrollView = fixture.scrollView
        let oldHost = MacGlassBackdropAdjustments()
        let newHost = MacGlassBackdropAdjustments()

        oldHost.applyScrollerOverlay(to: scrollView)
        let stale = oldHost.revert()
        XCTAssertTrue(stale.restored == 1 && scrollView.scrollerStyle == .legacy, "S9 旧宿主先还原时正常回 legacy（无新宿主）")

        let reapplied = newHost.applyScrollerOverlay(to: scrollView)
        XCTAssertTrue(reapplied.applied == 1 && scrollView.scrollerStyle == .overlay, "S9b 新宿主随后再接管")
        XCTAssertEqual(newHost.revert().restored, 1, "S9c 新宿主最终还原")
        fixture.window.orderOut(nil)
        pump(0.05)
    }

    func testNativeOverlayIsLeftAlone() {
        let fixture = makeFixture(style: .overlay, includeHorizontal: false)
        let scrollView = fixture.scrollView
        let adjustments = MacGlassBackdropAdjustments()
        let summary = adjustments.applyScrollerOverlay(to: scrollView)
        XCTAssertTrue(summary.views == 0 && summary.applied == 0, "S10 overlay 风格不接管")
        XCTAssertEqual(scrollView.scrollerStyle, .overlay, "S10b overlay 保持")
        XCTAssertEqual(MacGlassBackdropAdjustments.scrollerStyleRecordCount, 0, "S10c overlay 不记录")
        let restored = adjustments.revert()
        XCTAssertTrue(restored.restored == 0 && scrollView.scrollerStyle == .overlay, "S10d overlay 上 revert 是 no-op")
        fixture.window.orderOut(nil)
        pump(0.05)
    }

    func testHostRemovedFromWindowDoesNotRevert() {
        // 宿主 window=nil：SwiftUI 只重建宿主，不得还原（新宿主随后接管）
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 240),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 240))
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 360, height: 240))
        scrollView.hasVerticalScroller = true
        scrollView.scrollerStyle = .legacy
        scrollView.documentView = NSTableView(frame: NSRect(x: 0, y: 0, width: 360, height: 1600))
        container.addSubview(scrollView)
        let host = MacGlassTableBackdropStripper.BackdropView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        container.addSubview(host)
        window.contentView = container
        window.orderFront(nil)
        pump(0.1)

        XCTAssertTrue(MacGlassBackdropSearch.tableScrollView(above: host) === scrollView, "S11 夹具：宿主能找到表格滚动容器")
        host.apply(active: true)
        pump(0.05)
        XCTAssertEqual(scrollView.scrollerStyle, .overlay, "S11b 玻璃生效 → overlay")
        XCTAssertEqual(MacGlassBackdropAdjustments.scrollerStyleRecordCount, 1, "S11c 一条接管记录")

        host.removeFromSuperview()
        pump(0.03)
        XCTAssertNil(host.window, "S12 宿主已移出 window")
        XCTAssertEqual(scrollView.scrollerStyle, .overlay, "S12b window=nil 不还原（保持 overlay）")
        XCTAssertEqual(MacGlassBackdropAdjustments.scrollerStyleRecordCount, 1, "S12c 记录保留，等新宿主接管")

        host.restore()
        XCTAssertEqual(scrollView.scrollerStyle, .legacy, "S13 显式 restore 还原 legacy")
        XCTAssertEqual(MacGlassBackdropAdjustments.scrollerStyleRecordCount, 0, "S13b 无残留")
        window.orderOut(nil)
        pump(0.05)
    }
}
