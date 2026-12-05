//
//  ID3LyricsExtractor.swift
//  TingFi
//
//  ID3v2 内嵌歌词提取的唯一实现：USLT（非同步）/ SYLT（同步 -> LRC 文本）。
//

import Foundation

enum ID3LyricsExtractor {
    /// 按帧出现顺序返回歌词候选（调用方自行决定「可用性」与取第几条）。
    static func lyricsCandidates(from frames: [ID3v2Frame]) -> [String] {
        var candidates: [String] = []

        for frame in frames {
            switch frame.id {
            case "USLT":
                if let lyrics = unsyncedLyrics(fromFramePayload: frame.payload) {
                    candidates.append(lyrics)
                }
            case "SYLT":
                if let lyrics = syncedLyrics(fromFramePayload: frame.payload) {
                    candidates.append(lyrics)
                }
            default:
                break
            }
        }

        return candidates
    }

    /// USLT：[编码][语言 3 字节][描述][终止符][歌词]。
    static func unsyncedLyrics(fromFramePayload payload: Data) -> String? {
        guard payload.count > 4 else { return nil }

        let encoding = payload[0]
        guard let descriptor = ID3TextFrameDecoder.terminatorRange(in: payload, from: 4, encoding: encoding) else {
            return nil
        }

        let lyricsStart = descriptor.index + descriptor.length
        guard lyricsStart < payload.count else { return nil }

        return ID3TextFrameDecoder.decode(
            payload.subdata(in: lyricsStart ..< payload.count),
            encoding: encoding,
            latin1Fallback: true
        )
    }

    /// SYLT：[编码][语言 3][时间戳格式][内容类型][描述][终止符][文本][终止符][时间戳 4 字节]...
    /// 只接受毫秒时间戳（格式 2），输出 LRC 行；无有效行返回 nil。
    static func syncedLyrics(fromFramePayload payload: Data) -> String? {
        guard payload.count > 6 else { return nil }

        let encoding = payload[0]
        guard payload[4] == 2 else { return nil }

        var cursor = 6
        guard let descriptor = ID3TextFrameDecoder.terminatorRange(in: payload, from: cursor, encoding: encoding) else {
            return nil
        }
        cursor = descriptor.index + descriptor.length

        var lrcLines: [String] = []

        while cursor < payload.count {
            guard let textEnd = ID3TextFrameDecoder.terminatorRange(in: payload, from: cursor, encoding: encoding) else {
                break
            }

            let textData = payload.subdata(in: cursor ..< textEnd.index)
            cursor = textEnd.index + textEnd.length

            guard cursor + 4 <= payload.count else { break }
            let timestampMs = bigEndianUInt32(payload, at: cursor)
            cursor += 4

            guard let text = ID3TextFrameDecoder.decode(
                textData,
                encoding: encoding,
                latin1Fallback: true
            ), !text.isEmpty else {
                continue
            }

            let timestamp = Double(timestampMs) / 1000.0
            let minutes = Int(timestamp / 60)
            let seconds = Int(timestamp.truncatingRemainder(dividingBy: 60))
            let centiseconds = Int((timestamp - floor(timestamp)) * 100)
            lrcLines.append(String(format: "[%02d:%02d.%02d]%@", minutes, seconds, centiseconds, text))
        }

        return lrcLines.isEmpty ? nil : lrcLines.joined(separator: "\n")
    }

    private static func bigEndianUInt32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset]) << 24 |
            UInt32(data[offset + 1]) << 16 |
            UInt32(data[offset + 2]) << 8 |
            UInt32(data[offset + 3])
    }
}
