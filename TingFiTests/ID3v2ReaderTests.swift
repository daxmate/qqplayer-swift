//
//  ID3v2ReaderTests.swift
//  TingFiTests
//
//  ID3 收敛层（v2.3/v2.4 标签头 + 帧遍历、文本编码、APIC、USLT/SYLT、DSF 定位）的纯逻辑测试。
//  fixture 全部为合成字节，不依赖真实音频文件。
//

import Foundation
import Testing

@testable import TingFi

struct ID3v2ReaderTests {
    // MARK: - 合成 fixture

    private enum Fixture {
        static func synchsafe(_ value: Int) -> [UInt8] {
            [
                UInt8((value >> 21) & 0x7F),
                UInt8((value >> 14) & 0x7F),
                UInt8((value >> 7) & 0x7F),
                UInt8(value & 0x7F),
            ]
        }

        static func bigEndian(_ value: Int) -> [UInt8] {
            [
                UInt8((value >> 24) & 0xFF),
                UInt8((value >> 16) & 0xFF),
                UInt8((value >> 8) & 0xFF),
                UInt8(value & 0xFF),
            ]
        }

        static func littleEndian(_ value: Int, width: Int) -> [UInt8] {
            (0 ..< width).map { UInt8((value >> (8 * $0)) & 0xFF) }
        }

        static func frame(id: String, payload: [UInt8], version: UInt8, flags: UInt16 = 0) -> [UInt8] {
            Array(id.utf8)
                + (version >= 4 ? synchsafe(payload.count) : bigEndian(payload.count))
                + [UInt8(flags >> 8), UInt8(flags & 0xFF)]
                + payload
        }

        static func tag(version: UInt8, frames: [[UInt8]], padding: Int = 0, declaredSize: Int? = nil) -> Data {
            let body = frames.flatMap { $0 } + Array(repeating: UInt8(0), count: padding)
            let size = declaredSize ?? body.count
            return Data([0x49, 0x44, 0x33, version, 0x00, 0x00] + synchsafe(size) + body)
        }

        static func text(_ text: String, encoding: UInt8) -> [UInt8] {
            let encoded: [UInt8]
            switch encoding {
            case 0: encoded = text.data(using: .isoLatin1)!.map { $0 }
            case 1: encoded = text.data(using: .utf16)!.map { $0 }
            case 2: encoded = text.data(using: .utf16BigEndian)!.map { $0 }
            default: encoded = Array(text.utf8)
            }
            return [encoding] + encoded
        }

        static func apic(encoding: UInt8, mime: String, description: String, image: [UInt8]) -> [UInt8] {
            var bytes: [UInt8] = [encoding]
            bytes += Array(mime.utf8) + [0]
            bytes += [3] // 图片类型：front cover

            if encoding == 1 || encoding == 2 {
                let desc = description.data(using: encoding == 1 ? .utf16 : .utf16BigEndian)!.map { $0 }
                bytes += desc + [0, 0]
            } else {
                bytes += Array(description.utf8) + [0]
            }

            bytes += image
            return bytes
        }

        static func uslt(encoding: UInt8, language: String, descriptor: String, lyrics: String) -> [UInt8] {
            [encoding] + Array(language.utf8) + Array(descriptor.utf8) + [0] + Array(lyrics.utf8)
        }

        static func sylt(encoding: UInt8, language: String, entries: [(text: String, milliseconds: Int)]) -> [UInt8] {
            var bytes: [UInt8] = [encoding] + Array(language.utf8) + [2, 1, 0] // 格式 2 = 毫秒；空描述
            for entry in entries {
                bytes += Array(entry.text.utf8) + [0] + bigEndian(entry.milliseconds)
            }
            return bytes
        }

        /// 28 字节 DSF 头 + 填充到 metadataPointer + ID3 标签。
        static func dsf(metadataAt pointer: Int, id3: Data) -> Data {
            var bytes = [UInt8](repeating: 0, count: 28)
            bytes[0 ... 3] = [0x44, 0x53, 0x44, 0x20]
            let chunkSize = littleEndian(28, width: 8)
            bytes[4 ... 11] = ArraySlice(chunkSize)
            bytes[20 ... 27] = ArraySlice(littleEndian(pointer, width: 8))

            if bytes.count < pointer {
                bytes += Array(repeating: UInt8(0), count: pointer - bytes.count)
            }
            return Data(bytes) + id3
        }
    }

