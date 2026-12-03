//
//  MacSettingsCatalog+Routing.swift
//  TingFi
//
//  从 MacSettingsCatalog.swift 拆出（结构预算 ≤600 行，2026-12-03）：
//  设置定位路由 + 高亮环境值 + settingsAnchor 修饰器。
//

import SwiftUI

// MARK: - 定位请求（唯一入口）

/// 设置窗口定位请求的**唯一入口**：⌘K 浮层 → 主窗 → 设置窗口。
///
/// 两条投递路径缺一不可：
///  - 通知 `.macSettingsOpenCategory`：设置窗口**已经打开**时，设置页视图已在订阅。
///  - `pending`：设置窗口**尚未创建**时通知没有订阅者（会静默丢失，这正是原 bug 的一部分：
///    先 post 通知、再（用私有 selector）尝试开窗，而窗根本没开）。设置页 `onAppear`
///    消费一次兜底。
@MainActor
enum MacSettingsRouter {
    struct Request: Equatable {
        let category: MacSettingsCatalog.Category
        /// 需要滚动 + 高亮的设置项锚点 id
        let itemID: String?
    }

    private static var pending: Request?

    /// 发起定位：落 pending（兜底）+ 发通知（已开窗路径）。
    /// userInfo 保留 `"category"`（向后兼容），新增 `"item"`。
    static func open(_ request: Request) {
        pending = request
        var userInfo: [String: String] = ["category": request.category.rawValue]
        if let itemID = request.itemID {
            userInfo["item"] = itemID
        }
        NotificationCenter.default.post(
            name: .macSettingsOpenCategory,
            object: nil,
            userInfo: userInfo
        )
    }

    /// 通知 → 请求（订阅方收到即清 pending，避免下次 onAppear 重复定位）。
    static func request(from notification: Notification) -> Request? {
        guard let raw = notification.userInfo?["category"] as? String,
              let category = MacSettingsCatalog.Category(rawValue: raw) else { return nil }
        pending = nil
        let itemID = notification.userInfo?["item"] as? String
        return Request(category: category, itemID: itemID)
    }

    /// 设置页 onAppear 兜底：窗口后建时把最后一次请求补上（一次性）。
    static func consumePending() -> Request? {
        defer { pending = nil }
        return pending
    }
}

// MARK: - 锚点（唯一入口）

/// 锚点高亮值的环境入口：`MacSettingsView` 注入，`.settingsAnchor` 修饰器读取。
/// 不引入第二个单例——视图层直连 `<Type>.shared` 被棘轮契约禁止
/// （TingFiTests/ViewSharedSingletonContractTests.swift）。
private struct MacSettingsHighlightedIDKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    /// 当前短暂高亮的设置项锚点 id（nil = 无高亮）
    var macSettingsHighlightedID: String? {
        get { self[MacSettingsHighlightedIDKey.self] }
        set { self[MacSettingsHighlightedIDKey.self] = newValue }
    }
}

/// 锚点标记（**标记式扫描的目标**：契约测试在设置页源码里找 `.settingsAnchor(MacSettingsCatalog.<常量>)`）。
private struct MacSettingsAnchorModifier: ViewModifier {
    let item: MacSettingsCatalog.Item
    @Environment(\.appAccentColor) private var appAccentColor
    @Environment(\.macSettingsHighlightedID) private var highlightedID

    func body(content: Content) -> some View {
        content
            .id(item.id)
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.radius6)
                    .fill(appAccentColor.opacity(highlightedID == item.id ? 0.18 : 0))
                    .allowsHitTesting(false)
                    .animation(.easeInOut(duration: 0.2), value: highlightedID)
            }
    }
}

extension View {
    /// 给设置页的一行/一组标锚点。id 只能来自 `MacSettingsCatalog` 的条目常量
    /// （禁止手写等价字符串：同一语义一个入口，形状契约会红）。
    func settingsAnchor(_ item: MacSettingsCatalog.Item) -> some View {
        modifier(MacSettingsAnchorModifier(item: item))
    }
}
