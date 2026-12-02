//
//  MacM3UActions.swift
//  TingFi
//
//  macOS 侧 M3U 歌单导入 / 导出的面板与结果提示（TingFiMac target only）。
//
//  与 MacFileMenuCommands 同一层：动作不依赖任何 View 的 @State / @Environment，
//  走单例入口（AppCoordinator.shared），菜单在主窗关闭 / 迷你模式下也可用。
//  编解码与匹配在 Services（M3UCodec / M3UTrackMatcher），本文件只负责选文件、写文件、弹提示。
//

import AppKit
import SwiftUI

@MainActor
enum MacM3UActions {
    // MARK: - 导入歌单…

    static func importPlaylist() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = M3UFileTypes.all
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let outcome = try AppCoordinator.shared.importM3UPlaylist(from: url)
            showImportSummary(outcome)
        } catch M3UPlaylistError.allUnmatched(let total) {
            showAlert(
                style: .informational,
                title: Localized.m3uImportNothingTitle,
                message: Localized.m3uImportNothingMessage(total: total)
            )
        } catch {
            showAlert(
                style: .warning,
                title: Localized.m3uImportFailedTitle,
                message: "m3u_import_failed_message".localized(with: M3UPlaylistError.message(for: error))
            )
        }
    }

    // MARK: - 导出为 M3U…

    static func exportPlaylist(_ playlist: Playlist) {
        let document: M3UExportDocument
        do {
            document = try AppCoordinator.shared.m3uExportDocument(for: playlist)
        } catch {
            showAlert(
                style: .warning,
                title: Localized.m3uExportFailedTitle,
                message: "m3u_export_failed_message".localized(with: M3UPlaylistError.message(for: error))
            )
            return
        }

        // 空歌单：允许导出（只有 #EXTM3U），但先给一次明确提示。
        if document.text == M3UCodec.encode(entries: []) {
            let confirm = NSAlert()
            confirm.alertStyle = .informational
            confirm.messageText = Localized.m3uExportEmptyTitle
            confirm.informativeText = Localized.m3uExportEmptyMessage
            confirm.addButton(withTitle: Localized.m3uExportContinue)
            confirm.addButton(withTitle: Localized.cancel)
            guard confirm.runModal() == .alertFirstButtonReturn else { return }
        }

        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = document.fileName
        panel.allowedContentTypes = M3UFileTypes.all
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            try document.text.write(to: url, atomically: true, encoding: .utf8)
            AppLog.info(.general, "📤 M3U 导出：\(url.lastPathComponent)")
        } catch {
            showAlert(
                style: .warning,
                title: Localized.m3uExportFailedTitle,
                message: "m3u_export_failed_message".localized(with: error.localizedDescription)
            )
        }
    }

    // MARK: - 导出当前歌单为 M3U…

    /// 「文件 → 导出当前歌单为 M3U…」：目标 = 侧栏当前选中的用户自建歌单。
    static func exportCurrentPlaylist() {
        guard let id = MacLibrarySelectionStore.shared.selectedUserPlaylistId else { return }
        guard let playlist = (try? LibraryReads.playlists())?.first(where: { $0.id == id }) else {
            showAlert(
                style: .warning,
                title: Localized.m3uExportFailedTitle,
                message: Localized.m3uExportPlaylistMissing
            )
            return
        }
        exportPlaylist(playlist)
    }

    // MARK: - 提示

    private static func showImportSummary(_ outcome: M3UImportOutcome) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = Localized.m3uImportSuccessTitle
        alert.informativeText = Localized.m3uImportSummary(
            playlist: outcome.playlist.title,
            total: outcome.totalEntries,
            matched: outcome.matchedCount,
            unmatched: outcome.unmatchedCount,
            duplicates: outcome.duplicateCount
        )
        alert.addButton(withTitle: Localized.ok)
        alert.runModal()
    }

    private static func showAlert(style: NSAlert.Style, title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: Localized.ok)
        alert.runModal()
    }
}
