//
//  MacTableRowHighlight.swift
//  TingFi
//
//  列表行「选中态」的唯一绘制入口（Mac 专属；2026-12-03 方案 C 重写）。
//
//  为什么仍走 AppKit 桥接：SwiftUI `Table` 没有整行背景 / 整行选中块 API；过去在每个
//  单元格各铺 `.background`，NSTableView 的列间距会把色块切成几段。真正横贯整行的是
//  `NSTableRowView`：本文件挂进单元格，沿 superview 链找到它，在行视图内插一层自绘视图。
//
//  方案 C（用户 2026-12-03 拍板「做 C，一步到位」）：
//   · 选中态 = 内缩圆角块 + 左侧 accent 胶囊竖条（不再让 AppKit 画系统实色块）；
//   · 正在播放态 = 封面角标小喇叭（MacPlayingBadge）承担识别，这里**不画**整行底色；
//   · 行高亮逻辑全仓只允许这一处：分组模式（LazyVStack）只复用本文件常量，不另写桥接。
//
//  降级口径：找不到 `NSTableRowView` 时静默不动 —— 结果是「没有自绘选中块」，
//  选中/播放交互不受影响，绝不留半截色块。
//

import AppKit
import SwiftUI

/// 列表 / 分组共用的选中态量值（**唯一口径**；分组模式只读这些常量，不另立一套）。
enum MacRowSelectionMetrics {
    /// 浅色外观：选中块底色不透明度（accent 14%）
    static let selectedOpacityLight: Double = 0.14
    /// 深色外观：深底上更亮一档才可读（accent 20%）
    static let selectedOpacityDark: Double = 0.20
    /// 选中圆角块相对行视图的内缩（左右 / 上下）
    static let pillInsetX: CGFloat = 6
    static let pillInsetY: CGFloat = 2
    /// 左侧 accent 竖条（胶囊）
    static let barWidth: CGFloat = 2.5
    /// 竖条距圆角块左 / 上下的内缩
    static let barInsetX: CGFloat = 2
    static let barInsetY: CGFloat = 5
    /// 竖条不透明度
    static let barOpacity: Double = 0.9

    /// 按外观取选中块不透明度（SwiftUI 侧入口；AppKit 侧用同名两个常量）
    static func selectedOpacity(for colorScheme: ColorScheme) -> Double {
        colorScheme == .dark ? selectedOpacityDark : selectedOpacityLight
    }
}

/// 挂进单元格的零尺寸探针：在所在 `NSTableRowView` 里画选中块。
struct MacTableRowHighlight: NSViewRepresentable {
    /// 本行是否为当前播放行（播放标识已交给封面角标；保留参数让调用点语义完整）
    let isActive: Bool
    /// App 强调色（选中块底色 + 左侧竖条）
    let accent: Color

    func makeNSView(context: Context) -> MacTableRowHighlightProbe {
        let probe = MacTableRowHighlightProbe()
        probe.highlight(isActive: isActive, accent: NSColor(accent))
        return probe
    }

    func updateNSView(_ nsView: MacTableRowHighlightProbe, context: Context) {
        // 行复用：每次更新都按当前状态重设，滚动后不会残留上一行的选中块
        nsView.highlight(isActive: isActive, accent: NSColor(accent))
    }

    static func dismantleNSView(_ nsView: MacTableRowHighlightProbe, coordinator: ()) {
        nsView.reset()
    }
}

/// 「关掉表系统选中实色块」的共享入口（主列表 + 侧栏共用；全仓唯一实现）。
///
/// ⚠️ 血坑（2026-12-03 真机：98% CPU、列表空白、界面卡死）：`selectionHighlightStyle`
/// 的 setter 会触发 `_reloadTableForStyleDataChange`，清空并重建整表行视图；行视图重建
/// 又会重挂探针，若每次都无条件赋值，就形成「赋值 → 重建行 → 再赋值」的无限循环。
/// 因此必须：① 记忆是**表级**的（探针会随行复用被回收重建，用探针记状态挡不住循环）；
/// ② 赋值**异步**执行，避开当前行挂载 / 布局回调；③ 每张表只设一次。
@MainActor
enum MacTableSelectionStyle {
    /// 已经关掉系统选中实色块的表（弱引用：表销毁后自动移除）
    private static let styledTables = NSHashTable<NSTableView>.weakObjects()

    /// 沿 superview 链找到承载 `view` 的表（`NSOutlineView` 是 `NSTableView` 子类）并声明关样式。
    /// 找不到表时静默返回 —— 降级为「系统选中样式保留」，绝不崩、也不重试。
    static func disableSystemSelection(above view: NSView) {
        var candidate: NSView? = view.superview
        while let current = candidate {
            if let table = current as? NSTableView {
                claim(table)
                return
            }
            candidate = current.superview
        }
    }

