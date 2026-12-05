//
//  MacIdleLastPlayedTests.swift
//  TingFiMacTests
//
//  MacIdleLastPlayed 的纯选择逻辑（表驱动 + 边界）。
//  生产逻辑来自 TingFi/Services/MacIdleLastPlayed.swift，测试不碰数据库 / UserDefaults。
//

import XCTest

final class MacIdleLastPlayedTests: XCTestCase {
    private let current = MacTestSupport.makeTrack(stableId: "current", title: "正在播放")
    private let saved = MacTestSupport.makeTrack(stableId: "saved", title: "上次播放")
    private let historyA = MacTestSupport.makeTrack(stableId: "history-a", title: "历史 A")
    private let historyB = MacTestSupport.makeTrack(stableId: "history-b", title: "历史 B")

    private struct Case {
        let name: String
        let current: Track?
        let savedStableId: String?
        let lookup: (String) -> Track?
        let history: [Track]
        let expectedSource: MacIdleLastPlayed.Source?
        let expectedStableId: String?
    }

    func testSelectionPriorityTable() {
        let current = self.current
        let saved = self.saved
        let historyA = self.historyA
        let historyB = self.historyB
        let cases: [Case] = [
            Case(
                name: "有正在播放 → 恒取 current（即使存档/历史都在）",
                current: current,
                savedStableId: "saved",
                lookup: { _ in saved },
                history: [historyA],
                expectedSource: .current,
                expectedStableId: "current"
            ),
            Case(
                name: "无正在播放 + 存档可解析 → saved_state",
                current: nil,
                savedStableId: "saved",
                lookup: { _ in saved },
                history: [historyA],
                expectedSource: .savedState,
                expectedStableId: "saved"
            ),
            Case(
                name: "存档曲目已被删除（查不到）→ 降到播放历史第一条",
                current: nil,
                savedStableId: "saved",
                lookup: { _ in nil },
                history: [historyB, historyA],
                expectedSource: .history,
                expectedStableId: "history-b"
            ),
            Case(
                name: "无存档 + 有历史 → history",
                current: nil,
                savedStableId: nil,
                lookup: { _ in nil },
                history: [historyA],
                expectedSource: .history,
                expectedStableId: "history-a"
            ),
            Case(
                name: "空存档 + 空历史 → nil（保持原空态）",
                current: nil,
                savedStableId: nil,
                lookup: { _ in nil },
                history: [],
                expectedSource: nil,
                expectedStableId: nil
            ),
            Case(
                name: "存档为空串也不崩 → 按查不到处理",
                current: nil,
                savedStableId: "",
                lookup: { _ in nil },
                history: [],
                expectedSource: nil,
                expectedStableId: nil
            ),
        ]

        for item in cases {
            let selection = MacIdleLastPlayed.select(
                currentTrack: item.current,
                savedStableId: item.savedStableId,
                lookupSavedTrack: item.lookup,
                history: item.history
            )
            XCTAssertEqual(selection?.source, item.expectedSource, "\(item.name)：来源")
            XCTAssertEqual(selection?.track.stableId, item.expectedStableId, "\(item.name)：曲目")
        }
    }

    func testLookupOnlyCalledForSavedID() {
        var lookedUp: [String] = []
        _ = MacIdleLastPlayed.select(
            currentTrack: current,
            savedStableId: "saved",
            lookupSavedTrack: { id in
                lookedUp.append(id)
                return saved
            },
            history: []
        )
        XCTAssertEqual(lookedUp, [], "有正在播放时不应查存档（避免无谓 DB 读）")
    }

    func testPreservedQueue() {
        let saved = self.saved
        let current = self.current
        let other = MacTestSupport.makeTrack(stableId: "other", title: "别的歌")
        let queue = [other, saved]
        XCTAssertEqual(
            MacIdleLastPlayed.preservedQueue(for: saved, from: queue),
            queue,
            "队列包含该曲 → 原样沿用"
        )
        XCTAssertEqual(
            MacIdleLastPlayed.preservedQueue(for: current, from: queue),
            [],
            "队列不含该曲 → 空数组（单曲播放）"
        )
        XCTAssertEqual(
            MacIdleLastPlayed.preservedQueue(for: saved, from: []),
            [],
            "空队列 → 空数组"
        )
        XCTAssertEqual(
            MacIdleLastPlayed.preservedQueue(for: saved, from: [saved, saved]),
            [saved, saved],
            "重复项不改写队列（只判断包含关系）"
        )
    }
}
