//
//  LibraryGlassBackdropTests.swift
//  TingFiTests
//
//  库列表页「封面毛玻璃底」的纯逻辑 / 形状契约（不依赖 UI、不做截图或模拟器视觉自检）：
//    1. 生效判定矩阵：开关开 + 有当前曲目 + 有封面 + 未开「降低透明度」才生效，其余任一回落；
//    2. 四页接入契约：所有歌曲 / 专辑 / 艺人 / 歌单四页都走同一个容器
//       `ArtworkGlassScreenBackground`，且装饰底节点 `ScreenSpecificBackgroundView(screen: …)` 原地保留；
//       且必须是「背景修饰器」接法（`.background { … }`）—— 2026-11-23 真机回归：
//       把它当 ZStack 子节点会让 `scaledToFill` 的超额布局尺寸把整页撑宽后居中裁切；
//    3. 唯一实现契约：模糊层 `ArtworkBlurBackground` 只允许出现在共享组件与 Mac 窗口玻璃里
//       （页面不得自己拼第二份）；雾面数值只在共享组件里出现一次。
//    4. iOS 玻璃 = 纯模糊 + 单层均匀雾面（2026-12-04 对齐 macOS）：模糊层内不得再有渐变/遮罩，
//       任何文件都不得再画暗角遮罩。
//
//  fail-closed：文件读不到 = 红，绝不静默通过。
//

import Foundation
import Testing
@testable import TingFi

private enum GlassBackdropContract {
    static let repositoryRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// 唯一视觉实现（雾面数值唯一来源）
    static let sharedComponentPath = "TingFi/Views/Utility/ArtworkGlassBackdrop.swift"

    /// 模糊层（`scaledToFill` 所在层）：必须自带布局钳制
    static let blurLayerPath = "TingFi/Views/Utility/ArtworkBlurBackground.swift"

    /// 允许直接构造模糊层的文件：共享组件 + macOS 窗口玻璃（整窗玻璃数值独立，本批不动）
    static let blurLayerOwners: Set<String> = [
        sharedComponentPath,
        "TingFi/Mac/MacWindowGlass.swift",
    ]

    /// 4 个列表页 + 各自的装饰底屏型
    static let libraryPages: [(path: String, screen: String)] = [
        ("TingFi/Views/Library/LibraryScreens.swift", ".allSongs"),
        ("TingFi/Views/Albums/AlbumViews.swift", ".albums"),
        ("TingFi/Views/Artists/ArtistsScreen.swift", ".artists"),
        ("TingFi/Views/Playlists/PlaylistsScreen.swift", ".playlists"),
    ]

    /// 播放页（纯抽取：内联的雾面已迁到共享组件）
    static let playerPagePath = "TingFi/Views/Player/PlayerView.swift"

    static func read(_ relativePath: String) -> String? {
        try? String(contentsOf: repositoryRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }

    /// 剥掉 `//` 行注释：注释里提到实现名不算「用了」（与既有的形状契约同口径）
    static func stripped(_ source: String) -> String {
        source
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> Substring in
                guard let range = line.range(of: "//") else { return line }
                return line[line.startIndex ..< range.lowerBound]
            }
            .joined(separator: "\n")
    }

    /// 「背景修饰器」接法判定：`ArtworkGlassScreenBackground` 必须作为 `.background { … }` 的内容出现。
    ///
    /// 判据 = 该行上方第一条非空行是 `.background {`；直接写在 ZStack 里的子节点不满足（2026-11-23 真机回归：
    /// 子节点参与布局尺寸 ⇒ `scaledToFill` 的超额理想尺寸把整页撑宽后居中裁切）。
    static func usesBackgroundModifier(_ source: String) -> Bool {
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        guard let index = lines.firstIndex(where: { $0.contains("ArtworkGlassScreenBackground {") }),
              index > 0
        else { return false }
        var probe = index - 1
        while probe >= 0, lines[probe].trimmingCharacters(in: .whitespaces).isEmpty {
            probe -= 1
        }
        guard probe >= 0 else { return false }
        return lines[probe].contains(".background {") || lines[probe].contains(".background{")
    }

    /// 递归枚举 `TingFi/` 下的 .swift 文件（相对仓库根路径）
    static func swiftFiles() -> [String] {
        let root = repositoryRoot.appendingPathComponent("TingFi")
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        var result: [String] = []
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let relative = url.path.replacingOccurrences(of: repositoryRoot.path + "/", with: "")
            result.append(relative)
        }
        return result.sorted()
    }
}

// MARK: - 生效判定矩阵

