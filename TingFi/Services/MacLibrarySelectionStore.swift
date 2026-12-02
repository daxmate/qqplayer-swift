//
//  MacLibrarySelectionStore.swift
//  TingFi
//
//  「菜单层可见的当前歌单」镜像（2026-12-02）：
//  macOS 菜单（TingFiMacApp .commands）拿不到 MacLibraryView 的 @State，
//  所以主窗把侧栏选中项搬运到这里，「文件 → 导出当前歌单为 M3U…」据此
//  决定目标歌单与置灰状态。
//
//  职责边界：只做选择 id 的镜像；选择语义（哪些算自建歌单、失效如何回退）
//  仍由 MacLibrarySelection 定义，本类不重复判定。
//  放共享层 TingFi/Services/ 的原因同 MacLibrarySelection：纯逻辑可单测，
//  且 iOS target 也要能编译（TingFi/Mac/** 不在 iOS target 内）。
//

import Foundation
import Observation

@MainActor
@Observable
final class MacLibrarySelectionStore {
    /// 菜单共享单例（TingFiMacApp 读取，MacLibraryView 写入）。
    static let shared = MacLibrarySelectionStore()

    /// 当前选中的用户自建歌单 id；选中一级分区 / 自动歌单 / 推荐页时为 nil。
    private(set) var selectedUserPlaylistId: Int64?

    /// 保留 internal 以便单测新建实例（不碰共享单例）。
    init() {}

    /// 把侧栏当前选中项镜像进来。
    func update(_ selection: MacLibrarySelection) {
        switch selection {
        case let .userPlaylist(id):
            selectedUserPlaylistId = id
        case .section, .recommendations, .smartPlaylist:
            selectedUserPlaylistId = nil
        }
    }
}
