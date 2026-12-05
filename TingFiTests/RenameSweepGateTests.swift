//
//  RenameSweepGateTests.swift
//  TingFiTests
//
//  扫描尾部「改名自愈」的指纹门控（2026-12-05 内存硬化批 A）防回归测试。
//
//  背景：旧链路每轮扫描尾部都对全库 414 首重新 parseMetadata（NSFileCoordinator +
//  AVURLAsset），31 轮 ≈ 1.3 万次 AVAsset 装载——这是长跑实例内存膨胀的首要放大器。
//  硬化后：用「全库 stat（path + mtime + size）+ rulesVersion + 曲目数」算 SHA256 指纹，
//  与上次成功 sweep 后保存的相同就整轮跳过（不解析音频、不改名）。
//
//  覆盖：
//  - 纯函数指纹：同输入同结果 / mtime 变 / size 变 / rulesVersion 变 / 缺失文件标记 / 顺序无关
//  - 门控判定：force → 跑；无历史 → 跑；相同 → 跳过；不同 → 跑
//  - 集成（内存库 + 内存指纹存储 + 临时目录）：首轮执行并保存 → 二轮跳过（skippedByFingerprint）
//    / mtime 变 → 执行 / 旧规则版本指纹 → 执行 / force → 执行
//
//  fixtures 全部落在临时目录，不写用户曲库、不解析真实音频（测试文件只有几字节）。
//

import Foundation
import GRDB
import Testing

@testable import TingFi

/// 内存指纹存储（测试注入；不碰 UserDefaults）。
private final class MemoryFingerprintStore: RenameSweepFingerprintStore, @unchecked Sendable {
    private(set) var values: [String: String] = [:]

    func fingerprint(forKey key: String) -> String? {
        values[key]
    }

    func setFingerprint(_ fingerprint: String?, forKey key: String) {
        values[key] = fingerprint
    }
}

struct RenameSweepFingerprintTests {
    // MARK: - 纯函数：指纹计算

    private func entry(_ path: String, mtime: Int64?, size: Int64?) -> RenameSweepFingerprintEntry {
        RenameSweepFingerprintEntry(path: path, modificationTimeMicroseconds: mtime, byteSize: size)
    }

    @Test("同一 stat 事实 → 同一指纹（顺序无关）")
    func stableForSameEntries() {
        let a = entry("a.mp3", mtime: 1_000, size: 42)
        let b = entry("b.mp3", mtime: 2_000, size: 43)
        let forward = RenameSweepFingerprint.make(entries: [a, b], rulesVersion: 1)
        let backward = RenameSweepFingerprint.make(entries: [b, a], rulesVersion: 1)
        #expect(forward == backward)
        #expect(forward.count == 64) // SHA256 hex
    }

    @Test("mtime 变 → 指纹变（标签变化会改 mtime，必须放行）")
    func mtimeChangeInvalidates() {
        let before = RenameSweepFingerprint.make(
            entries: [entry("a.mp3", mtime: 1_000, size: 42)], rulesVersion: 1
        )
        let after = RenameSweepFingerprint.make(
            entries: [entry("a.mp3", mtime: 1_001, size: 42)], rulesVersion: 1
        )
        #expect(before != after)
    }

    @Test("大小变 / 路径变 / 曲目数变 → 指纹变")
    func sizePathCountInvalidate() {
        let base = RenameSweepFingerprint.make(
            entries: [entry("a.mp3", mtime: 1_000, size: 42)], rulesVersion: 1
        )
        #expect(base != RenameSweepFingerprint.make(entries: [entry("a.mp3", mtime: 1_000, size: 43)], rulesVersion: 1))
        #expect(base != RenameSweepFingerprint.make(entries: [entry("b.mp3", mtime: 1_000, size: 42)], rulesVersion: 1))
        #expect(base != RenameSweepFingerprint.make(entries: [], rulesVersion: 1))
    }

    @Test("rulesVersion 变 → 指纹变（改名规则升级必须让全库重跑）")
    func rulesVersionInvalidates() {
        let entries = [entry("a.mp3", mtime: 1_000, size: 42)]
        let v1 = RenameSweepFingerprint.make(entries: entries, rulesVersion: 1)
        let v2 = RenameSweepFingerprint.make(entries: entries, rulesVersion: 2)
        #expect(v1 != v2)
        // 生产版本号必须是正整数（升版本是手动动作，这里钉住起点）
        #expect(LibraryFileNaming.rulesVersion == 1)
    }

    @Test("缺失文件用固定标记，与「存在但 mtime/size 为 nil」区分")
    func missingFileMarker() {
        let missing = RenameSweepFingerprint.make(
            entries: [entry("a.mp3", mtime: nil, size: nil)], rulesVersion: 1
        )
        let present = RenameSweepFingerprint.make(
            entries: [entry("a.mp3", mtime: 0, size: 0)], rulesVersion: 1
        )
        #expect(missing != present)
        #expect(RenameSweepFingerprint.missingMarker == "-")
    }

    // MARK: - 纯函数：门控判定

