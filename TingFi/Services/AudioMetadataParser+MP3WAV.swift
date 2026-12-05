//
//  AudioMetadataParser+MP3WAV.swift
//  TingFi
//
//  MP3/WAV 解析域（AVFoundation）：MP3 入口编排（标签读取/格式/文件名回落
//  已拆到 Services/AudioMetadata/MP3/），以及 WAV 的 AVAudioFile 格式与标签读取。
//  本文件保留 track/disc 编号解析等 MP3/WAV 共用小工具。
//

import AVFoundation
import Foundation

extension AudioMetadataParser {
    private static func parseSlashSeparatedNumber(_ value: String) -> Int? {
        let firstPart = value.components(separatedBy: "/").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? value
        return Int(firstPart)
    }

    // MP4 trkn/disk atoms usually store values as big-endian UInt16 pairs.
    private static func parseMP4TrackOrDiscData(_ data: Data) -> Int? {
        let bytes = [UInt8](data)

        if bytes.count >= 4 {
            let valueAtOffset2 = (Int(bytes[2]) << 8) | Int(bytes[3])
            if valueAtOffset2 > 0 {
                return valueAtOffset2
            }
        }

        if bytes.count >= 2 {
            let valueAtOffset0 = (Int(bytes[0]) << 8) | Int(bytes[1])
            if valueAtOffset0 > 0 {
                return valueAtOffset0
            }
        }

        return nil
    }

    /// Genre 判定 + 取值（AVFoundation 域）：ID3 TCON（identifier "id3/TCON"）
    /// 或 iTunes/MP4 ©gen（"itsk/%A9gen"，keySpace .iTunes 的 key 常以数值 4CC
    /// 返回，不能按 key 字符串匹配——8-29 经验：显式按 identifier 拉）。
    /// 非 genre 项直接返回 nil，不触发异步加载。
    static func genreString(from item: AVMetadataItem) async -> String? {
        let identifier = item.identifier?.rawValue.lowercased()
        let isGenreItem = identifier == "id3/tcon" ||
            identifier == "itsk/%a9gen" ||
            identifier == "itsk/©gen"
        guard isGenreItem else { return nil }
        return Self.normalizedGenre(try? await item.load(.stringValue))
    }

    static func extractTrackOrDiscNumber(from metadata: AVMetadataItem) async -> Int? {
        if let stringValue = try? await metadata.load(.stringValue),
           let parsed = parseSlashSeparatedNumber(stringValue) {
            return parsed
        }

        if let numberValue = try? await metadata.load(.numberValue) {
            let value = numberValue.intValue
            if value > 0 {
                return value
            }
        }

        if let dataValue = try? await metadata.load(.dataValue),
           let parsed = parseMP4TrackOrDiscData(dataValue) {
            return parsed
        }

        return nil
    }

    static func parseMp3MetadataSync(from url: URL) async throws -> AudioMetadata {
        AppLog.info(.general, "📖 Reading MP3 metadata for: \(url.lastPathComponent)")

        let asset = try await loadMP3Asset(from: url)
        var fields = try await readMP3Tags(from: asset)
        let format = await readMP3FormatInfo(url: url, asset: asset)
        applyMP3FilenameFallback(to: &fields, url: url)

        AppLog.info(.general, "🎵 Final MP3 metadata for \(url.lastPathComponent):"
            + "\n   Title: \(fields.title ?? "nil")"
            + "\n   Artist: \(fields.artist ?? "nil")"
            + "\n   Album: \(fields.album ?? "nil")"
            + "\n   Album Artist: \(fields.albumArtist ?? "nil")"
            + "\n   Genre: \(fields.genre ?? "nil")")

        return AudioMetadata(
            title: fields.title,
            artist: fields.artist,
            album: fields.album,
            albumArtist: fields.albumArtist,
            genre: fields.genre,
            trackNumber: fields.trackNumber,
            discNumber: fields.discNumber,
            year: fields.year,
            durationMs: format.durationMs,
            sampleRate: format.sampleRate,
            bitDepth: nil, // MP3 is lossy, bit depth doesn't apply
            channels: format.channels,
            replaygainTrackGain: nil,
            replaygainAlbumGain: nil,
            replaygainTrackPeak: nil,
            replaygainAlbumPeak: nil,
            hasEmbeddedArt: fields.hasEmbeddedArt
        )
    }

