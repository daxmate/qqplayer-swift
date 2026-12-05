//
//  ID3v2Reader.swift
//  TingFi
//
//  ID3v2 标签头 + 帧遍历的唯一实现。
//  只支持 v2.3（big-endian 帧长）/ v2.4（synchsafe 帧长）；与既有四处手写实现一致，
//  不处理 unsynchronisation、extended header、v2.2（这些输入维持「解析不出来」的现状）。
//

import Foundation

/// 解析后的 ID3v2 标签。
struct ID3v2Tag: Equatable, Sendable {
    let majorVersion: UInt8
    let revision: UInt8
    let flags: UInt8
    /// 标签体字节数（header 的 synchsafe size，不含 10 字节头）。
    let bodySize: Int
    /// 按出现顺序的帧；遇到零填充 / 越界帧即停止。
    let frames: [ID3v2Frame]
}

enum ID3v2Reader {
    static let headerSize = 10
    static let frameHeaderSize = 10

    /// 解析 data 中从 offset 开始的 ID3v2 标签。
    /// - 返回 nil：不足 10 字节、ID3 签名不符。
    /// - 帧遍历与旧实现一致：帧头必须在标签体内、帧长为 0 或越界即停止。
    static func parse(_ data: Data, at offset: Int = 0) -> ID3v2Tag? {
        guard offset >= 0, data.count - offset >= headerSize else { return nil }
        guard data[offset] == 0x49, data[offset + 1] == 0x44, data[offset + 2] == 0x33 else { return nil }

        let majorVersion = data[offset + 3]
        let revision = data[offset + 4]
        let flags = data[offset + 5]
        let bodySize = Int(synchsafeUInt32(data, at: offset + 6))

        var frames: [ID3v2Frame] = []
        var cursor = offset + headerSize
        let endOffset = min(data.count, offset + headerSize + bodySize)

        while cursor + frameHeaderSize <= endOffset {
            let frameOffset = cursor
            let idBytes = data[frameOffset ..< frameOffset + 4]

            // 全零帧头 = 零填充，停止（对齐旧歌词实现的 padding 判定）。
            guard !idBytes.allSatisfy({ $0 == 0 }) else { break }

            let frameId = String(data: idBytes, encoding: .ascii) ?? ""
            let frameSize = frameSizeInBytes(data, at: frameOffset + 4, majorVersion: majorVersion)
            let frameFlags = UInt16(data[frameOffset + 8]) << 8 | UInt16(data[frameOffset + 9])

            cursor += frameHeaderSize
            guard frameSize > 0, cursor + frameSize <= endOffset else { break }

            frames.append(ID3v2Frame(
                id: frameId,
                flags: frameFlags,
                payload: data.subdata(in: cursor ..< cursor + frameSize)
            ))
            cursor += frameSize
        }

        return ID3v2Tag(
            majorVersion: majorVersion,
            revision: revision,
            flags: flags,
            bodySize: bodySize,
            frames: frames
        )
    }

    /// v2.4 帧长是 synchsafe，v2.3（及更早）是 32 位 big-endian。
    private static func frameSizeInBytes(_ data: Data, at offset: Int, majorVersion: UInt8) -> Int {
        if majorVersion >= 4 {
            return Int(synchsafeUInt32(data, at: offset))
        }
        return Int(bigEndianUInt32(data, at: offset))
    }

    private static func synchsafeUInt32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset]) << 21 |
            UInt32(data[offset + 1]) << 14 |
            UInt32(data[offset + 2]) << 7 |
            UInt32(data[offset + 3])
    }

    private static func bigEndianUInt32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset]) << 24 |
            UInt32(data[offset + 1]) << 16 |
            UInt32(data[offset + 2]) << 8 |
            UInt32(data[offset + 3])
    }
}
