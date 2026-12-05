//
//  MP3TagFields.swift
//  TingFi
//
//  MP3 标签读取中间态：逐字段可变，由 common metadata / 扩展 ID3 两轮填充，
//  再与格式信息一起组装成 AudioMetadata。
//

import Foundation

struct MP3TagFields {
    var title: String?
    var artist: String?
    var album: String?
    var albumArtist: String?
    var genre: String?
    var trackNumber: Int?
    var discNumber: Int?
    var year: Int?
    var hasEmbeddedArt = false
}
