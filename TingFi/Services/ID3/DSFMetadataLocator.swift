//
//  DSFMetadataLocator.swift
//  TingFi
//
//  DSF 容器里 ID3v2 标签的定位唯一实现：
//  'DSD ' 签名 -> offset 20 的 metadataPointer（little-endian）-> 指针处 'ID3' 校验。
//

import Foundation

enum DSFMetadataLocator {
    /// DSF 头至少 28 字节（'DSD ' + chunk size + file size + metadata pointer）。
    static let minimumHeaderSize = 28
    /// ID3v2 头长度。
    static let id3HeaderSize = 10

    /// 返回 ID3v2 标签在 DSF 数据中的起始偏移；签名/指针/ID3 签名任一不符返回 nil。
    static func id3TagOffset(in data: Data) -> Int? {
        guard let pointer = metadataPointer(in: data) else { return nil }
        guard pointer > 0, pointer < UInt64(data.count) else { return nil }

        let offset = Int(pointer)
        guard data.count - offset >= id3HeaderSize,
              data[offset] == 0x49, data[offset + 1] == 0x44, data[offset + 2] == 0x33 else {
            return nil
        }

        return offset
    }

    /// DSF 头里的 metadataPointer（little-endian UInt64，offset 20）；非 DSF 返回 nil。
    static func metadataPointer(in data: Data) -> UInt64? {
        guard hasDSFSignature(data) else { return nil }
        return readLittleEndianUInt64(data, at: 20)
    }

    /// 'D', 'S', 'D', ' ' 签名校验。
    static func hasDSFSignature(_ data: Data) -> Bool {
        data.count >= minimumHeaderSize
            && data[0] == 0x44 && data[1] == 0x53 && data[2] == 0x44 && data[3] == 0x20
    }

    /// little-endian 读取；越界返回 0（与旧实现一致）。
    static func readLittleEndianUInt64(_ data: Data, at offset: Int) -> UInt64 {
        guard offset >= 0, data.count - offset >= 8 else { return 0 }

        return UInt64(data[offset]) |
            UInt64(data[offset + 1]) << 8 |
            UInt64(data[offset + 2]) << 16 |
            UInt64(data[offset + 3]) << 24 |
            UInt64(data[offset + 4]) << 32 |
            UInt64(data[offset + 5]) << 40 |
            UInt64(data[offset + 6]) << 48 |
            UInt64(data[offset + 7]) << 56
    }

    /// little-endian 读取 UInt32；越界返回 0。
    static func readLittleEndianUInt32(_ data: Data, at offset: Int) -> UInt32 {
        guard offset >= 0, data.count - offset >= 4 else { return 0 }

        return UInt32(data[offset]) |
            UInt32(data[offset + 1]) << 8 |
            UInt32(data[offset + 2]) << 16 |
            UInt32(data[offset + 3]) << 24
    }
}
