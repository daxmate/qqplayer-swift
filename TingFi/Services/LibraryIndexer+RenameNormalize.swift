//
//  LibraryIndexer+RenameNormalize.swift
//  TingFi
//
//  索引自愈改名（2026-09-28「曲库命名对齐」批 A）。
//
//  索引链路（iOS `scanLocalDocuments` / macOS `scanMusicFolder`）在扫描完成后调用
//  **同一实现**：对库里「磁盘存在且标签可解析」的曲目，按文件自身标签渲染的规范名
//  调 `TrackFileRenameService`（唯一改名入口）。两端同一实现是本批的核心约束
//  —— 防止「iOS 有一份、Mac 又写一份」的第二实现。
//
//  取数口径（2026-09-28 22:1x 用户拍板「落库全部用简体」）：**读文件自身标签**拿到
//  原始 artist / title（存量 53 条是「磁盘简体 + 标签繁体」，标签才是事实来源），
//  再经 `LibraryFileNaming` 施加**落库口径规范化**（`DisplayScriptNormalizer.canonical`
//  ——入库写入的同一入口，固定简体）后渲染——不得用随 UI 方向变的显示名
//  （`ArtistNameNormalizer.displayName`），也不得照标签原文渲染（会把磁盘简体名
//  改成繁体，与落库口径相反）。
//
//  计数与日志：每个动作由 `TrackFileRenameService` 打点（`rename:` / `dedupe:` /
//  `skip-conflict:`），本函数再打一行汇总计数。
//
//  **指纹门控**（2026-12-05 内存硬化批 A）：每轮扫描尾部都把全库 414 首重新
//  `parseMetadata`（NSFileCoordinator + AVURLAsset）纯属浪费——标签没变、规则没变时
//  结果必然与上轮一致。故本函数先用「全库 stat（path + mtime + size）+ 规则版本 +
//  曲目数」算一个 SHA256 指纹（**只 stat，不解析音频**），与上次**成功** sweep 后保存的
//  指纹相同就整轮跳过；否则照旧执行，成功完成后保存新指纹（改名会改 path，故按
//  扫描后的磁盘状态重算）。取消/失败不保存，下一轮照常重试。
//

import CryptoKit
import Foundation

/// 一轮索引自愈改名的汇总（可观测 + 测试断言用）。
struct RenameSweepReport: Equatable {
    var renamed = 0
    var deduped = 0
    var skippedTargetConflict = 0
    var unchanged = 0
    var notRenameable = 0
    /// 磁盘不存在（含已被本轮回环处理而归档的源文件）——跳过。
    var fileMissing = 0
    /// 标签解析失败 / 备份目录内 —— 跳过。
    var skipped = 0
    /// 本轮因指纹未变（或 force=false 且无变化）被整体跳过，未遍历任何曲目。
    var skippedByFingerprint = false

    /// 本轮是否实际改动过文件（调用方据此决定是否再发刷新通知）。
    var didChangeAnything: Bool { renamed > 0 || deduped > 0 }

    var logLine: String {
        "🧹 rename sweep: renamed=\(renamed) deduped=\(deduped) "
            + "skip-conflict=\(skippedTargetConflict) unchanged=\(unchanged) "
            + "notRenameable=\(notRenameable) missing=\(fileMissing) skipped=\(skipped)"
    }
}

// MARK: - 指纹门控（纯计算，不解析音频）

/// 一条曲目的 stat 事实（指纹输入）。
struct RenameSweepFingerprintEntry: Equatable {
    /// 曲库内相对路径（`Track.path` 原值；改名成功后由数据库同步更新）。
    let path: String
    /// mtime（微秒，与 `LibraryIndexer.modificationTimestamp` 同口径）；nil = 磁盘缺失。
    let modificationTimeMicroseconds: Int64?
    /// 字节大小；nil = 磁盘缺失。
    let byteSize: Int64?
}

/// 改名自愈的指纹计算（纯函数：只做 stat 与 SHA256，**绝不解析音频**）。
enum RenameSweepFingerprint {
    /// 缺失文件的固定标记：让「存在与否」进入哈希，且不与任何真实数值混淆。
    static let missingMarker = "-"

