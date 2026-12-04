//
//  SyncDataBarTests.swift
//  TingFiTests
//
//  2026-12-04：播放数据页底栏的两块纯逻辑
//  - `SyncDataRunGate` 的可观察持有状态（自动轮占门必须对手动入口可见）
//  - `SyncDataBarPresenter` 的状态优先级（otherRun > running > failed > lastRun > never）
//
//  为什么单测：这是用户可见行为（「三次点同步数据全部被静默跳过」的事故防线），
//  不能只靠代码审查；本文件只测共享 Core 的纯逻辑，不碰 SwiftUI。
//

import Combine
import Testing

@testable import TingFi

// MARK: - 运行门可观察状态

@Suite(.serialized)
struct SyncDataRunGateObservationTests {
    @MainActor
    @Test("门：acquire → 观察者 true；release → false；重复 acquire 失败且不重复发信号")
    func gatePublishesHeldState() {
        let gate = SyncDataRunGate.shared
        gate.resetForTesting()
        var observed: [Bool] = []
        let cancellable = gate.isHeldPublisher.sink { observed.append($0) }
        defer {
            cancellable.cancel()
            gate.resetForTesting()
        }

        // CurrentValueSubject：订阅即拿当前值。
        #expect(observed == [false])
        #expect(gate.acquire())
        #expect(observed == [false, true])
        #expect(gate.isHeld)

        // 已被占用 = 取不到门，且持有状态不变（不重复发 true）。
        #expect(!gate.acquire())
        #expect(observed == [false, true])

        gate.release()
        #expect(observed == [false, true, false])
        #expect(!gate.isHeld)
    }
}

// MARK: - 形状：数据页底栏与传歌底栏分离（静态扫描）

