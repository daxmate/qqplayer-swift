//
//  MacGlassBackdropSupport.swift
//  TingFi
//  TingFiMac target only.
//
//  主窗玻璃模式的「背板剥离」支撑件（2026-11-25 拆出 MacWindowGlass.swift，控结构预算）：
//    - 判据（材质族 / 深度 / 祖先 / 已隐藏）→ 纯逻辑，harness 可直编断言；
//    - 视图树里的表格滚动容器查找；
//    - 属性接管记录器（原值还原）；
//    - 中栏曲目列表的滚动背板剥离器。
//
//  ⚠️ 本文件不画任何东西，只读 / 改 AppKit 背板属性。
//

import AppKit
import SwiftUI

// MARK: - 背板剥离判据（纯逻辑，harness 直编断言）

/// 主窗玻璃模式下要剥掉的系统背板材质族。
///
/// 用自有枚举而不是直接拿 `NSVisualEffectView.Material`：判据要能在
/// `scripts/mac-chrome-harness`（swiftc 直编生产源码、无 App target）里真跑断言。
enum MacGlassBackdropMaterial: String, CaseIterable, Equatable {
    case sidebar
    case underWindowBackground
    case headerView
}

/// 一次「这层背板要不要剥」的判定；失败分支同时就是日志口径。
enum MacGlassStripDecision: Equatable {
    case strip
    /// 材质不属于背板族（搜索框 / 行内小材质等）
    case skipNotBackdropMaterial
    /// 候选正好是探针的祖先：隐藏它会连侧栏内容一起抹掉
    case skipAncestorOfProbe
    /// 超出祖先链上探预算
    case skipTooDeep
    /// 已经是隐藏态：无需重复写入
    case skipAlreadyHidden
    /// 材质视图在探针**祖先**链上（macOS 15 侧栏的真实层次）：
    /// 不能隐藏（会连内容一起抹掉），改为给它设透明 `maskImage` 让背板不绘制
    case maskApplied

    var logCode: String {
        switch self {
        case .strip: return "strip"
        case .skipNotBackdropMaterial: return "not-backdrop"
        case .skipAncestorOfProbe: return "ancestor"
        case .skipTooDeep: return "too-deep"
        case .skipAlreadyHidden: return "already-hidden"
        case .maskApplied: return "mask-applied"
        }
    }
}

enum MacGlassBackdropPolicy {
    /// 祖先链最大上探层数。macOS 15 实测侧栏背板挂在第 10 层以外（原实现死线 10 层会漏），
    /// 放宽到 16：仍然有界，同时覆盖 `NSSplitViewItem` 的托管层级。
    static let maxAncestorDepth = 16

    /// 判定顺序：材质族 → 深度 → 祖先 → 是否已隐藏。
    /// 「已经隐藏」也走判定（而不是提前 return），是为了让每次 `strip()` 都能复查：
    /// 系统把同一个背板重新显示出来时，下一轮布局要能再隐藏（macOS 15 的一次性剥离修复点）。
    static func decision(
        material: MacGlassBackdropMaterial?,
        depth: Int,
        isAncestorOfProbe: Bool,
        alreadyHidden: Bool
    ) -> MacGlassStripDecision {
        guard material != nil else { return .skipNotBackdropMaterial }
        guard depth >= 0, depth < maxAncestorDepth else { return .skipTooDeep }
        guard !isAncestorOfProbe else { return .skipAncestorOfProbe }
        guard !alreadyHidden else { return .skipAlreadyHidden }
        return .strip
    }
}

extension NSVisualEffectView.Material {
    /// 归一到「背板族」；nil = 该材质不参与剥离（搜索框 / 行内小材质等）。
    var macGlassBackdropFamily: MacGlassBackdropMaterial? {
        switch self {
        case .sidebar: return .sidebar
        case .underWindowBackground: return .underWindowBackground
        case .headerView: return .headerView
        default: return nil
        }
    }
}

