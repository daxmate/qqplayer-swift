//
//  SyncTransferDirectionTests.swift
//  TingFiTests
//
//  T7（2026-09-11）「上传 / 下载」两个精确方向（纯逻辑，零 IO）：
//  - 选择集 → 对端请求集合（`SyncCollection`）的方向敏感映射
//  - 期望集合（对账基准）按方向取（`SyncExpectedPlanner`）
//  - 回归：「全库（`.all`）两个方向都不再空转」；download 能拉对端独有
//
//  fixture：纯值（ManifestEntry / SyncCollectionExpansion），不碰 DB 与文件系统。
//

import Foundation
import Testing

@testable import TingFi
private let hashA = String(repeating: "a", count: 64)
private let hashB = String(repeating: "b", count: 64)
/// 夹具自查（2026-09-28，CI run 36358602086）：`localManifest` 原先把 `local-only.flac` 与
/// `same.flac` 写成同一个 `hashA` —— 那是**两个不同的歌**被当成同一内容身份，于是新语义下
/// 「对端已持有该内容（同一 hashA 的 same.flac）」→ `local-only` 不再被推。改用独立指纹
/// 恢复 fixture 原意（对端确实没有 local-only 这首），**断言文本不变**。
private let hashLocal = String(repeating: "d", count: 64)

private func entry(_ path: String, hash: String? = nil) -> ManifestEntry {
    ManifestEntry(relativePath: path, size: 10, mtimeMs: 0, contentHash: hash)
}

// MARK: - ① 选择集 → 对端请求集合

@Suite("T7 对端请求集合映射")
struct SyncRemoteRequestCollectionTests {
    @Test("upload：选择在本端执行 → 一律请求全量")
    func uploadRequestsAll() {
        #expect(SyncCollectionSelection.all.remoteRequestCollection(for: .upload) == .all)
        #expect(SyncCollectionSelection.playlists(["p1"]).remoteRequestCollection(for: .upload) == .all)
        #expect(SyncCollectionSelection.relativePaths(["Album/a.flac"]).remoteRequestCollection(for: .upload) == .all)
    }

    @Test("download：全库 → .all；歌单 → .playlists(规范化 id)；相对路径 → .all（对端表达不了路径过滤）")
    func downloadMapping() {
        #expect(SyncCollectionSelection.all.remoteRequestCollection(for: .download) == .all)
        #expect(
            SyncCollectionSelection.playlists([" p2 ", "p1", "p1"]).remoteRequestCollection(for: .download)
                == SyncCollection.playlists(["p1", "p2"])
        )
        #expect(
            SyncCollectionSelection.relativePaths(["Album/a.flac"]).remoteRequestCollection(for: .download) == .all
        )
    }

    @Test("download + 纯智能快照 bundle → .all（对端表达不了快照）；混选 → 仍按真实歌单收口")
    func downloadSnapshotOnlyBundleRequestsAll() {
        let snapshotOnly = SyncCollectionSelection.playlistBundle(
            playlists: [],
            smartSnapshots: ["@smart:recentAdded": ["Album/a.flac", "Album/b.flac"]]
        )
        #expect(snapshotOnly.remoteRequestCollection(for: .download) == .all)
        #expect(snapshotOnly.remoteRequestCollection(for: .upload) == .all)

        // 混选下载保持现状：真实歌单收口（快照本次不参与混选下载）
        let mixed = SyncCollectionSelection.playlistBundle(
            playlists: ["rock"],
            smartSnapshots: ["@smart:recentAdded": ["Album/a.flac"]]
        )
        #expect(mixed.remoteRequestCollection(for: .download) == .playlists(["rock"]))
    }

    @Test("download + 空/非法歌单 → 空集合（绝不把空选择集升成全库）")
    func downloadEmptyPlaylistsStaysEmpty() {
        let empty = SyncCollectionSelection.playlists([]).remoteRequestCollection(for: .download)
        #expect(empty.isEmptySelection)

        let invalid = SyncCollectionSelection.playlists(["bad/id", "  "]).remoteRequestCollection(for: .download)
        #expect(invalid.isEmptySelection)
    }
}

