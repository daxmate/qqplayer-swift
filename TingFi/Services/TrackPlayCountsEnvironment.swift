import SwiftUI

//
//  TrackPlayCountsEnvironment.swift
//  TingFi
//
//  播放次数数据源的视图层注入通道（2026-12-02 结构棘轮修复）。
//  视图层不再直连 TrackPlayCountsProvider.shared：默认值只在本文件（非视图文件）出现，
//  视图通过 @Environment(\.playCountsProvider) 读取，便于测试替换。
//

protocol TrackPlayCountsProviding: Sendable {
    func playCounts() async -> [String: Int]
}

private struct PlayCountsProviderKey: EnvironmentKey {
    static let defaultValue: any TrackPlayCountsProviding = TrackPlayCountsProvider.shared
}

extension EnvironmentValues {
    /// 播放次数数据源（默认 = 进程内共享聚合器）。
    var playCountsProvider: any TrackPlayCountsProviding {
        get { self[PlayCountsProviderKey.self] }
        set { self[PlayCountsProviderKey.self] = newValue }
    }
}