/// 在视图树里找「承载表格的滚动容器」（侧栏 List / 中栏 Table 都是 NSTableView 内核）。
enum MacGlassBackdropSearch {
    /// 从探针向上找最近的、子树里含表格滚动容器的祖先。
    /// 只上探 `maxAncestorDepth` 层、每个祖先子树只下探 `maxSubtreeDepth` 层，
    /// 保证在最外层容器上也不会把别栏的表格认成自己。
    static func tableScrollView(
        above probe: NSView,
        maxAncestorDepth: Int = MacGlassBackdropPolicy.maxAncestorDepth,
        maxSubtreeDepth: Int = 6
    ) -> NSScrollView? {
        // AppKit 视图属性（superview / subviews / window …）在 Swift 6 下是主线程隔离的。
        // 本函数只被布局 / 视图回调调用，必在主线程；assumeIsolated 把这一点写实，
        // 越界调用会立刻暴露而不是静默产生数据竞争。
        MainActor.assumeIsolated {
            var node = probe.superview
            var depth = 0
            while let view = node, depth < maxAncestorDepth {
                if let found = firstTableScrollView(in: view, depthLeft: maxSubtreeDepth) { return found }
                node = view.superview
                depth += 1
            }
            return nil
        }
    }

    private static func firstTableScrollView(in view: NSView, depthLeft: Int) -> NSScrollView? {
        MainActor.assumeIsolated {
            if let scroll = view as? NSScrollView, scroll.documentView is NSTableView { return scroll }
            // 表格行不承载背板，也不再往下走（与设置窗剥离器同口径）
            guard depthLeft > 0, !(view is NSTableView) else { return nil }
            for subview in view.subviews {
                if let found = firstTableScrollView(in: subview, depthLeft: depthLeft - 1) { return found }
            }
            return nil
        }
    }

    /// 探针身后真正承载它的滚动容器：表格内核优先（Table / List 的历史口径），
    /// 否则退回到「最近的、与探针重叠的滚动容器」。
    ///
    /// 为什么要退回：中栏分组模式是 SwiftUI `ScrollView` + `LazyVStack`，滚动容器的
    /// `documentView` 不是 `NSTableView`，`tableScrollView(above:)` 恒为 nil；但白槽位
    /// 同样是 `NSScrollView` / legacy `NSScroller` 自己画的，需要同一套剥离。
    /// 表格口径先做几何校验，避免上探到分栏层时把**别栏**的表格认成自己。
    static func hostingScrollView(above probe: NSView) -> NSScrollView? {
        if let table = tableScrollView(above: probe), overlapArea(probe, table) > 0 {
            return table
        }
        return nearbyScrollView(above: probe)
    }

    /// 从探针向上找最近的、与探针矩形**重叠面积最大**的滚动容器（不限 `NSTableView` 内核）。
    /// `.background` 宿主与滚动容器是兄弟关系，靠几何过滤避免抓到同栏其它滚动容器。
    static func nearbyScrollView(
        above probe: NSView,
        maxAncestorDepth: Int = MacGlassBackdropPolicy.maxAncestorDepth,
        maxSubtreeDepth: Int = 6
    ) -> NSScrollView? {
        MainActor.assumeIsolated {
            var node = probe.superview
            var depth = 0
            while let view = node, depth < maxAncestorDepth {
                var candidates: [NSScrollView] = []
                collectScrollViews(in: view, depthLeft: maxSubtreeDepth, into: &candidates)
                if let best = candidates.max(by: { overlapArea(probe, $0) < overlapArea(probe, $1) }),
                   overlapArea(probe, best) > 0 {
                    return best
                }
                node = view.superview
                depth += 1
            }
            return nil
        }
    }

    private static func collectScrollViews(
        in view: NSView,
        depthLeft: Int,
        into result: inout [NSScrollView]
    ) {
        MainActor.assumeIsolated {
            // 候选数上限：`layout()` 每帧都会走到这里，防止病态层级下的重复扫描
            guard result.count < 16 else { return }
            if let scroll = view as? NSScrollView { result.append(scroll) }
            // 表格行里没有滚动容器，不再往下走（与 tableScrollView 同口径）
            guard depthLeft > 0, !(view is NSTableView) else { return }
            for subview in view.subviews {
                collectScrollViews(in: subview, depthLeft: depthLeft - 1, into: &result)
            }
        }
    }

    /// 探针与滚动容器在窗口坐标系里的重叠面积（>0 才认作「这个滚动容器在我身后」）。
    private static func overlapArea(_ probe: NSView, _ scrollView: NSScrollView) -> CGFloat {
        MainActor.assumeIsolated {
            guard let window = probe.window, scrollView.window === window else { return 0 }
            let overlap = probe.convert(probe.bounds, to: nil)
                .intersection(scrollView.convert(scrollView.bounds, to: nil))
            guard !overlap.isNull else { return 0 }
            return overlap.width * overlap.height
        }
    }
}

