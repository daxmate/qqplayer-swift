// target: ios-only
//
//  LibraryBackupSettingsSection.swift
//  TingFi
//
//  设置 → 资料库 →「数据与备份」（P1-B10，2026-12-03）。
//  四个入口：导出资料库（JSON）/ 导入资料库 / 完整数据库备份 / 从备份恢复。
//
//  本视图只做入口、确认与结果提示；读库 / 合并 / SQLite backup 全部在 Service
//  （后台任务执行），视图层不触碰 DatabaseManager。
//

import SwiftUI
import UniformTypeIdentifiers

struct LibraryBackupSettingsSection: View {
    @State private var isExporting = false
    @State private var isBusy = false
    @State private var busyLabel = ""
    @State private var pendingShareURL: URL?
    @State private var shareURL: URL?
    @State private var isShowingShareSheet = false
    @State private var isShowingResult = false
    @State private var resultTitle = ""
    @State private var resultMessage = ""
    @State private var confirmation: ConfirmationKind?
    @State private var includePlayHistory = false

    private enum ConfirmationKind: Identifiable {
        case importArchive(URL)
        case restoreArchive(URL)

        var id: String {
            switch self {
            case let .importArchive(url): return "import-\(url.path)"
            case let .restoreArchive(url): return "restore-\(url.path)"
            }
        }
    }

    private var sqliteType: UTType {
        UTType(filenameExtension: "sqlite") ?? .data
    }

