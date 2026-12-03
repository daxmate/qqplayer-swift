//
//  MacSidebarSelectionStyle.swift
//  TingFi
//
//  macOS 侧栏（SwiftUI `List` + `.listStyle(.sidebar)`）的系统选中态关闭探针
//  （2026-12-03 方案 C 对齐）。
//
//  侧栏选中块由 `MacLibraryView+Sidebar.swift` 用 `.listRowBackground` 自绘，
//  本探针只负责一件事：把所在 `NSTableView` 的 `selectionHighlightStyle` 置 `.none`，
//  让系统不再画灰/蓝实色块。必须走 `MacTableSelectionStyle` 的共享入口
//  （表级 weak set + 异步只设一次）—— 逐行赋值会触发整表行视图重建的死循环。
//
//  不画任何东西、不参与命中测试；找不到表时静默降级（系统选中样式保留，不崩）。
//

import AppKit
import SwiftUI

/// 挂在侧栏行背景里的零尺寸探针：只关系统选中样式，选中块由 SwiftUI 自绘。
struct MacSidebarSelectionStyleNone: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ nsView: Probe, context: Context) {
        nsView.applyIfReady()
    }

    /// 只探测、不绘制、不参与命中测试的透明视图。
    final class Probe: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyIfReady()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            applyIfReady()
        }

        /// window 非空才找表：首次挂载时层级可能还没搭好，SwiftUI 后续更新会再调。
        func applyIfReady() {
            guard window != nil else { return }
            MacTableSelectionStyle.disableSystemSelection(above: self)
        }
    }
}
