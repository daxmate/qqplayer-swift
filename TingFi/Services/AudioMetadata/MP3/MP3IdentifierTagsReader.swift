//
//  MP3IdentifierTagsReader.swift
//  TingFi
//
//  MP3 扩展标签按 identifier 的 ID3 分支：TRCK/TPOS/TPE2/TPE1/TIT2/TALB/
//  TYER/TDRC；其它 identifier 交给 MP4/iTunes 兜底解析。
//

import AVFoundation
import Foundation

extension AudioMetadataParser {
    static func applyMP3IdentifierTag(
        _ identifier: AVMetadataIdentifier,
        item: AVMetadataItem,
        fields: inout MP3TagFields
    ) async {
        switch identifier.rawValue {
        case "id3/TRCK":
            if fields.trackNumber == nil {
                fields.trackNumber = await extractTrackOrDiscNumber(from: item)
            }
        case "id3/TPOS":
            if fields.discNumber == nil {
                fields.discNumber = await extractTrackOrDiscNumber(from: item)
            }
        case "id3/TPE2":
            fields.albumArtist = try? await item.load(.stringValue)
            AppLog.info(.general, "🎤 Found album artist in TPE2: \(fields.albumArtist ?? "nil")")
        case "id3/TPE1":
            // Fallback for main artist if not found in common metadata
            if fields.artist == nil {
                fields.artist = try? await item.load(.stringValue)
                AppLog.info(.general, "🎤 Found artist in TPE1: \(fields.artist ?? "nil")")
            }
        case "id3/TIT2":
            // Title fallback
            if fields.title == nil {
                fields.title = try? await item.load(.stringValue)
            }
        case "id3/TALB":
            // Album fallback
            if fields.album == nil {
                fields.album = try? await item.load(.stringValue)
            }
        case "id3/TYER", "id3/TDRC":
            // Year frame (TYER in ID3v2.3, TDRC in ID3v2.4).
            // AVAsset does NOT map these to commonKeyCreationDate, so without
            // this branch every MP3 year is lost.
            if fields.year == nil, let yearString = try? await item.load(.stringValue) {
                fields.year = Int(String(yearString.prefix(4)))
                AppLog.info(.general, "🎤 Found year from \(identifier.rawValue): \(yearString) → \(fields.year ?? -1)")
            }
        default:
            await applyMP3FallbackIdentifierTag(identifier, item: item, fields: &fields)
        }
    }
}
