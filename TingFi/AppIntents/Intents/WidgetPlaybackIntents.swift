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
//   · The intents conform to `AudioPlaybackIntent` (iOS 17+), which makes the
//     system perform them in the app process in the background: no UI, no
//     foreground switch, and the app is launched in the background if needed.
//     `openAppWhenRun` stays at its default `false`. The app installs
//     `WidgetPlaybackCommandCenter.handler` in TingFiApp.init (deployment
//     floor iOS 18.5) and forwards to IntentPlaybackService.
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
/// Intents are compiled into both targets, but `AudioPlaybackIntent` makes the
/// system run `perform()` in the app process (background launch when the app is
/// not running). Until the app installs a handler, or when the app process has
/// no loaded track — in tests included — sending an action is a no-op.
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
struct WidgetPreviousTrackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Previous Track"
    static let identifier = "com.daxmate.tingfi.widget.previousTrack"
    static let action = WidgetPlaybackAction.previousTrack

    @MainActor
    func perform() async throws -> some IntentResult {
        await WidgetPlaybackCommandCenter.shared.send(Self.action)
        return .result()
    }
}

/// Toggles between play and pause.
struct WidgetPlayPauseIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play or Pause"
    static let identifier = "com.daxmate.tingfi.widget.togglePlayPause"
    static let action = WidgetPlaybackAction.togglePlayPause

    @MainActor
    func perform() async throws -> some IntentResult {
        await WidgetPlaybackCommandCenter.shared.send(Self.action)
        return .result()
    }
}

/// Skips to the next track.
struct WidgetNextTrackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Next Track"
    static let identifier = "com.daxmate.tingfi.widget.nextTrack"
    static let action = WidgetPlaybackAction.nextTrack

    @MainActor
    func perform() async throws -> some IntentResult {
        await WidgetPlaybackCommandCenter.shared.send(Self.action)
        return .result()
    }
}

// MARK: - iOS 27 execution target

// iOS 27 起系统按 allowedExecutionTargets 决定执行进程；显式固定为主 App 进程，
// 与 AudioPlaybackIntent 的既有语义一致（后台执行、不切前台）。
@available(iOS 27.0, *)
extension WidgetPreviousTrackIntent {
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
}

@available(iOS 27.0, *)
extension WidgetPlayPauseIntent {
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
}

@available(iOS 27.0, *)
extension WidgetNextTrackIntent {
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
}
