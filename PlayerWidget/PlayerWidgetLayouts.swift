//
//  PlayerWidgetLayouts.swift
//  PlayerWidget
//
//  systemSmall / systemLarge layouts for the "now playing" widget.
//  systemMedium keeps its existing layout in PlayerWidget.swift untouched.
//
//  Lives in PlayerWidget/ on purpose: that folder is a synchronized group of
//  PlayerWidgetExtension, so no project-membership bookkeeping is needed.
//

import AppIntents
import SwiftUI
import UIKit
import WidgetKit

// MARK: - Theme

/// Same hex parsing as the medium layout (which keeps its fileprivate
/// `Color(hex:)`); scoped by name so the two files do not redeclare it.
enum WidgetTheme {
    static func color(hex: String) -> Color {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3: (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6: (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8: (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default: (a, r, g, b) = (255, 0, 0, 0)
        }
        return Color(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255, opacity: Double(a) / 255)
    }
}

// MARK: - Artwork

/// Artwork tile backed by the shared artwork file (never UserDefaults).
/// Falls back to the accent gradient when the file is missing.
struct WidgetArtworkTile: View {
    let themeColor: Color

    var body: some View {
        Group {
            if let data = WidgetDataManager.shared.getArtwork(),
               let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .widgetAccentedRenderingMode(.fullColor)
                    .scaledToFill()
            } else {
                LinearGradient(
                    colors: [themeColor.opacity(0.55), themeColor.opacity(0.2)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .overlay(
                    Image(systemName: "music.note")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                )
            }
        }
    }
}

// MARK: - Small (2x2)

/// Cover fills the widget; one translucent play/pause button sits in the
/// bottom-right corner. No title/artist. Tapping the cover opens the app.
struct SmallWidgetView: View {
    let entry: WidgetEntry

    private var themeColor: Color {
        WidgetTheme.color(hex: entry.trackData.backgroundColorHex)
    }

    private var hasTrack: Bool {
        entry.trackData.trackId != "none"
    }

    private var playPauseLabel: LocalizedStringKey {
        entry.trackData.isPlaying ? "widget_pause" : "widget_play"
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            WidgetArtworkTile(themeColor: themeColor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

            LinearGradient(
                colors: [.clear, .black.opacity(0.35)],
                startPoint: .center,
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            Button(intent: WidgetPlayPauseIntent()) {
                Image(systemName: entry.trackData.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(.black.opacity(0.45), in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .disabled(!hasTrack)
            .opacity(hasTrack ? 1 : 0.4)
            .accessibilityLabel(Text(playPauseLabel))
            .padding(10)
        }
        .widgetURL(URL(string: "tingfi://"))
    }
}

// MARK: - Large (4x4)

/// Larger cover + title/artist + transport row + static progress + up-next
/// preview (max 3, read-only; tapping anywhere opens the app).
struct LargeWidgetView: View {
    let entry: WidgetEntry

    private var themeColor: Color {
        WidgetTheme.color(hex: entry.trackData.backgroundColorHex)
    }

    private var hasTrack: Bool {
        entry.trackData.trackId != "none"
    }

    var body: some View {
        ZStack {
            LinearGradient(
                gradient: Gradient(colors: [
                    themeColor.opacity(0.2),
                    themeColor.opacity(0.05),
                ]),
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            Color.white.opacity(0.1)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 14) {
                    WidgetArtworkTile(themeColor: themeColor)
                        .frame(width: 96, height: 96)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .shadow(color: .black.opacity(0.2), radius: 8, x: 0, y: 4)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.trackData.title)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.primary)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)

                        Text(entry.trackData.artist)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)
                }

                WidgetPlaybackControls(
                    isPlaying: entry.trackData.isPlaying,
                    isEnabled: hasTrack,
                    themeColor: themeColor
                )

                progressSection

                queueSection

                Spacer(minLength: 0)
            }
            .padding(16)
        }
        .widgetURL(URL(string: "tingfi://"))
    }

    @ViewBuilder
    private var progressSection: some View {
        if let total = entry.trackData.durationSeconds,
           total > 0,
           let elapsed = entry.trackData.elapsedSeconds {
            let clamped = min(max(elapsed, 0), total)
            VStack(spacing: 3) {
                ProgressView(value: clamped, total: total)
                    .tint(themeColor)
                HStack {
                    Text(Self.timeText(clamped))
                    Spacer()
                    Text(Self.timeText(total))
                }
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var queueSection: some View {
        if let queue = entry.trackData.queuePreview, !queue.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("widget_up_next")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)

                ForEach(Array(queue.enumerated()), id: \.offset) { _, item in
                    HStack(spacing: 8) {
                        Image(systemName: "music.note")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(themeColor)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title)
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                            Text(item.artist)
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    /// Static "m:ss" rendering — the widget never ticks per second.
    private static func timeText(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}