struct SyncDataBarShapeTests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func section(_ source: String, from start: String, to end: String) throws -> String {
        let startRange = try #require(source.range(of: start), "找不到起点：\(start)")
        let endRange = try #require(
            source.range(of: end, range: startRange.upperBound ..< source.endIndex),
            "找不到终点：\(end)"
        )
        return String(source[startRange.lowerBound ..< endRange.lowerBound])
    }

    @Test("形状：数据页底栏分派到 dataActionBar，且不复用传歌的选择摘要 / 开始按钮")
    func dataFlowUsesItsOwnBar() throws {
        let url = Self.repoRoot.appendingPathComponent("TingFi/Mac/MacSyncView+Run.swift")
        let source = try String(contentsOf: url, encoding: .utf8)

        let dispatch = try section(source, from: "var syncActionBar: some View {", to: "/// 传歌流底栏")
        #expect(
            dispatch.range(of: "case \\.data:\\s*dataActionBar", options: .regularExpression) != nil,
            "数据页底栏必须分派到 dataActionBar（不得复用传歌底栏）"
        )
        #expect(
            dispatch.range(of: "case \\.tracks:\\s*tracksActionBar", options: .regularExpression) != nil,
            "传歌底栏分派必须保持原样"
        )

        let dataBar = try section(source, from: "private var dataActionBar", to: "private var dataBarStatus")
        #expect(!dataBar.contains("actionBarSummaryText"), "数据页底栏不得渲染传歌选择摘要")
        #expect(!dataBar.contains("sync_run_reason_empty_selection"), "数据页底栏不得出现「请先选择…」")
        #expect(!dataBar.contains("startButtonTitle"), "数据页底栏不得渲染传歌「开始同步」按钮")
        #expect(dataBar.contains("dataBarContent"), "数据页底栏必须渲染播放数据状态")
    }

    /// 去掉行注释后再做包含性断言：守卫只看实现，不听注释。
    private func strippingLineComments(_ source: String) -> String {
        source
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in
                guard let range = line.range(of: "//") else { return String(line) }
                return String(line[line.startIndex ..< range.lowerBound])
            }
            .joined(separator: "\n")
    }

    @Test("形状：数据面板不再重复底栏的状态 / 结论文字（注释不算）")
    func paneDoesNotDuplicateStatusText() throws {
        let url = Self.repoRoot.appendingPathComponent("TingFi/Mac/SyncDataPane.swift")
        let code = strippingLineComments(try String(contentsOf: url, encoding: .utf8))

        #expect(!code.contains("sync_run_data_result_none"), "面板不得再显示「还没有同步过播放数据」")
        #expect(!code.contains("dataModel.errorMessage"), "失败文案由底栏承担，面板不重复")
        #expect(!code.contains("waitingText"), "等待 / 阶段文案由底栏承担")
        #expect(!code.contains("SyncConclusionLine"), "结论行由底栏承担，面板不重复数字")
    }

    @Test("形状：面板保留「详情」，内容取 displayReport")
    func paneKeepsDetailFromDisplayReport() throws {
        let url = Self.repoRoot.appendingPathComponent("TingFi/Mac/SyncDataPane.swift")
        let code = strippingLineComments(try String(contentsOf: url, encoding: .utf8))

        #expect(code.contains("DisclosureGroup"), "有明细时仍要有「详情」入口")
        #expect(code.contains("SyncEntityOutcomeDisclosure.detailLabelKey"))
        #expect(code.contains("let report = dataModel.displayReport"), "详情内容必须取最近结果")
    }

    @Test("形状：自动轮收尾先把报告写入最近结果再 finish（面板才读得到）")
    func autoRunnerRecordsBeforeFinish() throws {
        let url = Self.repoRoot.appendingPathComponent("TingFi/Mac/SyncHostCenter.swift")
        let code = strippingLineComments(try String(contentsOf: url, encoding: .utf8))

        let start = try #require(code.range(of: "coordinator.onStateChange = { [weak self] phase in"))
        let block = code[start.lowerBound...]
        let record = try #require(block.range(of: "SyncDataLastRunStore.shared.record(report)"))
        let finish = try #require(block.range(of: "self.finish()"))
        #expect(record.lowerBound < finish.lowerBound, "自动轮必须先记结果再释门")
    }

    @Test("形状：面板只出前置条件解释，旧的运行态解释行已移除（注释不算）")
    func paneHasNoRunStateExplanation() throws {
        let paneURL = Self.repoRoot.appendingPathComponent("TingFi/Mac/SyncDataPane.swift")
        let pane = strippingLineComments(try String(contentsOf: paneURL, encoding: .utf8))
        #expect(!pane.contains("unavailableReason"), "旧「不可用原因」行必须移除")
        #expect(
            !pane.contains("externalRunBlockedMessage"),
            "竞态兜底行必须移除（门一被占底栏立即显示状态）"
        )
        #expect(
            pane.contains("dataModel.blockExplanation(for: syncTargetStatus)"),
            "面板必须只调前置条件解释（blockExplanation）"
        )

        let vmURL = Self.repoRoot.appendingPathComponent("TingFi/Mac/MacSyncDataViewModel.swift")
        let vm = strippingLineComments(try String(contentsOf: vmURL, encoding: .utf8))
        #expect(
            !vm.contains("externalRunBlockedMessage"),
            "VM 不得再声明 / 赋值竞态兜底文案"
        )
        #expect(
            vm.contains("SyncDataSyncBlockExplanation.key(for:"),
            "VM 的解释映射必须走共享纯逻辑（唯一事实源）"
        )
    }

    @Test("形状：数据底栏读 displayReport（自动轮结果也能回到面板）")
    func dataBarUsesDisplayReport() throws {
        let url = Self.repoRoot.appendingPathComponent("TingFi/Mac/MacSyncView+Run.swift")
        let code = strippingLineComments(try String(contentsOf: url, encoding: .utf8))

        #expect(code.contains("isFinished: dataModel.displayReport.isFinished"))
        #expect(code.contains("dataConclusion(dataModel.displayReport)"))
    }
}

// MARK: - 数据页底栏状态优先级

