// target: ios-only
//
//  LibraryBackupSettingsSection.swift
//  TingFi
//
//  设置 → 资料库 →「导出曲库备份」（2026-12-01 B10）。
//  本视图只做入口与状态（进行中 / 成功摘要 / 失败提示 / 系统分享），
//  读库、组 JSON、写临时文件全部在 LibraryBackupExportService（后台执行）。
//

import SwiftUI

struct LibraryBackupSettingsSection: View {
    @State private var isExporting = false
    @State private var pendingShareURL: URL?
    @State private var shareURL: URL?
    @State private var isShowingShareSheet = false
    @State private var isShowingSuccess = false
    @State private var successMessage = ""
    @State private var isShowingError = false
    @State private var errorMessage = ""

    var body: some View {
        Section {
            Button(action: exportBackup) {
                HStack {
                    Image(systemName: "square.and.arrow.up")
                        .foregroundColor(.blue)
                        .font(.system(size: DesignTokens.font20))
                    Text(isExporting ? "library_backup_exporting".localized : "library_backup_entry".localized)
                        .foregroundColor(.primary)
                    Spacer()
                    if isExporting {
                        ProgressView()
                    }
                }
            }
            .disabled(isExporting)
        } footer: {
            Text("library_backup_description".localized)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .glassClearRowBackground()
        .alert("library_backup_done_title".localized, isPresented: $isShowingSuccess) {
            Button("library_backup_share_action".localized) {
                shareURL = pendingShareURL
                isShowingShareSheet = true
            }
            Button(Localized.done, role: .cancel) {}
        } message: {
            Text(successMessage)
        }
        .alert("library_backup_failed_title".localized, isPresented: $isShowingError) {
            Button(Localized.ok, role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
        .sheet(isPresented: $isShowingShareSheet) {
            if let shareURL {
                M3UActivityView(items: [shareURL])
            }
        }
    }

    private func exportBackup() {
        guard !isExporting else { return }
        isExporting = true
        Task {
            do {
                let result = try await LibraryBackupExportService.makeTemporaryBackup()
                AppLog.info(.general, "📤 曲库备份导出完成：\(result.summary.fileName)")
                successMessage = completionMessage(result.summary)
                pendingShareURL = result.url
                isShowingSuccess = true
            } catch {
                AppLog.error(.general, "❌ 曲库备份导出失败：\(error)")
                errorMessage = "library_backup_failed_message".localized(with: error.localizedDescription)
                isShowingError = true
            }
            isExporting = false
        }
    }

    private func completionMessage(_ summary: LibraryBackupSummary) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(summary.byteCount), countStyle: .file)
        return "library_backup_done_message".localized(
            with: summary.trackCount,
            summary.playlistCount,
            size
        )
    }
}

#Preview {
    Form {
        LibraryBackupSettingsSection()
    }
}
