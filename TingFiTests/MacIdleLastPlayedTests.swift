//
//  MacIdleLastPlayedTests.swift
//  TingFiTests
//
//  空闲态「上次播放」兜底（2026-12-01）：选择优先级纯逻辑 + 无副作用契约。
//  只覆盖纯函数 / 源码契约；UI 呈现（标注、进度条 0:00、静态歌词）由真机验收。
//

import Foundation
import Testing

@testable import TingFi

struct MacIdleLastPlayedTests {
    private func makeTrack(_ stableId: String, title: String = "花海") -> Track {
        Track(stableId: stableId, title: title, path: "/tmp/\(stableId).flac")
    }

    @Test("currentTrack 有值时优先用 currentTrack（不查状态/历史）")
    func prefersCurrentTrack() {
        let current = makeTrack("current", title: "正在播放")
        let selection = MacIdleLastPlayed.select(
            currentTrack: current,
            savedStableId: "saved",
            lookupSavedTrack: { _ in
                Issue.record("currentTrack 已命中时不应再查 TingFiState")
                return nil
            },
            history: [makeTrack("history")]
        )
        #expect(selection?.track.stableId == "current")
        #expect(selection?.source == .current)
    }

    @Test("TingFiState 的 stableId 能查到曲目时用它")
    func usesSavedState() {
        let saved = makeTrack("saved", title: "上次的歌")
        let selection = MacIdleLastPlayed.select(
            currentTrack: nil,
            savedStableId: "saved",
            lookupSavedTrack: { $0 == "saved" ? saved : nil },
            history: [makeTrack("history")]
        )
        #expect(selection?.track.stableId == "saved")
        #expect(selection?.source == .savedState)
    }

    @Test("TingFiState 指向已删除曲目 → 跳过，降到播放历史")
    func skipsDeletedSavedTrack() {
        let selection = MacIdleLastPlayed.select(
            currentTrack: nil,
            savedStableId: "deleted",
            lookupSavedTrack: { _ in nil },
            history: [makeTrack("history-1"), makeTrack("history-2")]
        )
        #expect(selection?.track.stableId == "history-1")
        #expect(selection?.source == .history)
    }

    @Test("没有状态时用播放历史最近一条")
    func fallsBackToHistory() {
        let selection = MacIdleLastPlayed.select(
            currentTrack: nil,
            savedStableId: nil,
            lookupSavedTrack: { _ in nil },
            history: [makeTrack("recent")]
        )
        #expect(selection?.track.stableId == "recent")
        #expect(selection?.source == .history)
    }

    // MARK: - 续播队列（占位态点播放键）

    @Test("续播队列：队列已恢复且包含该曲 → 沿用原队列")
    func preservesQueueContainingTrack() {
        let queue = [makeTrack("a"), makeTrack("b", title: "七里香")]
        let preserved = MacIdleLastPlayed.preservedQueue(for: makeTrack("b", title: "七里香"), from: queue)
        #expect(preserved.map(\.stableId) == ["a", "b"])
    }

    @Test("续播队列：队列不含该曲 → 单曲播放（空队列）")
    func dropsQueueWithoutTrack() {
        let preserved = MacIdleLastPlayed.preservedQueue(
            for: makeTrack("x"),
            from: [makeTrack("a"), makeTrack("b")]
        )
        #expect(preserved.isEmpty)
    }

    @Test("状态/历史都没有 → nil（调用方保持空态）")
    func returnsNilWhenNothingAvailable() {
        let selection = MacIdleLastPlayed.select(
            currentTrack: nil,
            savedStableId: nil,
            lookupSavedTrack: { _ in nil },
            history: []
        )
        #expect(selection == nil)
    }

