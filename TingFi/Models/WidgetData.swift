//
//  WidgetData.swift
//  TingFi
//
//  Shared data models for widget communication
//

import Foundation

// MARK: - Widget Queue Item

/// One "up next" row in the large widget. Text only — artwork never travels
/// through UserDefaults (shared artwork file stays the single image channel).
struct WidgetQueueItem: Codable, Hashable {
    let title: String
    let artist: String
}

/// Single truncation point for the queue preview: the widget payload stays
/// bounded no matter how long the playback queue is.
enum WidgetQueuePreviewBuilder {
    static let maxItems = 3

    static func make(from upcoming: [(title: String, artist: String)]) -> [WidgetQueueItem]? {
        let items = upcoming.prefix(maxItems).map { WidgetQueueItem(title: $0.title, artist: $0.artist) }
        return items.isEmpty ? nil : items
    }
}

// MARK: - Widget Track Data
struct WidgetTrackData: Codable {
    let trackId: String
    let title: String
    let artist: String
    let isPlaying: Bool
    let lastUpdated: Date
    let backgroundColorHex: String
    /// Optional so snapshots written by older app versions still decode.
    let durationSeconds: Double?
    let elapsedSeconds: Double?
    let queuePreview: [WidgetQueueItem]?

    init(
        trackId: String,
        title: String,
        artist: String,
        isPlaying: Bool,
        backgroundColorHex: String,
        durationSeconds: Double? = nil,
        elapsedSeconds: Double? = nil,
        queuePreview: [WidgetQueueItem]? = nil
    ) {
        self.trackId = trackId
        self.title = title
        self.artist = artist
        self.isPlaying = isPlaying
        self.lastUpdated = Date()
        self.backgroundColorHex = backgroundColorHex
        self.durationSeconds = durationSeconds
        self.elapsedSeconds = elapsedSeconds
        self.queuePreview = queuePreview
    }
}

// MARK: - Widget Data Manager
final class WidgetDataManager: @unchecked Sendable {
    static let shared = WidgetDataManager()

    private let userDefaults: UserDefaults?
    private let currentTrackKey = "widget.currentTrack"
    private let artworkFileName = "widget_artwork.jpg"

    private init() {
        // Use App Group to share data between app and widget
        userDefaults = UserDefaults(suiteName: "group.com.daxmate.qqplayer.ios")
    }

    // MARK: - Track Data (without artwork to avoid 4MB limit)

    func saveCurrentTrack(_ data: WidgetTrackData, artworkData: Data? = nil) {
        guard let userDefaults = userDefaults else {
            AppLog.warn(.general, "⚠️ Widget: Failed to access shared UserDefaults")
            return
        }

        do {
            // Save track data to UserDefaults (small, < 1KB)
            let encoded = try JSONEncoder().encode(data)
            userDefaults.set(encoded, forKey: currentTrackKey)
            userDefaults.synchronize()
            AppLog.info(.general, "✅ Widget: Saved track data - \(data.title) (\(encoded.count) bytes)")

            // Save artwork to shared file (can be > 4MB)
            if let artworkData = artworkData {
                saveArtwork(artworkData)
            } else {
                clearArtwork()
            }
        } catch {
            AppLog.error(.general, "❌ Widget: Failed to encode track data - \(error)")
        }
    }

    func getCurrentTrack() -> WidgetTrackData? {
        AppLog.info(.general, "📱 Widget: Attempting to retrieve track data...")
        AppLog.info(.general, "📱 Widget: Using suite: group.com.daxmate.qqplayer.ios")

        guard let userDefaults = userDefaults else {
            AppLog.warn(.general, "⚠️ Widget: Failed to access shared UserDefaults - userDefaults is nil")
            return nil
        }

        guard let data = userDefaults.data(forKey: currentTrackKey) else {
            AppLog.info(.general, "ℹ️ Widget: No track data found in UserDefaults for key: \(currentTrackKey)")
            if AppLog.isEnabled(.debug, .general) {
                AppLog.debug(.general, "ℹ️ Widget: Available keys: \(userDefaults.dictionaryRepresentation().keys)")
            }
            return nil
        }

        AppLog.info(.general, "📦 Widget: Found data, size: \(data.count) bytes")

        do {
            let decoded = try JSONDecoder().decode(WidgetTrackData.self, from: data)
            AppLog.info(.general, "✅ Widget: Retrieved track data - \(decoded.title) by \(decoded.artist)")
            AppLog.info(.general, "✅ Widget: Playing: \(decoded.isPlaying), Color: \(decoded.backgroundColorHex)")
            return decoded
        } catch {
            AppLog.error(.general, "❌ Widget: Failed to decode track data - \(error)")
            AppLog.error(.general, "❌ Widget: Data: \(String(data: data, encoding: .utf8) ?? "unable to decode")")
            return nil
        }
    }

