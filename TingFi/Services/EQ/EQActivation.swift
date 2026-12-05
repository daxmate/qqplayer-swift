//
//  EQActivation.swift
//  TingFi
//
//  「激活一个 DB 预设」的唯一语义入口（纯值，iOS / macOS 共用，可单测）。
//
//  2026-12-05 Q9-2 修 bug：iOS 导入预设后只设 `currentPreset`，未清内置态，
//  而 applyEQSettings 开头是 `if activeBuiltinKey != nil { applyBuiltinEQData(); return }`
//  → 实际仍在播内置曲线，UI 却显示导入预设。Mac 已显式 clearBuiltin()。
//  现在两端所有「选中 DB 预设」的调用点统一走 EQManager.activatePreset(_:)，
//  其最终状态由本文件的 activating(presetId:) 表达，路由由 applyRoute 决定。
//

import Foundation

/// 应用 EQ 时的路由（与 EQManager.applyEQSettings 的三个分支一一对应）。
enum EQApplyRoute: Equatable {
    case builtin
    case disabled
    case preset
}

/// EQ 应用决策所需的全部状态（纯值快照）。
struct EQActivationState: Equatable {
    var activeBuiltinKey: String?
    var isEnabled: Bool
    var currentPresetId: Int64?

    /// 激活一个 DB 预设后的目标状态：清内置态 + 启用 + 选中。
    /// 顺序语义（clearBuiltin → currentPreset → isEnabled）固化在 EQManager.activatePreset。
    static func activating(presetId: Int64?) -> EQActivationState {
        EQActivationState(activeBuiltinKey: nil, isEnabled: true, currentPresetId: presetId)
    }

    /// 与 EQManager.applyEQSettings 开头的分支顺序保持一致。
    var applyRoute: EQApplyRoute {
        if activeBuiltinKey != nil { return .builtin }
        if !isEnabled || currentPresetId == nil { return .disabled }
        return .preset
    }
}

/// 激活一个 DB 预设所需的最小宿主（EQManager 直接满足；单测用假实现验证顺序）。
@MainActor
protocol EQActivationHost: AnyObject {
    func clearBuiltin()
    func applyEQSettings()
    var isEnabled: Bool { get set }
    var currentPreset: EQPreset? { get set }
}

@MainActor
enum EQActivation {
    /// 激活序列（唯一实现）：先清内置态，再选中（触发应用），最后确保启用。
    /// clearBuiltin 必须最先执行——否则 applyEQSettings 会在内置分支早返回。
    static func activate(_ preset: EQPreset, on host: some EQActivationHost) {
        host.clearBuiltin()
        // 同一预设重选（典型路径：内置预设 → 切回原来的 DB 预设）时 currentPreset 的
        // didSet 不会触发，只清内置态不会重新下发曲线，所以必须显式再应用一次。
        let isSamePreset = host.currentPreset?.id == preset.id
        if !isSamePreset {
            host.currentPreset = preset
        }
        if !host.isEnabled {
            host.isEnabled = true
        }
        if isSamePreset, host.isEnabled {
            host.applyEQSettings()
        }
    }
}
