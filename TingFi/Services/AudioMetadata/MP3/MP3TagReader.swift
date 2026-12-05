//
//  MP3TagReader.swift
//  TingFi
//
//  MP3 标签两轮读取的编排：common metadata → 扩展 ID3/MP4 标签。
//  CancellationError 必须向上抛（审计要求：取消的解析必须停，不能被通用
//  catch 吞掉继续跑）；其它元数据加载失败只记日志并保留已读出的字段。
//

import AVFoundation
import Foundation

extension AudioMetadataParser {
    static func readMP3Tags(from asset: AVURLAsset) async throws -> MP3TagFields {
        var fields = MP3TagFields()
        do {
            let commonMetadata = try await asset.load(.commonMetadata)
            let allMetadata = try await asset.load(.metadata)

            try await readMP3CommonMetadata(commonMetadata, into: &fields)
            try await readMP3ExtendedMetadata(allMetadata, into: &fields)
        } catch is CancellationError {
            // Propagate cancellation instead of swallowing it in the generic
            // metadata-failure handler below (audit: cancelled parses must
            // stop, not keep going)
            throw CancellationError()
        } catch {
            AppLog.error(.general, "Failed to load asset metadata: \(error)")
        }
        return fields
    }
}
