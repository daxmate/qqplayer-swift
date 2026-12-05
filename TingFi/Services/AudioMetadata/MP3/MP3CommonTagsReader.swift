//
//  MP3CommonTagsReader.swift
//  TingFi
//
//  MP3 common metadata（AVFoundation 归一化键）第一轮读取：标题/艺人/专辑/
//  年份/封面 + track/disc 编号。缺失字段保持 nil，由扩展标签轮补。
//

import AVFoundation
import Foundation

extension AudioMetadataParser {
    static func readMP3CommonMetadata(
        _ items: [AVMetadataItem],
        into fields: inout MP3TagFields
    ) async throws {
        for item in items {
            try Task.checkCancellation()
            switch item.commonKey {
            case .commonKeyTitle:
                fields.title = try? await item.load(.stringValue)
            case .commonKeyArtist:
                fields.artist = try? await item.load(.stringValue)
                AppLog.info(.general, "🎤 Found artist in common metadata: \(fields.artist ?? "nil")")
            case .commonKeyAlbumName:
                fields.album = try? await item.load(.stringValue)
            case .commonKeyCreationDate:
                if let dateString = try? await item.load(.stringValue) {
                    fields.year = Int(String(dateString.prefix(4)))
                }
            case .commonKeyArtwork:
                fields.hasEmbeddedArt = true
            default:
                break
            }

            if fields.trackNumber == nil, item.commonKey?.rawValue == "trackNumber" {
                fields.trackNumber = await extractTrackOrDiscNumber(from: item)
            }

            if fields.discNumber == nil, item.commonKey?.rawValue == "discNumber" {
                fields.discNumber = await extractTrackOrDiscNumber(from: item)
            }
        }
    }
}