    @Test("选择过程不写 TingFiState（无副作用）")
    func doesNotMutateSavedState() {
        // ⚠️ 快照必须用独立 suite，不能用 `UserDefaults.standard`：
        // 测试宿主 App 本身会在启动/切场景时调 PlayerEngine.savePlayerState()
        // 往 .standard 写 TingFiState（ContentView scenePhase），Swift Testing 默认并行
        // ⇒ 共享域前后快照天然可能不同，这条会随机变红（2026-12-05 实测唯一红点）。
        let suiteName = "tingfi.tests.macIdleLastPlayed.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("无法创建测试 UserDefaults suite：\(suiteName)")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 预置一条「上次播放」状态：select 若落盘，快照就对不上。
        defaults.set(
            [MacIdleLastPlayed.currentTrackStableIdKey: "seeded"],
            forKey: MacIdleLastPlayed.stateDefaultsKey
        )
        let before = defaults.dictionary(forKey: MacIdleLastPlayed.stateDefaultsKey) as NSDictionary?

        _ = MacIdleLastPlayed.select(
            currentTrack: nil,
            savedStableId: "x",
            lookupSavedTrack: { _ in nil },
            history: []
        )

        let after = defaults.dictionary(forKey: MacIdleLastPlayed.stateDefaultsKey) as NSDictionary?
        // 内容比较（值含 Date / 数组，AnyHashable 转换不可靠；字典描述顺序也不该参与）
        #expect(before == after)
    }

    /// 上一条只能观测注入的 suite，看不到 `select` 对共享域的写入 —— 这里用源码形状补上：
    /// `select` 必须保持纯函数（没有 defaults 参数、不出现 UserDefaults），
    /// 否则「无副作用」的保证就只落在注入域上。
    @Test("select 保持纯函数：不触达 UserDefaults")
    func selectHasNoUserDefaultsAccess() throws {
        let source = try Self.codeOnly(Self.read(relativePath: "TingFi/Services/MacIdleLastPlayed.swift"))
        let start = try #require(source.range(of: "static func select("))
        let end = try #require(source.range(of: "static func preservedQueue("))
        let signatureAndBody = source[start.lowerBound ..< end.lowerBound]
        #expect(!signatureAndBody.contains("UserDefaults"), "select 不应触达 UserDefaults")
        #expect(!signatureAndBody.contains("defaults"), "select 不应接收 / 使用 defaults")
    }

    // MARK: - 源码契约：兜底模块不得触达播放引擎 / 音频会话 / 落盘

    /// 兜底展示必须纯只读：一旦这里出现 savePlayerState / loadTrack / AVAudioSession，
    /// 就会出现「打开 App 就覆盖上次状态 / 偷偷加载音频」的回归。
    @Test("兜底模块不调用播放引擎 / 音频会话 / 状态落盘")
    func idleModuleHasNoPlaybackSideEffects() throws {
        let source = try Self.codeOnly(Self.read(relativePath: "TingFi/Services/MacIdleLastPlayed.swift"))
        for forbidden in ["savePlayerState", "loadTrack", "AVAudioSession", "PlayerEngine", "setActive"] {
            #expect(!source.contains(forbidden), "MacIdleLastPlayed 不应出现 \(forbidden)")
        }
    }

    /// 底部条与右栏必须共用同一份占位解析 / 续播（2026-12-01 漂移回归：
    /// 右栏有了占位，底部条仍显示「未在播放」）。出现第二套 loadDisplay 调用即失败。
    @Test("底部条走共享占位 store（不另写解析）")
    func playerBarUsesSharedPlaceholderStore() throws {
        let source = try Self.codeOnly(Self.read(relativePath: "TingFi/Mac/MacPlayerBar.swift"))
        #expect(source.contains("MacIdlePlaceholderStore"), "MacPlayerBar 未接共享占位 store")
        #expect(source.contains("idlePlaceholder.resumeLastPlayed"), "MacPlayerBar 未走共享续播入口")
        #expect(!source.contains("MacIdleLastPlayed.loadDisplay"), "MacPlayerBar 不应自行解析占位")
    }

    // MARK: - 文件读取

    private static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func read(relativePath: String) throws -> String {
        let url = repositoryRoot.appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// 去掉注释（// 与 /* */），只看真实代码：注释里提到这些名字是允许的。
    private static func codeOnly(_ text: String) -> String {
        var result = ""
        var isBlockComment = false
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if isBlockComment {
                if let end = line.range(of: "*/") {
                    isBlockComment = false
                    result += line[end.upperBound...] + "\n"
                }
                continue
            }
            if let start = line.range(of: "/*") {
                isBlockComment = true
                result += line[..<start.lowerBound] + "\n"
                continue
            }
            let code = line.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            result += code + "\n"
        }
        return result
    }
}
