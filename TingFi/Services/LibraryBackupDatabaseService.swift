//
//  LibraryBackupDatabaseService.swift
//  TingFi
//
//  「完整备份 / 从备份恢复」的 SQLite 层（P1-B10）。
//
//  · 备份：用 SQLite backup API（GRDB Database.backup）生成一致性副本，
//    不直接 cp 热文件；目标文件先删除，避免旧页残留。
//  · 恢复：把备份库作为只读源，反向 backup 进当前库的写连接；恢复前由调用方
//    先生成自动快照（本文件也提供预置路径），恢复后补跑迁移。
//

import Foundation
@preconcurrency import GRDB

enum LibraryBackupDatabaseService {
    // MARK: - 文件名 / 位置

    /// TingFi-Backup-YYYYMMDD-HHMM.sqlite（用户本地时区）。
    static func defaultFileName(now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmm"
        return "TingFi-Backup-\(formatter.string(from: now)).sqlite"
    }

    /// App Support 下的自动快照路径（导入 / 恢复前各写一份）。
    static func autoSnapshotURL(kind: String, now: Date = Date(), fileManager: FileManager = .default) -> URL? {
        guard let root = supportDirectory(fileManager: fileManager) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return root.appendingPathComponent("TingFi-AutoBackup-\(kind)-\(formatter.string(from: now)).sqlite")
    }

    static func supportDirectory(fileManager: FileManager = .default) -> URL? {
        #if os(macOS)
            return LibraryRoot.macAppSupportRootURL(fileManager: fileManager)
        #else
            return fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        #endif
    }

    // MARK: - 备份

    /// 生成一致性快照，返回字节数。调用方应在后台任务执行。
    @discardableResult
    static func snapshot(to url: URL, database: DatabaseManager = .shared) throws -> Int64 {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }

        let destination = try DatabaseQueue(path: url.path)
        try database.read { source in
            try destination.writeWithoutTransaction { destinationDB in
                try source.backup(to: destinationDB)
            }
        }

        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        return (attributes[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// 把备份完整恢复到当前库。调用方必须先生成自动快照。
    static func restore(from url: URL, database: DatabaseManager = .shared) throws {
        var configuration = Configuration()
        configuration.readonly = true
        let source = try DatabaseQueue(path: url.path, configuration: configuration)

        try database.writeWithoutTransaction { destination in
            try source.read { sourceDB in
                try sourceDB.backup(to: destination)
            }
        }

        // 备份可能来自旧版本：恢复后补跑建表 / 补列，保证当前代码可用。
        try database.migrateDatabaseIfNeeded()
    }
}