/// 记录「玻璃模式下被改过的 AppKit 属性」，关玻璃 / 视图拆除时逐项还原。
///
/// 设置窗那套兜底（NSTableView.backgroundColor = .clear、NSScrollView / NSClipView
/// drawsBackground = false、隐藏同族 NSVisualEffectView）现在主窗侧栏与中栏列表都要用，
/// 所以只在这里记一次**原值**：重复调用只重放，不把「改过的值」当原值（否则还原不回去）。
/// 全部方法只从布局 / 视图回调（主线程）调用；Swift 6 下把这一点写成 @MainActor，
/// 而不是给每个 AppKit 属性访问加 assumeIsolated（后者会把 self 送进主隔离域）。
@MainActor
final class MacGlassBackdropAdjustments {
    /// 嵌套类型不继承外层类型的全局 actor，单独隔离（只被主线程的 adjust/reapply 使用）。
    @MainActor
    private final class Entry {
        weak var view: NSView?
        let kind: Kind
        var originalHidden = false
        var originalDrawsBackground = false
        var originalTableBackground: NSColor?

        init(view: NSView, kind: Kind) {
            self.view = view
            self.kind = kind
        }

        /// 重放时**只在值不同时写**：每次写属性都会让 AppKit 标脏布局，
        /// 无脑重写会和 `layout()` 里的重放形成自激循环。
        func reapply() {
            switch kind {
            case .visualEffectHidden:
                if let effect = view as? NSVisualEffectView, !effect.isHidden {
                    effect.isHidden = true
                }
            case .scrollViewBackground:
                if let scrollView = view as? NSScrollView, scrollView.drawsBackground {
                    scrollView.drawsBackground = false
                }
            case .clipViewBackground:
                if let clipView = view as? NSClipView, clipView.drawsBackground {
                    clipView.drawsBackground = false
                }
            case .tableViewBackground:
                if let tableView = view as? NSTableView, tableView.backgroundColor != .clear {
                    tableView.backgroundColor = .clear
                }
            }
        }
    }

    private enum Kind {
        case visualEffectHidden
        case scrollViewBackground
        case clipViewBackground
        case tableViewBackground
    }

    /// 扫描深度上限：超过 8 层基本是布局容器，没有继续下探的价值。
    private static let scanDepthLimit = 8

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var order: [ObjectIdentifier] = []

    /// 已接管的视图数（日志口径）
    var count: Int { entries.count }

    /// 一条「滚动条风格接管」记录：一个滚动容器一条（竖 / 横槽位同属一个 scrollView）。
    ///
    /// 为什么要**静态**注册表：SwiftUI 重建 backdrop 宿主视图时会复用同一个 NSScrollView，
    /// 新旧两个 `MacGlassBackdropAdjustments` 实例会短暂并存。谁最后写 `scrollerStyle`
    /// 必须由 owner 唯一决定，否则旧实例的 revert 会把新实例刚设的 overlay 顶回 legacy
    /// （macOS 15 实测：白槽位闪回且不再消失）。
    private final class ScrollerStyleRecord {
        weak var scrollView: NSScrollView?
        /// 接管前的原值（只在原值不是 overlay 时建记录，因此这里必然是 `.legacy`）。
        let originalStyle: NSScroller.Style
        /// 当前接管者；弱引用，宿主实例被丢掉时条目可回收。
        weak var owner: MacGlassBackdropAdjustments?

        init(scrollView: NSScrollView, originalStyle: NSScroller.Style, owner: MacGlassBackdropAdjustments) {
            self.scrollView = scrollView
            self.originalStyle = originalStyle
            self.owner = owner
        }
    }

    /// 一轮「强制 overlay」扫描的结果（日志口径）。
    struct ScrollerStyleSummary {
        /// 本轮确认由玻璃接管的滚动容器数（日志 views=N）
        var views = 0
        /// 本轮新写入 `.overlay` 的容器数（> 0 ⇒ result=apply，否则 result=hit）
        var applied = 0
    }

    /// `revert()` 的结果：还原条数 / 因所有权已转移而跳过的条数。
    struct ScrollerStyleRestoreSummary {
        var restored = 0
        var skipped = 0
    }

