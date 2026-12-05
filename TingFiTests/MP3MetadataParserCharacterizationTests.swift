//
//  MP3MetadataParserCharacterizationTests.swift
//  TingFiTests
//
//  MP3 元数据解析特征测试（characterization）：锁定重构前 parseMp3MetadataSync
//  的全部可观察输出（title/artist/album/albumArtist/genre/track/disc/year/
//  duration/sampleRate/channels/bitDepth/hasEmbeddedArt），保证
//  「纯重构、行为逐字段等价」。
//
//  样本全部为合成音频 + 手工构造 ID3 标签（见 MP3MetadataFixtures），无版权。
//  duration 为 AVAudioFile 帧数换算结果，允许 ±30ms 的平台换算误差。
//

import Foundation
import Testing

@testable import TingFi

struct MP3MetadataParserCharacterizationTests {
    private func parse(_ base64: String, named fileName: String) async throws -> AudioMetadata {
        let url = try MP3MetadataFixtures.write(base64, named: fileName)
        return try await AudioMetadataParser.parseMp3MetadataSync(from: url)
    }

    private func expectDuration(_ metadata: AudioMetadata, _ expected: Int) {
        let duration = metadata.durationMs ?? -1
        #expect(abs(duration - expected) <= 30, "durationMs=\(duration)，期望 \(expected)±30")
    }

    @Test("ID3v2.3 全字段：文本帧 + 编号斜杠 + TYER + APIC 封面")
    func fullID3v23() async throws {
        let metadata = try await parse(MP3MetadataFixtures.mp3FullID3v23, named: "full-v23.mp3")

        #expect(metadata.title == "测试标题")
        #expect(metadata.artist == "测试歌手")
        #expect(metadata.album == "测试专辑")
        #expect(metadata.albumArtist == "专辑歌手")
        #expect(metadata.genre == "Rock")
        #expect(metadata.trackNumber == 3)   // TRCK "3/12" 取斜杠前
        #expect(metadata.discNumber == 1)    // TPOS "1/2"
        #expect(metadata.year == 1999)       // TYER
        #expect(metadata.hasEmbeddedArt)
        #expect(metadata.sampleRate == 44100)
        #expect(metadata.channels == 2)
        #expect(metadata.bitDepth == nil)    // 有损格式不填位深
        expectDuration(metadata, 1000)
    }

    @Test("ID3v2.4 全字段：TDRC 年份 + 多值 TPE1（既有行为：只取首个值）")
    func fullID3v24WithMultiValueArtist() async throws {
        let metadata = try await parse(MP3MetadataFixtures.mp3FullID3v24MultiArtist, named: "v24-multi.mp3")

        #expect(metadata.title == "V24 Title")
        // 既有行为怪癖：AVFoundation 对 NUL 分隔的多值 TPE1 只回首个值，不拼接。
        // 纯重构必须保持该行为（真实语料「那英, 王菲」同理只取首值）。
        #expect(metadata.artist == "Artist One")
        #expect(metadata.album == "V24 Album")
        #expect(metadata.albumArtist == "Album Person")
        #expect(metadata.genre == "Jazz")
        #expect(metadata.trackNumber == 7)
        #expect(metadata.discNumber == 2)
        #expect(metadata.year == 2004)       // TDRC "2004-05-01" 取前 4 位
        #expect(!metadata.hasEmbeddedArt)
        #expect(metadata.sampleRate == 44100)
        #expect(metadata.channels == 2)
        expectDuration(metadata, 1000)
    }

    @Test("仅 ID3v1（无 v2）：TAG 块字段 + 流派索引映射")
    func id3v1Only() async throws {
        let metadata = try await parse(MP3MetadataFixtures.mp3ID3v1Only, named: "id3v1.mp3")

        #expect(metadata.title == "Old Title")
        #expect(metadata.artist == "Old Artist")
        #expect(metadata.album == "Old Album")
        #expect(metadata.albumArtist == nil)   // v1 无 album artist
        #expect(metadata.genre == "Rock")      // v1 genre index 17
        #expect(metadata.trackNumber == 5)
        #expect(metadata.discNumber == nil)
        #expect(metadata.year == 1988)
        #expect(!metadata.hasEmbeddedArt)
        #expect(metadata.sampleRate == 44100)
        #expect(metadata.channels == 2)
        expectDuration(metadata, 1000)
    }

    @Test("无标签 + 文件名「艺人 - 标题」：回落拆出 artist/title")
    func untaggedFilenameWithSeparator() async throws {
        let metadata = try await parse(MP3MetadataFixtures.mp3Untagged, named: "Artist Name - Fallback Title.mp3")

        #expect(metadata.title == "Fallback Title")
        #expect(metadata.artist == "Artist Name")
        #expect(metadata.album == nil)
        #expect(metadata.albumArtist == nil)
        #expect(metadata.genre == nil)
        #expect(metadata.trackNumber == nil)
        #expect(metadata.discNumber == nil)
        #expect(metadata.year == nil)
        #expect(!metadata.hasEmbeddedArt)
        #expect(metadata.sampleRate == 44100)
        #expect(metadata.channels == 2)
        expectDuration(metadata, 1000)
    }

    @Test("无标签 + 文件名无分隔符：整段作为 title，artist 保持 nil")
    func untaggedFilenameWithoutSeparator() async throws {
        let metadata = try await parse(MP3MetadataFixtures.mp3Untagged, named: "NoSeparatorTitle.mp3")

        #expect(metadata.title == "NoSeparatorTitle")
        #expect(metadata.artist == nil)
        #expect(metadata.album == nil)
        #expect(metadata.year == nil)
        expectDuration(metadata, 1000)
    }

    @Test("截断损坏文件：标签已读出的字段仍保留，不抛错")
    func truncatedFileKeepsReadableTags() async throws {
        let metadata = try await parse(MP3MetadataFixtures.mp3Truncated, named: "truncated.mp3")

        #expect(metadata.title == "测试标题")
        #expect(metadata.genre == "Rock")
        #expect(metadata.trackNumber == 3)
        #expect(metadata.hasEmbeddedArt)
        #expect(metadata.sampleRate == 44100)
        #expect(metadata.channels == 2)
    }

    @Test("空文件（0 字节）：走 AVAudioFile/AVAsset 双 catch，回落文件名 + 默认格式")
    func emptyFileFallsBack() async throws {
        let url = try MP3MetadataFixtures.write("", named: "empty.mp3")
        let metadata = try await AudioMetadataParser.parseMp3MetadataSync(from: url)

        #expect(metadata.title == "empty")
        #expect(metadata.artist == nil)
        #expect(metadata.durationMs == nil)   // 双 catch：时长确实不可得
        #expect(metadata.sampleRate == 44100) // 默认值
        #expect(metadata.channels == 2)       // 默认值
        #expect(metadata.bitDepth == nil)
        #expect(!metadata.hasEmbeddedArt)
    }

    @Test("文件不存在：抛 AudioParseError.fileNotReadable")
    func missingFileThrows() async throws {
        let url = URL(fileURLWithPath: "/tmp/tingfi-q9-3-does-not-exist-\(UUID().uuidString).mp3")
        await #expect(throws: AudioParseError.self) {
            _ = try await AudioMetadataParser.parseMp3MetadataSync(from: url)
        }
    }
}