    /// 计算指纹：`rules=<规则版本> count=<曲目数>` + 每曲一行 `path\tmtime\tsize`，
    /// 按 path 排序后 SHA256（顺序固定 ⇒ 同一磁盘状态必得同一指纹）。
    static func make(entries: [RenameSweepFingerprintEntry], rulesVersion: Int) -> String {
        var hasher = SHA256()
        hasher.update(data: Data("rules=\(rulesVersion)\ncount=\(entries.count)\n".utf8))
        for entry in entries.sorted(by: { $0.path < $1.path }) {
            let mtime = entry.modificationTimeMicroseconds.map(String.init) ?? missingMarker
            let size = entry.byteSize.map(String.init) ?? missingMarker
            hasher.update(data: Data("\(entry.path)\t\(mtime)\t\(size)\n".utf8))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 采集全库 stat 事实。缺失文件用 `nil`（→ `missingMarker`），**不读取音频内容**。
    static func entries(tracks: [Track], fileManager: FileManager) -> [RenameSweepFingerprintEntry] {
        tracks.map { track in
            let url = LibraryRoot.absoluteURL(forStoredPath: track.path, fileManager: fileManager)
            let attributes = try? fileManager.attributesOfItem(atPath: url.path)
            let modificationDate = attributes?[.modificationDate] as? Date
            let size = attributes?[.size] as? NSNumber
            return RenameSweepFingerprintEntry(
                path: track.path,
                modificationTimeMicroseconds: modificationDate.map {
                    Int64(($0.timeIntervalSince1970 * 1_000_000).rounded())
                },
                byteSize: size?.int64Value
            )
        }
    }

    /// UserDefaults 键：含曲库根路径的 SHA256（多曲库 / 换根后互不吃错指纹）。
    static func storeKey(for libraryRoot: URL) -> String {
        let path = libraryRoot.standardizedFileURL.path
        let digest = SHA256.hash(data: Data(path.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return "renameSweep.fingerprint.\(digest)"
    }

    /// 门控判定：force / 无历史指纹 / 指纹变化 → 执行；相同 → 跳过。
    static func shouldRun(force: Bool, stored: String?, current: String) -> Bool {
        if force { return true }
        guard let stored else { return true }
        return stored != current
    }
}

/// 指纹存储缝（生产 = UserDefaults，测试 = 内存实现）。
/// `Sendable`：跨 `nonisolated` 扫描上下文传递；`UserDefaults` 本身线程安全，
/// 实现以 `@unchecked Sendable` 声明。
protocol RenameSweepFingerprintStore: Sendable {
    func fingerprint(forKey key: String) -> String?
    func setFingerprint(_ fingerprint: String?, forKey key: String)
}

/// 生产实现：UserDefaults（App 内偏好，跟随安装存续）。
final class UserDefaultsRenameSweepFingerprintStore: RenameSweepFingerprintStore, @unchecked Sendable {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func fingerprint(forKey key: String) -> String? {
        defaults.string(forKey: key)
    }

    func setFingerprint(_ fingerprint: String?, forKey key: String) {
        if let fingerprint {
            defaults.set(fingerprint, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

extension LibraryIndexer {
    /// 索引自愈：把库里可解析标签的曲目按规范名对齐（两端同一实现）。
    ///
    /// 非阻塞设计：`nonisolated`（在扫描任务的后台上下文跑，不占主线程）；文件 IO 与
    /// 标签解析都在此逐条发生。逐条尽力而为，单条失败只打日志、不影响其余。
    ///
    /// - Parameters:
    ///   - libraryRoot: 曲库根（备份根 = 其父目录下的 `.qqplayer-rename-backup`）。
    ///     iOS = `MusicFolderResolver.iosMusicLibraryDirectoryURL()`；
    ///     macOS = `MacLibraryRoot.resolvedRootURL`。
    ///   - force: 跳过指纹门控、强制整轮执行（默认 false = 门控生效）。
    ///   - fileManager: 注入缝（测试用临时目录文件系统）。
    ///   - fingerprintStore: 指纹存储缝（生产 = UserDefaults；测试 = 内存实现）。
    @discardableResult
    nonisolated func runRenameNormalizationSweep(
        libraryRoot: URL,
        force: Bool = false,
        fileManager: FileManager = .default,
        fingerprintStore: any RenameSweepFingerprintStore = UserDefaultsRenameSweepFingerprintStore()
    ) async -> RenameSweepReport {
        var report = RenameSweepReport()

        let tracks: [Track]
        do {
            tracks = try databaseManager.getAllTracks()
        } catch {
            AppLog.warn(.general, "⚠️ rename sweep: 读取曲库失败，跳过本轮：\(error)")
            return report
        }

        // 指纹门控：先 stat 一遍全库（**不解析音频**）。与上次成功 sweep 后的指纹相同
        // ⇒ 标签没变、规则没变、文件没增删 ⇒ 本轮结果必然一致，直接跳过。
        let fingerprintKey = RenameSweepFingerprint.storeKey(for: libraryRoot)
        let fingerprintBefore = RenameSweepFingerprint.make(
            entries: RenameSweepFingerprint.entries(tracks: tracks, fileManager: fileManager),
            rulesVersion: LibraryFileNaming.rulesVersion
        )
        guard RenameSweepFingerprint.shouldRun(
            force: force,
            stored: fingerprintStore.fingerprint(forKey: fingerprintKey),
            current: fingerprintBefore
        ) else {
            report.skippedByFingerprint = true
            AppLog.info(.general, "rename sweep: skipped (unchanged)")
            return report
        }

        for track in tracks {
            if Task.isCancelled { break }
            let url = LibraryRoot.absoluteURL(forStoredPath: track.path, fileManager: fileManager)
            // 备份/台账目录内绝不处理（防御：备份文件不该被当作曲目）
            if LibraryFileNaming.isInsideRenameBackup(url) {
                report.skipped += 1
                continue
            }
            guard fileManager.fileExists(atPath: url.path) else {
                report.fileMissing += 1
                continue
            }

            let metadata: AudioMetadata
            do {
                metadata = try await AudioMetadataParser.parseMetadata(from: url)
            } catch {
                report.skipped += 1
                continue
            }

            do {
                let outcome = try TrackFileRenameService.rename(
                    track: track,
                    artist: metadata.artist,
                    title: metadata.title,
                    libraryRoot: libraryRoot,
                    databaseManager: databaseManager,
                    fileManager: fileManager
                )
                switch outcome {
                case .unchanged: report.unchanged += 1
                case .renamed: report.renamed += 1
                case .deduped: report.deduped += 1
                case .skippedTargetConflict: report.skippedTargetConflict += 1
                case .notRenameable: report.notRenameable += 1
                }
            } catch {
                report.skipped += 1
                AppLog.warn(.general, "⚠️ rename sweep: \(url.lastPathComponent) 处理失败：\(error)")
            }
        }

        AppLog.info(.general, report.logLine)

        // 取消（stop / 切换离线）= 本轮不完整：不保存指纹，下次扫描照常重试。
        guard !Task.isCancelled else {
            AppLog.info(.general, "rename sweep: cancelled (fingerprint not saved)")
            return report
        }

        // 成功完成 → 保存「扫描后」指纹。改名会改 path（mtime 不变），必须按扫描后的
        // 数据库 + 磁盘状态重算；无改动时 before 即事实，免一次全库 stat。
        if let fingerprintAfter = postSweepFingerprint(
            unchangedValue: fingerprintBefore,
            didChange: report.didChangeAnything,
            fileManager: fileManager
        ) {
            fingerprintStore.setFingerprint(fingerprintAfter, forKey: fingerprintKey)
        }
        return report
    }

    /// 扫描后的指纹：无改动 → 沿用扫描前值；有改动 → 重读曲库（path 已更新）重算。
    /// 重读失败返回 nil（**不保存**，宁可在下轮重跑，也不写入与磁盘不符的指纹）。
    private nonisolated func postSweepFingerprint(
        unchangedValue: String,
        didChange: Bool,
        fileManager: FileManager
    ) -> String? {
        guard didChange else { return unchangedValue }
        guard let tracks = try? databaseManager.getAllTracks() else {
            AppLog.warn(.general, "⚠️ rename sweep: 扫描后重读曲库失败，本轮不保存指纹")
            return nil
        }
        return RenameSweepFingerprint.make(
            entries: RenameSweepFingerprint.entries(tracks: tracks, fileManager: fileManager),
            rulesVersion: LibraryFileNaming.rulesVersion
        )
    }
}
