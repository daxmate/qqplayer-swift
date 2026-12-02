//
//  MacNotificationSettingsView.swift
//  TingFi
//
//  推荐 v3 之后新增的 macOS「设置 → 通知」分类（B11 本地通知）。
//
//  - 四类事件开关，默认全关；首次打开才申请系统权限。
//  - 被拒后开关回落，并显示「去系统设置开启」入口。
//  - 视图层不直连 UNUserNotificationCenter：读写全走 NotificationService。
//

import AppKit
import SwiftUI

struct MacNotificationSettingsView: View {
    @State private var service = NotificationService.shared
    @State private var enabled: [NotificationEvent: Bool] = [:]

    var body: some View {
        Form {
            Section {
                toggleRow(.sleepTimer)
                    .settingsAnchor(MacSettingsCatalog.notificationSleepTimer)
                toggleRow(.libraryScan)
                    .settingsAnchor(MacSettingsCatalog.notificationLibraryScan)
                toggleRow(.sync)
                    .settingsAnchor(MacSettingsCatalog.notificationSync)
                toggleRow(.lyricsAlignment)
                    .settingsAnchor(MacSettingsCatalog.notificationLyricsAlignment)
            } header: {
                Text(Localized.notifEventsHeader)
            } footer: {
                if service.authorizationStatus == .denied {
                    permissionDeniedFooter
                }
            }
        }
        .formStyle(.grouped)
        .macSettingsGlassListBackground()
        .onAppear {
            Task {
                await service.reconcileEnabledStates()
                reload()
            }
        }
    }

    private var permissionDeniedFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Localized.notifPermissionHint)
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(Localized.notifOpenSystemSettings) {
                guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else { return }
                NSWorkspace.shared.open(url)
            }
            .font(.footnote)
        }
    }

    private func toggleRow(_ event: NotificationEvent) -> some View {
        Toggle(isOn: binding(for: event)) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title(for: event))
                Text(description(for: event))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func binding(for event: NotificationEvent) -> Binding<Bool> {
        Binding(
            get: { enabled[event] ?? false },
            set: { requested in
                enabled[event] = requested
                Task {
                    let effective = await service.setEnabled(requested, for: event)
                    enabled[event] = effective
                }
            }
        )
    }

    private func reload() {
        var values: [NotificationEvent: Bool] = [:]
        for event in NotificationEvent.allCases {
            values[event] = service.isEnabled(event)
        }
        enabled = values
    }

    private func title(for event: NotificationEvent) -> String {
        switch event {
        case .sleepTimer: return Localized.notifEventSleepTimer
        case .libraryScan: return Localized.notifEventLibraryScan
        case .sync: return Localized.notifEventSync
        case .lyricsAlignment: return Localized.notifEventLyricsAlignment
        }
    }

    private func description(for event: NotificationEvent) -> String {
        switch event {
        case .sleepTimer: return Localized.notifEventSleepTimerDesc
        case .libraryScan: return Localized.notifEventLibraryScanDesc
        case .sync: return Localized.notifEventSyncDesc
        case .lyricsAlignment: return Localized.notifEventLyricsAlignmentDesc
        }
    }
}