    /// scrollView → 当前接管者。进程内静态：同一个 NSScrollView 跨宿主重建只有一份真相。
    /// `nonisolated(unsafe)`：这些属性只在主线程读写；harness 用 swiftc 直编，
    /// Swift 5 / 6 两种语言模式都要能过。
    private nonisolated(unsafe) static var scrollerStyleRecords: [ObjectIdentifier: ScrollerStyleRecord] = [:]

    /// 本实例接管过的 scrollView（revert 只碰这些键，别人的记录不动）。
    private var scrollerKeys: Set<ObjectIdentifier> = []

    /// 注册表条目数（测试口径：revert 后必须归零，证明没有泄漏）。
    static var scrollerStyleRecordCount: Int {
        sweepScrollerStyleRecords()
        return scrollerStyleRecords.count
    }

    /// 从 `root` 起逐层接管背板属性（幂等）。
    func apply(in root: NSView) {
        applyRecursively(root, depth: 0)
    }

    // MARK: 滚动条风格（legacy 常驻滚动条的白槽位 ⇒ 强制 overlay）

    /// 扫描 `root` 子树，把列表滚动容器强制成 `.overlay`（幂等）。
    ///
    /// **为什么是 `.overlay`**：macOS 15 上 legacy 白槽位由 NSScroller 自己绘制；换成
    /// 「只覆写 drawKnobSlot」的子类后整条 scroller 渲染为透明（opaque=0，滑块也不画，
    /// 真机像素探针结论），该方案不成立。`.overlay` 直接复用系统实现：细滚动条、无槽位，
    /// 与触控板机器观感一致。**代价是有意覆盖用户「始终显示滚动条」的系统偏好** ——
    /// 只发生在玻璃模式内，关玻璃立即还原，非玻璃模式不碰 `scrollerStyle`。
    ///
    /// 与 `apply(in:)` 分开的理由：背板剥离侧栏与中栏都要做，滚动条风格只针对中栏曲目列表
    /// （本任务范围）；两者共用一个记录器，关玻璃时 `revert()` 一并还原。
    @discardableResult
    func applyScrollerOverlay(in root: NSView) -> ScrollerStyleSummary {
        var summary = ScrollerStyleSummary()
        collectScrollerStyles(in: root, depth: 0, summary: &summary)
        Self.sweepScrollerStyleRecords()
        return summary
    }

    /// 单容器入口（harness 夹具用；不扫子树）。
    @discardableResult
    func applyScrollerOverlay(to scrollView: NSScrollView) -> ScrollerStyleSummary {
        var summary = ScrollerStyleSummary()
        adoptScrollerStyle(scrollView, summary: &summary)
        Self.sweepScrollerStyleRecords()
        return summary
    }

    private func collectScrollerStyles(in view: NSView, depth: Int, summary: inout ScrollerStyleSummary) {
        guard depth < Self.scanDepthLimit else { return }
        if let scrollView = view as? NSScrollView {
            adoptScrollerStyle(scrollView, summary: &summary)
        }
        // 表格行内部没有滚动容器，不再往下走（与背板剥离同口径）
        guard !(view is NSTableView) else { return }
        for subview in view.subviews {
            collectScrollerStyles(in: subview, depth: depth + 1, summary: &summary)
        }
    }

    private func adoptScrollerStyle(_ scrollView: NSScrollView, summary: inout ScrollerStyleSummary) {
        let id = ObjectIdentifier(scrollView)
        if let record = Self.scrollerStyleRecords[id], record.scrollView === scrollView {
            // 已接管（可能是另一个宿主实例写的原值）：只接所有权，不重记原值。
            record.owner = self
            scrollerKeys.insert(id)
            summary.views += 1
            // 系统把风格改回去时补写（layout 每帧复查的意义所在）
            if scrollView.scrollerStyle != .overlay {
                scrollView.scrollerStyle = .overlay
                summary.applied += 1
            }
            return
        }
        // 本来就是 overlay：系统不画槽位，不写也不记录（避免无谓状态与无谓还原）。
        guard scrollView.scrollerStyle == .legacy else { return }
        let record = ScrollerStyleRecord(scrollView: scrollView, originalStyle: scrollView.scrollerStyle, owner: self)
        Self.scrollerStyleRecords[id] = record
        scrollerKeys.insert(id)
        // 只改风格：hasVerticalScroller / autohidesScrollers / knobStyle 与布局宽高全不动。
        scrollView.scrollerStyle = .overlay
        summary.views += 1
        summary.applied += 1
    }

