//
//  MacFileMenuCommands.swift
//  QQPlayer
//
//  macOS「文件」菜单动作层（QQPlayerMac target only，2026-11-30 文件菜单 v1）。
//
//  为什么单独一层：菜单命令挂在 `QQPlayerMacApp.commands` 上，生命周期独立于主窗。
//  主窗关闭 / 迷你模式 / 设置窗在前台时菜单仍可点，动作因此**不得**依赖任何 View 的
//  @State / @Environment —— 全部走单例入口（MacImportService / AppCoordinator /
//  LibraryIndexer），与侧栏、拖拽导入、设置页共用同一条写路径。
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum MacFileMenuCommands {
    // MARK: - 导入音乐文件…（⌘O）

    /// 选文件 → 复用 `MacImportService.importFiles`（复制进曲库 + 触发重扫 + 主窗 toast）。
    /// 过滤格式由 `LibraryAudioFormats.allSupported` 推导，与扫描 / 拖拽共用同一份白名单。
    static func importMusicFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = LibraryAudioFormats.allSupported.compactMap {
            UTType(filenameExtension: $0)
        }
        panel.title = Localized.fileMenuImportMusic
        // 主窗可能已关闭：panel 自带窗口，不依赖任何现有 window。
        guard panel.runModal() == .OK else { return }

        let urls = panel.urls
        guard !urls.isEmpty else { return }

        Task {
            let result = await MacImportService.importFiles(urls)
            AppLog.info(
                .general,
                "📥 文件菜单导入：选中 \(urls.count)，导入 \(result.importedCount)，跳过 \(result.skippedCount)"
            )
        }
    }

    // MARK: - 新建播放列表…（⌘N）

    /// NSAlert + NSTextField 输入名称（不依赖主窗：迷你模式 / 设置窗前台也能用）。
    /// 唯一写入口 = `AppCoordinator.createPlaylist(title:)`；成功后 post `.playlistsChanged`
    /// （与侧栏一致），失败用既有 `playlist_create_failed` 文案弹错，不再静默关闭。
    static func newPlaylist() {
        let alert = NSAlert()
        alert.messageText = Localized.createNewPlaylist
        alert.informativeText = Localized.enterPlaylistName
        alert.addButton(withTitle: Localized.create)
        alert.addButton(withTitle: Localized.cancel)

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = Localized.playlistNamePlaceholder
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }

        do {
            let playlist = try AppCoordinator.shared.createPlaylist(title: title)
            NotificationCenter.default.post(name: .playlistsChanged, object: nil)
            AppLog.info(.ui, "➕ 文件菜单新建歌单：\(playlist.title)")
        } catch {
            AppLog.error(.ui, "❌ 文件菜单新建歌单失败：\(error)")
            let failure = NSAlert()
            failure.alertStyle = .warning
            failure.messageText = "error".localized
            failure.informativeText = "playlist_create_failed".localized(with: error.localizedDescription)
            failure.addButton(withTitle: Localized.ok)
            failure.runModal()
        }
    }

    // MARK: - 刷新音乐库

    /// 唯一扫描入口 `LibraryIndexer.requestScan()`：空闲直接开扫，扫描中排队补扫
    /// （旧 `start()` 的 `guard !isIndexing` 会静默 no-op）。主窗关闭时同样生效。
    static func refreshLibrary() {
        LibraryIndexer.shared.requestScan()
        AppLog.info(.general, "🔄 文件菜单刷新音乐库")
    }
}

// MARK: - 文件菜单文案访问器（Mac 专属；不放进 LocalizationHelper 以免顶破 600 行棘轮）

extension Localized {
    static var fileMenuImportMusic: String { "file_menu_import_music".localized }
    static var fileMenuNewPlaylist: String { "file_menu_new_playlist".localized }
}