struct SyncDataBarPresenterTests {
    private func facts(
        otherRun: Bool = false,
        running: Bool = false,
        waiting: String? = nil,
        phase: SyncDataSyncPhase = .idle,
        error: String? = nil,
        finished: Bool = false
    ) -> SyncDataBarFacts {
        SyncDataBarFacts(
            isOtherRunInProgress: otherRun,
            isRunning: running,
            waitingText: waiting,
            phase: phase,
            errorMessage: error,
            isFinished: finished
        )
    }

    @Test("优先级：另一轮在跑压过一切（即使本 VM 也报 running）")
    func otherRunWins() {
        let status = SyncDataBarPresenter.status(facts(
            otherRun: true,
            running: true,
            waiting: "waiting",
            phase: .pulling,
            error: "boom",
            finished: true
        ))
        #expect(status.kind == .autoRunning)
        // 底栏用**状态句**；「…完成后再试」是按钮禁用解释，两 key 不得混用（2026-12-04）。
        #expect(status.textKey == "sync_run_data_bar_auto_running")
        #expect(status.textKey != "sync_run_data_reason_auto_running")
        #expect(status.text == nil)
    }

    @Test("本 VM 在跑：等待提示优先于阶段文案")
    func runningPrefersWaitingText() {
        let waiting = SyncDataBarPresenter.status(facts(
            running: true,
            waiting: "等待对端整理中（3 秒后重试）",
            phase: .pulling
        ))
        #expect(waiting.kind == .running)
        #expect(waiting.text == "等待对端整理中（3 秒后重试）")
        #expect(waiting.textKey == nil)

        let phase = SyncDataBarPresenter.status(facts(running: true, phase: .pulling))
        #expect(phase.kind == .running)
        #expect(phase.textKey == "sync_run_data_phase_pulling")

        let pushing = SyncDataBarPresenter.status(facts(running: true, phase: .pushing))
        #expect(pushing.kind == .running)
        #expect(pushing.textKey == "sync_run_data_phase_pushing")
    }

    @Test("失败：优先于上次结果；文本原样透传")
    func failedBeforeLastRun() {
        let status = SyncDataBarPresenter.status(facts(
            phase: .finished,
            error: "对端无应答",
            finished: true
        ))
        #expect(status.kind == .failed)
        #expect(status.text == "对端无应答")
    }

    @Test("上次结果：已收尾 → lastRun（结论行由 View 取 E 的同一投影）")
    func lastRunUsesFinishedFact() {
        let status = SyncDataBarPresenter.status(facts(phase: .finished, finished: true))
        #expect(status.kind == .lastRun)
        #expect(status.textKey == nil)
        #expect(status.text == nil)

        // 未收尾但 phase 已 finished（迟到帧前的瞬间）不算「上次结果」。
        let notFinished = SyncDataBarPresenter.status(facts(phase: .finished, finished: false))
        #expect(notFinished.kind == .never)
    }

    @Test("还没跑过：兜底文案；数据页绝不产出「请先选择歌单或歌曲」")
    func neverFallsBackAndNeverAsksSelection() {
        let status = SyncDataBarPresenter.status(facts())
        #expect(status.kind == .never)
        #expect(status.textKey == "sync_run_data_result_none")

        // 穷举输入组合：任何一档都不得出现传歌的空选择文案（事故 2026-12-04 的回归保护）。
        let forbidden = "sync_run_reason_empty_selection"
        for otherRun in [false, true] {
            for running in [false, true] {
                for phase in [SyncDataSyncPhase.idle, .pushing, .pulling, .finished] {
                    for hasError in [false, true] {
                        for finished in [false, true] {
                            let status = SyncDataBarPresenter.status(facts(
                                otherRun: otherRun,
                                running: running,
                                phase: phase,
                                error: hasError ? "e" : nil,
                                finished: finished
                            ))
                            #expect(status.textKey != forbidden)
                            #expect(status.text?.contains(forbidden) != true)
                        }
                    }
                }
            }
        }
    }
}
