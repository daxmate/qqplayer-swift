//
//  WidgetPlaybackIntents.swift
//  TingFi
//
//  Transport buttons for the "now playing" home-screen widget:
//  previous / play-pause / next.
//
//  Cross-target mechanics (deliberate, see report):
//   · PlayerWidgetExtension cannot reach PlayerEngine / AppCoordinator / the
//     database — those are app-only. So the intents carry no playback logic.
//   · This file is compiled into BOTH TingFi and PlayerWidgetExtension: the
//     widget target lists it in the existing PBXFileSystemSynchronized
//     membership exception set for the TingFi folder (widget membership is a
//     whitelist there; nothing else in TingFi/ is compiled into the widget).
//   · `openAppWhenRun` makes the system perform the intent in the app process.
//     The app installs `WidgetPlaybackCommandCenter.handler` in TingFiApp.init
//     (deployment floor iOS 18.5) and forwards to IntentPlaybackService.
//

import AppIntents
import Foundation

// MARK: - Actions

/// The three transport actions the now-playing widget can request.
enum WidgetPlaybackAction: String, CaseIterable, Sendable {
    case previousTrack
    case togglePlayPause
    case nextTrack
}

// MARK: - Command channel

/// Target-agnostic seam between the widget intents and the app.
///
/// Intents are compiled into both targets, but `perform()` only runs in the app
/// process (`openAppWhenRun == true`). Until the app installs a handler —
/// in the widget process, or in tests — sending an action is a no-op.
@MainActor
final class WidgetPlaybackCommandCenter {
    static let shared = WidgetPlaybackCommandCenter()

    /// Installed once by the app at launch. `nil` means "nothing to control".
    var handler: (@MainActor (WidgetPlaybackAction) async -> Void)?

    private init() {}

    func send(_ action: WidgetPlaybackAction) async {
        guard let handler else { return }
        await handler(action)
    }
}

// MARK: - Intents

/// Skips to the previous track/restart logic handled by PlayerEngine.
struct WidgetPreviousTrackIntent: AppIntent {
    static let title: LocalizedStringResource = "Previous Track"
    static let identifier = "com.daxmate.tingfi.widget.previousTrack"
    static let openAppWhenRun = true
    static let action = WidgetPlaybackAction.previousTrack

    @MainActor
    func perform() async throws -> some IntentResult {
        await WidgetPlaybackCommandCenter.shared.send(Self.action)
        return .result()
    }
}

/// Toggles between play and pause.
struct WidgetPlayPauseIntent: AppIntent {
    static let title: LocalizedStringResource = "Play or Pause"
    static let identifier = "com.daxmate.tingfi.widget.togglePlayPause"
    static let openAppWhenRun = true
    static let action = WidgetPlaybackAction.togglePlayPause

    @MainActor
    func perform() async throws -> some IntentResult {
        await WidgetPlaybackCommandCenter.shared.send(Self.action)
        return .result()
    }
}

/// Skips to the next track.
struct WidgetNextTrackIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Track"
    static let identifier = "com.daxmate.tingfi.widget.nextTrack"
    static let openAppWhenRun = true
    static let action = WidgetPlaybackAction.nextTrack

    @MainActor
    func perform() async throws -> some IntentResult {
        await WidgetPlaybackCommandCenter.shared.send(Self.action)
        return .result()
    }
}
