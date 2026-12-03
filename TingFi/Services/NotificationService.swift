//
//  NotificationService.swift
//  TingFi
//
//  本地通知（B11）：授权状态、发送、前台展示。
//  业务代码只经本服务的方法发通知，**不散落 UNUserNotificationCenter 调用**。
//
//  边界：
//  - 只读 `NotificationPreferences`（开关）与系统授权状态；不持有任何业务状态。
//  - 中心可注入（`UserNotificationCenterClient`）：单测用假实现，不弹真实通知。
//  - 同一事件在短窗口内重复回调按 dedupeKey 去重（窗口外再次触发正常发送）。
//  - 前台展示委托：实现 willPresent，至少出 banner，避免前台完全静默。
//

import Foundation
import Observation
import UserNotifications
#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

/// 通知中心的窄接口（真实实现 = `SystemUserNotificationCenter`；单测注入假实现）。
@MainActor
protocol UserNotificationCenterClient: AnyObject {
    var delegate: (any UNUserNotificationCenterDelegate)? { get set }
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization() async -> Bool
    func add(title: String, body: String, identifier: String) async throws
}

/// 生产实现：包装 `UNUserNotificationCenter.current()`。
@MainActor
final class SystemUserNotificationCenter: UserNotificationCenterClient {
    private let center = UNUserNotificationCenter.current()

    var delegate: (any UNUserNotificationCenterDelegate)? {
        get { center.delegate }
        set { center.delegate = newValue }
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func add(title: String, body: String, identifier: String) async throws {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        try await center.add(request)
    }
}

/// 前台展示委托（无状态；非 MainActor，满足非隔离的协议要求）。
final class NotificationPresentationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}

/// 本地通知服务（App 内唯一入口）。
@MainActor
@Observable
final class NotificationService {
    /// 生产单例；组合根（AppCoordinator）持有并接线业务事件。
    static let shared = NotificationService()

    /// 最近一次读到的系统授权状态（设置页据此显示「去系统设置」提示）。
    private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined

    private let center: any UserNotificationCenterClient
    private let defaults: UserDefaults
    /// 前台展示委托必须强持有：UNUserNotificationCenter.delegate 是 weak。
    private let presentationDelegate = NotificationPresentationDelegate()
    /// 同一 dedupeKey 的去重窗口：窗口内的重复回调视为同一次事件的重复上报，只发一次；
    /// 窗口外再次触发 = 用户真实的每一次新事件，必须正常发送。
    private let dedupeWindow: TimeInterval
    /// 各 dedupeKey 最近一次发送的时刻（只保留窗口内的条目，随发送自动修剪）。
    private var lastDeliveredAt: [String: Date] = [:]
    /// 当前时间来源（单测注入可控时钟；生产用 `Date.init`）。
    private let now: () -> Date

    init(
        center: (any UserNotificationCenterClient)? = nil,
        defaults: UserDefaults = .standard,
        dedupeWindow: TimeInterval = 2,
        now: @escaping () -> Date = Date.init
    ) {
        // 默认实现在 init 内构造：默认参数在非隔离上下文求值，不能直接 new 受 MainActor 隔离的类型。
        let center = center ?? SystemUserNotificationCenter()
        self.center = center
        self.defaults = defaults
        self.dedupeWindow = dedupeWindow
        self.now = now
        NotificationPreferences.registerDefaults(defaults)
        center.delegate = presentationDelegate
    }

    // MARK: - 授权 / 开关

    /// 重新读取系统授权状态（启动、回前台、打开设置页时调用）。
    func refreshAuthorizationStatus() async {
        authorizationStatus = await center.authorizationStatus()
    }

    func isEnabled(_ event: NotificationEvent) -> Bool {
        NotificationPreferences.isEnabled(event, defaults: defaults)
    }

