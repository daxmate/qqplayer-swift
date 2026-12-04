//  ⚠️ 2026-12-04 起更新入口由 Sparkle 接管（见 SparkleUpdater.swift），本文件保留待真机验证后移除。
//
//  UpdateFeedModels.swift
//  TingFi
//
//  更新源（GitHub Release / 站点 latest.json）的公共数据模型（纯逻辑）。
//

import Foundation

/// 机器架构（与站点清单 assets 的键、GitHub 资产文件名后缀一一对应）。
enum UpdateArchitecture: String, CaseIterable, Sendable {
    case arm64
    case x86_64

    /// 机器**真实**架构：Rosetta 下运行的 x86_64 进程也判 arm64。
    static var current: UpdateArchitecture {
        #if arch(arm64)
            return .arm64
        #else
            var value: Int32 = 0
            var size = MemoryLayout<Int32>.size
            let result = sysctlbyname("hw.optional.arm64", &value, &size, nil, 0)
            return result == 0 && value == 1 ? .arm64 : .x86_64
        #endif
    }
}

/// 一个可下载资产（每条源各自带自己的 sha256，下载后按来源校验）。
struct UpdateAsset: Equatable, Sendable {
    let url: URL
    /// 小写 64 位 hex。
    let sha256: String
    /// 期望字节数（清单/API 提供时用于进度条；缺省时用下载回调的总量）。
    let byteCount: Int64?
}

/// 一次检查得出的「有更新」结果。
struct UpdateRelease: Equatable, Sendable {
    let version: UpdateVersion
    let notesMarkdown: String
    let releasePageURL: URL?
    /// GitHub 资产（sha256 已解析；取不到 sha256 时为 nil）
    let githubAsset: UpdateAsset?
    /// 站点镜像资产（同架构、同版本才有）
    let siteAsset: UpdateAsset?

    /// 主下载源：GitHub 优先。
    var primaryAsset: UpdateAsset? { githubAsset ?? siteAsset }

    /// 切源镜像：仅当与主源不是同一个 URL。
    var mirrorAsset: UpdateAsset? {
        guard let githubAsset, let siteAsset, siteAsset.url != githubAsset.url else { return nil }
        return siteAsset
    }
}

/// 检查失败（UI 按 reason 选文案，detail 只进日志/次要说明）。
struct UpdateCheckFailure: Error, Equatable, Sendable {
    enum Reason: String, Equatable, Sendable {
        case network
        case invalidResponse
        case missingAsset
    }

    let reason: Reason
    let detail: String
}

enum UpdateCheckResult: Equatable, Sendable {
    case upToDate(current: UpdateVersion)
    case available(UpdateRelease)
    case failed(UpdateCheckFailure)
}
