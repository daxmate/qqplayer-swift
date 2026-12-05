//
//  AudioMetadataParser+DSD.swift
//  TingFi
//
//  DSD 解析域：DSF 头/ID3v2 标签解析、文本帧解码、little-endian 读取辅助
//

import Foundation

extension AudioMetadataParser {
    // Parse DSD metadata with proper ID3v2 tag extraction from DSF files
    static func parseDSDBasicMetadata(_ url: URL) async throws -> AudioMetadata {
        AppLog.info(.general, "📖 Reading DSD metadata with ID3v2 extraction for: \(url.lastPathComponent)")

        var title: String?
        var artist: String?
        var album: String?
        var albumArtist: String?
        var trackNumber: Int?
        var discNumber: Int?
        var year: Int?
        var hasEmbeddedArt = false
        var sampleRate = 0
        var channels = 0
        let bitDepth = 1  // DSD is always 1-bit

        // Try to extract metadata from DSF file
        if url.pathExtension.lowercased() == "dsf" {
            do {
                let metadata = try await extractDSFMetadata(from: url)
                title = metadata.title
                artist = metadata.artist
                album = metadata.album
                albumArtist = metadata.albumArtist
                trackNumber = metadata.trackNumber
                discNumber = metadata.discNumber
                year = metadata.year
                hasEmbeddedArt = metadata.hasEmbeddedArt
                sampleRate = metadata.sampleRate
                channels = metadata.channels
                AppLog.info(.general, "✅ Successfully extracted DSF metadata for: \(url.lastPathComponent)")
            } catch {
                AppLog.warn(.general, "⚠️ Failed to extract DSF metadata, falling back to filename parsing: \(error)")
            }
        }

        // Fallback to filename parsing if metadata extraction failed
        if title == nil {
            let filename = url.deletingPathExtension().lastPathComponent
            title = filename

            // Try to parse "Artist - Title" format
            let components = filename.components(separatedBy: " - ")
            if components.count >= 2 {
                artist = components[0].trimmingCharacters(in: .whitespaces)
                title = components.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces)
            }
        }

        // Check for embedded artwork if not already determined
        if !hasEmbeddedArt {
            hasEmbeddedArt = await checkForEmbeddedArtwork(url: url)
        }

        AppLog.info(.general, "🎵 DSD metadata for \(url.lastPathComponent):"
            + "\n   Title: \(title ?? "Unknown")"
            + "\n   Artist: \(artist ?? "Unknown")"
            + "\n   Album: \(album ?? "Unknown")"
            + "\n   Track: \(trackNumber?.description ?? "Unknown")"
            + "\n   Sample Rate: \(sampleRate > 0 ? "\(sampleRate) Hz" : "Unknown")"
            + "\n   Channels: \(channels > 0 ? "\(channels)" : "Unknown")"
            + "\n   Has Artwork: \(hasEmbeddedArt)")