    /// 拨动开关：开启时按需申请权限；返回**最终生效状态**（被拒 = false，开关应回落）。
    func setEnabled(_ requested: Bool, for event: NotificationEvent) async -> Bool {
        guard requested else {
            NotificationPreferences.setEnabled(false, for: event, defaults: defaults)
            return false
        }

        await refreshAuthorizationStatus()
        if authorizationStatus == .notDetermined {
            _ = await center.requestAuthorization()
            await refreshAuthorizationStatus()
        }

        let effective = NotificationPolicy.effectiveEnabledState(
            requested: requested,
            authorizationStatus: authorizationStatus
        )
        NotificationPreferences.setEnabled(effective, for: event, defaults: defaults)
        return effective
    }

    /// 打开设置页时对齐：系统权限已被收回 → 本地开关全部回落为关。
    func reconcileEnabledStates() async {
        await refreshAuthorizationStatus()
        guard !NotificationPolicy.isAuthorized(authorizationStatus) else { return }
        for event in NotificationEvent.allCases where isEnabled(event) {
            NotificationPreferences.setEnabled(false, for: event, defaults: defaults)
        }
    }

    // MARK: - 四类事件入口

    func notifySleepTimerFinished(track: Track?) async {
        let body = track.map { String(format: Localized.notifSleepTimerBody, $0.title) }
            ?? Localized.notifSleepTimerBodyGeneric
        await deliver(
            event: .sleepTimer,
            title: Localized.notifSleepTimerTitle,
            body: body,
            dedupeKey: "sleepTimer"
        )
    }

    func notifyLibraryScanFinished() async {
        await deliver(
            event: .libraryScan,
            title: Localized.notifLibraryScanTitle,
            body: Localized.notifLibraryScanBody,
            dedupeKey: "libraryScan"
        )
    }

    func notifySyncFinished() async {
        await deliver(
            event: .sync,
            title: Localized.notifSyncTitle,
            body: Localized.notifSyncBody,
            dedupeKey: "sync"
        )
    }

    func notifyLyricsAlignmentFinished(track: Track?) async {
        let body = track.map { String(format: Localized.notifLyricsBody, $0.title) }
            ?? Localized.notifLyricsBodyGeneric
        await deliver(
            event: .lyricsAlignment,
            title: Localized.notifLyricsTitle,
            body: body,
            dedupeKey: "lyrics:\(track?.stableId ?? "-")"
        )
    }

    // MARK: - 系统设置入口

    /// 打开系统「通知」设置页（权限被拒时的恢复入口）。
    /// 视图层不直连 NSWorkspace / UIApplication，URL 与打开方式统一收在服务里。
    func openSystemSettings() {
        #if os(macOS)
            guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else { return }
            NSWorkspace.shared.open(url)
        #else
            guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
            UIApplication.shared.open(url)
        #endif
    }

    // MARK: - 发送

    private func deliver(event: NotificationEvent, title: String, body: String, dedupeKey: String) async {
        await refreshAuthorizationStatus()
        guard NotificationPolicy.shouldSend(
            event: event,
            isEnabled: isEnabled(event),
            authorizationStatus: authorizationStatus
        ) else { return }
        // 短窗口去重：只合并「同一次事件被重复回调」，不吞掉用户之后的再次触发。
        let timestamp = now()
        lastDeliveredAt = lastDeliveredAt.filter { timestamp.timeIntervalSince($0.value) < dedupeWindow }
        guard lastDeliveredAt[dedupeKey] == nil else { return }
        lastDeliveredAt[dedupeKey] = timestamp

        do {
            // identifier 每次唯一：同 key 的新通知不会把上一条顶掉。
            let identifier = "tingfi.\(event.rawValue).\(UUID().uuidString)"
            try await center.add(title: title, body: body, identifier: identifier)
            AppLog.info(.general, "🔔 本地通知已发送：\(event.rawValue)")
        } catch {
            // 发送失败回滚去重记录，允许立即重试（保持原有行为）。
            lastDeliveredAt.removeValue(forKey: dedupeKey)
            AppLog.error(.general, "本地通知发送失败（\(event.rawValue)）：\(error)")
        }
    }
}
