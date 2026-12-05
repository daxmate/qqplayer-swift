//  PlayerEngine+NowPlaying+ArtworkID3.swift
//  TingFi
//
//  ID3v2 / DSF cover-art extraction for PlayerEngine (iOS): SFBAudioEngine probe,
//  DSF metadata-pointer walk and APIC frame parsing.
//
//  2026-09-21 从 PlayerEngine+NowPlaying.swift 原样搬出（纯搬家，无逻辑变更）。
#if os(iOS)
    import Foundation
    import MediaPlayer
    import SFBAudioEngine
    import UIKit
    extension PlayerEngine {
        /// 分片：跨文件可见（原 private）
        nonisolated func loadArtworkFromSFBAudioEngine(url: URL) -> MPMediaItemArtwork? {
            do {
                // Try to use SFBAudioEngine to extract artwork
                let audioFile = try SFBAudioEngine.AudioFile(readingPropertiesAndMetadataFrom: url)
                let metadata = audioFile.metadata

                // SFBAudioEngine AudioMetadata doesn't expose raw artwork data directly
                // The current SFBAudioEngine API doesn't provide easy access to embedded artwork
                // We'll need to use the direct file parsing method instead
                AppLog.info(.general, "🔍 SFBAudioEngine metadata available but artwork extraction not directly supported")
                AppLog.info(.general, "🔍 Metadata - Title: \(metadata.title ?? "nil"), Artist: \(metadata.artist ?? "nil")")

                return nil
            } catch {
                AppLog.warn(.general, "⚠️ SFBAudioEngine artwork extraction failed: \(error)")
                return nil
            }
        }
        // Extract artwork from DSF file using ID3v2 APIC frames
        /// 分片：跨文件可见（原 private）
        nonisolated func extractDSFArtworkFromID3(data: Data, filename: String) -> UIImage? {
            guard DSFMetadataLocator.hasDSFSignature(data) else {
                AppLog.warn(.general, "⚠️ Invalid DSF signature in: \(filename)")
                return nil
            }

            guard let metadataOffset = DSFMetadataLocator.id3TagOffset(in: data) else {
                AppLog.warn(.general, "⚠️ No ID3v2 tag found at metadata pointer in: \(filename)")
                return nil
            }

            AppLog.info(.general, "🏷️ Found ID3v2 tag in DSF file: \(filename)")

            let id3Data = data.subdata(in: metadataOffset ..< data.count)
            guard let tag = ID3v2Reader.parse(id3Data) else { return nil }

            AppLog.info(.general, "🏷️ Searching for APIC frame in ID3v2.\(tag.majorVersion) tag, size: \(tag.bodySize) bytes")

            for imageData in ID3ArtworkExtractor.apicImageDataCandidates(from: tag.frames) {
                if let image = UIImage(data: imageData) {
                    AppLog.info(.general, "✅ Successfully extracted artwork from ID3v2 APIC frame: \(filename)")
                    return image
                }
                AppLog.warn(.general, "⚠️ Could not create UIImage from APIC data in: \(filename)")
            }

            AppLog.warn(.general, "⚠️ No APIC frame found in ID3v2 tag: \(filename)")
            return nil
        }
    }
#endif
