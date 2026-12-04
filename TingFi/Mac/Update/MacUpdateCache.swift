//  ⚠️ 2026-12-04 起更新入口由 Sparkle 接管（见 SparkleUpdater.swift），本文件保留待真机验证后移除。
//
//  MacUpdateCache.swift
//  TingFi
//  TingFiMac target only.
//
//  更新包缓存目录（任务包 4.3 固定路径）：
//    ~/Library/Caches/com.daxmate.qqplayer.mac/Updates/
//

import Foundation

enum MacUpdateCache {
    static let folderName = "com.daxmate.qqplayer.mac"
    static let subfolderName = "Updates"

    static func directory(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base
            .appendingPathComponent(folderName, isDirectory: true)
            .appendingPathComponent(subfolderName, isDirectory: true)
    }

    static func fileURL(
        version: UpdateVersion,
        architecture: UpdateArchitecture,
        fileManager: FileManager = .default
    ) -> URL {
        let name = "TingFi-" + version.displayString + "-" + architecture.rawValue + ".dmg"
        return directory(fileManager: fileManager).appendingPathComponent(name)
    }

    /// 检查时清理 7 天前的 dmg（任务包 4.3）。
    static func removeExpiredDownloads(
        olderThan interval: TimeInterval = 7 * 24 * 60 * 60,
        now: Date = Date(),
        fileManager: FileManager = .default
    ) {
        let folder = directory(fileManager: fileManager)
        guard let items = try? fileManager.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        for item in items where item.pathExtension.lowercased() == "dmg" {
            guard let values = try? item.resourceValues(forKeys: [.contentModificationDateKey]),
                  let modified = values.contentModificationDate,
                  now.timeIntervalSince(modified) > interval
            else { continue }
            try? fileManager.removeItem(at: item)
        }
    }
}
