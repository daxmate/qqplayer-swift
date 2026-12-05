//
//  MP3ExtendedTagsReader.swift
//  TingFi
//
//  MP3 扩展标签第二轮读取：按 commonKey 补 albumArtist/track/disc，按
//  identifier 补 TRCK/TPOS/TPE2/TPE1/TIT2/TALB/TYER/TDRC 与 MP4/iTunes 的
//  trkn/disk/©alb/©day（这些键 AVFoundation 不映射到 commonKey）。
//

import AVFoundation
import Foundation

extension AudioMetadataParser {
    static func readMP3ExtendedMetadata(
        _ items: [AVMetadataItem],
        into fields: inout MP3TagFields
    ) async throws {
        for item in items {
            try Task.checkCancellation()
            // Genre first: AVAsset maps ID3 TCON to commonKey "type" (not a
            // real common key) and iTunes ©gen has no commonKey at all, so
            // neither reliably reaches the keyed branches below - match by
            // identifier up front (8-29 lesson: pull explicitly, don't rely
            // on commonKey).
            if fields.genre == nil, let genreValue = await Self.genreString(from: item) {
                fields.genre = genreValue
                AppLog.info(.general, "🎸 Found genre from \(item.identifier?.rawValue ?? "tag"): \(genreValue)")
            }
            if let key = item.commonKey?.rawValue {
                await applyMP3CommonKeyTag(key, item: item, fields: &fields)
            } else if let identifier = item.identifier {
                if AppLog.isEnabled(.debug, .general) {
                    AppLog.debug(.general, "🔍 Checking ID3 tag: \(identifier.rawValue)")
                }
                await applyMP3IdentifierTag(identifier, item: item, fields: &fields)
            }
        }
    }

    private static func applyMP3CommonKeyTag(
        _ key: String,
        item: AVMetadataItem,
        fields: inout MP3TagFields
    ) async {
        switch key {
        case "albumArtist":
            fields.albumArtist = try? await item.load(.stringValue)
        case "artist":
            // Additional check for artist in common key
            if fields.artist == nil {
                fields.artist = try? await item.load(.stringValue)
                AppLog.info(.general, "🎤 Found artist in additional common key: \(fields.artist ?? "nil")")
            }
        case "trackNumber":
            if fields.trackNumber == nil {
                fields.trackNumber = await extractTrackOrDiscNumber(from: item)
            }
        case "discNumber":
            if fields.discNumber == nil {
                fields.discNumber = await extractTrackOrDiscNumber(from: item)
            }
        default:
            break
        }
    }
}
