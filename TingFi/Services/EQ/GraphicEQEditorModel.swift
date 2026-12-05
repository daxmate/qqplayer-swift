//
//  GraphicEQEditorModel.swift
//  TingFi
//
//  10 段图形 EQ 编辑器的共享状态（iOS / macOS 共用，无 UI 依赖，可单测）。
//  频点由视图注入（BuiltinEQPresets.bands10），增益范围注入（两端均为 ±12）。
//

import Foundation
import Observation

@MainActor
@Observable
final class GraphicEQEditorModel {
    let frequencies: [Double]
    let gainRange: ClosedRange<Double>
    let gainStep: Double
    var gains: [Double]

    init(
        frequencies: [Double],
        gainRange: ClosedRange<Double> = -12.0 ... 12.0,
        gainStep: Double = 0.5
    ) {
        self.frequencies = frequencies
        self.gainRange = gainRange
        self.gainStep = gainStep
        gains = Array(repeating: 0.0, count: frequencies.count)
    }

    var bandCount: Int { frequencies.count }

    /// 已处于自定义模式时恢复当前增益，否则从平坦开始。
    func loadInitialGains(isCustom: Bool, currentGains: [Double]) {
        if isCustom, currentGains.count == bandCount {
            gains = currentGains.map { EQBandMath.clampGain($0, in: gainRange) }
            return
        }
        gains = Array(repeating: 0.0, count: bandCount)
    }

    func setGain(_ gain: Double, at index: Int) {
        guard gains.indices.contains(index) else { return }
        gains[index] = EQBandMath.clampGain(gain, in: gainRange)
    }

    func resetToFlat() {
        gains = Array(repeating: 0.0, count: bandCount)
    }

    func bandLabel(at index: Int) -> String {
        guard frequencies.indices.contains(index) else { return "" }
        let frequency = frequencies[index]
        if frequency >= 1000 {
            return String(format: "%.0f kHz", frequency / 1000)
        }
        return String(format: "%.0f Hz", frequency)
    }
}
