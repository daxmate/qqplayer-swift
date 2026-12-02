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
//  - 同一事件重复回调按 dedupeKey 幂等（一次会话内只发一次）。
//  - 前台展示委托：实现 willPresent，至少出 banner，避免前台完全静默。
//

import Foundation
import Observation
import UserNotifications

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
    /// 已发过的 dedupeKey（一次会话内幂等；进程重启后重新计数）。
    private var deliveredKeys: Set<String> = []

    init(
        center: (any UserNotificationCenterClient)? = nil,
        defaults: UserDefaults = .standard
    ) {
        // 默认实现在 init 内构造：默认参数在非隔离上下文求值，不能直接 new 受 MainActor 隔离的类型。
        let center = center ?? SystemUserNotificationCenter()
        self.center = center
        self.defaults = defaults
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

    // MARK: - 发送

    private func deliver(event: NotificationEvent, title: String, body: String, dedupeKey: String) async {
        await refreshAuthorizationStatus()
        guard NotificationPolicy.shouldSend(
            event: event,
            isEnabled: isEnabled(event),
            authorizationStatus: authorizationStatus
        ) else { return }
        guard !deliveredKeys.contains(dedupeKey) else { return }

        deliveredKeys.insert(dedupeKey)
        do {
            try await center.add(title: title, body: body, identifier: "tingfi.\(dedupeKey)")
            AppLog.info(.general, "🔔 本地通知已发送：\(event.rawValue)")
        } catch {
            deliveredKeys.remove(dedupeKey)
            AppLog.error(.general, "本地通知发送失败（\(event.rawValue)）：\(error)")
        }
    }
}
