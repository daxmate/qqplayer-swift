//
//  SyncDataBarPresenter.swift
//  TingFi
//
//  2026-12-04：播放数据页**底部状态栏**的纯逻辑投影（零 IO、零 SwiftUI、可单测）。
//
//  背景（用户 2026-12-04 拍板）：数据页保留底部固定执行底栏，但内容换成「播放数据
//  同步状态」，不得再显示传歌的选择摘要与「开始同步」按钮；自动同步占门时手动入口
//  必须可见地置灰 + 说明（事故现场：三次点「同步数据」全部被静默跳过）。
//
//  纪律：状态的**优先级**是行为，不能散在 View 里。本类型只回答「现在该显示哪一档」，
//  文案 key / 已本地化文本 / 结论行全部按既有投影给出，View 只做渲染映射。
//  数字一律来自 `SyncEntityOutcomeDisclosure.dataConclusion`（禁止新算）。
//

import Foundation

/// 播放数据页底栏的状态（与传歌底栏完全分开；数据页不显示选择摘要）。
struct SyncDataBarStatus: Equatable {
    enum Kind: Equatable {
        /// 另一轮数据同步（自动或手动）正占着共用运行门。
        case autoRunning
        /// 本 VM 的一轮正在跑（文案 = 等待对端提示或阶段文案）。
        case running
        /// 最近一轮失败 / 中断（文案已本地化）。
        case failed
        /// 最近一轮已收尾（结论行来自唯一投影）。
        case lastRun
        /// 还没跑过。
        case never
    }

    var kind: Kind
    /// 需要本地化的 key（autoRunning / running 阶段 / never）。
    var textKey: String?
    /// 已本地化的文本（running 的等待提示 / failed 的失败文案）。
    var text: String?

    init(kind: Kind, textKey: String? = nil, text: String? = nil) {
        self.kind = kind
        self.textKey = textKey
        self.text = text
    }
}

/// 底栏判定的事实输入（一个值，避免 6 参数函数；字段语义见 `SyncDataBarPresenter.status`）。
struct SyncDataBarFacts {
    /// 运行门被**另一轮**占着（本 VM 不在跑）。
    var isOtherRunInProgress: Bool
    /// 本 VM 这一轮正在进行。
    var isRunning: Bool
    /// 等待对端 / 重试倒计时（已本地化；nil = 无）。
    var waitingText: String?
    /// 本 VM 阶段（running 时用于阶段文案）。
    var phase: SyncDataSyncPhase
    /// 失败 / 中断文案（已本地化；nil = 无）。
    var errorMessage: String?
    /// 最近一轮是否已收尾（`displayReport.isFinished`）；true = 底栏显示「上次同步」+ 结论行。
    var isFinished: Bool
}

/// 数据页底栏状态的唯一判定（优先级从高到低）：
/// 另一轮在跑 → 本 VM 在跑 → 失败 → 上次结果 → 还没跑过。
enum SyncDataBarPresenter {
    /// 底栏的**状态句**（「正在自动同步播放数据…」）。⚠️ 与按钮禁用解释
    /// `sync_run_data_reason_auto_running`（「…完成后再试。」）**不是同一句**，不得混用
    /// （2026-12-04 用户要求：底栏只说状态，不说「怎么办」）。
    static let autoRunningKey = "sync_run_data_bar_auto_running"
    static let neverKey = "sync_run_data_result_none"
    static let phasePushingKey = "sync_run_data_phase_pushing"
    static let phasePullingKey = "sync_run_data_phase_pulling"

    static func status(_ facts: SyncDataBarFacts) -> SyncDataBarStatus {
        // 1. 别的轮次占门：必须直说「正在自动同步」，不能装作空闲。
        if facts.isOtherRunInProgress {
            return SyncDataBarStatus(kind: .autoRunning, textKey: autoRunningKey)
        }
        // 2. 本 VM 正在跑：等待提示优先于阶段（与 Pane 同口径）。
        if facts.isRunning {
            if let waitingText = facts.waitingText {
                return SyncDataBarStatus(kind: .running, text: waitingText)
            }
            return SyncDataBarStatus(kind: .running, textKey: phaseTextKey(for: facts.phase))
        }
        // 3. 失败 / 中断：失败必须一直可见。
        if let errorMessage = facts.errorMessage {
            return SyncDataBarStatus(kind: .failed, text: errorMessage)
        }
        // 4. 上次结果：结论行由 View 取 E 结果区的**同一投影**，本处不新算数字。
        if facts.isFinished {
            return SyncDataBarStatus(kind: .lastRun)
        }
        // 5. 从没跑过。⚠️ 数据页绝不产出「请先选择歌单或歌曲」。
        return SyncDataBarStatus(kind: .never, textKey: neverKey)
    }

    /// 进行中的阶段文案 key（idle / finished 走到这里属防御，回推送文案）。
    static func phaseTextKey(for phase: SyncDataSyncPhase) -> String {
        switch phase {
        case .pulling: return phasePullingKey
        case .idle, .pushing, .finished: return phasePushingKey
        }
    }
}
