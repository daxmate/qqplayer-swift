//
//  SettingsNotificationsView.swift
//  TingFi
// target: ios-only
//
//  设置 → 通知（B11）：四类本地通知开关，默认全关。
//  首次打开任一开关才申请系统权限；被拒后开关回落，并提示去系统设置开启。
//

import SwiftUI

struct SettingsNotificationsView: View {
    @Environment(AppCoordinator.self) private var coordinator
    @State private var enabled: [NotificationEvent: Bool] = [:]

    private var service: NotificationService { coordinator.notificationService }

    var body: some View {
        Form {
            Section {
                ForEach(NotificationEvent.allCases) { event in
                    Toggle(isOn: binding(for: event)) {
                        VStack(alignment: .leading, spacing: DesignTokens.space2) {
                            Text(title(for: event))
                            Text(description(for: event))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text(Localized.notifEventsHeader)
            } footer: {
                if service.authorizationStatus == .denied {
                    permissionDeniedFooter
                }
            }
        }
        .navigationTitle(Localized.notifCategory)
        .task {
            await service.reconcileEnabledStates()
            reload()
        }
    }

    private var permissionDeniedFooter: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space8) {
            Text(Localized.notifPermissionHint)
            Button(Localized.notifOpenSystemSettings) {
                service.openSystemSettings()
            }
            .font(.footnote)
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
