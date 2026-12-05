//
//  MacGlassBackdropTests.swift
//  TingFiMacTests
//
//  迁移自 scripts/mac-chrome-harness/main.swift（背板剥离判据 P / 祖先遮罩 M / 源码契约 S）：
//  - 纯判据：MacGlassBackdropPolicy 的材质族 / 深度 / 祖先 / 已隐藏
//  - 真 AppKit 树：macOS 15 侧栏「祖先背板 ⇒ 透明遮罩」（施加 / 复查 / 还原）
//  - 源码契约：剥离每次复查、滚动容器查找、属性接管
//

import AppKit
import XCTest

@MainActor
final class MacGlassBackdropTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
    }

    // MARK: - 纯判据

    func testBackdropPolicyTable() {
        for material in MacGlassBackdropMaterial.allCases {
            XCTAssertEqual(
                MacGlassBackdropPolicy.decision(
                    material: material,
                    depth: 0,
                    isAncestorOfProbe: false,
                    alreadyHidden: false
                ),
                .strip,
                "P1-\(material.rawValue) 背板族材质应剥离"
            )
        }

        XCTAssertEqual(
            MacGlassBackdropPolicy.decision(
                material: nil,
                depth: 0,
                isAncestorOfProbe: false,
                alreadyHidden: false
            ),
            .skipNotBackdropMaterial,
            "P2 非背板族材质不剥离"
        )
        XCTAssertEqual(
            MacGlassBackdropPolicy.decision(
                material: .sidebar,
                depth: MacGlassBackdropPolicy.maxAncestorDepth - 1,
                isAncestorOfProbe: false,
                alreadyHidden: false
            ),
            .strip,
            "P3a 深度上限内仍剥离（depth = max - 1）"
        )
        XCTAssertEqual(
            MacGlassBackdropPolicy.decision(
                material: .sidebar,
                depth: MacGlassBackdropPolicy.maxAncestorDepth,
                isAncestorOfProbe: false,
                alreadyHidden: false
            ),
            .skipTooDeep,
            "P3b 超出深度上限不剥离（depth = max）"
        )
        XCTAssertEqual(
            MacGlassBackdropPolicy.decision(
                material: .sidebar,
                depth: -1,
                isAncestorOfProbe: false,
                alreadyHidden: false
            ),
            .skipTooDeep,
            "P3c 负深度按超限处理"
        )
        XCTAssertEqual(
            MacGlassBackdropPolicy.decision(
                material: .sidebar,
                depth: 2,
                isAncestorOfProbe: true,
                alreadyHidden: false
            ),
            .skipAncestorOfProbe,
            "P4 祖先层不隐藏（否则连侧栏内容一起抹掉）"
        )
        XCTAssertEqual(
            MacGlassBackdropPolicy.decision(
                material: .sidebar,
                depth: 1,
                isAncestorOfProbe: false,
                alreadyHidden: true
            ),
            .skipAlreadyHidden,
            "P5 已隐藏不重复写入"
        )
        XCTAssertGreaterThanOrEqual(
            MacGlassBackdropPolicy.maxAncestorDepth,
            12,
            "P6 深度上限放宽到 ≥12 层（macOS 15 背板挂在 10 层之外）"
        )

        XCTAssertEqual(NSVisualEffectView.Material.sidebar.macGlassBackdropFamily, .sidebar, "P7a .sidebar 归一")
        XCTAssertEqual(
            NSVisualEffectView.Material.underWindowBackground.macGlassBackdropFamily,
            .underWindowBackground,
            "P7b .underWindowBackground 归一"
        )
        XCTAssertEqual(NSVisualEffectView.Material.headerView.macGlassBackdropFamily, .headerView, "P7c .headerView 归一")
        XCTAssertNil(NSVisualEffectView.Material.contentBackground.macGlassBackdropFamily, "P7d 其他材质不归一")
    }

    // MARK: - 祖先背板 ⇒ 透明遮罩

    private struct SidebarColumnFixture {
        let window: NSWindow
        let backdrop: NSVisualEffectView
        let content: NSView
        let stripper: MacSidebarMaterialStripper.StripperView
    }

    /// 按真机层次搭一列：window → NSVisualEffectView(.sidebar) → 内容 → stripper。
    private func makeSidebarColumn(
        material: NSVisualEffectView.Material = .sidebar,
        originalMask: NSImage? = nil
    ) -> SidebarColumnFixture {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 320))
        window.contentView = root

        let backdrop = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 220, height: 320))
        backdrop.material = material
        backdrop.maskImage = originalMask
        root.addSubview(backdrop)

        let content = NSView(frame: backdrop.bounds)
        backdrop.addSubview(content)

        let stripper = MacSidebarMaterialStripper.StripperView(frame: content.bounds)
        content.addSubview(stripper)

        window.makeKeyAndOrderFront(nil)
        window.layoutIfNeeded()
        pump(0.6)
        return SidebarColumnFixture(window: window, backdrop: backdrop, content: content, stripper: stripper)
    }

    func testAncestorBackdropGetsTransparentMask() {
        XCTAssertEqual(MacGlassStripDecision.maskApplied.logCode, "mask-applied", "M0 日志决策码可辨识")

        let column = makeSidebarColumn()
        XCTAssertNotNil(column.backdrop.maskImage, "M1 祖先背板被施加透明遮罩")
        XCTAssertEqual(
            column.backdrop.maskImage?.size,
            NSSize(width: 1, height: 1),
            "M1b 遮罩是 1×1 的图（不是 nil：nil = 正常绘制）"
        )
        XCTAssertFalse(column.backdrop.isHidden, "M2 背板本身不隐藏（隐藏会连侧栏内容一起消失）")
        XCTAssertTrue(
            !column.content.isHidden && column.stripper.superview === column.content,
            "M2b 侧栏内容仍在原位且可见"
        )

        let applied = column.backdrop.maskImage
        column.stripper.strip()
        XCTAssertTrue(column.backdrop.maskImage === applied, "M3 重复 strip 不重复赋值（幂等）")

        // 模拟系统在窗口激活 / 侧栏重建时把 maskImage 清回 nil
        column.backdrop.maskImage = nil
        column.stripper.strip()
        XCTAssertNotNil(column.backdrop.maskImage, "M4 被系统清空后下一轮 strip 重设遮罩（不是一次性）")

        column.stripper.restore()
        XCTAssertNil(column.backdrop.maskImage, "M5 restore 还原原值（原值 nil 就写回 nil）")
        column.stripper.restore()
        XCTAssertNil(column.backdrop.maskImage, "M5b restore 幂等")
        column.window.orderOut(nil)
    }

    func testOriginalMaskIsRestored() {
        let original = NSImage(size: NSSize(width: 2, height: 2))
        let column = makeSidebarColumn(originalMask: original)
        XCTAssertFalse(column.backdrop.maskImage === original, "M6 原 maskImage 非 nil 时也会被临时替换")
        XCTAssertNotNil(column.backdrop.maskImage, "M6b 替换成的是透明遮罩（非 nil）")
        column.stripper.restore()
        XCTAssertTrue(column.backdrop.maskImage === original, "M6c restore 还原原 maskImage 实例")
        column.window.orderOut(nil)
    }

    func testNonBackdropMaterialUntouched() {
        let column = makeSidebarColumn(material: .contentBackground)
        XCTAssertNil(column.backdrop.maskImage, "M7 非背板族材质不施加遮罩")
        XCTAssertFalse(column.backdrop.isHidden, "M7b 非背板族材质也不隐藏")
        column.window.orderOut(nil)
    }

    func testSiblingMaterialFallsBackToHidden() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 320))
        window.contentView = root

        let siblingMaterial = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 220, height: 320))
        siblingMaterial.material = .sidebar
        root.addSubview(siblingMaterial)

        let stripper = MacSidebarMaterialStripper.StripperView(frame: NSRect(x: 0, y: 0, width: 220, height: 320))
        root.addSubview(stripper)

        window.makeKeyAndOrderFront(nil)
        window.layoutIfNeeded()
        pump(0.6)

        XCTAssertTrue(siblingMaterial.isHidden, "M8 兄弟/叔伯材质仍走旧隐藏路径（兜底保留）")
        XCTAssertNil(siblingMaterial.maskImage, "M8b 兜底路径不改 maskImage")
        stripper.restore()
        XCTAssertFalse(siblingMaterial.isHidden, "M8c restore 恢复兜底路径的可见性")
        window.orderOut(nil)
    }

    // MARK: - 源码契约

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // TingFiMacTests
            .deletingLastPathComponent() // 仓库根
    }

    func testStrippingIsRecheckedNotOneShot() throws {
        let glassPath = repoRoot.appendingPathComponent("TingFi/Mac/MacWindowGlass.swift").path
        let rawGlassSource = try String(contentsOfFile: glassPath, encoding: .utf8)
        // 只看代码：注释里引用旧实现（说明修复原因）不算「还在用」。
        let glassSource = rawGlassSource
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")

        XCTAssertFalse(
            glassSource.contains("guard strippedMaterial !== target else { return }"),
            "S1 侧栏剥离不再用「同实例直接 return」的一次性守卫"
        )
        XCTAssertTrue(
            glassSource.contains("NSWindow.didBecomeKeyNotification"),
            "S2 窗口激活后复查（观察 didBecomeKey）"
        )
        XCTAssertTrue(
            glassSource.contains("MacGlassBackdropSearch.tableScrollView"),
            "S3 侧栏 / 中栏共用表格滚动容器查找"
        )
        XCTAssertTrue(
            glassSource.contains("MacGlassBackdropAdjustments"),
            "S4 侧栏走属性接管记录器（原值还原）"
        )

        let supportPath = repoRoot.appendingPathComponent("TingFi/Mac/MacGlassBackdropSupport.swift").path
        let supportSource = try String(contentsOfFile: supportPath, encoding: .utf8)
        XCTAssertTrue(supportSource.contains("drawsBackground = false"), "S4b 滚动容器背景关闭（白底来源）")
        XCTAssertTrue(supportSource.contains("tableView.backgroundColor = .clear"), "S4c 表格内容底色清空")
    }

    func testColumnFitIsWiredInResizerAndList() throws {
        let resizerPath = repoRoot.appendingPathComponent("TingFi/Mac/MacTrackColumnResizer.swift").path
        let resizerSource = try String(contentsOfFile: resizerPath, encoding: .utf8)
        XCTAssertTrue(resizerSource.contains("MacTrackColumnFit.fitted("), "S6 列宽走渲染期收敛（NSTableColumn 侧）")
        XCTAssertTrue(resizerSource.contains("applyFittedColumnWidthsIfNeeded()"), "S6b 容器宽度变化后重放收敛")

        let listPath = repoRoot.appendingPathComponent("TingFi/Mac/MacTrackListView.swift").path
        let listSource = try String(contentsOfFile: listPath, encoding: .utf8)
        XCTAssertTrue(listSource.contains("MacGlassTableBackdropStripper("), "S5 中栏 Table 挂上玻璃背板剥离器")
    }
}
