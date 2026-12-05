//
//  MacHelpers.swift
//  TingFi
//
//  Shared helpers for the macOS UI (TingFiMac target only).
//

import AppKit
import Foundation
import UniformTypeIdentifiers

enum MacTimeFormat {
    /// "m:ss" — matches the iOS player label format.
    static func format(_ time: TimeInterval) -> String {
        let safeTime = time.isFinite ? max(0, time) : 0
        let minutes = Int(safeTime) / 60
        let seconds = Int(safeTime) % 60
        return String(format: "%d:%02d", minutes, seconds)
    }
}

extension NSItemProvider {
    /// 把拖入的 fileURL provider 异步解出本地 URL（Finder 文件拖拽走
    /// public.file-url，值为 NSURL/Data 两种形态都可能，双兼容）。
    ///
    /// nonisolated(nonsending)：provider 是主线程拖放回调交来的非 Sendable 对象；
    /// 本方法只是注册 completion 后挂起等 continuation，不跨执行器，标成 nonsending
    /// 后就不再需要把 provider「送」到并发执行器（Swift 6 的 sending 检查）。
    nonisolated(nonsending) func loadFileURL() async -> URL? {
        await withCheckedContinuation { continuation in
            loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let data = item as? Data,
                          let path = String(data: data, encoding: .utf8) {
                    continuation.resume(returning: URL(fileURLWithPath: path))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

// Track is shared Core (Equatable only). The macOS table/list views need
// Identifiable + Hashable; the conformance lives here so the iOS target is
// untouched. Track already exposes `id: Int64?`, which satisfies Identifiable.
extension Track: Identifiable, Hashable {
    func hash(into hasher: inout Hasher) {
        hasher.combine(stableId)
    }
}

/// Table row wrapper with a non-optional identity.
///
/// `Track.id` is an optional database primary key (`Int64?`); using it as the
/// `Table` element identity breaks SwiftUI's selection mechanism on macOS
/// (rows never highlight on click and the double-click primary action never
/// fires). Every other list in the codebase uses the non-optional `stableId`
/// (`ForEach(..., id: \.stableId)` / `List(..., id: \.stableId)`) — this
/// wrapper does the same for `Table`.
struct MacTrackRow: Identifiable, Hashable {
    let id: String
    let track: Track

    static func == (lhs: MacTrackRow, rhs: MacTrackRow) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}
