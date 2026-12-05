//
//  HarnessSupport.swift — macOS 窗口 chrome harness 的断言记录器（**不参与 App target 编译**）
//
//  夹具（窗口结构 / 视图树工具 / 玻璃开态不变量）已拆到同目录 ChromeFixture.swift：
//  该文件同时被 TingFiMacTests（macOS 单元测试 target）编译，保证两条通道用同一份夹具。
//  本文件只保留 CLI harness 专用的「check + 打印 + 汇总」簿记，测试侧用 XCTest 断言。
//

import AppKit
import SwiftUI

// MARK: - 迷你断言（与 sync harness 同形）

var checks = 0
var failures: [String] = []

func section(_ title: String) {
    print("\n—— \(title)")
}

func check(_ condition: Bool, _ label: String, expected: String = "", actual: String = "") {
    checks += 1
    if condition {
        print("  ✅ \(label)")
        return
    }
    print("  ❌ \(label)")
    if !expected.isEmpty || !actual.isEmpty {
        print("      期望: \(expected)")
        print("      实际: \(actual)")
    }
    failures.append(label)
}

func checkClose(_ actual: CGFloat, _ expected: CGFloat, tolerance: CGFloat, _ label: String) {
    check(
        abs(actual - expected) <= tolerance,
        label,
        expected: "\(fmt(expected)) ±\(fmt(tolerance))",
        actual: fmt(actual)
    )
}