    /// 每张表只关一次；赋值异步执行，避开当前行挂载 / 布局回调。
    private static func claim(_ table: NSTableView) {
        guard !styledTables.contains(table) else { return }
        styledTables.add(table)
        Task { @MainActor [weak table] in
            guard let table, table.selectionHighlightStyle != .none else { return }
            table.selectionHighlightStyle = .none
        }
    }
}

/// 只接管行选中态、不参与命中测试的探针视图。
final class MacTableRowHighlightProbe: NSView {
    /// 当前所在的行视图（superview 链向上找到的第一个）
    private var rowView: NSTableRowView?
    /// 行内自绘选中块（挂在行视图 index 0，位于单元格内容之下）
    private var overlay: MacRowSelectionOverlay?
    /// 选中态变化要立刻重画，否则系统没画（.none）而自绘层还是旧状态
    private var selectionObservation: NSKeyValueObservation?
    private var isPlaying = false
    private var accentColor: NSColor = .clear
    /// 行视图自己的底色（`NSTableRowView.backgroundColor` 非可选），撤销时原样还回去
    private var rowBaseColor: NSColor = .clear
    /// 首次挂载时层级可能还没搭好，只补一次延迟解析，避免反复调度
    private var hasScheduledResolve = false

    /// 纯绘制层：不能参与命中测试，否则会挡住单元格点击 / 悬停 / 双击。
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else {
            reset()
            return
        }
        resolveRowViewIfNeeded()
        refresh()
        scheduleResolveIfNeeded()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        guard superview != nil else {
            // 被移出层级（行复用 / 滚动回收）：拆掉旧行上的自绘层与样式接管
            reset()
            return
        }
        resolveRowViewIfNeeded()
        refresh()
        scheduleResolveIfNeeded()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        overlay?.isDarkAppearance = isDarkAppearance
        overlay?.needsDisplay = true
    }

    /// SwiftUI 每次求值都会调到这里：更新意图并同步到行视图。
    func highlight(isActive: Bool, accent: NSColor) {
        self.isPlaying = isActive
        self.accentColor = accent
        resolveRowViewIfNeeded()
        refresh()
        scheduleResolveIfNeeded()
    }

    /// 放弃对行视图的所有权（卸载 / 复用前调用）：移除自绘层、还原行底色。
    func reset() {
        detachRow()
    }

    // MARK: - 行 / 表解析

    /// 沿 superview 链向上找本行；找不到就保持现状（降级为没有选中块，绝不半截铺色）。
    private func resolveRowViewIfNeeded() {
        var candidate = superview
        while let view = candidate {
            if let row = view as? NSTableRowView {
                adopt(row)
                return
            }
            candidate = view.superview
        }
    }

    private func adopt(_ row: NSTableRowView) {
        if row !== rowView {
            detachRow()
            rowBaseColor = row.backgroundColor
            rowView = row
            selectionObservation = row.observe(\.isSelected, options: [.new]) { [weak self] _, _ in
                // isSelected 只由主线程改（NSTableView 选中），按主 actor 续上
                MainActor.assumeIsolated {
                    self?.refresh()
                }
            }
        }
        adoptTableView(from: row)
        installOverlayIfNeeded(in: row)
    }

    /// 声明关掉系统选中实色块（唯一实现见 `MacTableSelectionStyle`，侧栏共用）。
    private func adoptTableView(from row: NSTableRowView) {
        MacTableSelectionStyle.disableSystemSelection(above: row)
    }

    /// 拆掉当前行的自绘层、恢复行底色与表样式；可重复调用。
    private func detachRow() {
        selectionObservation = nil
        overlay?.removeFromSuperview()
        overlay?.isHidden = true
        if let rowView {
            rowView.backgroundColor = rowBaseColor
        }
        rowView = nil
    }

    // MARK: - 自绘层

    private func installOverlayIfNeeded(in row: NSTableRowView) {
        if let overlay, overlay.superview === row { return }
        overlay?.removeFromSuperview()
        // 同一行只允许一层自绘块（防御行复用瞬间残留的外来层）
        for subview in row.subviews where subview is MacRowSelectionOverlay && subview !== overlay {
            subview.removeFromSuperview()
        }
        let overlay = self.overlay ?? MacRowSelectionOverlay()
        self.overlay = overlay
        overlay.frame = row.bounds
        overlay.autoresizingMask = [.width, .height]
        // index 0：在行视图底色之上、单元格内容之下，不挡文字与封面
        row.addSubview(overlay, positioned: .below, relativeTo: nil)
    }

    /// 同步一次：行底色恒为基线色；选中块由自绘层负责（表样式只在表首次出现时关一次）。
    private func refresh() {
        guard let rowView else { return }
        rowView.backgroundColor = rowBaseColor
        // 播放态本身不改行内绘制（角标在 SwiftUI 层，见 MacPlayingBadge）：
        // 这里只在 active 变化时补一次行重绘，保证行级状态与自绘层同步。
        if isPlaying {
            rowView.needsDisplay = true
        }
        let isSelected = rowView.isSelected
        overlay?.isHidden = !isSelected
        overlay?.rowAccent = accentColor
        overlay?.isDarkAppearance = isDarkAppearance
        overlay?.needsDisplay = true
    }

    private var isDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    private func scheduleResolveIfNeeded() {
        guard rowView == nil, !hasScheduledResolve else { return }
        hasScheduledResolve = true
        Task { @MainActor in
            self.hasScheduledResolve = false
            self.resolveRowViewIfNeeded()
            self.refresh()
        }
    }
}

