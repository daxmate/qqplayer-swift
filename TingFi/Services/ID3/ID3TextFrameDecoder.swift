//
//  ID3TextFrameDecoder.swift
//  TingFi
//
//  ID3v2 文本帧解码：编码字节 0x00-0x03（ISO-8859-1 / UTF-16 BOM / UTF-16BE / UTF-8）。
//  与旧实现一致：解码后去除控制字符与首尾空白；多值 NUL 分隔不拆分。
//

import Foundation

enum ID3TextFrameDecoder {
    /// 文本帧（T***）负载：首字节为编码，其余为文本。
    static func text(fromFramePayload payload: Data) -> String? {
        guard !payload.isEmpty else { return nil }
        let encoding = payload[0]
        return decode(payload.subdata(in: 1 ..< payload.count), encoding: encoding)
    }

    /// TXXX：编码 + 描述 + 终止符 + 值。
    static func txxx(fromFramePayload payload: Data) -> (description: String, value: String?)? {
        guard !payload.isEmpty else { return nil }
        let encoding = payload[0]
        let body = payload.subdata(in: 1 ..< payload.count)
        guard let terminator = terminatorRange(in: body, from: 0, encoding: encoding) else { return nil }

        let description = decode(body.subdata(in: 0 ..< terminator.index), encoding: encoding) ?? ""
        let valueStart = terminator.index + terminator.length
        let value = valueStart < body.count
            ? decode(body.subdata(in: valueStart ..< body.count), encoding: encoding)
            : ""
        return (description, value)
    }

    /// 按 ID3v2 编码字节解码并 trim。
    /// - Parameter latin1Fallback: 未知编码时是否再试 ISO-8859-1（歌词实现的历史行为）。
    static func decode(_ bytes: Data, encoding: UInt8, latin1Fallback: Bool = false) -> String? {
        let decoded: String?

        switch encoding {
        case 0:
            decoded = String(data: bytes, encoding: .isoLatin1)
        case 1:
            decoded = String(data: bytes, encoding: .utf16)
        case 2:
            decoded = String(data: bytes, encoding: .utf16BigEndian)
        case 3:
            decoded = String(data: bytes, encoding: .utf8)
        default:
            let utf8 = String(data: bytes, encoding: .utf8)
            decoded = latin1Fallback ? (utf8 ?? String(data: bytes, encoding: .isoLatin1)) : utf8
        }

        return decoded?.trimmingCharacters(in: .controlCharacters.union(.whitespacesAndNewlines))
    }

    /// 字符串终止符位置（编码 1/2 为双字节 0，其余单字节 0）。
    /// 双字节编码按 2 字节步进，与旧歌词实现一致。
    static func terminatorRange(in data: Data, from start: Int, encoding: UInt8) -> (index: Int, length: Int)? {
        guard start >= 0, start < data.count else { return nil }

        if encoding == 1 || encoding == 2 {
            var index = start
            while index + 1 < data.count {
                if data[index] == 0, data[index + 1] == 0 {
                    return (index, 2)
                }
                index += 2
            }
            return nil
        }

        var index = start
        while index < data.count {
            if data[index] == 0 {
                return (index, 1)
            }
            index += 1
        }
        return nil
    }
}
