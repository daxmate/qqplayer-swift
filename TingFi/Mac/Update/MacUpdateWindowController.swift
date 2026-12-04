//  ⚠️ 2026-12-04 起更新入口由 Sparkle 接管（见 SparkleUpdater.swift），本文件保留待真机验证后移除。
//
//  MacUpdateWindowController.swift
//  TingFi
//  TingFiMac target only.
//
//  更新窗（AppKit 单实例 + SwiftUI 内容）。手动 hosting 根不继承 App 场景环境，
//  故在这里显式注入控制器与强调色（组合根唯一落点）。
//

import AppKit
import SwiftUI

@MainActor
final class MacUpdateWindowController: NSWindowController {
    static let shared = MacUpdateWindowController()

    private static let contentSize = NSSize(width: 560, height: 620)

    private init() {
        let rootView = MacUpdateView()
            .environment(MacUpdateController.shared)
            .environment(\.appAccentColor, MacAppearance.currentAccentColor)
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: Self.contentSize)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.contentSize),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.title = "update.window_title".localized
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
    }

    required init?(coder: NSCoder) {
        // 窗口只由 present() 的代码路径创建，不参与 nib 反序列化。
        nil
    }

    func present() {
        window?.title = "update.window_title".localized
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func dismiss() {
        window?.close()
    }
}