    @Test("门控：force 恒执行；无历史执行；相同跳过；不同执行")
    func gateDecision() {
        #expect(RenameSweepFingerprint.shouldRun(force: true, stored: "same", current: "same"))
        #expect(RenameSweepFingerprint.shouldRun(force: true, stored: nil, current: "x"))
        #expect(RenameSweepFingerprint.shouldRun(force: false, stored: nil, current: "x"))
        #expect(!RenameSweepFingerprint.shouldRun(force: false, stored: "same", current: "same"))
        #expect(RenameSweepFingerprint.shouldRun(force: false, stored: "old", current: "new"))
    }

    @Test("存储键按曲库根区分（多曲库/换根不互相吃指纹）")
    func storeKeyPerLibraryRoot() {
        let a = RenameSweepFingerprint.storeKey(for: URL(fileURLWithPath: "/tmp/lib-a"))
        let b = RenameSweepFingerprint.storeKey(for: URL(fileURLWithPath: "/tmp/lib-b"))
        #expect(a != b)
        #expect(a.hasPrefix("renameSweep.fingerprint."))
    }
}

@MainActor
struct RenameSweepGateIntegrationTests {
    // MARK: - fixtures

    private func makeLibrary() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RenameSweepGateTests-\(UUID().uuidString)")
            .appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func makeManager() throws -> DatabaseManager {
        let manager = DatabaseManager(dbWriter: try DatabaseQueue())
        try manager.createTables()
        return manager
    }

    @discardableResult
    private func insertTrack(_ manager: DatabaseManager, path: String) throws -> Track {
        let track = Track(
            stableId: DatabaseManager.generatePathStableId(forPath: path),
            title: "t",
            path: path
        )
        try manager.write { db in try track.insert(db) }
        return track
    }

    /// 几字节的假音频：门控测试只关心 stat，不关心能否解析（解析失败只记 skipped）。
    private func writeFile(_ name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data(repeating: 0, count: 8).write(to: url)
        return url
    }

    private func sweep(
        _ indexer: LibraryIndexer,
        root: URL,
        store: MemoryFingerprintStore,
        force: Bool = false
    ) async -> RenameSweepReport {
        await indexer.runRenameNormalizationSweep(
            libraryRoot: root,
            force: force,
            fileManager: .default,
            fingerprintStore: store
        )
    }

    // MARK: - 门控集成

    @Test("空库：首轮执行并保存指纹，第二轮跳过（skippedByFingerprint）")
    func secondSweepSkipsWhenUnchanged() async throws {
        let root = try makeLibrary()
        let manager = try makeManager()
        let store = MemoryFingerprintStore()
        let indexer = LibraryIndexer(databaseManager: manager)

        let first = await sweep(indexer, root: root, store: store)
        #expect(!first.skippedByFingerprint)
        #expect(store.values.count == 1)

        let storedAfterFirst = store.values.values.first
        let second = await sweep(indexer, root: root, store: store)
        #expect(second.skippedByFingerprint)
        // 跳过 = 不重写指纹（报告全零，未遍历任何曲目）
        #expect(second.renamed == 0 && second.unchanged == 0 && second.skipped == 0)
        #expect(store.values.values.first == storedAfterFirst)
    }

    @Test("mtime 变 → 指纹变化 → 不跳过（标签变化必须照常改名）")
    func mtimeChangeRunsSweep() async throws {
        let root = try makeLibrary()
        let manager = try makeManager()
        let store = MemoryFingerprintStore()
        let indexer = LibraryIndexer(databaseManager: manager)

        let file = try writeFile("a.mp3", in: root)
        try insertTrack(manager, path: file.path)

        let first = await sweep(indexer, root: root, store: store)
        #expect(!first.skippedByFingerprint)

        let past = Date(timeIntervalSinceNow: -120)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: file.path)

        let second = await sweep(indexer, root: root, store: store)
        #expect(!second.skippedByFingerprint)
    }

    @Test("旧 rulesVersion 的指纹 → 视为变化 → 执行（规则升级不被门控吞掉）")
    func rulesVersionChangeRunsSweep() async throws {
        let root = try makeLibrary()
        let manager = try makeManager()
        let store = MemoryFingerprintStore()
        let indexer = LibraryIndexer(databaseManager: manager)

        let key = RenameSweepFingerprint.storeKey(for: root)
        let tracks = try manager.getAllTracks()
        let entries = RenameSweepFingerprint.entries(tracks: tracks, fileManager: .default)
        let stale = RenameSweepFingerprint.make(
            entries: entries,
            rulesVersion: LibraryFileNaming.rulesVersion - 1
        )
        store.setFingerprint(stale, forKey: key)

        let report = await sweep(indexer, root: root, store: store)
        #expect(!report.skippedByFingerprint)
        #expect(store.values[key] != stale)
    }

    @Test("force → 跳过门控强制执行（人工修复入口）")
    func forceRunsSweep() async throws {
        let root = try makeLibrary()
        let manager = try makeManager()
        let store = MemoryFingerprintStore()
        let indexer = LibraryIndexer(databaseManager: manager)

        _ = await sweep(indexer, root: root, store: store)
        let skipped = await sweep(indexer, root: root, store: store)
        #expect(skipped.skippedByFingerprint)

        let forced = await sweep(indexer, root: root, store: store, force: true)
        #expect(!forced.skippedByFingerprint)
    }
}