    var body: some View {
        Section {
            Toggle("library_export_include_history".localized, isOn: $includePlayHistory)

            Button(action: exportLibrary) {
                actionLabel(
                    title: isExporting ? "library_exporting".localized : "library_export_entry".localized,
                    systemImage: "square.and.arrow.up"
                )
            }
            .disabled(isBusy)

            Button(action: { isImporting = true }) {
                actionLabel(title: "library_import_entry".localized, systemImage: "square.and.arrow.down")
            }
            .disabled(isBusy)

            Button(action: fullBackup) {
                actionLabel(title: "library_full_backup_entry".localized, systemImage: "externaldrive")
            }
            .disabled(isBusy)

            Button(action: { isRestoring = true }) {
                actionLabel(title: "library_restore_entry".localized, systemImage: "arrow.counterclockwise.icloud")
            }
            .disabled(isBusy)
        } header: {
            Text("data_backup_section_title".localized)
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("data_backup_description".localized)
                if isBusy {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(busyLabel)
                    }
                }
            }
            .font(.caption)
            .foregroundColor(.secondary)
        }
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            handlePick(result, kind: { .importArchive($0) })
        }
        .fileImporter(
            isPresented: $isRestoring,
            allowedContentTypes: [sqliteType],
            allowsMultipleSelection: false
        ) { result in
            handlePick(result, kind: { .restoreArchive($0) })
        }
        .alert(confirmationTitle, isPresented: confirmationPresented) {
            Button(Localized.cancel, role: .cancel) { confirmation = nil }
            Button(confirmationButtonTitle, role: .destructive) { performConfirmed() }
        } message: {
            Text(confirmationMessage)
        }
        .alert(resultTitle, isPresented: $isShowingResult) {
            Button(Localized.ok, role: .cancel) {}
        } message: {
            Text(resultMessage)
        }
        .sheet(isPresented: $isShowingShareSheet) {
            if let shareURL {
                M3UActivityView(items: [shareURL])
            }
        }
    }

    @State private var isImporting = false
    @State private var isRestoring = false

    private func actionLabel(title: String, systemImage: String) -> some View {
        HStack {
            Image(systemName: systemImage)
                .frame(width: 22)
            Text(title)
            Spacer()
        }
    }

    // MARK: - 导出

    private func exportLibrary() {
        guard !isBusy else { return }
        isBusy = true
        isExporting = true
        busyLabel = "library_exporting".localized
        Task {
            do {
                let includeHistory = includePlayHistory
                let result = try await LibraryBackupExportService.makeTemporaryBackup(
                    includePlayHistory: includeHistory
                )
                await MainActor.run {
                    pendingShareURL = result.url
                    shareURL = result.url
                    isShowingShareSheet = true
                    isBusy = false
                    isExporting = false
                }
            } catch {
                await MainActor.run {
                    isBusy = false
                    isExporting = false
                    presentResult(
                        title: "library_backup_failed_title".localized,
                        message: error.localizedDescription
                    )
                }
            }
        }
    }

    // MARK: - 完整备份

    private func fullBackup() {
        guard !isBusy else { return }
        isBusy = true
        busyLabel = "library_backup_in_progress".localized
        Task.detached(priority: .userInitiated) {
            do {
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("tingfi-db-backup", isDirectory: true)
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let url = directory.appendingPathComponent(LibraryBackupDatabaseService.defaultFileName())
                let bytes = try LibraryBackupDatabaseService.snapshot(to: url)
                let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                await MainActor.run {
                    isBusy = false
                    shareURL = url
                    isShowingShareSheet = true
                    presentResult(
                        title: "library_backup_done_title".localized,
                        message: "library_full_backup_done_message".localized(with: size)
                    )
                }
            } catch {
                await MainActor.run {
                    isBusy = false
                    presentResult(
                        title: "library_backup_failed_title".localized,
                        message: error.localizedDescription
                    )
                }
            }
        }
    }

    // MARK: - 选择文件 → 确认

    private func handlePick(
        _ result: Result<[URL], Error>,
        kind: (URL) -> ConfirmationKind
    ) {
        switch result {
        case let .success(urls):
            guard let url = urls.first else { return }
            confirmation = kind(url)
        case let .failure(error):
            presentResult(
                title: "library_backup_failed_title".localized,
                message: error.localizedDescription
            )
        }
    }

    private var confirmationTitle: String {
        switch confirmation {
        case .importArchive: return "library_import_confirm_title".localized
        case .restoreArchive: return "library_restore_confirm_title".localized
        case nil: return ""
        }
    }

    private var confirmationButtonTitle: String {
        switch confirmation {
        case .importArchive: return "import".localized
        case .restoreArchive: return "library_restore_action".localized
        case nil: return Localized.ok
        }
    }

    private var confirmationMessage: String {
        switch confirmation {
        case .importArchive: return "library_import_confirm_message".localized
        case .restoreArchive: return "library_restore_confirm_message".localized
        case nil: return ""
        }
    }

    private var confirmationPresented: Binding<Bool> {
        Binding(
            get: { confirmation != nil && !isBusy },
            set: { if !$0 { confirmation = nil } }
        )
    }

    // MARK: - 执行导入 / 恢复

    private func performConfirmed() {
        guard let confirmation else { return }
        self.confirmation = nil
        switch confirmation {
        case let .importArchive(url):
            importArchive(url)
        case let .restoreArchive(url):
            restoreArchive(url)
        }
    }

    private func importArchive(_ url: URL) {
        isBusy = true
        busyLabel = "library_import_in_progress".localized
        Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let summary = try LibraryBackupImportService.importArchive(from: url)
                await MainActor.run {
                    isBusy = false
                    presentResult(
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
                    presentResult(
                        title: "library_import_failed_title".localized,
                        message: error.localizedDescription
                    )
                }
            }
        }
    }

    private func restoreArchive(_ url: URL) {
        isBusy = true
        busyLabel = "library_restore_in_progress".localized
        Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                if let snapshotURL = LibraryBackupDatabaseService.autoSnapshotURL(kind: "PreRestore") {
                    _ = try LibraryBackupDatabaseService.snapshot(to: snapshotURL)
                }
                try LibraryBackupDatabaseService.restore(from: url)
                await MainActor.run {
                    isBusy = false
                    presentResult(
                        title: "library_restore_done_title".localized,
                        message: "library_restore_done_message".localized
                    )
                    NotificationCenter.default.post(name: .libraryNeedsRefresh, object: nil)
                }
            } catch {
                await MainActor.run {
                    isBusy = false
                    presentResult(
                        title: "library_restore_failed_title".localized,
                        message: error.localizedDescription
                    )
                }
            }
        }
    }

    private func presentResult(title: String, message: String) {
        resultTitle = title
        resultMessage = message
        isShowingResult = true
    }
}

#Preview {
    Form {
        LibraryBackupSettingsSection()
    }
}