struct LibraryGlassActivationTests {
    @Test("开关开 + 有当前曲目 + 有封面 + 未开降低透明度 ⇒ 玻璃生效")
    func activeWhenAllConditionsMet() {
        #expect(ArtworkGlassScreenActivation.isActive(
            hasCurrentTrack: true,
            hasArtwork: true,
            isEnabled: true,
            reduceTransparency: false
        ))
    }

    @Test("开关关 ⇒ 回落（装饰底照常显示）")
    func fallsBackWhenDisabled() {
        #expect(!ArtworkGlassScreenActivation.isActive(
            hasCurrentTrack: true,
            hasArtwork: true,
            isEnabled: false,
            reduceTransparency: false
        ))
    }

    @Test("首启未播放（无当前曲目）⇒ 回落")
    func fallsBackWithoutCurrentTrack() {
        #expect(!ArtworkGlassScreenActivation.isActive(
            hasCurrentTrack: false,
            hasArtwork: true,
            isEnabled: true,
            reduceTransparency: false
        ))
    }

    @Test("当前曲目无封面 ⇒ 回落")
    func fallsBackWithoutArtwork() {
        #expect(!ArtworkGlassScreenActivation.isActive(
            hasCurrentTrack: true,
            hasArtwork: false,
            isEnabled: true,
            reduceTransparency: false
        ))
    }

    @Test("系统「降低透明度」⇒ 回落")
    func fallsBackWhenReduceTransparency() {
        #expect(!ArtworkGlassScreenActivation.isActive(
            hasCurrentTrack: true,
            hasArtwork: true,
            isEnabled: true,
            reduceTransparency: true
        ))
    }

    @Test("与唯一判定入口 PlayerGlassBackground 结论一致（不另写一套）")
    func matchesSingleEntryPoint() {
        for enabled in [true, false] {
            for artwork in [true, false] {
                for reduce in [true, false] {
                    let expected = PlayerGlassBackground.isActive(
                        isEnabled: enabled,
                        hasArtwork: artwork,
                        reduceTransparency: reduce
                    )
                    #expect(ArtworkGlassScreenActivation.isActive(
                        hasCurrentTrack: true,
                        hasArtwork: artwork,
                        isEnabled: enabled,
                        reduceTransparency: reduce
                    ) == expected)
                }
            }
        }
    }
}

// MARK: - 四页接入契约

struct LibraryGlassPageContractTests {
    @Test("四个列表页都通过共享容器接入玻璃底（背景修饰器接法），装饰底节点原地保留")
    func allLibraryPagesUseSharedContainer() {
        for page in GlassBackdropContract.libraryPages {
            guard let source = GlassBackdropContract.read(page.path) else {
                Issue.record("列表页读不到（fail-closed）：\(page.path)")
                continue
            }
            let stripped = GlassBackdropContract.stripped(source)
            #expect(stripped.contains("ArtworkGlassScreenBackground {"), "\(page.path) 未接入共享玻璃容器")
            #expect(
                stripped.contains("ScreenSpecificBackgroundView(screen: \(page.screen))"),
                "\(page.path) 的装饰底节点被改动或删除（应保留 ScreenSpecificBackgroundView(screen: \(page.screen))）"
            )
            // 2026-11-23 真机回归：ZStack 子节点参与布局尺寸 ⇒ 整页被撑宽后居中裁切。
            #expect(
                GlassBackdropContract.usesBackgroundModifier(stripped),
                "\(page.path) 的玻璃底不是 .background 修饰器接法（ZStack 子节点会撑宽整页）"
            )
        }
    }

    @Test("页面不得自己拼玻璃层（雾面 / 模糊都只在共享组件里；不得画暗角）")
    func pagesDoNotComposeGlassLayer() {
        for page in GlassBackdropContract.libraryPages {
            guard let source = GlassBackdropContract.read(page.path) else {
                Issue.record("列表页读不到（fail-closed）：\(page.path)")
                continue
            }
            let stripped = GlassBackdropContract.stripped(source)
            #expect(!stripped.contains("ArtworkBlurBackground("), "\(page.path) 直接构造了模糊层")
            #expect(!stripped.contains("startRadius: 180"), "\(page.path) 自己画了暗角（iOS 玻璃不叠暗角）")
            #expect(!stripped.contains("opacity(0.36)"), "\(page.path) 自己加了雾面")
        }
    }

    @Test("播放页改为调用共享组件（纯抽取，不再内联雾面）")
    func playerPageUsesSharedBackdrop() {
        guard let source = GlassBackdropContract.read(GlassBackdropContract.playerPagePath) else {
            Issue.record("播放页读不到（fail-closed）：\(GlassBackdropContract.playerPagePath)")
            return
        }
        let stripped = GlassBackdropContract.stripped(source)
        #expect(stripped.contains("ArtworkGlassBackdrop(artwork:"), "播放页未复用共享玻璃底")
        #expect(!stripped.contains("startRadius: 180"), "播放页仍内联暗角（iOS 不叠暗角）")
        #expect(!stripped.contains("opacity(0.36)"), "播放页仍内联雾面（应只在共享组件里）")
    }
}

// MARK: - 布局钳制契约（2026-11-23 真机回归）