    /// 还原本实例接管过的滚动容器；所有权已转移给新实例的条目**跳过**。
    ///
    /// 守卫的必要性：SwiftUI 重建宿主时「新实例接管」与「旧实例 dismantle → restore」
    /// 的先后是竞态的；没有守卫时旧实例会把新实例刚设的 overlay 改回 legacy，
    /// 白槽位闪回（macOS 15 实测）。
    private func restoreScrollerStyles() -> ScrollerStyleRestoreSummary {
        var summary = ScrollerStyleRestoreSummary()
        for id in scrollerKeys {
            guard let record = Self.scrollerStyleRecords[id] else { continue }
            guard record.owner === self else {
                // 同一个 scrollView 已由新宿主实例接管：不动风格，也不删它的条目。
                summary.skipped += 1
                continue
            }
            Self.scrollerStyleRecords.removeValue(forKey: id)
            guard let scrollView = record.scrollView else { continue }
            if scrollView.scrollerStyle != record.originalStyle {
                scrollView.scrollerStyle = record.originalStyle
                summary.restored += 1
            }
        }
        scrollerKeys.removeAll()
        Self.sweepScrollerStyleRecords()
        return summary
    }

    /// 回收失效条目（视图 / 接管者已释放）。**不**改视图状态：
    /// 宿主被拆掉后没新宿主接管时保持 overlay，是玻璃模式可接受的观感。
    private static func sweepScrollerStyleRecords() {
        scrollerStyleRecords = scrollerStyleRecords.filter { _, record in
            record.scrollView != nil && record.owner != nil
        }
    }

    /// 还原所有记录过的属性；无记录时是 no-op（关闭玻璃的用户没有任何额外开销）。
    /// - Returns: 滚动条风格还原结果（日志口径；overlay 风格 / 未接管时全 0）。
    @discardableResult
    func revert() -> ScrollerStyleRestoreSummary {
        let restoreSummary = restoreScrollerStyles()
        for id in order {
            guard let entry = entries[id] else { continue }
            guard let view = entry.view else { continue }
            switch entry.kind {
            case .visualEffectHidden:
                view.isHidden = entry.originalHidden
            case .scrollViewBackground:
                (view as? NSScrollView)?.drawsBackground = entry.originalDrawsBackground
            case .clipViewBackground:
                (view as? NSClipView)?.drawsBackground = entry.originalDrawsBackground
            case .tableViewBackground:
                (view as? NSTableView)?.backgroundColor = entry.originalTableBackground ?? .clear
            }
        }
        entries.removeAll()
        order.removeAll()
        return restoreSummary
    }

    private func applyRecursively(_ view: NSView, depth: Int) {
        adjust(view)
        guard !(view is NSTableView), depth < Self.scanDepthLimit else { return }
        for subview in view.subviews {
            applyRecursively(subview, depth: depth + 1)
        }
    }

    private func adjust(_ view: NSView) {
        let id = ObjectIdentifier(view)
        if let existing = entries[id], existing.view === view {
            existing.reapply()
            return
        }
        if let effect = view as? NSVisualEffectView {
            guard effect.material.macGlassBackdropFamily != nil else { return }
            let entry = Entry(view: effect, kind: .visualEffectHidden)
            entry.originalHidden = effect.isHidden
            store(entry)
            entry.reapply()
            return
        }
        if let scrollView = view as? NSScrollView {
            let entry = Entry(view: scrollView, kind: .scrollViewBackground)
            entry.originalDrawsBackground = scrollView.drawsBackground
            store(entry)
            entry.reapply()
            return
        }
        if let clipView = view as? NSClipView {
            let entry = Entry(view: clipView, kind: .clipViewBackground)
            entry.originalDrawsBackground = clipView.drawsBackground
            store(entry)
            entry.reapply()
            return
        }
        if let tableView = view as? NSTableView {
            let entry = Entry(view: tableView, kind: .tableViewBackground)
            entry.originalTableBackground = tableView.backgroundColor
            store(entry)
            entry.reapply()
        }
    }

    private func store(_ entry: Entry) {
        guard let view = entry.view else { return }
        let id = ObjectIdentifier(view)
        entries[id] = entry
        order.append(id)
    }
}

