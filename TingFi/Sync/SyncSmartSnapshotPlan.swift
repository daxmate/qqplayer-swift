//
//  SyncSmartSnapshotPlan.swift
//  TingFi
//
//  P1b-2（2026-12-03）：智能源「整组勾选 = 快照」的**纯逻辑**收口（零 IO、零 UI）。
//
//  背景：下载方向（iPhone → Mac）的对端清单里也有三个自动歌单（`@smart:*`），
//  但选择入口只认本端（`source == .local`）→ 行显示正常却点了没反应（用户 2026-12-03）。
//  本文件只回答两件事：
//   1. 分页结果怎么聚合成快照（去非法 / 去重 / 排序 —— 复用 `SyncFetchRequest.normalize`）
//   2. 一次勾选该落成什么动作（写快照 / 删快照 / 空结果不写）
//  取数（本端 DB 分页 / 对端帧 15 分页）与代际守卫由 `MacSyncContentModel` 负责。
//

import Foundation

/// 智能源快照的提交方案（纯值；调用方只按方案落库，不再二次判断）。
enum SyncSmartSnapshotPlan: Equatable, Sendable {
    /// 写入快照（路径已归一：去非法 / 去重 / 升序）。
    case write(paths: [String])
    /// 删除快照（取消勾选）。
    case remove
    /// 没有曲目 → 不写入（调用方给「没有找到歌曲」提示）。
    case empty

    /// 勾选决策：已选 → 删；否则聚合分页结果，空结果不写。
    static func decide(isSelected: Bool, pagePaths: [[String]]) -> SyncSmartSnapshotPlan {
        if isSelected { return .remove }
        let paths = relativePaths(fromPagePaths: pagePaths)
        return paths.isEmpty ? .empty : .write(paths: paths)
    }

    /// 分页结果聚合：逐页拼接 → 归一（去非法 / 去重 / 升序）。
    /// 快照只关心路径集合（成员顺序不是契约），排序让结果可复现、可断言。
    static func relativePaths(fromPagePaths pages: [[String]]) -> [String] {
        SyncFetchRequest.normalize(pages.flatMap { $0 })
    }
}

/// 异步取数的代际令牌：方向切换 / 关闭面板都会递增代际 → 旧结果不得写入。
struct SyncSmartSnapshotToken: Equatable, Sendable {
    let generation: Int

    func isCurrent(_ current: Int) -> Bool { generation == current }
}
