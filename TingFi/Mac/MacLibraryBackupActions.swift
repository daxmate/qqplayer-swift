//
//  MacLibraryBackupActions.swift
//  TingFi
// target: macos-only
//
//  macOS「文件 → 导出曲库备份…」的动作层（TingFiMac target only）。
//  与 MacFileMenuCommands / MacM3UActions 同层：不依赖任何视图状态，菜单在
//  主窗关闭 / 迷你模式下也可用；导出本身在后台执行，进行中菜单项禁用、完成后弹摘要。
//

import AppKit
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class MacLibraryBackupController {
    /// 菜单项据此显示「正在导出…」并禁用，避免重复点击。
    private(set) var isExporting = false

    func exportBackup() {
        guard !isExporting else { return }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = LibraryBackupExportService.defaultFileName()
        guard panel.runModal() == .OK, let url = panel.url else { return }

        isExporting = true
        Task {
            do {
                let summary = try await LibraryBackupExportService.export(to: url)
                AppLog.info(.general, "📤 曲库备份导出完成：\(summary.fileName)")
                presentSuccess(summary)
            } catch {
                AppLog.error(.general, "❌ 曲库备份导出失败：\(error)")
                presentFailure(error)
            }
            isExporting = false
        }
    }

    private func presentSuccess(_ summary: LibraryBackupSummary) {
        let size = ByteCountFormatter.string(fromByteCount: Int64(summary.byteCount), countStyle: .file)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "library_backup_done_title".localized
        alert.informativeText = "library_backup_done_message".localized(
            with: summary.trackCount,
            summary.playlistCount,
            size
        )
        alert.addButton(withTitle: Localized.ok)
        alert.runModal()
    }

    private func presentFailure(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "library_backup_failed_title".localized
        alert.informativeText = "library_backup_failed_message".localized(with: error.localizedDescription)
        alert.addButton(withTitle: Localized.ok)
        alert.runModal()
    }
}
