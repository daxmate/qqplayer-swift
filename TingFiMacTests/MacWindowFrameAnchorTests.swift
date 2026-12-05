//
//  MacWindowFrameAnchorTests.swift
//  TingFiMacTests
//
//  迁移自 scripts/mac-chrome-harness/main.swift（几何段，G1–G6）：
//  「增删 .fullSizeContentView 只改高度不改 origin」的掩码手术锚定上边缘。
//  生产实现：TingFi/Mac/MacWindowFrameAnchor.swift（不复制公式）。
//

import AppKit
import XCTest

@MainActor
final class MacWindowFrameAnchorTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
    }

    private let anchorBase = NSRect(x: 120, y: 300, width: 900, height: 600)

    func testAnchoredFrameKeepsTopEdgeWhenGrowing() {
        let anchorTaller = NSRect(x: 120, y: 300, width: 900, height: 652)
        let kept = MacWindowFrameAnchor.anchoredFrame(before: anchorBase, after: anchorTaller)
        XCTAssertEqual(kept.size, anchorTaller.size, "G1a 高度增加：size 用 after（不改尺寸，只挪 origin.y）")
        XCTAssertEqual(kept.origin.x, anchorBase.origin.x, "G1b 高度增加：origin.x 不动")
        XCTAssertEqual(kept.maxY, anchorBase.maxY, "G1c 高度增加：上边缘（maxY）不动")
        XCTAssertNotEqual(kept.origin.y, anchorTaller.origin.y, "G1d 高度增加：origin.y 真的被改写（否则等于没锚）")
    }

    func testAnchoredFrameKeepsTopEdgeWhenShrinking() {
        let anchorShorter = NSRect(x: 120, y: 300, width: 900, height: 548)
        let kept = MacWindowFrameAnchor.anchoredFrame(before: anchorBase, after: anchorShorter)
        XCTAssertEqual(kept.size, anchorShorter.size, "G2a 高度减少：size 用 after")
        XCTAssertEqual(kept.maxY, anchorBase.maxY, "G2b 高度减少：上边缘（maxY）不动")
        XCTAssertTrue(
            kept.origin.x == anchorBase.origin.x && kept.width == anchorBase.width,
            "G2c 高度减少：origin.x / width 不动"
        )
    }

    func testAnchoredFramePassesThroughWhenHeightUnchanged() {
        let anchorSameHeight = NSRect(x: 40, y: 100, width: 700, height: 600)
        let kept = MacWindowFrameAnchor.anchoredFrame(before: anchorBase, after: anchorSameHeight)
        XCTAssertEqual(kept, anchorSameHeight, "G3 高度不变：原样返回 after（不越权挪窗口）")
    }

    func testLogLineFormat() {
        let anchorTaller = NSRect(x: 120, y: 300, width: 900, height: 652)
        let kept = MacWindowFrameAnchor.anchoredFrame(before: anchorBase, after: anchorTaller)
        let line = MacWindowFrameAnchor.logLine(
            op: "insert",
            why: "设置窗玻璃",
            title: "",
            outcome: (anchorBase, anchorTaller, kept)
        )
        XCTAssertTrue(line.contains("op=insert"), "G4a 日志带 op")
        XCTAssertTrue(line.contains("title=-"), "G4b 空标题落成 -")
        XCTAssertTrue(line.contains("deltaH=52.0"), "G4c deltaH = after − before")
        XCTAssertTrue(line.contains("corrected=true"), "G4d 真校正过 → corrected=true")
        XCTAssertTrue(line.contains("why=设置窗玻璃"), "G4e 日志带 why")
        XCTAssertFalse(line.contains("\n"), "G4f 日志行内不换行")
    }

    func testReportOnlyWhenHeightChanged() {
        let anchorTaller = NSRect(x: 120, y: 300, width: 900, height: 652)
        let kept = MacWindowFrameAnchor.anchoredFrame(before: anchorBase, after: anchorTaller)
        var emitted: [String] = []
        MacWindowFrameAnchor.report((anchorBase, anchorTaller, kept), op: "insert", why: "设置窗玻璃", title: "t") {
            emitted.append($0)
        }
        XCTAssertEqual(emitted.count, 1, "G5a 高度变了 → 打一条")

        emitted.removeAll()
        let anchorSameHeight = NSRect(x: 40, y: 100, width: 700, height: 600)
        MacWindowFrameAnchor.report((anchorBase, anchorSameHeight, anchorSameHeight), op: "remove", why: "主窗chrome", title: "t") {
            emitted.append($0)
        }
        XCTAssertTrue(emitted.isEmpty, "G5b 高度没变 → 不打日志")
    }

    func testPerformOnRealWindow() {
        let window = NSWindow(
            contentRect: NSRect(x: 200, y: 200, width: 800, height: 600),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.setFrame(NSRect(x: 200, y: 200, width: 800, height: 600), display: false)
        window.orderFrontRegardless()
        pump(0.2)
        let before = window.frame

        let outcome = MacWindowFrameAnchor.perform(on: window) {
            // 模拟掩码手术的真实效果：只改高度、origin 不动。
            window.setFrame(NSRect(x: 200, y: 200, width: 800, height: 652), display: false)
        }
        XCTAssertEqual(outcome.before, before, "G6a perform 记录手术前 frame")
        XCTAssertEqual(outcome.after.height, 652, "G6b perform 记录手术后 frame（高度已变）")
        XCTAssertEqual(outcome.corrected.maxY, before.maxY, "G6c perform 把上边缘掰回 before.maxY")
        XCTAssertEqual(window.frame.maxY, before.maxY, "G6d 窗口最终 frame 的上边缘 = 手术前（真 setFrame 生效）")

        window.orderOut(nil)
    }
}
