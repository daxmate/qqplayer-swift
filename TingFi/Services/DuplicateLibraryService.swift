//
//  DuplicateLibraryService.swift
//  TingFi
//
//  「查找重复歌曲」的数据装配层（2026-12-01 B4 批）。
//
//  视图只拿 `Snapshot`；DB / 艺名 / 专辑名查询全部走 `LibraryReads`（视图层只读入口，
//  见 `ViewDataAccessContractTests`），判定本身只在 `DuplicateDetector`。
//  大曲库要求检测不阻塞主线程 → 调用方用 `Task.detached { try scan() }`（形状同
//  `ReclaimAreaCatalog`）。
//
// target: 两端共享（iOS + TingFiMac 白名单）。
//

import Foundation

enum DuplicateLibraryService {
    /// 一次扫描的结果（Sendable，可跨 actor 传递）。
    struct Snapshot: Sendable, Equatable {
        let groups: [DuplicateGroup]
        let scannedTrackCount: Int

        static let empty = Snapshot(groups: [], scannedTrackCount: 0)
    }

    /// 扫描整个曲库并分组。只做只读查询；不写库、不动磁盘。
    static func scan() throws -> Snapshot {
        let tracks = try LibraryReads.allTracks()
        guard !tracks.isEmpty else { return .empty }

        let fallbackArtistIds = tracks.reduce(into: [String: Int64]()) { result, track in
            guard let artistId = track.artistId else { return }
            result[track.stableId] = artistId
        }
        let artistNames = try LibraryReads.artistDisplayNames(
            forTrackStableIds: tracks.map(\.stableId),
            fallbackArtistIdsByStableId: fallbackArtistIds
        )
        let albumTitles = try LibraryReads.albumTitlesById()

        let candidates = tracks.map { track in
            DuplicateCandidate(
                stableId: track.stableId,
                title: track.title,
                artistName: artistNames[track.stableId] ?? "",
                albumTitle: track.albumId.flatMap { albumTitles[$0] },
                path: track.path,
                durationMs: track.durationMs,
                fileSize: track.fileSize,
                contentHash: track.contentHash
            )
        }

        let groups = DuplicateDetector.groups(from: candidates)
        AppLog.info(.general, "重复检测：扫描 \(tracks.count) 首，命中 \(groups.count) 组")
        return Snapshot(groups: groups, scannedTrackCount: tracks.count)
    }
}
