//
//  MacTestStubs.swift
//  TingFiMacTests
//
//  编译替身（不复制任何生产实现；签名漂移即编译失败 = fail-closed）：
//   - String.localized：生产实现在 TingFi/Helpers/LocalizationHelper.swift，
//     牵连 AppLanguage 热切换（IO 图），本 target 只编纯逻辑源码。
//   - SmartPlaylistStore / LibraryReads：MacIdleLastPlayed 的数据库入口。测试只覆盖
//     纯选择逻辑（select / preservedQueue），这两个入口在测试里不被调用。
//   - SyncCollectionSelection / SyncUIPlaylistOption / SyncUITrackOption /
//     SyncTransferDirection / SyncPeerLibraryClient.ClientError：SyncUIDirectionContent.swift
//     引用的数据形状，生产定义在 SyncUIState.swift / SyncCollectionSelection.swift /
//     SyncCollectionSelection+Bundle.swift（这三个文件拖入 DB / 传输依赖闭包）。
//     被测试的是 SyncUIDirectionContent.swift 里的真实决策函数，不是这些形状。
//

import Foundation

// MARK: - 本地化替身（与 scripts/mac-legacy-cleanup-harness 同形）

extension String {
    var localized: String { self }

    func localized(with arguments: CVarArg...) -> String {
        String(format: self, arguments: arguments)
    }
}

// MARK: - MacIdleLastPlayed 的 DB 入口替身（测试不触达）

enum SmartPlaylistStore {
    static func recentPlayedTracks() throws -> [Track] { [] }
}

enum LibraryReads {
    static func track(stableId: String) throws -> Track? { nil }

    static func artistDisplayName(forTrackStableId stableId: String, fallbackArtistId: Int64?) throws -> String? {
        nil
    }
}

// MARK: - SyncUIDirectionContent 的数据形状替身

enum SyncTransferDirection: Equatable, Sendable {
    case upload
    case download
}

struct SyncUIPlaylistOption: Equatable, Sendable, Identifiable {
    var id: String
    var title: String
    var trackCount: Int

    init(id: String, title: String, trackCount: Int) {
        self.id = id
        self.title = title
        self.trackCount = trackCount
    }
}

struct SyncUITrackOption: Equatable, Sendable, Identifiable {
    var relativePath: String
    var title: String
    var artistName: String?
    var fileSize: Int64?

    var id: String { relativePath }
}

enum SyncCollectionSelection: Equatable, Sendable {
    static let favoritesPlaylistID = "@favorites"
    static let maxPlaylistIDLength = 128

    /// compile-only：本文件只负责让 SyncUIDirectionContent 的 mapper 能编译；
    /// 这些 mapper 不在本次测试范围内，故这里刻意不实现生产校验逻辑（避免测副本）。
    static func isValidPlaylistID(_ id: String) -> Bool { !id.isEmpty }
}

struct SyncUILibraryFacts: Equatable, Sendable {
    var trackCount: Int
    var totalBytes: Int64

    /// compile-only（格式化与断言无关；生产实现见 SyncUIState.swift）。
    var sizeText: String { "\(totalBytes) B" }
}

enum SyncUISizeText {
    /// compile-only：生产的字节格式化不参与本次断言。
    static func humanReadable(bytes: Int64) -> String { "\(bytes) B" }
}

enum SyncPeerLibraryClient {
    enum ClientError: Error, Equatable, Sendable {
        case sessionNotReady
        case timeout
        case cancelled
        case sessionClosed
        case sendFailed(String)
    }
}
