//
//  NotificationServiceTests.swift
//  TingFiTests
//
//  B11 本地通知纯逻辑防回归：开关 × 授权状态 × 事件判定、权限被拒后开关回落、
//  发送幂等、四类事件入口。
//  全部注入假 center（不建真实通知、不弹窗）。
//

import Foundation
import Testing
import UserNotifications

@testable import TingFi

@MainActor
struct NotificationServiceTests {
    // MARK: - Fixtures

    final class FakeCenter: UserNotificationCenterClient {
        var delegate: (any UNUserNotificationCenterDelegate)?
        var status: UNAuthorizationStatus = .authorized
        var requestResult = true
        /// 申请后系统落到哪个状态（nil = 不变）。
        var statusAfterRequest: UNAuthorizationStatus?
        var requestCount = 0
        var sent: [(title: String, body: String, identifier: String)] = []

        func authorizationStatus() async -> UNAuthorizationStatus { status }

        func requestAuthorization() async -> Bool {
            requestCount += 1
            if let statusAfterRequest { status = statusAfterRequest }
            return requestResult
        }

        func add(title: String, body: String, identifier: String) async throws {
            sent.append((title, body, identifier))
        }
    }

    final class DefaultsFixture {
        let defaults: UserDefaults
        private let name = "NotificationServiceTests.\(UUID().uuidString)"

        init() {
            defaults = UserDefaults(suiteName: name)!
            defaults.removePersistentDomain(forName: name)
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: name)
        }
    }

    // MARK: - 纯策略

    @Test("开关关 / 未授权 / 已授权 三种组合的发送判定")
    func policyShouldSend() {
        #expect(!NotificationPolicy.shouldSend(event: .sleepTimer, isEnabled: false, authorizationStatus: .authorized))
        #expect(!NotificationPolicy.shouldSend(event: .sync, isEnabled: true, authorizationStatus: .denied))
        #expect(!NotificationPolicy.shouldSend(event: .libraryScan, isEnabled: true, authorizationStatus: .notDetermined))
        #expect(NotificationPolicy.shouldSend(event: .lyricsAlignment, isEnabled: true, authorizationStatus: .authorized))
        #expect(NotificationPolicy.shouldSend(event: .sleepTimer, isEnabled: true, authorizationStatus: .provisional))
    }

    @Test("四个事件的存储键互不相同且默认关闭")
    func storageKeysAreDistinctAndDefaultOff() {
        let fixture = DefaultsFixture()
        defer { fixture.cleanUp() }
        NotificationPreferences.registerDefaults(fixture.defaults)

        let keys = Set(NotificationEvent.allCases.map(\.storageKey))
        #expect(keys.count == NotificationEvent.allCases.count)
        for event in NotificationEvent.allCases {
            #expect(NotificationPreferences.isEnabled(event, defaults: fixture.defaults) == false)
        }
    }

    // MARK: - 服务行为

    @Test("开关关闭时四类事件都不发送")
    func disabledEventsDoNotSend() async {
        let fixture = DefaultsFixture()
        defer { fixture.cleanUp() }
        let center = FakeCenter()
        let service = NotificationService(center: center, defaults: fixture.defaults)

        await service.notifySleepTimerFinished(track: nil)
        await service.notifyLibraryScanFinished()
        await service.notifySyncFinished()
        await service.notifyLyricsAlignmentFinished(track: nil)

        #expect(center.sent.isEmpty)
    }

    @Test("已授权 + 开关打开：发送一次，重复回调幂等")
    func sendsOncePerEvent() async {
        let fixture = DefaultsFixture()
        defer { fixture.cleanUp() }
        let center = FakeCenter()
        let service = NotificationService(center: center, defaults: fixture.defaults)
        NotificationPreferences.setEnabled(true, for: .libraryScan, defaults: fixture.defaults)

        await service.notifyLibraryScanFinished()
        await service.notifyLibraryScanFinished()

        #expect(center.sent.count == 1)
        #expect(center.sent.first?.identifier == "tingfi.libraryScan")
    }

    @Test("权限被拒：打开开关回落为关且不发送")
    func deniedPermissionFallsBack() async {
        let fixture = DefaultsFixture()
        defer { fixture.cleanUp() }
        let center = FakeCenter()
        center.status = .notDetermined
        center.requestResult = false
        center.statusAfterRequest = .denied
        let service = NotificationService(center: center, defaults: fixture.defaults)

        let effective = await service.setEnabled(true, for: .sync)

        #expect(effective == false)
        #expect(service.isEnabled(.sync) == false)
        #expect(center.requestCount == 1)

        center.status = .denied
        await service.notifySyncFinished()
        #expect(center.sent.isEmpty)
    }

    @Test("权限已授予：打开开关生效并真正发送")
    func grantedPermissionEnablesAndSends() async {
        let fixture = DefaultsFixture()
        defer { fixture.cleanUp() }
        let center = FakeCenter()
        center.status = .notDetermined
        center.requestResult = true
        center.statusAfterRequest = .authorized
        let service = NotificationService(center: center, defaults: fixture.defaults)

        let effective = await service.setEnabled(true, for: .sleepTimer)

        #expect(effective == true)
        #expect(service.isEnabled(.sleepTimer) == true)

        await service.notifySleepTimerFinished(track: nil)
        #expect(center.sent.count == 1)
        #expect(center.sent.first?.title == Localized.notifSleepTimerTitle)
    }

    @Test("reconcile：系统权限被收回后，已开的开关全部回落")
    func reconcileClearsStaleSwitches() async {
        let fixture = DefaultsFixture()
        defer { fixture.cleanUp() }
        let center = FakeCenter()
        let service = NotificationService(center: center, defaults: fixture.defaults)
        NotificationPreferences.setEnabled(true, for: .libraryScan, defaults: fixture.defaults)
        NotificationPreferences.setEnabled(true, for: .sync, defaults: fixture.defaults)

        center.status = .denied
        await service.reconcileEnabledStates()

        #expect(service.isEnabled(.libraryScan) == false)
        #expect(service.isEnabled(.sync) == false)
    }

    @Test("delegate 已挂上（前台展示路径存在）")
    func delegateIsInstalled() {
        let fixture = DefaultsFixture()
        defer { fixture.cleanUp() }
        let center = FakeCenter()
        _ = NotificationService(center: center, defaults: fixture.defaults)
        #expect(center.delegate is NotificationPresentationDelegate)
    }
}
