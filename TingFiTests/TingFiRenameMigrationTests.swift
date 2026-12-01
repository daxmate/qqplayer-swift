//
//  TingFiRenameMigrationTests.swift
//  TingFiTests
//
//  更名批（2026-12-01）的两条一次性迁移：
//    1. `MacLegacyDataDirectoryMigrator`：旧数据目录 QQPlayerMac → TingFiMac
//       （旧无 / 旧有新无 / 旧有新也有 / 搬移失败回退拷贝 四种情形）
//    2. `UserDefaultsKeyMigrator`：qqplayer.* / QQPlayer.* → tingfi.*
//       （值搬过去、旧 key 删除、重复执行幂等、新值优先）
//
//  全部用临时目录 / 独立 suite 的 UserDefaults，不碰真实数据。
//

import Foundation
import Testing
@testable import TingFi

@Suite("MacLegacyDataDirectoryMigrator")
struct MacLegacyDataDirectoryMigratorTests {
    private func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tingfi-datadir-migration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ relative: String, content: String, in root: URL) throws {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try content.data(using: .utf8)!.write(to: url)
    }

    private func read(_ relative: String, in root: URL) throws -> String {
        try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
    }

    @Test("目录名与 LibraryRoot 唯一事实源一致")
    func directoryNameMatchesLibraryRoot() {
        #expect(MacLegacyDataDirectoryMigrator.currentDirectoryName == LibraryRoot.macAppSupportDirectoryName)
        #expect(MacLegacyDataDirectoryMigrator.legacyDirectoryName == "QQPlayerMac")
    }

    @Test("旧目录不存在：什么都不做")
    func noLegacyDirectory() throws {
        let root = try makeRoot()
        let outcome = MacLegacyDataDirectoryMigrator.migrate(applicationSupportRoot: root)
        #expect(outcome == .noLegacyDirectory)
        let entries = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(entries.isEmpty)
    }

    @Test("旧有新无：搬移成功，旧目录消失")
    func movesWhenDestinationMissing() throws {
        let root = try makeRoot()
        try write("QQPlayerMac/qqplayer.db", content: "db-bytes", in: root)
        try write("QQPlayerMac/quark_cookies.json", content: "{}", in: root)

        let outcome = MacLegacyDataDirectoryMigrator.migrate(applicationSupportRoot: root)

        #expect(outcome == .moved)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("QQPlayerMac").path))
        #expect(try read("TingFiMac/qqplayer.db", in: root) == "db-bytes")
        #expect(try read("TingFiMac/quark_cookies.json", in: root) == "{}")

        // 可重入：再跑一次无事发生
        #expect(MacLegacyDataDirectoryMigrator.migrate(applicationSupportRoot: root) == .noLegacyDirectory)
    }

    @Test("旧有新也有：不动，不覆盖不合并不删旧")
    func keepsBothWhenDestinationExists() throws {
        let root = try makeRoot()
        try write("QQPlayerMac/qqplayer.db", content: "old", in: root)
        try write("TingFiMac/qqplayer.db", content: "new", in: root)

        let outcome = MacLegacyDataDirectoryMigrator.migrate(applicationSupportRoot: root)

        #expect(outcome == .alreadyMigrated)
        #expect(try read("QQPlayerMac/qqplayer.db", in: root) == "old")
        #expect(try read("TingFiMac/qqplayer.db", in: root) == "new")
    }

    @Test("搬移失败：回退递归拷贝，旧目录保留")
    func copiesWhenMoveFails() throws {
        let root = try makeRoot()
        try write("QQPlayerMac/sub/qqplayer.db", content: "db-bytes", in: root)

        let legacyName = MacLegacyDataDirectoryMigrator.legacyDirectoryName
        let moved = MacLegacyDataDirectoryMigrator.migrate(
            applicationSupportRoot: root,
            moveItem: { from, to in
                // 只让「旧目录 → 新目录」这一步失败，模拟跨卷/权限失败
                if from.lastPathComponent == legacyName {
                    throw NSError(domain: "test", code: 1)
                }
                try FileManager.default.moveItem(at: from, to: to)
            }
        )

        #expect(moved == .copiedLegacyKept)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("QQPlayerMac/sub/qqplayer.db").path))
        #expect(try read("TingFiMac/sub/qqplayer.db", in: root) == "db-bytes")

        // 拷贝成功后旧目录保留，但新目录已存在 ⇒ 下次启动不再动
        #expect(MacLegacyDataDirectoryMigrator.migrate(applicationSupportRoot: root) == .alreadyMigrated)
    }
}

@Suite("UserDefaultsKeyMigrator")
struct UserDefaultsKeyMigratorTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let name = "tingfi.tests.udmig.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return (defaults, name)
    }

    @Test("旧 key 的值搬到新 key，旧 key 删除")
    func migratesLegacyKeys() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }

        defaults.set("debug", forKey: "qqplayer.log.level")
        defaults.set(true, forKey: "QQPlayer.macPlayerBarVisible")
        defaults.set(0.7, forKey: "qqplayer.playback.volume.v1")
        defaults.set(["playbackTime": 12.5], forKey: "QQPlayerState")

        let migrated = UserDefaultsKeyMigrator.migrateIfNeeded(defaults: defaults)

        #expect(migrated == 4)
        #expect(defaults.string(forKey: "tingfi.log.level") == "debug")
        #expect(defaults.bool(forKey: "tingfi.macPlayerBarVisible") == true)
        #expect(defaults.double(forKey: "tingfi.playback.volume.v1") == 0.7)
        #expect(defaults.object(forKey: "qqplayer.log.level") == nil)
        #expect(defaults.object(forKey: "QQPlayer.macPlayerBarVisible") == nil)
        #expect(defaults.dictionary(forKey: "TingFiState")?["playbackTime"] as? Double == 12.5)
        #expect(defaults.object(forKey: "QQPlayerState") == nil)
        #expect(defaults.bool(forKey: UserDefaultsKeyMigrator.markerKey) == true)
    }

    @Test("重复执行幂等：第二次不再迁移")
    func idempotent() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }

        defaults.set("info", forKey: "qqplayer.log.level")
        #expect(UserDefaultsKeyMigrator.migrateIfNeeded(defaults: defaults) == 1)

        defaults.set("warn", forKey: "tingfi.log.level")
        // 第二次：标记已写，直接 0，且新值不被旧值覆盖
        #expect(UserDefaultsKeyMigrator.migrateIfNeeded(defaults: defaults) == 0)
        #expect(defaults.string(forKey: "tingfi.log.level") == "warn")
    }

    @Test("新 key 已有值时不被旧值覆盖")
    func newValueWins() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }

        defaults.set(1, forKey: "qqplayer.eq.activeBuiltinKey")
        defaults.set(2, forKey: "tingfi.eq.activeBuiltinKey")

        _ = UserDefaultsKeyMigrator.migrateIfNeeded(defaults: defaults)

        #expect(defaults.integer(forKey: "tingfi.eq.activeBuiltinKey") == 2)
        #expect(defaults.object(forKey: "qqplayer.eq.activeBuiltinKey") == nil)
    }
}
