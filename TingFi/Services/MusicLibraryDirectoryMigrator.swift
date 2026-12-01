//
//  MusicLibraryDirectoryMigrator.swift
//  TingFi
//
//  曲库目录一次性迁移：`~/Music/QQPlayer` → `~/Music/TingFi`（2026-12-01 更名批）。
//
//  口径（用户已拍板：曲库默认目录迁到 ~/Music/TingFi）：
//    · 新目录不存在 + 旧目录存在 → `moveItem` 整目录搬移（同卷原子、秒级）
//    · 搬移失败（跨卷 / 权限）→ **不拷贝音乐文件**（体积大），保留旧目录；
//      扫描回落旧目录（见 `MusicFolderResolver.macResolvedDefaultFolderURL`）
//    · 新目录已存在 → 不动（不覆盖、不合并、不删旧）
//    · 旧目录不存在 → 什么都不做
//    · 可重入：重复调用无副作用
//
//  纯逻辑、目录可注入；调用点 `MacLibraryRoot.ensureRootExists`（早于首次曲库扫描），
//  `TingFiTests/TingFiRenameMigrationTests.swift` 覆盖四种情形。
//

import Foundation

enum MusicLibraryDirectoryMigrator {
    enum Outcome: Equatable {
        /// 旧目录不存在：什么都没做。
        case noLegacyDirectory
        /// 新目录已存在：不动（不覆盖、不合并、不删旧）。
        case alreadyMigrated
        /// `moveItem` 成功。
        case moved
        /// 搬移失败：旧目录保留（**不拷贝**音乐文件），由扫描回落旧目录。
        case failed(String)
    }

    /// 旧曲库目录名（历史名，固定不变——它指的是改名前的磁盘布局）。
    static let legacyDirectoryName = "QQPlayer"

    /// 新曲库目录名；必须与 `MusicFolderResolver.macDefaultFolderURL` 的末级一致（单测有断言）。
    static let currentDirectoryName = "TingFi"

    /// 执行一次性迁移。`musicRoot` = 用户的 `~/Music`（测试注入临时目录）。
    @discardableResult
    static func migrateIfNeeded(
        musicRoot: URL,
        fileManager: FileManager = .default,
        moveItem: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }
    ) -> Outcome {
        let legacy = musicRoot.appendingPathComponent(legacyDirectoryName, isDirectory: true)
        let destination = musicRoot.appendingPathComponent(currentDirectoryName, isDirectory: true)

        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: legacy.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            return .noLegacyDirectory
        }
        // 新目录已存在 → 不动（不合并、不覆盖、不删旧）。
        guard !fileManager.fileExists(atPath: destination.path) else {
            return .alreadyMigrated
        }

        do {
            try moveItem(legacy, destination)
            return .moved
        } catch {
            // 跨卷 / 权限失败：**不拷贝**音乐文件，保留旧目录，扫描回落旧目录。
            return .failed("\(error)")
        }
    }
}
