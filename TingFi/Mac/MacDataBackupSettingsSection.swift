// target: macos-only
//
//  MacDataBackupSettingsSection.swift
//  TingFi
//
//  设置 →「音乐库」→「数据与备份」（P1-B10，2026-12-03）。
//  与 iOS 同一套 Service：导出 / 导入 JSON、完整 SQLite 备份、从备份恢复。
//  面板与提示在 mac 侧用 AppKit；耗时工作在后台任务执行。
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MacDataBackupSettingsSection: View {
    @State private var isBusy = false
    @State private var busyLabel = ""
    @State private var includePlayHistory = false

    var body: some View {
        Section {
            Toggle("library_export_include_history".localized, isOn: $includePlayHistory)

            Button(action: exportLibrary) {
                Label(
                    isBusy ? busyLabel : "library_export_entry".localized,
                    systemImage: "square.and.arrow.up"
                )
            }
            .disabled(isBusy)

            Button(action: importLibrary) {
                Label("library_import_entry".localized, systemImage: "square.and.arrow.down")
            }
            .disabled(isBusy)

            Button(action: fullBackup) {
                Label("library_full_backup_entry".localized, systemImage: "externaldrive")
            }
            .disabled(isBusy)

            Button(action: restoreBackup) {
                Label("library_restore_entry".localized, systemImage: "arrow.counterclockwise.icloud")
            }
            .disabled(isBusy)
        } header: {
            Text("data_backup_section_title".localized)
                .settingsAnchor(MacSettingsCatalog.libraryDataBackup)
        } footer: {
            Text("data_backup_description".localized)
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    // MARK: - 导出

    private func exportLibrary() {
        guard !isBusy else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = LibraryBackupExportService.defaultFileName()
        guard panel.runModal() == .OK, let url = panel.url else { return }

        isBusy = true
        busyLabel = "library_exporting".localized
        let includeHistory = includePlayHistory
        Task {
            do {
                let summary = try await LibraryBackupExportService.export(
                    to: url,
                    includePlayHistory: includeHistory
                )
                await MainActor.run {
                    isBusy = false
                    presentInfo(
                        title: "library_backup_done_title".localized,
                        message: "library_backup_done_message".localized(
                            with: summary.trackCount,
                            summary.playlistCount,
                            ByteCountFormatter.string(fromByteCount: Int64(summary.byteCount), countStyle: .file)
                        )
                    )
                }
            } catch {
                await MainActor.run {
                    isBusy = false
                    presentError(error)
                }
            }
        }
    }

    // MARK: - 导入

    private func importLibrary() {
        guard !isBusy else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard confirm(
            title: "library_import_confirm_title".localized,
            message: "library_import_confirm_message".localized,
            action: "import".localized
        ) else { return }

        isBusy = true
        busyLabel = "library_import_in_progress".localized
        Task.detached(priority: .userInitiated) {
            do {
                let summary = try LibraryBackupImportService.importArchive(from: url)
                await MainActor.run {
                    isBusy = false
                    presentInfo(
                        title: "library_import_done_title".localized,
                        message: "library_import_done_message".localized(
                            with: summary.createdTracks,
                            summary.updatedTracks,
                            summary.createdPlaylists + summary.copiedPlaylists,
                            summary.missingFiles
                        )
                    )
                    NotificationCenter.default.post(name: .libraryNeedsRefresh, object: nil)
                }
            } catch {
                await MainActor.run {
                    isBusy = false
                    presentError(error)
                }
            }
        }
    }

    // MARK: - 完整备份

    private func fullBackup() {
        guard !isBusy else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "sqlite") ?? .data]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = LibraryBackupDatabaseService.defaultFileName()
        guard panel.runModal() == .OK, let url = panel.url else { return }

        isBusy = true
        busyLabel = "library_backup_in_progress".localized
        Task.detached(priority: .userInitiated) {
            do {
                let bytes = try LibraryBackupDatabaseService.snapshot(to: url)
                await MainActor.run {
                    isBusy = false
                    presentInfo(
                        title: "library_backup_done_title".localized,
                        message: "library_full_backup_done_message".localized(
                            with: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                        )
                    )
                }
            } catch {
                await MainActor.run {
                    isBusy = false
                    presentError(error)
                }
            }
        }
    }

    // MARK: - 恢复

    private func restoreBackup() {
        guard !isBusy else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "sqlite") ?? .data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard confirm(
            title: "library_restore_confirm_title".localized,
            message: "library_restore_confirm_message".localized,
            action: "library_restore_action".localized
        ) else { return }

        isBusy = true
        busyLabel = "library_restore_in_progress".localized
        Task.detached(priority: .userInitiated) {
            do {
                if let snapshotURL = LibraryBackupDatabaseService.autoSnapshotURL(kind: "PreRestore") {
                    _ = try LibraryBackupDatabaseService.snapshot(to: snapshotURL)
                }
                try LibraryBackupDatabaseService.restore(from: url)
                await MainActor.run {
                    isBusy = false
                    presentInfo(
                        title: "library_restore_done_title".localized,
                        message: "library_restore_done_message".localized
                    )
                    NotificationCenter.default.post(name: .libraryNeedsRefresh, object: nil)
                }
            } catch {
                await MainActor.run {
                    isBusy = false
                    presentError(error)
                }
            }
        }
    }

    // MARK: - 提示

    private func confirm(title: String, message: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: Localized.cancel)
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func presentInfo(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: Localized.ok)
        alert.runModal()
    }

    private func presentError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "library_backup_failed_title".localized
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: Localized.ok)
        alert.runModal()
    }
}
