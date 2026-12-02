//
//  NotificationSettings.swift
//  TingFi
//
//  本地通知（B11）的**唯一口径**：四类事件、开关存储键、默认值、发送策略。
//  双端共用（iOS / macOS 设置页与通知服务都只读这一份，不各写字面量）。
//
//  设计要点：
//  - 事件枚举即存储键前缀：新增事件只改这里，两端设置页 / 服务按 allCases 展开。
//  - 默认全关：registerDefaults 注册 false，用户主动打开才申请系统权限。
//  - 发送判定抽成纯函数（开关 × 授权状态 × 事件），可单测，不依赖 UNUserNotificationCenter。
//

import Foundation
import UserNotifications

/// 四类本地通知事件（B11）。
enum NotificationEvent: String, CaseIterable, Identifiable, Sendable {
    case sleepTimer = "sleep_timer"
    case libraryScan = "library_scan"
    case sync = "sync"
    case lyricsAlignment = "lyrics_alignment"

    var id: String { rawValue }

    /// UserDefaults 键（两端共用，唯一）；默认值见 `NotificationPreferences.registerDefaults`。
    var storageKey: String { "tingfi.notifications.\(rawValue)" }

    /// 设置页开关标题的本地化 key。
    var titleKey: String { "notif_event_\(rawValue)" }

    /// 设置页开关说明的本地化 key。
    var descriptionKey: String { "notif_event_\(rawValue)_desc" }
}

/// 开关存储：UserDefaults 独立键（沿用 `PlayerGlassBackground` 的简单开关模式）。
enum NotificationPreferences {
    /// 默认值：全部关闭。App 启动时调用一次（未写过该键的用户读到 false）。
    static func registerDefaults(_ defaults: UserDefaults = .standard) {
        var values: [String: Any] = [:]
        for event in NotificationEvent.allCases {
            values[event.storageKey] = false
        }
        defaults.register(defaults: values)
    }

    static func isEnabled(_ event: NotificationEvent, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: event.storageKey)
    }

    static func setEnabled(_ enabled: Bool, for event: NotificationEvent, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: event.storageKey)
    }
}

/// 发送策略（纯函数）：开关 × 授权状态 × 事件 → 是否发送 / 开关是否生效。
enum NotificationPolicy {
    /// 已获准发通知（authorized / provisional）。
    static func isAuthorized(_ status: UNAuthorizationStatus) -> Bool {
        switch status {
        case .authorized, .provisional:
            return true
        default:
            return false
        }
    }

    /// 事件真正发生时是否应该发通知。
    ///
    /// - 开关关 → 不发（用户没同意这一类）。
    /// - 系统未授权 → 不发（发了也进不了通知中心）。
    static func shouldSend(
        event: NotificationEvent,
        isEnabled: Bool,
        authorizationStatus: UNAuthorizationStatus
    ) -> Bool {
        _ = event
        guard isEnabled else { return false }
        return isAuthorized(authorizationStatus)
    }

    /// 用户拨动开关后的**最终生效状态**：系统权限没给，开关必须回落为关，
    /// 避免「开关开着但永远不响」的错觉。
    static func effectiveEnabledState(
        requested: Bool,
        authorizationStatus: UNAuthorizationStatus
    ) -> Bool {
        guard requested else { return false }
        return isAuthorized(authorizationStatus)
    }
}