    func clearCurrentTrack() {
        userDefaults?.removeObject(forKey: currentTrackKey)
        userDefaults?.synchronize()
        clearArtwork()
        AppLog.info(.general, "🗑️ Widget: Cleared track data")
    }

    // MARK: - Artwork File Storage (avoids 4MB UserDefaults limit)

    private func getSharedContainerURL() -> URL? {
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.daxmate.qqplayer.ios")
    }

    private func saveArtwork(_ data: Data) {
        guard let containerURL = getSharedContainerURL() else {
            AppLog.warn(.general, "⚠️ Widget: Failed to get shared container URL")
            return
        }

        let fileURL = containerURL.appendingPathComponent(artworkFileName)

        do {
            try data.write(to: fileURL, options: .atomic)
            AppLog.info(.general, "✅ Widget: Saved artwork to file (\(data.count) bytes)")
        } catch {
            AppLog.error(.general, "❌ Widget: Failed to save artwork - \(error)")
        }
    }

    public func getArtwork() -> Data? {
        guard let containerURL = getSharedContainerURL() else {
            AppLog.warn(.general, "⚠️ Widget: Failed to get shared container URL")
            return nil
        }

        let fileURL = containerURL.appendingPathComponent(artworkFileName)

        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            AppLog.info(.general, "ℹ️ Widget: No artwork file found")
            return nil
        }

        do {
            let data = try Data(contentsOf: fileURL)
            AppLog.info(.general, "✅ Widget: Loaded artwork from file (\(data.count) bytes)")
            return data
        } catch {
            AppLog.error(.general, "❌ Widget: Failed to load artwork - \(error)")
            return nil
        }
    }

    private func clearArtwork() {
        guard let containerURL = getSharedContainerURL() else { return }

        let fileURL = containerURL.appendingPathComponent(artworkFileName)

        if FileManager.default.fileExists(atPath: fileURL.path) {
            try? FileManager.default.removeItem(at: fileURL)
            AppLog.info(.general, "🗑️ Widget: Cleared artwork file")
        }
    }
}

// MARK: - Widget Playlist Data
public struct WidgetPlaylistData: Codable {
    public let id: String
    public let name: String
    public let trackCount: Int
    public let colorHex: String
    public let artworkPaths: [String] // Filenames of artwork files in shared container
    public let customCoverImagePath: String? // Custom user-selected cover image

    public init(id: String, name: String, trackCount: Int, colorHex: String, artworkPaths: [String], customCoverImagePath: String? = nil) {
        self.id = id
        self.name = name
        self.trackCount = trackCount
        self.colorHex = colorHex
        self.artworkPaths = artworkPaths
        self.customCoverImagePath = customCoverImagePath
    }
}

// MARK: - Playlist Data Manager
public final class PlaylistDataManager: @unchecked Sendable {
    public static let shared = PlaylistDataManager()

    private let userDefaults: UserDefaults?
    private let playlistsKey = "widget.playlists"

    private init() {
        userDefaults = UserDefaults(suiteName: "group.com.daxmate.qqplayer.ios")
    }

    public func savePlaylists(_ playlists: [WidgetPlaylistData]) {
        guard let userDefaults = userDefaults else {
            AppLog.warn(.general, "⚠️ Widget: Failed to access shared UserDefaults for playlists")
            return
        }

        do {
            let encoded = try JSONEncoder().encode(playlists)
            userDefaults.set(encoded, forKey: playlistsKey)
            userDefaults.synchronize()
            AppLog.info(.general, "✅ Widget: Saved \(playlists.count) playlists")
        } catch {
            AppLog.error(.general, "❌ Widget: Failed to encode playlists - \(error)")
        }
    }

    public func getPlaylists() -> [WidgetPlaylistData] {
        guard let userDefaults = userDefaults else {
            AppLog.warn(.general, "⚠️ Widget: Failed to access shared UserDefaults for playlists")
            return []
        }

        guard let data = userDefaults.data(forKey: playlistsKey) else {
            AppLog.info(.general, "ℹ️ Widget: No playlist data found")
            return []
        }

        do {
            let decoded = try JSONDecoder().decode([WidgetPlaylistData].self, from: data)
            AppLog.info(.general, "✅ Widget: Retrieved \(decoded.count) playlists")
            return decoded
        } catch {
            AppLog.error(.general, "❌ Widget: Failed to decode playlists - \(error)")
            return []
        }
    }

    public func clearPlaylists() {
        userDefaults?.removeObject(forKey: playlistsKey)
        userDefaults?.synchronize()
        AppLog.info(.general, "🗑️ Widget: Cleared playlists")
    }
}
