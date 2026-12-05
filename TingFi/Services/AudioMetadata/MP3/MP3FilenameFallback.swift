//
//  MP3FilenameFallback.swift
//  TingFi
//
//  无标题时的文件名回落：「艺人 - 标题」拆两段，否则整段作为 title。
//

import Foundation

extension AudioMetadataParser {
    static func applyMP3FilenameFallback(to fields: inout MP3TagFields, url: URL) {
        guard fields.title == nil else { return }

        let fileName = url.deletingPathExtension().lastPathComponent
        let components = fileName.components(separatedBy: " - ")

        if components.count >= 2 {
            fields.artist = fields.artist ?? components[0].trimmingCharacters(in: .whitespaces)
            fields.title = components[1].trimmingCharacters(in: .whitespaces)
        } else {
            fields.title = fileName
        }
    }
}
