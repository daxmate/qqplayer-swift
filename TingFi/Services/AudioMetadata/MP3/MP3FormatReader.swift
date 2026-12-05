//
//  MP3FormatReader.swift
//  TingFi
//
//  MP3 实际音频格式：优先 AVAudioFile 的精确帧数/采样率，失败时回落到
//  AVAsset 的 duration，并用 44.1kHz/立体声兜底。
//

import AVFoundation
import Foundation

extension AudioMetadataParser {
    static func readMP3FormatInfo(
        url: URL,
        asset: AVURLAsset
    ) async -> (sampleRate: Int, channels: Int, durationMs: Int?) {
        var sampleRate: Int?
        var channels: Int?
        var durationMs: Int?

        // Use AVAudioFile to get precise format info
        do {
            let audioFile = try AVAudioFile(forReading: url)
            let format = audioFile.processingFormat

            sampleRate = Int(format.sampleRate)
            channels = Int(format.channelCount)

            // Calculate precise duration
            let totalFrames = audioFile.length
            durationMs = Int((Double(totalFrames) / format.sampleRate) * 1000)
        } catch {
            // Fallback to AVAsset for duration if AVAudioFile fails
            do {
                let duration = try await asset.load(.duration)
                if duration.isValid && !duration.isIndefinite {
                    durationMs = Int(CMTimeGetSeconds(duration) * 1000)
                }
            } catch {
                AppLog.error(.general, "Failed to load duration: \(error)")
            }

            // Use reasonable defaults for format if we can't determine
            sampleRate = sampleRate ?? 44100
            channels = channels ?? 2
        }

        return (sampleRate ?? 44100, channels ?? 2, durationMs)
    }
}
