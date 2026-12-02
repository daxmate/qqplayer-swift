//
//  WidgetPlaybackControls.swift
//  PlayerWidget
//
//  Transport row for the now-playing widget. The buttons are App Intents
//  (WidgetPlaybackIntents.swift, compiled into this extension as well); the
//  intent itself is performed by the app, which owns the player.
//
//  Lives in PlayerWidget/ on purpose: that folder is a synchronized group of
//  PlayerWidgetExtension, so no project-membership bookkeeping is needed.
//

import AppIntents
import SwiftUI

struct WidgetPlaybackControls: View {
    let isPlaying: Bool
    let isEnabled: Bool
    let themeColor: Color

    private var playPauseLabel: LocalizedStringKey {
        isPlaying ? "widget_pause" : "widget_play"
    }

    var body: some View {
        HStack(spacing: 22) {
            Button(intent: WidgetPreviousTrackIntent()) {
                Image(systemName: "backward.fill")
            }
            .accessibilityLabel(Text("widget_previous_track"))

            Button(intent: WidgetPlayPauseIntent()) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
            }
            .accessibilityLabel(Text(playPauseLabel))

            Button(intent: WidgetNextTrackIntent()) {
                Image(systemName: "forward.fill")
            }
            .accessibilityLabel(Text("widget_next_track"))
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(isEnabled ? themeColor : Color.secondary.opacity(0.4))
        .buttonStyle(.plain)
        .disabled(!isEnabled)
    }
}
