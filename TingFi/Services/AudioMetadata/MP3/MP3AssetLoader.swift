//
//  MP3AssetLoader.swift
//  TingFi
//
//  MP3 读取入口的 asset 建立：NSFileCoordinator 下创建 AVURLAsset
//  （iCloud 未下载文件也能走同一路径）。
//

import AVFoundation
import Foundation

extension AudioMetadataParser {
    static func loadMP3Asset(from url: URL) async throws -> AVURLAsset {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                var error: NSError?
                let coordinator = NSFileCoordinator()

                coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { readingURL in
                    // Create fresh URL to avoid stale metadata
                    let freshURL = URL(fileURLWithPath: readingURL.path)
                    AppLog.info(.general, "🔄 Using NSFileCoordinator for MP3: \(freshURL.lastPathComponent)")

                    // Check if file actually exists at path
                    guard FileManager.default.fileExists(atPath: freshURL.path) else {
                        continuation.resume(throwing: AudioParseError.fileNotReadable)
                        return
                    }

                    let asset = AVURLAsset(url: freshURL)
                    AppLog.info(.general, "✅ MP3 AVURLAsset created successfully via NSFileCoordinator")
                    continuation.resume(returning: asset)
                }

                if let error = error {
                    AppLog.error(.general, "❌ NSFileCoordinator error for MP3: \(error)")
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