/// 中栏曲目列表的滚动背板剥离器（玻璃生效时挂在 Table 上）。
///
/// 白底来源不是 Table 内容（`.scrollContentBackground(.hidden)` 已清掉），
/// 而是滚动容器自己：`NSScrollView.drawsBackground` + `NSClipView.drawsBackground`
/// 在表格内容之外（含底部水平滚动条槽位）铺系统背景色。
/// 这里只改属性并记录原值，玻璃关闭 / 视图拆除时整组还原。
///
/// 背景之外还有一条白色槽位：legacy 风格 `NSScroller` 的 slot 由系统自己画（macOS 15
/// 真机像素探针：#FBFBFB、7604px 全白）。「覆写 `drawKnobSlot` 的子类」旧方案在该系统上
/// 整条渲染为透明（opaque=0，连滑块都不画），已被放弃；改为在玻璃模式内对滚动容器强制
/// `.overlay`：系统自绘细滚动条、无槽位，与触控板机器一致。用户「始终显示滚动条」的偏好
/// 在玻璃模式内被**有意覆盖**（取舍：玻璃观感优先），关玻璃即还原，非玻璃模式不碰。
struct MacGlassTableBackdropStripper: NSViewRepresentable {
    /// 玻璃是否生效（唯一入口：`macWindowGlassActive` 环境值；调用点不用重复传参）
    @Environment(\.macWindowGlassActive) private var isWindowGlassActive

    func makeNSView(context: Context) -> BackdropView {
        BackdropView()
    }

    func updateNSView(_ view: BackdropView, context: Context) {
        view.apply(active: isWindowGlassActive)
    }

    static func dismantleNSView(_ view: BackdropView, coordinator: ()) {
        view.restore()
    }

    /// 只改背板属性、不画任何东西的宿主视图。
    final class BackdropView: NSView {
        private let adjustments = MacGlassBackdropAdjustments()
        private var active = false
        /// 日志节流：同一种结果只记一条（layout 每帧都会重放）
        private var lastLogCode: String?
        /// 滚动条槽位日志的独立节流（与背板日志不同源，互不吞条）
        private var lastScrollerLogCode: String?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func apply(active: Bool) {
            self.active = active
            if active {
                reapply()
            } else {
                restore()
            }
        }

        func restore() {
            logScrollerRestore(adjustments.revert())
            lastLogCode = nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // window == nil 只说明 SwiftUI 重建了宿主视图：**不还原**。同一个
            // NSScrollView 会被新宿主复用，提前还原会把 overlay 顶回 legacy（白槽位闪回）。
            // 只有显式关闭玻璃（apply(active: false)）或 dismantle 才还原，且还原前有
            // 所有权守卫，旧宿主的 revert 不会覆盖新宿主刚接管的风格。
            guard window != nil else { return }
            reapply()
        }

        override func layout() {
            super.layout()
            // 视图重建 / 列宽变化后重放（幂等：只补写，不重记原值）
            reapply()
        }

        private func reapply() {
            guard active, window != nil else { return }
            guard let scrollView = MacGlassBackdropSearch.hostingScrollView(above: self) else {
                logOnce("result=miss")
                return
            }
            adjustments.apply(in: scrollView)
            logOnce("result=hit views=\(adjustments.count)")
            logScroller(adjustments.applyScrollerOverlay(in: scrollView))
        }

        private func logOnce(_ detail: String) {
            guard lastLogCode != detail else { return }
            lastLogCode = detail
            AppLog.info(.ui, "[glass] table.background \(detail)")
        }

        /// 滚动条风格日志：玻璃生效时记 apply / hit，同值不刷屏。
        private func logScroller(_ summary: MacGlassBackdropAdjustments.ScrollerStyleSummary) {
            guard summary.views > 0 else { return }
            let result = summary.applied > 0 ? "apply" : "hit"
            let detail = "result=\(result) views=\(summary.views)"
            guard lastScrollerLogCode != detail else { return }
            lastScrollerLogCode = detail
            AppLog.info(.ui, "[glass] scroller.overlay \(detail)")
        }

        private func logScrollerRestore(_ summary: MacGlassBackdropAdjustments.ScrollerStyleRestoreSummary) {
            if summary.restored > 0 {
                AppLog.info(.ui, "[glass] scroller.overlay result=restore views=\(summary.restored)")
            } else if summary.skipped > 0 {
                AppLog.info(.ui, "[glass] scroller.overlay result=skip-owner views=\(summary.skipped)")
            }
            // 还原后清节流：下次开玻璃重新记一条 apply
            lastScrollerLogCode = nil
        }
    }
}