        return AudioMetadata(
            title: title,
            artist: artist,
            album: album,
            albumArtist: albumArtist,
            genre: nil,
            trackNumber: trackNumber,
            discNumber: discNumber,
            year: year,
            durationMs: 0,  // Duration will be calculated during playback
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            channels: channels,
            replaygainTrackGain: nil,
            replaygainAlbumGain: nil,
            replaygainTrackPeak: nil,
            replaygainAlbumPeak: nil,
            hasEmbeddedArt: hasEmbeddedArt
        )
    }

    // Extract metadata from DSF file using DSF format specification and ID3v2 tags
    private static func extractDSFMetadata(from url: URL) async throws -> (title: String?, artist: String?, album: String?, albumArtist: String?, trackNumber: Int?, discNumber: Int?, year: Int?, hasEmbeddedArt: Bool, sampleRate: Int, channels: Int) {
        // Add memory safety check - avoid large file loading during startup if low memory
        let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        if fileSize > 50_000_000 { // Skip files larger than 50MB to prevent memory pressure
            AppLog.warn(.general, "⚠️ Skipping large DSF file during startup: \(url.lastPathComponent) (\(fileSize) bytes)")
            return (nil, nil, nil, nil, nil, nil, nil, false, 0, 0)
        }

        let data = try Data(contentsOf: url, options: .mappedIfSafe)

        // Validate DSF signature: 'D', 'S', 'D', ' ' (includes 1 space)
        guard data.count >= 28,
              data[0] == 0x44, data[1] == 0x53, data[2] == 0x44, data[3] == 0x20 else {
            throw AudioParseError.unsupportedFormat
        }

        // Read DSF header (little-endian)；字节读取统一走 DSFMetadataLocator
        let chunkSize = DSFMetadataLocator.readLittleEndianUInt64(data, at: 4)
        let totalFileSize = DSFMetadataLocator.readLittleEndianUInt64(data, at: 12)
        let metadataPointer = DSFMetadataLocator.metadataPointer(in: data) ?? 0

        AppLog.info(.general, "📊 DSF Header Analysis for \(url.lastPathComponent):"
            + "\n   Chunk Size: \(chunkSize)"
            + "\n   Total File Size: \(totalFileSize)"
            + "\n   Metadata Pointer: \(metadataPointer)")

        // Parse format chunk to get sample rate and channels
        var sampleRate = 0
        var channels = 0

        // Look for fmt chunk after DSD chunk (at offset 28)
        if data.count >= 52 &&
            data[28] == 0x66 && data[29] == 0x6D && data[30] == 0x74 && data[31] == 0x20 { // "fmt "

            let fmtChunkSize = DSFMetadataLocator.readLittleEndianUInt64(data, at: 32)

            if fmtChunkSize >= 52 {
                let formatVersion = DSFMetadataLocator.readLittleEndianUInt32(data, at: 40)
                let formatId = DSFMetadataLocator.readLittleEndianUInt32(data, at: 44)
                let channelType = DSFMetadataLocator.readLittleEndianUInt32(data, at: 48)
                let channelNum = DSFMetadataLocator.readLittleEndianUInt32(data, at: 52)
                let sampleFrequency = DSFMetadataLocator.readLittleEndianUInt32(data, at: 56)

                sampleRate = Int(sampleFrequency)
                channels = Int(channelNum)

                AppLog.info(.general, "   Format Version: \(formatVersion)"
                    + "\n   Format ID: \(formatId)"
                    + "\n   Channel Type: \(channelType)"
                    + "\n   Channels: \(channels)"
                    + "\n   Sample Rate: \(sampleRate) Hz")
            }
        }

        // Parse ID3v2 metadata if metadata pointer is valid
        var title: String?
        var artist: String?
        var album: String?
        var albumArtist: String?
        var trackNumber: Int?
        var discNumber: Int?
        var year: Int?
        var hasEmbeddedArt = false

        if let metadataOffset = DSFMetadataLocator.id3TagOffset(in: data) {
            AppLog.info(.general, "🏷️ Found ID3v2 tag at offset \(metadataOffset)")

            let id3Data = data.subdata(in: metadataOffset ..< data.count)
            if let tag = ID3v2Reader.parse(id3Data) {
                AppLog.info(.general, "🏷️ ID3v2.\(tag.majorVersion).\(tag.revision) tag, size: \(tag.bodySize) bytes, flags: 0x\(String(tag.flags, radix: 16))")

                // 字段选择策略与旧实现逐字一致：同一帧多次出现时后者覆盖前者
                for frame in tag.frames {
                    switch frame.id {
                    case "TIT2":
                        title = ID3TextFrameDecoder.text(fromFramePayload: frame.payload)
                    case "TPE1":
                        artist = ID3TextFrameDecoder.text(fromFramePayload: frame.payload)
                    case "TALB":
                        album = ID3TextFrameDecoder.text(fromFramePayload: frame.payload)
                    case "TPE2":
                        albumArtist = ID3TextFrameDecoder.text(fromFramePayload: frame.payload)
                    case "TRCK":
                        if let trackString = ID3TextFrameDecoder.text(fromFramePayload: frame.payload) {
                            trackNumber = Int(trackString.components(separatedBy: "/").first ?? "")
                        }
                    case "TPOS":
                        if let discString = ID3TextFrameDecoder.text(fromFramePayload: frame.payload) {
                            discNumber = Int(discString.components(separatedBy: "/").first ?? "")
                        }
                    case "TYER", "TDRC":
                        if let yearString = ID3TextFrameDecoder.text(fromFramePayload: frame.payload) {
                            year = Int(String(yearString.prefix(4)))
                        }
                    case "APIC":
                        hasEmbeddedArt = true
                        AppLog.info(.general, "🎨 Found embedded artwork in ID3v2 tag")
                    default:
                        break
                    }
                }

                AppLog.info(.general, "🎵 Parsed ID3v2 metadata:"
                    + "\n   Title: \(title ?? "nil")"
                    + "\n   Artist: \(artist ?? "nil")"
                    + "\n   Album: \(album ?? "nil")"
                    + "\n   Album Artist: \(albumArtist ?? "nil")"
                    + "\n   Track: \(trackNumber?.description ?? "nil")"
                    + "\n   Year: \(year?.description ?? "nil")"
                    + "\n   Has Artwork: \(hasEmbeddedArt)")
            }
        }

        return (
            title: title,
            artist: artist,
            album: album,
            albumArtist: albumArtist,
            trackNumber: trackNumber,
            discNumber: discNumber,
            year: year,
            hasEmbeddedArt: hasEmbeddedArt,
            sampleRate: sampleRate,
            channels: channels
        )
    }
}
