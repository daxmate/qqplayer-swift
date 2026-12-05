//
//  ManualEQEditorModel.swift
//  TingFi
//
//  手动参数 EQ 编辑器的共享状态机（iOS / macOS 共用，无 UI 依赖，可单测）。
//  2026-12-05 Q9-2：两端视图原先各有一份 80%+ 相同的 @State + 编辑方法；
//  现由本模型承载增删 band / 拖动频率·增益·Q / 校验 / 保存，视图只剩壳。
//

import Foundation
import Observation

/// 手动 EQ 编辑器的数据入口（EQManager 在 app 侧直接满足；测试用假实现）。
@MainActor
protocol EQBandStore: AnyObject {
    func loadBands(for preset: EQPreset) async throws -> [EQBand]
    func updatePresetBands(_ preset: EQPreset, frequencies: [Double], gains: [Double], bandwidths: [Double]) async throws
}

@MainActor
@Observable
final class ManualEQEditorModel {
    /// 平台增益范围（iOS ±18 / macOS ±12，产品口径不统一，注入而非写死）
    let gainRange: ClosedRange<Double>
    let maxBands: Int

    var bandFrequencies: [Double] = []
    var bandGains: [Double] = []
    var bandBandwidths: [Double] = []
    var selectedBandIndex: Int?
    var isLoading = true
    var saveError: String?

    init(gainRange: ClosedRange<Double>, maxBands: Int = EQBandMath.maxBands) {
        self.gainRange = gainRange
        self.maxBands = maxBands
    }

    var editableBandCount: Int {
        min(bandFrequencies.count, min(bandGains.count, bandBandwidths.count))
    }

    // MARK: - 加载 / 保存

    func loadBands(for preset: EQPreset, from store: some EQBandStore) async throws {
        defer { isLoading = false }
        let bands = try await store.loadBands(for: preset)
        apply(EQBandMath.values(from: bands))
        selectedBandIndex = editableBandCount > 0 ? 0 : nil
    }

    func save(preset: EQPreset, to store: some EQBandStore) async throws {
        let count = editableBandCount
        let sorted = (0 ..< count)
            .map { index in
                (frequency: bandFrequencies[index], gain: bandGains[index], bandwidth: bandBandwidths[index])
            }
            .sorted { $0.frequency < $1.frequency }

        try await store.updatePresetBands(
            preset,
            frequencies: sorted.map { $0.frequency },
            gains: sorted.map { $0.gain },
            bandwidths: sorted.map { $0.bandwidth }
        )
    }

    func apply(_ values: EQBandValues) {
        bandFrequencies = values.frequencies
        bandGains = values.gains
        bandBandwidths = values.bandwidths
    }

    // MARK: - 选中 band 的读数 / 写入

    func gain(at index: Int) -> Double {
        bandGains[index]
    }

    func setGain(_ gain: Double, at index: Int) {
        guard bandGains.indices.contains(index) else { return }
        bandGains[index] = EQBandMath.clampGain(gain, in: gainRange)
    }

    func frequencyDisplay(at index: Int) -> String {
        EQBandMath.formatFrequency(bandFrequencies[index])
    }

    func logFrequencyValue(at index: Int) -> Double {
        EQBandMath.logFrequencyValue(for: bandFrequencies[index])
    }

    func setFrequency(logValue: Double, at index: Int) {
        setFrequency(EQBandMath.frequency(fromLogValue: logValue), at: index)
    }

    func setFrequency(_ frequency: Double, at index: Int) {
        guard bandFrequencies.indices.contains(index) else { return }
        bandFrequencies[index] = (EQBandMath.clampFrequency(frequency) * 10).rounded() / 10
    }

    func qFactor(at index: Int) -> Double {
        EQBandMath.qFactor(fromBandwidth: bandBandwidths[index])
    }

    func setQFactor(_ q: Double, at index: Int) {
        guard bandBandwidths.indices.contains(index) else { return }
        bandBandwidths[index] = EQBandMath.bandwidth(fromQFactor: q)
    }

    func clampGainForSlider(_ gain: Double) -> Double {
        EQBandMath.clampGain(gain, in: gainRange)
    }

    // MARK: - 编辑动作

    func resetToFlat() {
        let defaults = EQBandMath.defaultFrequencies(for: editableBandCount)
        for index in 0 ..< editableBandCount {
            // 防御：默认频率表长度 clamp 到 16，可能短于当前 band 数（> 16 的旧数据）
            if index < defaults.count {
                bandFrequencies[index] = defaults[index]
            }
            bandGains[index] = 0.0
            bandBandwidths[index] = 1.0
        }
    }

    func addBand() {
        guard editableBandCount < maxBands else { return }

        let newFrequency: Double
        if let selectedBandIndex,
           bandFrequencies.indices.contains(selectedBandIndex),
           selectedBandIndex < editableBandCount - 1 {
            newFrequency = sqrt(bandFrequencies[selectedBandIndex] * bandFrequencies[selectedBandIndex + 1])
        } else if let lastFrequency = bandFrequencies.last {
            newFrequency = min(EQBandMath.maxFrequency, lastFrequency * 1.5)
        } else {
            newFrequency = 1000.0
        }

        bandFrequencies.append(EQBandMath.clampFrequency(newFrequency))
        bandGains.append(0.0)
        bandBandwidths.append(1.0)

        selectedBandIndex = bandFrequencies.count - 1
    }

    func removeSelectedBand() {
        guard editableBandCount > 0 else { return }
        let indexToRemove: Int
        if let selectedBandIndex, selectedBandIndex >= 0, selectedBandIndex < editableBandCount {
            indexToRemove = selectedBandIndex
        } else {
            indexToRemove = editableBandCount - 1
        }

        bandFrequencies.remove(at: indexToRemove)
        bandGains.remove(at: indexToRemove)
        bandBandwidths.remove(at: indexToRemove)

        if editableBandCount == 0 {
            selectedBandIndex = nil
        } else {
            selectedBandIndex = min(indexToRemove, editableBandCount - 1)
        }
    }

    /// band 数变化后把选中下标夹回合法区间（视图 onChange 调用一次）。
    func normalizeSelection() {
        if editableBandCount == 0 {
            selectedBandIndex = nil
        } else if let selectedBandIndex, selectedBandIndex >= editableBandCount {
            self.selectedBandIndex = editableBandCount - 1
        }
    }
}
