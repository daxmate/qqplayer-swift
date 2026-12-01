//
//  MacLegacyDataDirectoryMigrator.swift
//  TingFiMac
//
//  旧数据目录一次性迁移：`<Application Support>/QQPlayerMac` → `<Application Support>/TingFiMac`。
//
//  口径（2026-12-01 更名批）：
//    · 旧有 + 新无 → **搬移**（跨卷/权限失败 → 递归拷贝，成功后**保留旧目录**）
//    · 旧有 + 新有 → **不动**（不覆盖、不合并、不删旧）
//    · 旧无        → 什么都不做
//    · 可重入：重复调用无副作用
//    · **必须在数据库打开之前执行**（调用点：`DatabaseManager.setupDatabaseWithRetry` 首行）
//
//  纯逻辑、目录可注入，`TingFiTests/TingFiRenameMigrationTests.swift` 覆盖四种情形。
//

import Foundation

/// 只做目录搬运，不依赖 AppLog；日志由调用点输出。
enum MacLegacyDataDirectoryMigrator {
    enum Outcome: Equatable {
        /// 旧目录不存在：什么都没做。
        case noLegacyDirectory
        /// 新目录已存在：不动（不覆盖、不合并、不删旧）。
        case alreadyMigrated
        /// `moveItem` 成功。
        case moved
        /// `moveItem` 失败 → 递归拷贝成功，**旧目录保留**。
        case copiedLegacyKept
        /// 搬移与拷贝都失败。
        case failed(String)
    }

    /// 旧目录名（历史名，固定不变——它指的是改名前的磁盘布局）。
    static let legacyDirectoryName = "QQPlayerMac"

    /// 新目录名；必须与 `LibraryRoot.macAppSupportDirectoryName` 一致（单测有断言）。
    static let currentDirectoryName = "TingFiMac"

    /// 生产入口：解析 Application Support 后迁移。
    static func migrateIfNeeded(
        applicationSupportRoot: URL? = nil,
        fileManager: FileManager = .default
    ) -> Outcome {
        guard let root = applicationSupportRoot
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else {
            return .failed("Application Support directory unavailable")
        }
        return migrate(applicationSupportRoot: root, fileManager: fileManager)
    }

    /// 纯逻辑入口（目录与文件操作均可注入，便于单测）。
    static func migrate(
        applicationSupportRoot root: URL,
        fileManager: FileManager = .default,
        moveItem: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) },
        copyItem: (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }
    ) -> Outcome {
        let legacy = root.appendingPathComponent(legacyDirectoryName, isDirectory: true)
        let destination = root.appendingPathComponent(currentDirectoryName, isDirectory: true)

        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: legacy.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            return .noLegacyDirectory
        }
        guard !fileManager.fileExists(atPath: destination.path) else {
            return .alreadyMigrated
        }

        do {
            try moveItem(legacy, destination)
            return .moved
        } catch {
            // 跨卷 / 权限等：回退递归拷贝。
            // 先拷到临时名再改名，避免「半拷贝」被下一次启动当成已迁移（数据残缺）。
            let staging = root.appendingPathComponent(
                ".\(legacyDirectoryName)-migrating-\(UUID().uuidString)",
                isDirectory: true
            )
            do {
                try copyItem(legacy, staging)
                try moveItem(staging, destination)
                return .copiedLegacyKept
            } catch {
                try? fileManager.removeItem(at: staging)
                return .failed("\(error)")
            }
        }
    }
}
