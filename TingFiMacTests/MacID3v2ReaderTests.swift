//
//  MacID3v2ReaderTests.swift
//  TingFiMacTests
//
//  ID3 收敛层（ID3v2Reader / ID3TextFrameDecoder / ID3ArtworkExtractor /
//  ID3LyricsExtractor / DSFMetadataLocator）的纯逻辑测试。
//  生产实现以源码方式编入本测试 target（与本 target 其它用例一致），fixture 全为合成字节。
//

import Foundation
import XCTest

final class MacID3v2ReaderTests: XCTestCase {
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
            bytes += [3]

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
            var bytes: [UInt8] = [encoding] + Array(language.utf8) + [2, 1, 0]
            for entry in entries {
                bytes += Array(entry.text.utf8) + [0] + bigEndian(entry.milliseconds)
            }
            return bytes
        }

        static func dsf(metadataAt pointer: Int, id3: Data) -> Data {
            var bytes = [UInt8](repeating: 0, count: 28)
            bytes[0 ... 3] = [0x44, 0x53, 0x44, 0x20]
            bytes[4 ... 11] = ArraySlice(littleEndian(28, width: 8))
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

    func testV23FrameBoundariesKeepOrderAndFlags() throws {
        let tagData = Fixture.tag(version: 3, frames: [
            Fixture.frame(id: "TIT2", payload: Fixture.text("Hello", encoding: 3), version: 3, flags: 0x4000),
            Fixture.frame(id: "TPE1", payload: Fixture.text("Artist", encoding: 3), version: 3),
            Fixture.frame(id: "TALB", payload: Fixture.text("Album", encoding: 3), version: 3),
        ])

        let tag = try XCTUnwrap(ID3v2Reader.parse(tagData))
        XCTAssertEqual(tag.majorVersion, 3)
        XCTAssertEqual(tag.frames.map(\.id), ["TIT2", "TPE1", "TALB"])
        XCTAssertEqual(tag.frames[0].flags, 0x4000)
        XCTAssertEqual(tag.frames[0].payload, Data([3] + Array("Hello".utf8)))
        XCTAssertEqual(tag.frames[1].payload, Data([3] + Array("Artist".utf8)))
    }

    func testV24UsesSynchsafeFrameSize() throws {
        let payload = [UInt8](repeating: 0x61, count: 200)
        let frameBytes = Fixture.frame(id: "TIT2", payload: payload, version: 4)

        XCTAssertEqual(Array(frameBytes[4 ..< 8]), [0x00, 0x00, 0x01, 0x48])

        let tag = try XCTUnwrap(ID3v2Reader.parse(Fixture.tag(version: 4, frames: [frameBytes])))
        XCTAssertEqual(tag.majorVersion, 4)
        XCTAssertEqual(tag.frames.count, 1)
        XCTAssertEqual(tag.frames[0].payload.count, 200)
        XCTAssertTrue(tag.frames[0].payload.allSatisfy { $0 == 0x61 })
    }

    func testUnknownFrameSkippedButFollowingFrameParsed() throws {
        let tagData = Fixture.tag(version: 3, frames: [
            Fixture.frame(id: "XYZW", payload: [1, 2, 3], version: 3),
            Fixture.frame(id: "TIT2", payload: Fixture.text("After", encoding: 3), version: 3),
        ])

        let tag = try XCTUnwrap(ID3v2Reader.parse(tagData))
        XCTAssertEqual(tag.frames.map(\.id), ["XYZW", "TIT2"])
        XCTAssertEqual(ID3TextFrameDecoder.text(fromFramePayload: tag.frames[1].payload), "After")
    }

    func testZeroPaddingStopsFrameWalk() throws {
        let tagData = Fixture.tag(version: 3, frames: [
            Fixture.frame(id: "TIT2", payload: Fixture.text("Only", encoding: 3), version: 3),
        ], padding: 64)

        let tag = try XCTUnwrap(ID3v2Reader.parse(tagData))
        XCTAssertEqual(tag.frames.count, 1)
        XCTAssertEqual(tag.bodySize, 15 + 64)
    }

    func testOversizedFrameReturnedIntact() throws {
        let payload = [UInt8](repeating: 0x42, count: 5000)
        let tag = try XCTUnwrap(ID3v2Reader.parse(Fixture.tag(version: 3, frames: [
            Fixture.frame(id: "APIC", payload: payload, version: 3),
        ])))
        XCTAssertEqual(tag.frames.count, 1)
        XCTAssertEqual(tag.frames[0].payload.count, 5000)
    }

    func testTruncatedFrameDoesNotCrashOrOverrun() throws {
        var frameHeader = Array("TIT2".utf8) + Fixture.bigEndian(100) + [0, 0]
        frameHeader += [3] + Array("abcde".utf8)
        let data = Data([0x49, 0x44, 0x33, 3, 0, 0] + Fixture.synchsafe(frameHeader.count) + frameHeader)

        let tag = try XCTUnwrap(ID3v2Reader.parse(data))
        XCTAssertTrue(tag.frames.isEmpty)

        let shortData = Data([0x49, 0x44, 0x33, 3, 0, 0] + Fixture.synchsafe(1024) + Array("TIT2".utf8))
        XCTAssertEqual(ID3v2Reader.parse(shortData)?.frames.isEmpty, true)
    }

    func testInvalidHeadersReturnNil() {
        XCTAssertNil(ID3v2Reader.parse(Data([0x49, 0x44, 0x33])))
        XCTAssertNil(ID3v2Reader.parse(Data("NOTID3TAG".utf8)))
        XCTAssertNil(ID3v2Reader.parse(Data()))
    }

    // MARK: - 文本编码

    func testAllFourTextEncodings() {
        XCTAssertEqual(ID3TextFrameDecoder.text(fromFramePayload: Data(Fixture.text("Café", encoding: 0))), "Café")
        XCTAssertEqual(ID3TextFrameDecoder.text(fromFramePayload: Data(Fixture.text("歌曲", encoding: 1))), "歌曲")
        XCTAssertEqual(ID3TextFrameDecoder.text(fromFramePayload: Data(Fixture.text("歌曲", encoding: 2))), "歌曲")
        XCTAssertEqual(ID3TextFrameDecoder.text(fromFramePayload: Data(Fixture.text("歌曲 🎵", encoding: 3))), "歌曲 🎵")
    }

    func testTextFrameTrimsWhitespaceAndControls() {
        let payload = Data([3] + Array("  Title \u{0}\n ".utf8))
        XCTAssertEqual(ID3TextFrameDecoder.text(fromFramePayload: payload), "Title")
    }

    func testEmptyTextPayload() {
        XCTAssertNil(ID3TextFrameDecoder.text(fromFramePayload: Data()))
        XCTAssertEqual(ID3TextFrameDecoder.text(fromFramePayload: Data([3]))?.isEmpty, true)
    }

    func testTXXXDescriptionAndValue() throws {
        let payload = Data([3] + Array("REPLAYGAIN_TRACK_GAIN".utf8) + [0] + Array("-6.50 dB".utf8))
        let parsed = try XCTUnwrap(ID3TextFrameDecoder.txxx(fromFramePayload: payload))
        XCTAssertEqual(parsed.description, "REPLAYGAIN_TRACK_GAIN")
        XCTAssertEqual(parsed.value, "-6.50 dB")
    }

    func testTXXXWithoutValueOrTerminator() throws {
        let noValue = try XCTUnwrap(ID3TextFrameDecoder.txxx(
            fromFramePayload: Data([3] + Array("KEY".utf8) + [0])
        ))
        XCTAssertEqual(noValue.description, "KEY")
        XCTAssertEqual(noValue.value?.isEmpty, true)

        XCTAssertNil(ID3TextFrameDecoder.txxx(fromFramePayload: Data([3] + Array("NO_TERMINATOR".utf8))))
    }

    // MARK: - APIC

    func testAPICReturnsOriginalImageData() throws {
        let payload = Fixture.apic(encoding: 0, mime: "image/jpeg", description: "cover", image: jpegBytes)
        let frames = [ID3v2Frame(id: "APIC", flags: 0, payload: Data(payload))]

        let candidates = ID3ArtworkExtractor.apicImageDataCandidates(from: frames)
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates[0], Data(jpegBytes))
        XCTAssertEqual(ID3ArtworkExtractor.apicImageData(fromFramePayload: Data(payload)), Data(jpegBytes))
    }

    func testAPICWithUTF16Description() throws {
        let payload = Fixture.apic(encoding: 1, mime: "image/png", description: "封面", image: pngBytes)
        let data = try XCTUnwrap(ID3ArtworkExtractor.apicImageData(fromFramePayload: Data(payload)))
        XCTAssertEqual(data, Data(pngBytes))
    }

    func testAPICMultipleFramesPreserveOrder() {
        let first = ID3v2Frame(id: "APIC", flags: 0, payload: Data(
            Fixture.apic(encoding: 0, mime: "image/jpeg", description: "a", image: jpegBytes)
        ))
        let second = ID3v2Frame(id: "APIC", flags: 0, payload: Data(
            Fixture.apic(encoding: 0, mime: "image/png", description: "b", image: pngBytes)
        ))

        let candidates = ID3ArtworkExtractor.apicImageDataCandidates(from: [first, second])
        XCTAssertEqual(candidates, [Data(jpegBytes), Data(pngBytes)])
    }

    func testMalformedAPICStopsCandidateScan() {
        let malformed = ID3v2Frame(id: "APIC", flags: 0, payload: Data([0]))
        let valid = ID3v2Frame(id: "APIC", flags: 0, payload: Data(
            Fixture.apic(encoding: 0, mime: "image/jpeg", description: "a", image: jpegBytes)
        ))

        XCTAssertNil(ID3ArtworkExtractor.apicImageData(fromFramePayload: Data([0])))
        XCTAssertTrue(ID3ArtworkExtractor.apicImageDataCandidates(from: [malformed, valid]).isEmpty)
    }

    func testAPICFromCompleteTag() throws {
        let tag = try XCTUnwrap(ID3v2Reader.parse(Fixture.tag(version: 3, frames: [
            Fixture.frame(id: "TIT2", payload: Fixture.text("Song", encoding: 3), version: 3),
            Fixture.frame(id: "APIC", payload: Fixture.apic(
                encoding: 0, mime: "image/jpeg", description: "cover", image: jpegBytes
            ), version: 3),
        ])))
        let candidates = ID3ArtworkExtractor.apicImageDataCandidates(from: tag.frames)
        XCTAssertEqual(candidates, [Data(jpegBytes)])
    }

    // MARK: - 歌词

    func testUSLTExtractsLyricsAfterDescriptor() {
        let payload = Fixture.uslt(encoding: 3, language: "eng", descriptor: "desc", lyrics: "第一行\n第二行")
        let frames = [ID3v2Frame(id: "USLT", flags: 0, payload: Data(payload))]

        XCTAssertEqual(ID3LyricsExtractor.lyricsCandidates(from: frames), ["第一行\n第二行"])
    }

    func testSYLTConvertsMillisecondsToLRC() {
        let payload = Fixture.sylt(encoding: 3, language: "eng", entries: [
            ("line1", 1234),
            ("line2", 61234),
        ])
        let frames = [ID3v2Frame(id: "SYLT", flags: 0, payload: Data(payload))]

        XCTAssertEqual(ID3LyricsExtractor.lyricsCandidates(from: frames), ["[00:01.23]line1\n[01:01.23]line2"])
    }

    func testSYLTRejectsNonMillisecondTimestamps() {
        var payload = Fixture.sylt(encoding: 3, language: "eng", entries: [("line", 1000)])
        payload[4] = 1
        XCTAssertNil(ID3LyricsExtractor.syncedLyrics(fromFramePayload: Data(payload)))
    }

    func testLyricsOnlyCollectsUSLTAndSYLT() {
        let frames = [
            ID3v2Frame(id: "TIT2", flags: 0, payload: Data(Fixture.text("Song", encoding: 3))),
            ID3v2Frame(id: "USLT", flags: 0, payload: Data(
                Fixture.uslt(encoding: 3, language: "eng", descriptor: "", lyrics: "歌词")
            )),
        ]
        XCTAssertEqual(ID3LyricsExtractor.lyricsCandidates(from: frames), ["歌词"])
    }

    // MARK: - DSF 定位

    func testDSFLocatorFindsID3Tag() throws {
        let id3 = Fixture.tag(version: 3, frames: [
            Fixture.frame(id: "TIT2", payload: Fixture.text("DSD", encoding: 3), version: 3),
        ])
        let data = Fixture.dsf(metadataAt: 64, id3: id3)

        XCTAssertTrue(DSFMetadataLocator.hasDSFSignature(data))
        XCTAssertEqual(DSFMetadataLocator.metadataPointer(in: data), 64)
        let offset = try XCTUnwrap(DSFMetadataLocator.id3TagOffset(in: data))
        XCTAssertEqual(offset, 64)
        XCTAssertEqual(ID3v2Reader.parse(data, at: offset)?.majorVersion, 3)
    }

    func testDSFLocatorRejectsInvalidLayouts() {
        var badSignature = Fixture.dsf(metadataAt: 28, id3: Data())
        badSignature[0] = 0x58
        XCTAssertNil(DSFMetadataLocator.id3TagOffset(in: badSignature))

        XCTAssertNil(DSFMetadataLocator.id3TagOffset(in: Fixture.dsf(metadataAt: 0, id3: Data())))

        var noID3 = Fixture.dsf(metadataAt: 28, id3: Data(repeating: 0x41, count: 32))
        noID3[28] = 0x41
        XCTAssertNil(DSFMetadataLocator.id3TagOffset(in: noID3))

        XCTAssertNil(DSFMetadataLocator.id3TagOffset(in: Data()))
    }

    // MARK: - 旧实现字段口径

    func testNumericFieldExtractionStaysOnOldPolicy() {
        let payload = Data([0] + Array("03/12".utf8))
        let text = ID3TextFrameDecoder.text(fromFramePayload: payload)
        XCTAssertEqual(text, "03/12")
        XCTAssertEqual(Int((text ?? "").components(separatedBy: "/").first ?? ""), 3)
        XCTAssertEqual(Int(String("1999-05-01".prefix(4))), 1999)
    }
}
