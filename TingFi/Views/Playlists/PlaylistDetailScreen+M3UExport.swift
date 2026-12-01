// target: ios-only
//
//  PlaylistDetailScreen+M3UExport.swift
//  TingFi
//
//  歌单详情页「导出为 M3U…」的 iOS 侧流程：
//    取文本（AppCoordinator.m3uExportDocument）→ 空歌单先确认 → 写临时目录 →
//    弹系统分享面板（UIActivityViewController）。
//  文本生成与路径策略在 Services，视图只管落盘位置与交互。
//

import SwiftUI

extension PlaylistDetailScreen {
    /// 菜单入口：先取文档，空歌单先弹确认（允许导出，但明确提示）。
    func requestM3UExport() {
        do {
            let document = try appCoordinator.m3uExportDocument(for: playlist)
            if document.text == M3UCodec.encode(entries: []) {
                showM3UEmptyExportConfirm = true
                return
            }
            presentM3UExport(document)
        } catch {
            presentM3UExportError(error)
        }
    }

    /// 空歌单确认后的「仍要导出」。
    func performM3UExport() {
        do {
            presentM3UExport(try appCoordinator.m3uExportDocument(for: playlist))
        } catch {
            presentM3UExportError(error)
        }
    }

    // MARK: - 落盘与分享

    private func presentM3UExport(_ document: M3UExportDocument) {
        do {
            // 每次导出独立子目录：同名歌单重复导出不会互相覆盖，且便于系统清理临时区。
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("tingfi-m3u-export", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(document.fileName)
            try document.text.write(to: url, atomically: true, encoding: .utf8)
            m3uExportFileURL = url
            showM3UExportSheet = true
            AppLog.info(.general, "📤 M3U 导出：\(document.fileName)")
        } catch {
            presentM3UExportError(error)
        }
    }

    private func presentM3UExportError(_ error: Error) {
        m3uExportErrorMessage = M3UPlaylistError.message(for: error)
        showM3UExportError = true
    }
}