struct ArtworkGlassLayoutClampTests {
    @Test("模糊层与玻璃底都必须钳制布局尺寸（scaledToFill 会报告超额尺寸）")
    func backdropComponentsClampLayoutSize() {
        for path in [GlassBackdropContract.blurLayerPath, GlassBackdropContract.sharedComponentPath] {
            guard let source = GlassBackdropContract.read(path) else {
                Issue.record("组件读不到（fail-closed）：\(path)")
                continue
            }
            let stripped = GlassBackdropContract.stripped(source)
            #expect(
                stripped.contains(".frame(maxWidth: .infinity, maxHeight: .infinity)"),
                "\(path) 缺少布局钳制：scaledToFill 的超额布局尺寸会撑宽整页"
            )
        }
    }
}

// MARK: - 唯一实现契约

struct GlassBackdropSingleImplementationTests {
    @Test("模糊层只允许共享组件与 macOS 窗口玻璃构造（禁止第二实现）")
    func blurLayerHasSingleOwner() {
        var offenders: [String] = []
        for relative in GlassBackdropContract.swiftFiles() {
            guard let source = GlassBackdropContract.read(relative) else {
                Issue.record("源码读不到（fail-closed）：\(relative)")
                continue
            }
            guard GlassBackdropContract.stripped(source).contains("ArtworkBlurBackground(") else { continue }
            if !GlassBackdropContract.blurLayerOwners.contains(relative) {
                offenders.append(relative)
            }
        }
        #expect(offenders.isEmpty, "以下文件绕过了共享玻璃底直接构造模糊层：\(offenders)")
    }

    @Test("iOS 玻璃不再叠暗角（暗角遮罩已移除，与 MacWindowGlass 同构）")
    func vignetteRemovedFromSharedBackdrop() {
        var vignetteOwners: [String] = []
        var scrimMissing = false
        for relative in GlassBackdropContract.swiftFiles() {
            guard let source = GlassBackdropContract.read(relative) else {
                Issue.record("源码读不到（fail-closed）：\(relative)")
                continue
            }
            let stripped = GlassBackdropContract.stripped(source)
            if stripped.contains("startRadius: 180"), stripped.contains("endRadius: 760") {
                vignetteOwners.append(relative)
            }
            if relative == GlassBackdropContract.sharedComponentPath {
                // 单层雾面数值与 macOS 逐字同值（浅 0.62 / 深 0.36；2026-12-04 用户拍板对齐）
                #expect(stripped.contains("Color.black.opacity(0.36)"), "深色雾面数值被改动")
                #expect(stripped.contains("Color.white.opacity(0.62)"), "浅色雾面数值被改动")
                scrimMissing = !stripped.contains("private var scrim: Color")
            }
        }
        #expect(vignetteOwners.isEmpty, "iOS 玻璃不应再叠暗角：\(vignetteOwners)")
        #expect(!scrimMissing, "共享组件缺少雾面层")
    }

    @Test("共享组件仍在位（删掉 = 契约失效）")
    func sharedComponentExists() {
        #expect(GlassBackdropContract.read(GlassBackdropContract.sharedComponentPath) != nil)
    }

    @Test("iOS 玻璃雾面与 macOS 窗口玻璃逐字同值（浅 0.62 / 深 0.36）")
    func scrimMatchesMacOSWindowGlass() {
        let macPath = "TingFi/Mac/MacWindowGlass.swift"
        guard let mac = GlassBackdropContract.read(macPath),
              let ios = GlassBackdropContract.read(GlassBackdropContract.sharedComponentPath)
        else {
            Issue.record("雾面契约读取失败（fail-closed）")
            return
        }
        for source in [GlassBackdropContract.stripped(mac), GlassBackdropContract.stripped(ios)] {
            #expect(source.contains("Color.white.opacity(0.62)"), "浅色雾面未与 macOS 对齐（应为 white 0.62）")
            #expect(source.contains("Color.black.opacity(0.36)"), "深色雾面被改动（应为 black 0.36）")
        }
    }
}

// MARK: - 模糊层纯度契约（2026-12-04：删掉遗留 LinearGradient）

struct GlassBlurLayerPurityTests {
    @Test("模糊层只做模糊：内部不得再出现任何渐变 / 遮罩层")
    func blurLayerHasNoMask() {
        guard let source = GlassBackdropContract.read(GlassBackdropContract.blurLayerPath) else {
            Issue.record("模糊层读不到（fail-closed）：\(GlassBackdropContract.blurLayerPath)")
            return
        }
        let stripped = GlassBackdropContract.stripped(source)
        #expect(!stripped.contains("LinearGradient"), "模糊层又叠了线性渐变遮罩")
        #expect(!stripped.contains("RadialGradient"), "模糊层又叠了径向渐变遮罩")
        #expect(!stripped.contains("private var mask"), "模糊层又出现遮罩属性")
        #expect(!stripped.contains("opacity(0.42)") && !stripped.contains("opacity(0.28)"), "模糊层又出现旧的压暗数值")
    }
}
