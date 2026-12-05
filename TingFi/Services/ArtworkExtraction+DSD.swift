//
//  ArtworkExtraction+DSD.swift
//  TingFi
//
//  DSD / DSF 内嵌封面提取 + ID3v2 帧解析（自 ArtworkExtraction.swift 拆出）。
//  同族：ArtworkExtraction.swift（入口分派 + MP3/FLAC/M4A 提取）、
//        ArtworkExtraction+OpusVorbis.swift（Opus/OGG 提取 + Vorbis comment / FLAC picture 解析）。
//

import AVFoundation
import Foundation
import SFBAudioEngine
#if os(iOS)
    import UIKit
#else
    import AppKit
#endif

extension ArtworkManager {
    // MARK: - DSD Artwork Extraction

    /// 分片：跨文件可见（原 private）
    nonisolated func extractDSDArtwork(from url: URL) async -> ArtworkImage? {
        do {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)

            // For DSF files, try ID3v2 APIC frame extraction first
            if url.pathExtension.lowercased() == "dsf" {
                if let artwork = extractDSFArtworkFromID3(data: data, filename: url.lastPathComponent) {
                    return artwork
                }
            }

            // Fallback to binary signature search for both DSF and DFF files
            AppLog.warn(.general, "⚠️ No ID3v2 artwork found, searching for binary signatures in: \(url.lastPathComponent)")

            // Image signatures to look for
            let jpegSignature = Data([0xFF, 0xD8, 0xFF])
            let pngSignature = Data([0x89, 0x50, 0x4E, 0x47])

            // Search for embedded images in DSD files
            let searchRange = 0 ..< min(data.count, 2097152) // Search first 2MB

            // Look for JPEG images
            if let jpegRange = data.range(of: jpegSignature, in: searchRange) {
                let startOffset = jpegRange.lowerBound

                // Look for JPEG end marker (FF D9)
                let jpegEndSignature = Data([0xFF, 0xD9])
                if let endRange = data.range(of: jpegEndSignature, in: startOffset ..< min(data.count, startOffset + 1048576)) {
                    let endOffset = endRange.upperBound
                    let imageData = data.subdata(in: startOffset ..< endOffset)

                    if let image = ArtworkImage(data: imageData) {
                        AppLog.info(.general, "🎨 Extracted JPEG artwork from DSD file (binary search): \(url.lastPathComponent)")
                        return image
                    }
                }
            }

            // Look for PNG images
            if let pngRange = data.range(of: pngSignature, in: searchRange) {
                let startOffset = pngRange.lowerBound

                // PNG files end with IEND chunk (49 45 4E 44)
                let pngEndSignature = Data([0x49, 0x45, 0x4E, 0x44])
                if let endRange = data.range(of: pngEndSignature, in: startOffset ..< min(data.count, startOffset + 1048576)) {
                    let endOffset = endRange.upperBound + 4 // Include CRC after IEND
                    let imageData = data.subdata(in: startOffset ..< min(endOffset, data.count))

                    if let image = ArtworkImage(data: imageData) {
                        AppLog.info(.general, "🎨 Extracted PNG artwork from DSD file (binary search): \(url.lastPathComponent)")
                        return image
                    }
                }
            }

            AppLog.warn(.general, "⚠️ No artwork found in DSD file: \(url.lastPathComponent)")
            return nil
        } catch {
            AppLog.error(.general, "❌ DSD artwork extraction failed: \(error)")
            return nil
        }
    }
    // Extract artwork from DSF file using ID3v2 APIC frames
    private nonisolated func extractDSFArtworkFromID3(data: Data, filename: String) -> ArtworkImage? {
        guard DSFMetadataLocator.hasDSFSignature(data) else {
            AppLog.warn(.general, "⚠️ Invalid DSF signature in: \(filename)")
            return nil
        }

        guard let pointer = DSFMetadataLocator.metadataPointer(in: data),
              pointer > 0, pointer < UInt64(data.count) else {
            AppLog.warn(.general, "⚠️ No metadata pointer in DSF file: \(filename)")
            return nil
        }

        guard let metadataOffset = DSFMetadataLocator.id3TagOffset(in: data) else {
            AppLog.warn(.general, "⚠️ No ID3v2 tag found at metadata pointer in: \(filename)")
            return nil
        }

        AppLog.info(.general, "🏷️ Found ID3v2 tag in DSF file: \(filename)")

        let id3Data = data.subdata(in: metadataOffset ..< data.count)
        guard let tag = ID3v2Reader.parse(id3Data) else { return nil }

        for imageData in ID3ArtworkExtractor.apicImageDataCandidates(from: tag.frames) {
            if let image = ArtworkImage(data: imageData) {
                AppLog.info(.general, "✅ Successfully extracted artwork from ID3v2 APIC frame: \(filename)")
                return image
            }
            AppLog.warn(.general, "⚠️ Could not create ArtworkImage from APIC data in: \(filename)")
        }

        AppLog.warn(.general, "⚠️ No APIC frame found in ID3v2 tag: \(filename)")
        return nil
    }
}
