//
//  MacTestSupport.swift
//  TingFiMacTests
//
//  共享夹具：独立 UserDefaults suite、Track 构造、本地化替身。
//  不复制任何生产实现——Track / UserDefaults 语义一律来自生产源码。
//

import Foundation
import XCTest

enum MacTestSupport {
    /// 每个用例独立 suite：互不污染，也不会写进本机 TingFi 的真实偏好。
    static func freshDefaults(_ name: String) -> UserDefaults {
        let suite = "com.daxmate.tingfi.mac-tests.\(name)"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        guard let defaults = UserDefaults(suiteName: suite) else {
            fatalError("无法创建 UserDefaults suite：\(suite)")
        }
        // suite 可能残留旧值：清空后再用（首次创建时这一步是空操作）。
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    /// 最小可用 Track（纯值；测试不落库）。
    static func makeTrack(
        stableId: String = "stable-1",
        title: String = "Song",
        artistId: Int64? = nil,
        path: String = "/music/song.m4a"
    ) -> Track {
        Track(
            id: nil,
            stableId: stableId,
            albumId: nil,
            artistId: artistId,
            title: title,
            genre: nil,
            trackNo: nil,
            discNo: nil,
            durationMs: nil,
            sampleRate: nil,
            bitDepth: nil,
            channels: nil,
            path: path,
            fileSize: nil,
            modificationDate: nil,
            contentHash: nil,
            replaygainTrackGain: nil,
            replaygainAlbumGain: nil,
            replaygainTrackPeak: nil,
            replaygainAlbumPeak: nil,
            replaygainSource: nil,
            replaygainAnalysisState: nil,
            replaygainAnalyzedAt: nil,
            replaygainAlbumAnalysisAt: nil,
            isOffline: nil
        )
    }
}