    static func parseWavMetadataSync(from url: URL) async throws -> AudioMetadata {
        AppLog.info(.general, "📖 Reading WAV metadata for: \(url.lastPathComponent)")

        // For WAV files, use AVAudioFile to get format info and try AVAsset for metadata
        var sampleRate: Int?
        var channels: Int?
        var bitDepth: Int?
        var durationMs: Int?
        var title: String?
        var artist: String?
        var album: String?
        var genre: String?
        let albumArtist: String? = nil
        let trackNumber: Int? = nil
        let discNumber: Int? = nil
        var year: Int?
        var hasEmbeddedArt = false

        // Get audio format info
        do {
            let audioFile = try AVAudioFile(forReading: url)
            let format = audioFile.processingFormat

            sampleRate = Int(format.sampleRate)
            channels = Int(format.channelCount)

            // Calculate duration
            let totalFrames = audioFile.length
            durationMs = Int((Double(totalFrames) / format.sampleRate) * 1000)

            // Try to get bit depth from format settings
            if let settings = audioFile.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int {
                bitDepth = settings
            }
        } catch {
            AppLog.warn(.general, "⚠️ Failed to read WAV audio format: \(error)")
        }

        // Try to get metadata from AVAsset (some WAV files may have ID3 tags or other metadata)
        do {
            let asset = AVURLAsset(url: url)
            let commonMetadata = try await asset.load(.commonMetadata)

            for item in commonMetadata {
                switch item.commonKey {
                case .commonKeyTitle:
                    title = try? await item.load(.stringValue)
                case .commonKeyArtist:
                    artist = try? await item.load(.stringValue)
                case .commonKeyAlbumName:
                    album = try? await item.load(.stringValue)
                case .commonKeyCreationDate:
                    if let dateString = try? await item.load(.stringValue) {
                        year = Int(String(dateString.prefix(4)))
                    }
                case .commonKeyArtwork:
                    hasEmbeddedArt = true
                default:
                    break
                }
            }

            // Genre has no commonKey (same as TYER/TDRC) - scan all metadata
            // for the ID3 TCON frame / iTunes ©gen atom explicitly.
            if genre == nil {
                let allMetadata = try await asset.load(.metadata)
                for item in allMetadata {
                    guard genre == nil else { break }
                    if let genreValue = await Self.genreString(from: item) {
                        genre = genreValue
                    }
                }
            }
        } catch {
            AppLog.warn(.general, "⚠️ Failed to read WAV metadata: \(error)")
        }

        // Fallback to filename parsing if no metadata found
        if title == nil {
            let fileName = url.deletingPathExtension().lastPathComponent
            let components = fileName.components(separatedBy: " - ")

            if components.count >= 2 {
                artist = artist ?? components[0].trimmingCharacters(in: .whitespaces)
                title = components[1].trimmingCharacters(in: .whitespaces)
            } else {
                title = fileName
            }
        }

        // Default values for WAV
        sampleRate = sampleRate ?? 44100
        channels = channels ?? 2
        bitDepth = bitDepth ?? 16

        AppLog.info(.general, "🎵 Final WAV metadata for \(url.lastPathComponent):"
            + "\n   Title: \(title ?? "nil")"
            + "\n   Artist: \(artist ?? "nil")"
            + "\n   Sample Rate: \(sampleRate ?? 0) Hz"
            + "\n   Channels: \(channels ?? 0)"
            + "\n   Bit Depth: \(bitDepth ?? 0)")

        return AudioMetadata(
            title: title,
            artist: artist,
            album: album,
            albumArtist: albumArtist,
            genre: genre,
            trackNumber: trackNumber,
            discNumber: discNumber,
            year: year,
            durationMs: durationMs,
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

}
