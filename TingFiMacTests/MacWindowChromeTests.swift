//
//  MacWindowChromeTests.swift
//  TingFiMacTests
//
//  迁移自 scripts/mac-chrome-harness/main.swift（① ② ③ ⑤ ④ 段）：
//  整窗玻璃开/关、10 轮翻转、冷启动、工具栏几何与按钮分区。
//  夹具与判据复用 scripts/mac-chrome-harness/ChromeFixture.swift（与 CLI harness 同一份）。
//

import AppKit
import XCTest

@MainActor
final class MacWindowChromeTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
    }

    private func assertGlassOnProblems(_ label: String, _ fixture: ChromeFixture) {
        let problems = glassOnViolations(fixture)
        if problems.isEmpty {
            XCTAssertTrue(true, "\(label)：a–g 全部成立")
        } else {
            for problem in problems {
                XCTFail("\(label)：\(problem.0)", file: #filePath, line: #line)
                print("      \(problem.1)")
            }
        }
    }

    func testGlassOnInvariants() {
        let fixture = ChromeFixture()
        fixture.show()
        fixture.setGlassActive(true)
        fixture.recordGlassOnButtonFrames()

        if liquidGlassAvailable {
            let glassCount = fixture.sidebarGlassViews().count
            XCTAssertFalse(
                glassCount == 0,
                "A0_sidebar_glass_wrapper_exists：侧栏子树存在 NSGlassEffectView（0 个 → 夹具结构变了，后续玻璃断言无意义）"
            )
        }
        assertGlassOnProblems("A_玻璃开", fixture)
        fixture.window.orderOut(nil)
    }

    func testGlassOffRestoresChrome() {
        let fixture = ChromeFixture()
        fixture.show()
        fixture.setGlassActive(true)
        fixture.recordGlassOnButtonFrames()
        let glassOnFrames = fixture.glassOnButtonFrames

        fixture.setGlassActive(false)
        if liquidGlassAvailable {
            XCTAssertEqual(
                fixture.platters().count,
                fixture.baselinePlatterCount,
                "B2_platter_count_back_to_baseline"
            )
        } else {
            print("  ⏭  B2 跳过（本系统无 platter）")
        }

        XCTAssertEqual(
            fixture.liveToggleItem?.isBordered,
            true,
            "B3_sidebar_toggle_bordered_again：外观必须与改动前一致"
        )

        let restoredFrames = fixture.businessButtonFrames()
        for (index, pair) in zip(glassOnFrames, restoredFrames).enumerated() {
            // 只比水平方向：垂直位移会随窗口标题栏模式变，那不是「按钮跑到中间」的回归；
            // 回归特征是右分区垮掉（水平位置跳变）。
            let drift = max(abs(pair.0.minX - pair.1.minX), abs(pair.0.maxX - pair.1.maxX))
            XCTAssertTrue(drift <= 1, "B4_button_\(index)_frame_stable_across_states：漂移 \(fmt(drift))pt")
        }

        fixture.window.orderOut(nil)
    }

    func testTenFlipsKeepInvariants() {
        let fixture = ChromeFixture()
        fixture.show()

        var flipViolations: [(Int, String, String)] = []
        for round in 1 ... 10 {
            fixture.setGlassActive(true)
            for problem in glassOnViolations(fixture) {
                flipViolations.append((round, problem.0, problem.1))
            }

            fixture.setGlassActive(false)
            // 约束数只打印不断言（原因见 run-mac-window-chrome-tests.sh 注释）。
            pump(0.15)
            if fixture.liveToggleItem?.isBordered != true {
                flipViolations.append((round, "C1_toggle_bordered_after_flip_off", "第 \(round) 轮关闭后 isBordered 仍为 false"))
            }
        }

        if flipViolations.isEmpty {
            XCTAssertTrue(true, "C1_ten_flips_keep_glass_on_invariants")
        } else {
            for violation in flipViolations.prefix(8) {
                XCTFail("C1_ten_flips：第 \(violation.0) 轮 \(violation.1)")
                print("      \(violation.2)")
            }
            if flipViolations.count > 8 {
                print("      （另有 \(flipViolations.count - 8) 条同类失败未逐条打印）")
            }
        }

        fixture.window.orderOut(nil)
    }

    func testWindowChromeAfterGlassOff() {
        let fixture = ChromeFixture()
        fixture.show()
        fixture.setGlassActive(true)
        fixture.setGlassActive(false)

        XCTAssertFalse(
            fixture.window.titlebarAppearsTransparent,
            "B5_titlebar_not_transparent_after_off"
        )
        XCTAssertTrue(fixture.window.isOpaque, "B5_window_opaque_after_off")

        fixture.window.orderOut(nil)
    }

    func testColdStart() {
        let coldStart = ChromeFixture()
        coldStart.show()
        coldStart.applier.apply(active: true)
        pump(0.4)
        coldStart.stripper.strip()
        pump(0.3)

        if liquidGlassAvailable {
            XCTAssertEqual(
                coldStart.platters().count,
                coldStart.baselinePlatterCount - 1,
                "D1_cold_start_toggle_platter_removed_one：after = before − 1"
            )
        } else {
            print("  ⏭  D1 跳过（本系统无 platter）")
        }
        XCTAssertEqual(coldStart.liveToggleItem?.isBordered, false, "D2_cold_start_toggle_unbordered")

        // item 后到：apply 时工具栏里还没有侧栏切换 item，生产必须靠 +0.3s 重试把它同步过来。
        let lateToggle = ChromeFixture()
        lateToggle.show()
        lateToggle.removeSidebarToggleItem()
        lateToggle.applier.apply(active: true)
        pump(0.2)
        lateToggle.reinsertSidebarToggleItem()
        XCTAssertEqual(
            lateToggle.liveToggleItem?.isBordered,
            false,
            "D3_late_toggle_item_synced_by_retry：+0.3s 重试路径生效"
        )

        coldStart.window.orderOut(nil)
        lateToggle.window.orderOut(nil)
    }
}