/// 行内自绘的选中块：内缩圆角底 + 左侧 accent 胶囊竖条。
///
/// 全部在 `draw(_:)` 里按 `bounds` 现算 —— 窗口缩放 / 列宽拖动 / 行高变化自动跟随，
/// 不依赖任何 frame 缓存；深色判断用视图自己的 `effectiveAppearance`。
final class MacRowSelectionOverlay: NSView {
    var rowAccent: NSColor = .clear
    var isDarkAppearance = false

    /// 与行视图同为 flipped 坐标系（上下内缩对称，仍保持一致以防后续改动踩坑）
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 0, bounds.height > 0 else { return }

        let blockRect = bounds.insetBy(
            dx: MacRowSelectionMetrics.pillInsetX,
            dy: MacRowSelectionMetrics.pillInsetY
        )
        guard blockRect.width > 0, blockRect.height > 0 else { return }

        let radius = DesignTokens.radius6
        let opacity = isDarkAppearance
            ? MacRowSelectionMetrics.selectedOpacityDark
            : MacRowSelectionMetrics.selectedOpacityLight
        rowAccent.withAlphaComponent(opacity).setFill()
        NSBezierPath(roundedRect: blockRect, xRadius: radius, yRadius: radius).fill()

        let barHeight = blockRect.height - MacRowSelectionMetrics.barInsetY * 2
        guard barHeight > 0 else { return }
        let barRect = NSRect(
            x: blockRect.minX + MacRowSelectionMetrics.barInsetX,
            y: blockRect.minY + MacRowSelectionMetrics.barInsetY,
            width: MacRowSelectionMetrics.barWidth,
            height: barHeight
        )
        rowAccent.withAlphaComponent(MacRowSelectionMetrics.barOpacity).setFill()
        NSBezierPath(
            roundedRect: barRect,
            xRadius: MacRowSelectionMetrics.barWidth / 2,
            yRadius: MacRowSelectionMetrics.barWidth / 2
        ).fill()
    }
}

// MARK: - SwiftUI 行选中态（侧栏 / 设置窗 / 搜索结果共用）

/// 行选中态修饰器：内缩圆角 accent 块 + 左侧胶囊竖条 + 关系统选中实色块。
///
/// 为什么用 mini View 包一层：View 扩展方法拿不到 @Environment(\.colorScheme)，
/// 而选中块深浅两档（14% / 20%）必须按外观取值，故把环境读取放进 ViewModifier。
private struct MacRowSelectionModifier: ViewModifier {
    let isSelected: Bool
    let accent: Color

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .listRowBackground(
                RoundedRectangle(cornerRadius: DesignTokens.radius6, style: .continuous)
                    .fill(
                        isSelected
                            ? accent.opacity(MacRowSelectionMetrics.selectedOpacity(for: colorScheme))
                            : Color.clear
                    )
                    .padding(.horizontal, MacRowSelectionMetrics.pillInsetX)
                    .padding(.vertical, MacRowSelectionMetrics.pillInsetY)
            )
            .overlay(alignment: .leading) {
                if isSelected {
                    Capsule()
                        .fill(accent.opacity(MacRowSelectionMetrics.barOpacity))
                        .frame(width: MacRowSelectionMetrics.barWidth)
                        // 竖条内缩 = 圆角块内缩 + 竖条自身内缩（不再写字面量）
                        .padding(.leading, MacRowSelectionMetrics.pillInsetX + MacRowSelectionMetrics.barInsetX)
                        .padding(.vertical, MacRowSelectionMetrics.pillInsetY + MacRowSelectionMetrics.barInsetY)
                        .allowsHitTesting(false)
                }
            }
            // 关掉系统选中实色块（表级、异步只设一次；见 MacTableSelectionStyle）
            .background(MacSidebarSelectionStyleNone())
    }
}

extension View {
    /// 行选中态＝内缩圆角 accent 块＋左侧胶囊竖条＋关系统选中样式。
    /// 只在 List 行内使用（底色由 .listRowBackground 提供，List 外不生效）。
    func macRowSelection(isSelected: Bool, accent: Color) -> some View {
        modifier(MacRowSelectionModifier(isSelected: isSelected, accent: accent))
    }
}
