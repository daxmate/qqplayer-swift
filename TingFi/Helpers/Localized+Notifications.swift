//
//  Localized+Notifications.swift
//  TingFi
//
//  本地通知（B11）的文案入口：设置页开关 + 通知标题/正文 + 权限提示。
//  单独成文件而不是继续堆进 LocalizationHelper.swift（同 Localized+Crossfade 的纪律：
//  那个文件已达结构预算上限，新增键走独立扩展）。
//

import Foundation

extension Localized {
    // MARK: 设置页

    static var notifCategory: String { "notif_category".localized }
    static var notifEventsHeader: String { "notif_events_header".localized }
    static var notifEventSleepTimer: String { "notif_event_sleep_timer".localized }
    static var notifEventSleepTimerDesc: String { "notif_event_sleep_timer_desc".localized }
    static var notifEventLibraryScan: String { "notif_event_library_scan".localized }
    static var notifEventLibraryScanDesc: String { "notif_event_library_scan_desc".localized }
    static var notifEventSync: String { "notif_event_sync".localized }
    static var notifEventSyncDesc: String { "notif_event_sync_desc".localized }
    static var notifEventLyricsAlignment: String { "notif_event_lyrics_alignment".localized }
    static var notifEventLyricsAlignmentDesc: String { "notif_event_lyrics_alignment_desc".localized }
    static var notifPermissionHint: String { "notif_permission_hint".localized }
    static var notifOpenSystemSettings: String { "notif_open_system_settings".localized }

    // MARK: 通知内容

    static var notifSleepTimerTitle: String { "notif_sleep_timer_title".localized }
    static var notifSleepTimerBody: String { "notif_sleep_timer_body".localized }
    static var notifSleepTimerBodyGeneric: String { "notif_sleep_timer_body_generic".localized }
    static var notifLibraryScanTitle: String { "notif_library_scan_title".localized }
    static var notifLibraryScanBody: String { "notif_library_scan_body".localized }
    static var notifSyncTitle: String { "notif_sync_title".localized }
    static var notifSyncBody: String { "notif_sync_body".localized }
    static var notifLyricsTitle: String { "notif_lyrics_title".localized }
    static var notifLyricsBody: String { "notif_lyrics_body".localized }
    static var notifLyricsBodyGeneric: String { "notif_lyrics_body_generic".localized }
}
