//
//  MP3MP4TagsReader.swift
//  TingFi
//
//  MP4/iTunes 标识符兜底：trkn/disk 编号、©ALB 专辑、©day 年份，
//  以及未处理艺人相关标签的调试日志。
//

import AVFoundation
import Foundation

extension AudioMetadataParser {
    static func applyMP3FallbackIdentifierTag(
        _ identifier: AVMetadataIdentifier,
        item: AVMetadataItem,
        fields: inout MP3TagFields
    ) async {
        let identifierValue = identifier.rawValue.lowercased()

        // Handle MP4/iTunes metadata identifiers (e.g. trkn/disk)
        if fields.trackNumber == nil && isMP4TrackIdentifier(identifierValue) {
            fields.trackNumber = await extractTrackOrDiscNumber(from: item)
        }
        if fields.discNumber == nil && isMP4DiscIdentifier(identifierValue) {
            fields.discNumber = await extractTrackOrDiscNumber(from: item)
        }

        // iTunes/MP4 ©ALB/©day 无 commonKey（genreString 同款缺口 8-29 已拉
        // genre；album/year 同样只能按 identifier 拉——否则 SFB 写的 m4a
        // 标签读回 album/year 全丢）
        if fields.album == nil && isMP4AlbumIdentifier(identifierValue) {
            fields.album = try? await item.load(.stringValue)
            AppLog.info(.general, "🎵 Found album from MP4 ©ALB: \(fields.album ?? "nil")")
        }
        if fields.year == nil && isMP4YearIdentifier(identifierValue),
           let yearString = try? await item.load(.stringValue) {
            fields.year = Int(String(yearString.prefix(4)))
            AppLog.info(.general, "🎤 Found year from MP4 ©day: \(yearString) → \(fields.year ?? -1)")
        }

        // Debug: log unhandled tags that might contain artist info
        if identifier.rawValue.contains("ART") || identifier.rawValue.contains("TPE") {
            let value = try? await item.load(.stringValue)
            if AppLog.isEnabled(.debug, .general) {
                AppLog.debug(.general, "🔍 Unhandled artist-related tag \(identifier.rawValue): \(value ?? "nil")")
            }
        }
    }

    private static func isMP4TrackIdentifier(_ value: String) -> Bool {
        value.contains("trkn") || value.contains("tracknumber")
    }

    private static func isMP4DiscIdentifier(_ value: String) -> Bool {
        value.contains("disk") || value.contains("discnumber")
    }

    private static func isMP4AlbumIdentifier(_ value: String) -> Bool {
        value.contains("%a9alb") || value.contains("©alb")
    }

    private static func isMP4YearIdentifier(_ value: String) -> Bool {
        value.contains("%a9day") || value.contains("©day")
    }
}