// MARK: - ② 期望集合（对账基准）按方向取

@Suite("T7 期望集合按方向取")
struct SyncExpectedPlannerTests {
    private let localManifest = [
        entry("Album/local-only.flac", hash: hashLocal), entry("Album/same.flac", hash: hashA),
    ]
    private let remoteManifest = [entry("Album/same.flac", hash: hashA), entry("Album/peer-only.flac", hash: hashB)]

    @Test("来源映射：upload×.all=本端全量；upload×选择集=本端展开；download×.all/.playlists=对端清单；download×路径=选择集本身")
    func sourceMapping() {
        #expect(
            SyncExpectedPlanner.source(selection: .all, direction: .upload) == .localManifest
        )
        #expect(
            SyncExpectedPlanner.source(selection: .playlists(["p1"]), direction: .upload) == .expansion
        )
        #expect(
            SyncExpectedPlanner.source(selection: .relativePaths(["Album/a.flac"]), direction: .upload) == .expansion
        )
        #expect(SyncExpectedPlanner.source(selection: .all, direction: .download) == .remoteManifest)
        #expect(
            SyncExpectedPlanner.source(selection: .playlists(["p1"]), direction: .download) == .remoteManifest
        )
        #expect(
            SyncExpectedPlanner.source(selection: .relativePaths(["Album/a.flac"]), direction: .download)
                == .selectionPaths
        )
    }

    @Test("upload × .all：期望 = 本端全量（修「全库空转」）")
    func uploadAllUsesLocalManifest() {
        let expansion = SyncCollectionExpander.expand(selection: .all, facts: MemoryNoFacts())
        #expect(expansion.isLibraryWide)

        let expected = SyncExpectedPlanner.expected(
            selection: .all,
            direction: .upload,
            expansion: expansion,
            localManifest: localManifest,
            remoteManifest: remoteManifest
        )
        #expect(expected == ["Album/local-only.flac", "Album/same.flac"])

        // 回归：期望非空 → 全库 upload 真的产出计划（旧语义下差集恒空）
        let diff = SyncCollectionDiffPlanner.plan(
            expected: expected, local: localManifest, remote: remoteManifest, direction: .upload
        )
        #expect(diff.toPush == ["Album/local-only.flac"])
        #expect(diff.transferCount == 1)
    }

    @Test("download × .all：期望 = 对端清单（对端独有 → 能拉回来）")
    func downloadAllUsesRemoteManifest() {
        let expected = SyncExpectedPlanner.expected(
            selection: .all,
            direction: .download,
            expansion: SyncCollectionExpander.expand(selection: .all, facts: MemoryNoFacts()),
            localManifest: localManifest,
            remoteManifest: remoteManifest
        )
        #expect(expected == ["Album/peer-only.flac", "Album/same.flac"])

        let diff = SyncCollectionDiffPlanner.plan(
            expected: expected, local: localManifest, remote: remoteManifest, direction: .download
        )
        #expect(diff.toPull == ["Album/peer-only.flac"])
        #expect(diff.transferCount == 1)
    }

    @Test("download × .playlists：期望 = 对端清单（对端已按歌单收口）")
    func downloadPlaylistsUsesRemoteManifest() {
        let expansion = SyncCollectionExpander.expand(
            selection: .playlists(["p1"]),
            facts: MemoryPlaylistFacts()
        )
        let expected = SyncExpectedPlanner.expected(
            selection: .playlists(["p1"]),
            direction: .download,
            expansion: expansion,
            localManifest: localManifest,
            remoteManifest: remoteManifest
        )
        #expect(expected == ["Album/peer-only.flac", "Album/same.flac"])
    }

    @Test("download × .relativePaths：期望 = 选择集本身（本端展开查不到的歌正是要拉的）")
    func downloadRelativePathsUsesSelection() {
        // 本端对这两条都查不到 → 不是「未解析跳过」，正是本次要拉的路径（账目不再记 unresolved）
        let expansion = SyncCollectionExpander.expand(
            selection: .relativePaths(["Album/peer-only.flac", "Album/same.flac"]),
            facts: MemoryNoFacts(),
            direction: .download
        )
        #expect(expansion.relativePaths.isEmpty)
        #expect(expansion.unresolvedCount == 0)

        let expected = SyncExpectedPlanner.expected(
            selection: .relativePaths(["Album/peer-only.flac", "Album/same.flac"]),
            direction: .download,
            expansion: expansion,
            localManifest: localManifest,
            remoteManifest: remoteManifest
        )
        #expect(expected == ["Album/peer-only.flac", "Album/same.flac"])

        let diff = SyncCollectionDiffPlanner.plan(
            expected: expected, local: localManifest, remote: remoteManifest, direction: .download
        )
        #expect(diff.toPull == ["Album/peer-only.flac"])
        #expect(diff.unchanged == ["Album/same.flac"])
    }

    @Test("download × 纯快照 bundle：期望 = 快照路径并集（去重/升序），本端缺的全部 toPull")
    func downloadSnapshotOnlyUsesExpansion() {
        let selection = SyncCollectionSelection.playlistBundle(
            playlists: [],
            smartSnapshots: [
                "@smart:recentAdded": ["Album/b.flac", "Album/a.flac"],
                "@smart:recentlyPlayed": ["Album/a.flac", "Album/c.flac"],
            ]
        )
        #expect(SyncExpectedPlanner.source(selection: selection, direction: .download) == .expansion)

        let expansion = SyncCollectionExpander.expand(
            selection: selection,
            facts: MemoryNoFacts(),
            direction: .download
        )
        #expect(expansion.unresolvedCount == 0, "下载下本端查不到 = 要拉的，不是未解析")

        let remote = [entry("Album/a.flac", hash: hashB), entry("Album/b.flac", hash: hashA), entry("Album/c.flac", hash: hashLocal)]
        let expected = SyncExpectedPlanner.expected(
            selection: selection,
            direction: .download,
            expansion: expansion,
            localManifest: [],
            remoteManifest: remote
        )
        #expect(expected == ["Album/a.flac", "Album/b.flac", "Album/c.flac"])

        let diff = SyncCollectionDiffPlanner.plan(expected: expected, local: [], remote: remote, direction: .download)
        #expect(diff.toPull == ["Album/a.flac", "Album/b.flac", "Album/c.flac"])
    }

    @Test("expected 去重 + 升序（确定性）")
    func expectedDeterministic() {
        let expected = SyncExpectedPlanner.expected(
            selection: .all,
            direction: .upload,
            expansion: SyncCollectionExpansion(),
            localManifest: [entry("Album/b.flac"), entry("Album/a.flac"), entry("Album/b.flac")],
            remoteManifest: []
        )
        #expect(expected == ["Album/a.flac", "Album/b.flac"])
    }
}

// MARK: - 测试用曲库事实桩

/// 什么都没有（显式路径一律 unresolved）。
private struct MemoryNoFacts: SyncCollectionFactsProviding {
    func tracks(inPlaylist playlistID: String) -> [SyncCollectionTrackFact]? { nil }
    func track(atRelativePath relativePath: String) -> SyncCollectionTrackFact? { nil }
    func hasLyrics(atWirePath wirePath: String) -> Bool { false }
}

/// 只有一个歌单 p1（对 `.playlists` 展开的用例）。
private struct MemoryPlaylistFacts: SyncCollectionFactsProviding {
    func tracks(inPlaylist playlistID: String) -> [SyncCollectionTrackFact]? {
        guard playlistID == "p1" else { return nil }
        return [SyncCollectionTrackFact(stableId: "s1", relativePath: "Album/same.flac", contentHash: hashA)]
    }

    func track(atRelativePath relativePath: String) -> SyncCollectionTrackFact? { nil }
    func hasLyrics(atWirePath wirePath: String) -> Bool { false }
}
