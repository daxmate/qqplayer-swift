//
//  ID3ArtworkExtractor.swift
//  TingFi
//
//  ID3v2 APIC 封面提取的唯一实现：返回原始图片 Data（平台图片类型由调用方转换）。
//

import Foundation

enum ID3ArtworkExtractor {
    /// 按出现顺序返回可尝试解码的 APIC 图片数据。
    /// 遇到结构损坏的 APIC 帧即停止（与旧实现的外层 break 一致）。
    static func apicImageDataCandidates(from frames: [ID3v2Frame]) -> [Data] {
        var candidates: [Data] = []

        for frame in frames where frame.id == "APIC" {
            guard let imageData = apicImageData(fromFramePayload: frame.payload) else { break }
            candidates.append(imageData)
        }

        return candidates
    }

    /// APIC 负载：[编码][MIME][图片类型][描述终止符][图片数据]。
    /// 描述终止符按编码取单/双字节 0；结构不完整时返回 nil。
    static func apicImageData(fromFramePayload payload: Data) -> Data? {
        guard !payload.isEmpty else { return nil }

        let encoding = payload[0]
        var cursor = 1 // 跳过编码字节

        // 跳过 MIME（单字节 0 结尾）
        while cursor < payload.count, payload[cursor] != 0 {
            cursor += 1
        }
        cursor += 1

        // 跳过图片类型
        cursor += 1

        // 跳过描述（编码 1/2 为双字节 0 结尾）
        if encoding == 1 || encoding == 2 {
            while cursor < payload.count - 1, !(payload[cursor] == 0 && payload[cursor + 1] == 0) {
                cursor += 1
            }
            cursor += 2
        } else {
            while cursor < payload.count, payload[cursor] != 0 {
                cursor += 1
            }
            cursor += 1
        }

        guard cursor < payload.count else { return nil }
        return payload.subdata(in: cursor ..< payload.count)
    }
}
