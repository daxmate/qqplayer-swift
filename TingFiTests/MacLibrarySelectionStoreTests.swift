//
//  MacLibrarySelectionStoreTests.swift
//  TingFiTests
//
//  「文件 → 导出当前歌单为 M3U…」依赖的菜单镜像契约：
//  只有 .userPlaylist(id) 会给出导出目标，其余选中项必须置空（菜单置灰）。
//

import Testing

@testable import TingFi

@MainActor
@Suite("MacLibrarySelectionStore")
struct MacLibrarySelectionStoreTests {
    @Test("选中自建歌单 → 镜像该 id")
    func mirrorsUserPlaylist() {
        let store = MacLibrarySelectionStore()
        store.update(.userPlaylist(42))
        #expect(store.selectedUserPlaylistId == 42)
    }

    @Test("切到一级分区 → 置空")
    func clearsForSection() {
        let store = MacLibrarySelectionStore()
        store.update(.userPlaylist(42))
        store.update(.section(.tracks))
        #expect(store.selectedUserPlaylistId == nil)
    }

    @Test("切到推荐页 → 置空")
    func clearsForRecommendations() {
        let store = MacLibrarySelectionStore()
        store.update(.userPlaylist(42))
        store.update(.recommendations)
        #expect(store.selectedUserPlaylistId == nil)
    }

    @Test("切到自动歌单 → 置空")
    func clearsForSmartPlaylist() {
        let store = MacLibrarySelectionStore()
        store.update(.userPlaylist(42))
        store.update(.smartPlaylist(.recentAdded))
        #expect(store.selectedUserPlaylistId == nil)
    }
}