    private let jpegBytes: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x41, 0x42, 0xFF, 0xD9]
    private let pngBytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    // MARK: - 帧边界

    @Test("v2.3：帧边界、顺序与标志位")
    func v23FrameBoundaries() throws {
        let tagData = Fixture.tag(version: 3, frames: [
            Fixture.frame(id: "TIT2", payload: Fixture.text("Hello", encoding: 3), version: 3, flags: 0x4000),
            Fixture.frame(id: "TPE1", payload: Fixture.text("Artist", encoding: 3), version: 3),
            Fixture.frame(id: "TALB", payload: Fixture.text("Album", encoding: 3), version: 3),
        ])

        let tag = try #require(ID3v2Reader.parse(tagData))
        #expect(tag.majorVersion == 3)
        #expect(tag.frames.count == 3)
        #expect(tag.frames.map(\.id) == ["TIT2", "TPE1", "TALB"])
        #expect(tag.frames[0].flags == 0x4000)
        #expect(tag.frames[0].payload == Data([3] + Array("Hello".utf8)))
        #expect(tag.frames[1].payload.count == 1 + "Artist".count)
    }

    @Test("v2.4：synchsafe 帧长（200 字节 = 00 00 01 48）")
    func v24SynchsafeFrameSize() throws {
        let payload = [UInt8](repeating: 0x61, count: 200)
        let frameBytes = Fixture.frame(id: "TIT2", payload: payload, version: 4)
        // 帧长字段在帧头 4..<8
        #expect(Array(frameBytes[4 ..< 8]) == [0x00, 0x00, 0x01, 0x48])

        let tag = try #require(ID3v2Reader.parse(Fixture.tag(version: 4, frames: [frameBytes])))
        #expect(tag.majorVersion == 4)
        #expect(tag.frames.count == 1)
        #expect(tag.frames[0].payload.count == 200)
        #expect(tag.frames[0].payload.allSatisfy { $0 == 0x61 })
    }

    @Test("未知帧跳过，后续帧仍解析")
    func unknownFrameSkipped() throws {
        let tagData = Fixture.tag(version: 3, frames: [
            Fixture.frame(id: "XYZW", payload: [1, 2, 3], version: 3),
            Fixture.frame(id: "TIT2", payload: Fixture.text("After", encoding: 3), version: 3),
        ])

        let tag = try #require(ID3v2Reader.parse(tagData))
        #expect(tag.frames.map(\.id) == ["XYZW", "TIT2"])
        #expect(ID3TextFrameDecoder.text(fromFramePayload: tag.frames[1].payload) == "After")
    }

    @Test("零填充：padding 后停止，不产生空帧")
    func paddingStopsFrames() throws {
        let tagData = Fixture.tag(version: 3, frames: [
            Fixture.frame(id: "TIT2", payload: Fixture.text("Only", encoding: 3), version: 3),
        ], padding: 64)

        let tag = try #require(ID3v2Reader.parse(tagData))
        #expect(tag.frames.count == 1)
        #expect(tag.bodySize == 15 + 64)
    }

    @Test("超长帧（5000 字节负载）完整返回")
    func oversizedFrame() throws {
        let payload = [UInt8](repeating: 0x42, count: 5000)
        let tag = try #require(ID3v2Reader.parse(Fixture.tag(version: 3, frames: [
            Fixture.frame(id: "APIC", payload: payload, version: 3),
        ])))
        #expect(tag.frames.count == 1)
        #expect(tag.frames[0].payload.count == 5000)
    }

    @Test("被截断的帧：不越界、不产帧")
    func truncatedFrameDoesNotCrash() throws {
        // 帧头声明 100 字节，标签体只留 5 字节负载
        var frameHeader = Array("TIT2".utf8) + Fixture.bigEndian(100) + [0, 0]
        frameHeader += [3] + Array("abcde".utf8)
        let data = Data([0x49, 0x44, 0x33, 3, 0, 0] + Fixture.synchsafe(frameHeader.count) + frameHeader)

        let tag = try #require(ID3v2Reader.parse(data))
        #expect(tag.frames.isEmpty)

        // 声称的标签体比实际数据大：按实际数据封顶
        let shortData = Data([0x49, 0x44, 0x33, 3, 0, 0] + Fixture.synchsafe(1024) + Array("TIT2".utf8))
        #expect(ID3v2Reader.parse(shortData)?.frames.isEmpty == true)
    }

    @Test("不足 10 字节 / 非 ID3 签名：返回 nil")
    func invalidHeaders() {
        #expect(ID3v2Reader.parse(Data([0x49, 0x44, 0x33])) == nil)
        #expect(ID3v2Reader.parse(Data("NOTID3TAG".utf8)) == nil)
        #expect(ID3v2Reader.parse(Data()) == nil)
    }

    // MARK: - 文本编码

    @Test("四种文本编码（0/1/2/3）")
    func textEncodings() {
        #expect(ID3TextFrameDecoder.text(fromFramePayload: Data(Fixture.text("Café", encoding: 0))) == "Café")
        #expect(ID3TextFrameDecoder.text(fromFramePayload: Data(Fixture.text("歌曲", encoding: 1))) == "歌曲")
        #expect(ID3TextFrameDecoder.text(fromFramePayload: Data(Fixture.text("歌曲", encoding: 2))) == "歌曲")
        #expect(ID3TextFrameDecoder.text(fromFramePayload: Data(Fixture.text("歌曲 🎵", encoding: 3))) == "歌曲 🎵")
    }

    @Test("文本帧去除首尾空白与控制字符")
    func textTrimming() {
        let payload = Data([3] + Array("  Title \u{0}\n ".utf8))
        #expect(ID3TextFrameDecoder.text(fromFramePayload: payload) == "Title")
    }

    @Test("空负载 / 只有编码字节：返回 nil 或空串")
    func emptyTextPayload() {
        #expect(ID3TextFrameDecoder.text(fromFramePayload: Data()) == nil)
        #expect(ID3TextFrameDecoder.text(fromFramePayload: Data([3]))?.isEmpty == true)
    }

    @Test("TXXX：描述与值")
    func txxx() throws {
        let payload = Data([3] + Array("REPLAYGAIN_TRACK_GAIN".utf8) + [0] + Array("-6.50 dB".utf8))
        let parsed = try #require(ID3TextFrameDecoder.txxx(fromFramePayload: payload))
        #expect(parsed.description == "REPLAYGAIN_TRACK_GAIN")
        #expect(parsed.value == "-6.50 dB")
    }

    @Test("TXXX：无值 / 无终止符")
    func txxxEdgeCases() throws {
        let noValue = try #require(ID3TextFrameDecoder.txxx(
            fromFramePayload: Data([3] + Array("KEY".utf8) + [0])
        ))
        #expect(noValue.description == "KEY")
        #expect(noValue.value?.isEmpty == true)

        #expect(ID3TextFrameDecoder.txxx(fromFramePayload: Data([3] + Array("NO_TERMINATOR".utf8))) == nil)
    }

    // MARK: - APIC

    @Test("APIC（单字节描述）：返回原始图片 Data")
    func apicSingleByteDescription() throws {
        let payload = Fixture.apic(encoding: 0, mime: "image/jpeg", description: "cover", image: jpegBytes)
        let frames = [ID3v2Frame(id: "APIC", flags: 0, payload: Data(payload))]

        let candidates = ID3ArtworkExtractor.apicImageDataCandidates(from: frames)
        #expect(candidates.count == 1)
        #expect(candidates[0] == Data(jpegBytes))
        #expect(ID3ArtworkExtractor.apicImageData(fromFramePayload: Data(payload)) == Data(jpegBytes))
    }

    @Test("APIC（UTF-16 描述）：跳过双字节终止符")
    func apicUTF16Description() throws {
        let payload = Fixture.apic(encoding: 1, mime: "image/png", description: "封面", image: pngBytes)
        let data = try #require(ID3ArtworkExtractor.apicImageData(fromFramePayload: Data(payload)))
        #expect(data == Data(pngBytes))
    }

    @Test("APIC：多个 APIC 按顺序全部返回候选")
    func apicMultipleFrames() {
        let first = ID3v2Frame(id: "APIC", flags: 0, payload: Data(
            Fixture.apic(encoding: 0, mime: "image/jpeg", description: "a", image: jpegBytes)
        ))
        let second = ID3v2Frame(id: "APIC", flags: 0, payload: Data(
            Fixture.apic(encoding: 0, mime: "image/png", description: "b", image: pngBytes)
        ))

        let candidates = ID3ArtworkExtractor.apicImageDataCandidates(from: [first, second])
        #expect(candidates == [Data(jpegBytes), Data(pngBytes)])
    }

    @Test("APIC：结构不完整时终止候选扫描")
    func apicMalformedStopsScan() {
        let malformed = ID3v2Frame(id: "APIC", flags: 0, payload: Data([0]))
        let valid = ID3v2Frame(id: "APIC", flags: 0, payload: Data(
            Fixture.apic(encoding: 0, mime: "image/jpeg", description: "a", image: jpegBytes)
        ))

        #expect(ID3ArtworkExtractor.apicImageData(fromFramePayload: Data([0])) == nil)
        #expect(ID3ArtworkExtractor.apicImageDataCandidates(from: [malformed, valid]).isEmpty)
    }

    @Test("从完整标签里取 APIC")
    func apicFromTag() throws {
        let tag = try #require(ID3v2Reader.parse(Fixture.tag(version: 3, frames: [
            Fixture.frame(id: "TIT2", payload: Fixture.text("Song", encoding: 3), version: 3),
            Fixture.frame(id: "APIC", payload: Fixture.apic(
                encoding: 0, mime: "image/jpeg", description: "cover", image: jpegBytes
            ), version: 3),
        ])))
        let candidates = ID3ArtworkExtractor.apicImageDataCandidates(from: tag.frames)
        #expect(candidates == [Data(jpegBytes)])
    }

    // MARK: - 歌词

    @Test("USLT：跳过语言与描述，返回歌词")
    func usltLyrics() throws {
        let payload = Fixture.uslt(encoding: 3, language: "eng", descriptor: "desc", lyrics: "第一行\n第二行")
        let frames = [ID3v2Frame(id: "USLT", flags: 0, payload: Data(payload))]

        let candidates = ID3LyricsExtractor.lyricsCandidates(from: frames)
        #expect(candidates.count == 1)
        #expect(candidates[0] == "第一行\n第二行")
    }

    @Test("SYLT：毫秒时间戳转为 LRC 行")
    func syltLyrics() throws {
        let payload = Fixture.sylt(encoding: 3, language: "eng", entries: [
            ("line1", 1234),
            ("line2", 61234),
        ])
        let frames = [ID3v2Frame(id: "SYLT", flags: 0, payload: Data(payload))]

        let candidates = ID3LyricsExtractor.lyricsCandidates(from: frames)
        #expect(candidates == ["[00:01.23]line1\n[01:01.23]line2"])
    }

    @Test("SYLT：非毫秒时间戳不解析")
    func syltUnsupportedTimestampFormat() {
        var payload = Fixture.sylt(encoding: 3, language: "eng", entries: [("line", 1000)])
        payload[4] = 1
        #expect(ID3LyricsExtractor.syncedLyrics(fromFramePayload: Data(payload)) == nil)
    }

    @Test("歌词：只收集 USLT/SYLT，忽略其它帧")
    func lyricsIgnoresOtherFrames() {
        let frames = [
            ID3v2Frame(id: "TIT2", flags: 0, payload: Data(Fixture.text("Song", encoding: 3))),
            ID3v2Frame(id: "USLT", flags: 0, payload: Data(
                Fixture.uslt(encoding: 3, language: "eng", descriptor: "", lyrics: "歌词")
            )),
        ]
        #expect(ID3LyricsExtractor.lyricsCandidates(from: frames) == ["歌词"])
    }

    // MARK: - DSF 定位

    @Test("DSF：metadataPointer 定位到 ID3")
    func dsfLocatesID3() throws {
        let id3 = Fixture.tag(version: 3, frames: [
            Fixture.frame(id: "TIT2", payload: Fixture.text("DSD", encoding: 3), version: 3),
        ])
        let data = Fixture.dsf(metadataAt: 64, id3: id3)

        #expect(DSFMetadataLocator.hasDSFSignature(data))
        #expect(DSFMetadataLocator.metadataPointer(in: data) == 64)
        let offset = try #require(DSFMetadataLocator.id3TagOffset(in: data))
        #expect(offset == 64)
        #expect(ID3v2Reader.parse(data, at: offset)?.majorVersion == 3)
    }

    @Test("DSF：签名错误 / 指针 0 / 指针处无 ID3 均返回 nil")
    func dsfRejectsInvalidLayout() {
        var badSignature = Fixture.dsf(metadataAt: 28, id3: Data())
        badSignature[0] = 0x58
        #expect(DSFMetadataLocator.id3TagOffset(in: badSignature) == nil)

        let zeroPointer = Fixture.dsf(metadataAt: 0, id3: Data())
        #expect(DSFMetadataLocator.id3TagOffset(in: zeroPointer) == nil)

        var noID3 = Fixture.dsf(metadataAt: 28, id3: Data(repeating: 0x41, count: 32))
        noID3[28] = 0x41
        #expect(DSFMetadataLocator.id3TagOffset(in: noID3) == nil)

        #expect(DSFMetadataLocator.id3TagOffset(in: Data()) == nil)
    }

    // MARK: - 行为等价（旧实现能解析的输入）

    @Test("旧实现口径：TRCK/TPOS 取斜杠前数字，TYER 取前 4 位")
    func numericFields() {
        #expect(Int("03/12".components(separatedBy: "/").first ?? "") == 3)
        #expect(Int(String("1999-05-01".prefix(4))) == 1999)
        // 复用解码入口，确认文本帧可直接喂给字段抽取
        let payload = Data([0] + Array("03/12".utf8))
        let text = ID3TextFrameDecoder.text(fromFramePayload: payload)
        #expect(text == "03/12")
        #expect(Int((text ?? "").components(separatedBy: "/").first ?? "") == 3)
    }
}
