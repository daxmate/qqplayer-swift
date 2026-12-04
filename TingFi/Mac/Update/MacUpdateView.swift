//  ⚠️ 2026-12-04 起更新入口由 Sparkle 接管（见 SparkleUpdater.swift），本文件保留待真机验证后移除。
//
//  MacUpdateView.swift
//  TingFi
//  TingFiMac target only.
//
//  更新窗内容：检查中 / 已是最新 / 发现新版本（markdown 说明）/
//  下载进度 / 校验中 / 已就绪 / 失败。
//  视觉遵循既有玻璃与设计令牌：窗口底由 NSWindow 透明 + regularMaterial 承担。
//

import SwiftUI

struct MacUpdateView: View {
    @Environment(MacUpdateController.self) private var updater
    @Environment(\.appAccentColor) private var accentColor

    var body: some View {
        VStack(spacing: DesignTokens.space0) {
            header
            Divider()
            stateContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, DesignTokens.space20)
                .padding(.vertical, DesignTokens.space16)
            Divider()
            footer
        }
        .frame(width: 560, height: 620)
        .background(.regularMaterial)
    }

    // MARK: - 头部

    private var header: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space2) {
            Text("update.window_title".localized)
                .font(.system(size: DesignTokens.font18, weight: .semibold))
            Text("update.current_version".localized(with: updater.currentVersionString))
                .font(.system(size: DesignTokens.font12))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, DesignTokens.space20)
        .padding(.top, DesignTokens.space16)
        .padding(.bottom, DesignTokens.space12)
    }

    // MARK: - 状态区

    @ViewBuilder
    private var stateContent: some View {
        switch updater.phase {
        case .idle:
            UpdateStateMessage(
                systemImage: "arrow.triangle.2.circlepath",
                title: "update.not_checked".localized,
                detail: nil
            )
        case .checking:
            VStack(spacing: DesignTokens.space12) {
                ProgressView()
                    .controlSize(.small)
                Text("update.checking".localized)
                    .font(.system(size: DesignTokens.font13))
                    .foregroundColor(.secondary)
            }
            .frame(maxHeight: .infinity)
        case .upToDate(let version):
            UpdateStateMessage(
                systemImage: "checkmark.circle",
                title: "update.up_to_date".localized,
                detail: "update.up_to_date_detail".localized(with: version.displayString)
            )
        case .available(let release):
            availableContent(release)
        case .downloading(let release):
            downloadingContent(release)
        case .verifying(let release, let stage):
            verifyingContent(release, stage: stage)
        case .ready(_, let url):
            readyContent(url)
        case .failed(let failure):
            failedContent(failure)
        }
    }

    private func availableContent(_ release: UpdateRelease) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.space12) {
            Text("update.available_title".localized)
                .font(.system(size: DesignTokens.font16, weight: .semibold))
            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text("update.current_version".localized(with: updater.currentVersionString))
                Text("update.new_version".localized(with: release.version.displayString))
            }
            .font(.system(size: DesignTokens.font12))
            .foregroundColor(.secondary)

            if release.notesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Spacer(minLength: DesignTokens.space0)
            } else {
                VStack(alignment: .leading, spacing: DesignTokens.space6) {
                    Text("update.notes_title".localized)
                        .font(.system(size: DesignTokens.font13, weight: .semibold))
                    ScrollView {
                        UpdateNotesView(markdown: release.notesMarkdown)
                            .padding(.trailing, DesignTokens.space8)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func downloadingContent(_ release: UpdateRelease) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.space12) {
            Text("update.new_version".localized(with: release.version.displayString))
                .font(.system(size: DesignTokens.font13, weight: .semibold))
            if updater.progress.total > 0 {
                ProgressView(value: progressFraction)
                    .progressViewStyle(.linear)
                    .tint(accentColor)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(accentColor)
            }
            HStack {
                Text(progressText)
                    .font(.system(size: DesignTokens.font12))
                    .foregroundColor(.secondary)
                Spacer()
                Text(speedText)
                    .font(.system(size: DesignTokens.font12))
                    .foregroundColor(.secondary)
            }
            Text("update.downloading".localized)
                .font(.system(size: DesignTokens.font12))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func verifyingContent(_ release: UpdateRelease, stage: MacUpdateController.VerifyStage) -> some View {
        VStack(spacing: DesignTokens.space12) {
            ProgressView()
                .controlSize(.small)
            Text(stage == .checksum ? "update.verifying_checksum".localized : "update.verifying_signature".localized)
                .font(.system(size: DesignTokens.font13))
                .foregroundColor(.secondary)
            Text("update.new_version".localized(with: release.version.displayString))
                .font(.system(size: DesignTokens.font12))
                .foregroundColor(.secondary)
        }
        .frame(maxHeight: .infinity)
    }

    private func readyContent(_ url: URL) -> some View {
        VStack(spacing: DesignTokens.space12) {
            Image(systemName: "checkmark.seal")
                .font(.system(size: DesignTokens.font40, weight: .regular))
                .foregroundColor(accentColor)
            Text("update.ready_title".localized)
                .font(.system(size: DesignTokens.font16, weight: .semibold))
            Text("update.install_instructions".localized)
                .font(.system(size: DesignTokens.font13))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text("update.quit_hint".localized)
                .font(.system(size: DesignTokens.font12))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(url.lastPathComponent)
                .font(.system(size: DesignTokens.font12))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, DesignTokens.space16)
    }

    private func failedContent(_ failure: MacUpdateController.Failure) -> some View {
        VStack(spacing: DesignTokens.space12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: DesignTokens.font32, weight: .regular))
                .foregroundColor(.orange)
            Text("update.failed_title".localized)
                .font(.system(size: DesignTokens.font16, weight: .semibold))
            Text(failureMessage(failure))
                .font(.system(size: DesignTokens.font13))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if !failure.detail.isEmpty {
                Text(failure.detail)
                    .font(.system(size: DesignTokens.font12))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .truncationMode(.tail)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, DesignTokens.space16)
    }

    // MARK: - 底部按钮

    @ViewBuilder
    private var footer: some View {
        HStack(spacing: DesignTokens.space8) {
            Spacer(minLength: DesignTokens.space0)
            footerButtons
        }
        .padding(.horizontal, DesignTokens.space20)
        .padding(.vertical, DesignTokens.space12)
    }

    @ViewBuilder
    private var footerButtons: some View {
        switch updater.phase {
        case .idle, .checking:
            Button("update.close".localized) { updater.dismiss() }
                .keyboardShortcut(.cancelAction)
        case .upToDate:
            Button("update.close".localized) { updater.dismiss() }
                .keyboardShortcut(.defaultAction)
        case .available:
            Button("update.later".localized) { updater.dismiss() }
            Button("update.skip_version".localized) { updater.skipVersion() }
            Button("update.download".localized) { updater.download() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
        case .downloading:
            Button("update.cancel".localized) { updater.cancelDownload() }
                .keyboardShortcut(.cancelAction)
        case .verifying:
            EmptyView()
        case .ready:
            Button("update.show_in_finder".localized) { updater.revealInstaller() }
            Button("update.open_installer".localized) { updater.openInstaller() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
        case .failed:
            Button("update.open_release_page".localized) { updater.openReleasePage() }
            Button("update.retry".localized) { updater.retry() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
        }
    }

    // MARK: - 辅助

    private var progressFraction: Double {
        guard updater.progress.total > 0 else { return 0 }
        return min(max(Double(updater.progress.bytes) / Double(updater.progress.total), 0), 1)
    }

    private var progressText: String {
        "update.download_progress".localized(
            with: Self.byteCount(updater.progress.bytes),
            Self.byteCount(updater.progress.total)
        )
    }

    private var speedText: String {
        "update.download_speed".localized(with: Self.byteCount(Int64(updater.progress.bytesPerSecond)))
    }

    private func failureMessage(_ failure: MacUpdateController.Failure) -> String {
        switch failure.reason {
        case .check: return "update.error.check".localized
        case .download: return "update.error.download".localized
        case .checksum: return "update.error.checksum".localized
        case .signature: return "update.error.signature".localized
        case .missingAsset: return "update.error.missing_asset".localized
        }
    }

    private static func byteCount(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(value, 0), countStyle: .file)
    }
}

// MARK: - 状态提示

private struct UpdateStateMessage: View {
    let systemImage: String
    let title: String
    let detail: String?

    var body: some View {
        VStack(spacing: DesignTokens.space12) {
            Image(systemName: systemImage)
                .font(.system(size: DesignTokens.font32, weight: .regular))
                .foregroundColor(.secondary)
            Text(title)
                .font(.system(size: DesignTokens.font16, weight: .semibold))
            if let detail {
                Text(detail)
                    .font(.system(size: DesignTokens.font13))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Markdown 说明

private struct UpdateNotesView: View {
    let markdown: String

    var body: some View {
        let blocks = UpdateNotesParser.blocks(from: markdown)
        VStack(alignment: .leading, spacing: DesignTokens.space6) {
            ForEach(blocks.indices, id: \.self) { index in
                row(for: blocks[index])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func row(for block: UpdateNotesParser.Block) -> some View {
        switch block {
        case .heading(let text):
            Text(inlineMarkdown(text))
                .font(.system(size: DesignTokens.font13, weight: .semibold))
                .padding(.top, DesignTokens.space4)
        case .bullet(let text):
            HStack(alignment: .top, spacing: DesignTokens.space6) {
                Text("•")
                    .font(.system(size: DesignTokens.font13))
                Text(inlineMarkdown(text))
                    .font(.system(size: DesignTokens.font13))
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .paragraph(let text):
            Text(inlineMarkdown(text))
                .font(.system(size: DesignTokens.font13))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func inlineMarkdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

enum UpdateNotesParser {
    enum Block: Equatable {
        case heading(String)
        case bullet(String)
        case paragraph(String)
    }

    static func blocks(from markdown: String) -> [Block] {
        var blocks: [Block] = []
        for rawLine in markdown.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                let text = String(line.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { blocks.append(.heading(text)) }
                continue
            }
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
                let text = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { blocks.append(.bullet(text)) }
                continue
            }
            blocks.append(.paragraph(line))
        }
        return blocks
    }
}
