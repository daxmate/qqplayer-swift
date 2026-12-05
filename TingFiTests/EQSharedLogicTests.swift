//
//  EQSharedLogicTests.swift
//  TingFiTests
//
//  iOS 侧的共享 EQ 层测试（Q9-2 后续）：覆盖率闸门只统计 iOS 测试的 xcresult，
//  这些纯逻辑文件必须由 iOS 测试真正执行，不能只靠 Mac 测试包。
//  覆盖 Services/EQ 下 5 个纯逻辑文件中的 4 个（EQManager+BandStore 是 12 行
//  协议一致性声明，依赖 AVAudioEngine/SFBAudioEngine，不在本 target 强拉）：
//    1. EQActivation：applyRoute 三分支 + activate 顺序 + 同一预设重选重新应用；
//    2. EQBandMath：默认频点表、越界安全取值、clamp、Q ↔ bandwidth 已知点；
//    3. ManualEQEditorModel：加载/增删/重置/保存载荷/上限；
//    4. GraphicEQEditorModel：增益归一、自定义增益恢复（长度不符回落平坦）。
//  只使用假实现与纯值，不启动音频引擎、不读写 UserDefaults。
//

import Foundation
import Testing

@testable import TingFi

@MainActor
struct EQSharedLogicTests {
    // MARK: - 假实现

    @MainActor
    private final class FakeActivationHost: EQActivationHost {
        var events: [String] = []
        private(set) var clearBuiltinCalls = 0
        private(set) var applyCalls = 0

        var isEnabled = false {
            didSet { events.append("isEnabled=\(isEnabled)") }
        }

        var currentPreset: EQPreset? {
            didSet { events.append("preset=\(currentPreset?.id ?? -1)") }
        }

        func clearBuiltin() {
            clearBuiltinCalls += 1
            events.append("clearBuiltin")
        }

        func applyEQSettings() {
            applyCalls += 1
            events.append("apply")
        }
    }

    @MainActor
    private final class FakeBandStore: EQBandStore {
        var loadedBands: [EQBand] = []
        var savedFrequencies: [Double]?
        var savedGains: [Double]?
        var savedBandwidths: [Double]?
        var loadError: Error?

        func loadBands(for _: EQPreset) async throws -> [EQBand] {
            if let loadError { throw loadError }
            return loadedBands
        }

        func updatePresetBands(_: EQPreset, frequencies: [Double], gains: [Double], bandwidths: [Double]) async throws {
            savedFrequencies = frequencies
            savedGains = gains
            savedBandwidths = bandwidths
        }
    }

    private func makePreset(id: Int64 = 42) -> EQPreset {
        EQPreset(
            id: id,
            name: "Imported",
            isBuiltIn: false,
            isActive: false,
            presetType: .imported,
            createdAt: 0,
            updatedAt: 0
        )
    }

    private func makeBands(count: Int) -> [EQBand] {
        (0 ..< count).map { index in
            EQBand(
                id: Int64(index),
                presetId: 7,
                frequency: Double(20 + index * 500),
                gain: Double(index) - 5.0,
                bandwidth: 1.0,
                bandIndex: index
            )
        }
    }

    // MARK: - EQActivation：applyRoute 三分支

    @Test func applyRoutePrefersBuiltinEvenWhenPresetSelected() {
        let state = EQActivationState(activeBuiltinKey: "rock", isEnabled: true, currentPresetId: 42)
        #expect(state.applyRoute == .builtin)
    }

    @Test func applyRouteFallsBackToDisabled() {
        #expect(EQActivationState(activeBuiltinKey: nil, isEnabled: false, currentPresetId: 42).applyRoute == .disabled)
        #expect(EQActivationState(activeBuiltinKey: nil, isEnabled: true, currentPresetId: nil).applyRoute == .disabled)
    }

    @Test func applyRouteUsesPresetBranchWhenEnabled() {
        let state = EQActivationState(activeBuiltinKey: nil, isEnabled: true, currentPresetId: 42)
        #expect(state.applyRoute == .preset)
    }

    @Test func activatingPresetClearsBuiltinAndEnables() {
        let state = EQActivationState.activating(presetId: 42)
        #expect(state.activeBuiltinKey == nil)
        #expect(state.isEnabled)
        #expect(state.currentPresetId == 42)
        #expect(state.applyRoute == .preset)
    }

    // MARK: - EQActivation：activate 顺序语义

    @Test func activateClearsBuiltinBeforeSelectingThenEnables() {
        let host = FakeActivationHost()
        let preset = makePreset(id: 42)

        EQActivation.activate(preset, on: host)

        // clearBuiltin 必须最先——否则 applyEQSettings 会在内置分支早返回。
        #expect(host.events.first == "clearBuiltin")
        #expect(host.clearBuiltinCalls == 1)
        #expect(host.currentPreset?.id == 42)
        #expect(host.isEnabled)
        // 换预设时由 currentPreset 的 didSet 触发应用，不应再显式 apply。
        #expect(host.applyCalls == 0)
    }

    @Test func activateSamePresetReappliesBecauseSelectionDidNotChange() {
        // 374388ba 修的 bug：内置预设 → 切回原 DB 预设时 id 相同，didSet 不触发，
        // 只清内置态不会重新下发曲线（UI 显示预设、实际还在播内置）。
        let host = FakeActivationHost()
        let preset = makePreset(id: 42)
        host.currentPreset = preset
        host.isEnabled = true
        host.events.removeAll()

        EQActivation.activate(preset, on: host)

        #expect(host.clearBuiltinCalls == 1)
        #expect(host.applyCalls == 1)
        #expect(host.events == ["clearBuiltin", "apply"])
    }

    @Test func activateSamePresetWhileDisabledEnablesThenApplies() {
        let host = FakeActivationHost()
        let preset = makePreset(id: 42)
        host.currentPreset = preset
        host.isEnabled = false
        host.events.removeAll()

        EQActivation.activate(preset, on: host)

        #expect(host.clearBuiltinCalls == 1)
        #expect(host.isEnabled)
        #expect(host.applyCalls == 1)
    }

    // MARK: - EQBandMath：默认频点表与安全取值

    @Test func defaultFrequenciesClampCountAndSpanFullRange() {
        #expect(EQBandMath.defaultFrequencies(for: 0).isEmpty)
        #expect(EQBandMath.defaultFrequencies(for: -3).isEmpty)
        #expect(EQBandMath.defaultFrequencies(for: 1) == [1000.0])
        #expect(EQBandMath.defaultFrequencies(for: 16).count == EQBandMath.maxBands)
        #expect(EQBandMath.defaultFrequencies(for: 20).count == EQBandMath.maxBands)

        let table = EQBandMath.defaultFrequencies(for: EQBandMath.maxBands)
        #expect(abs(table.first! - EQBandMath.minFrequency) < 1e-9)
        #expect(abs(table.last! - EQBandMath.maxFrequency) < 1e-6)
    }

    @Test func valuesFromBandsSortsAndNeverIndexesPastSixteen() {
        // 旧 Mac 实现用 defaultFrequencies(for: count)[index] 填默认值，
        // DB 里 band 数 > 16 时下标越界崩溃；这里 20 段必须完整返回。
        let bands = makeBands(count: 20).reversed()
        let values = EQBandMath.values(from: Array(bands))

        #expect(values.frequencies.count == 20)
        #expect(values.gains.count == 20)
        #expect(values.bandwidths.count == 20)
        #expect(values.frequencies[0] == 20)
        #expect(values.gains[19] == 14)
    }

    @Test func valuesFromBandsClampsFrequencyAndBandwidth() {
        let bands = [
            EQBand(id: 2, presetId: 1, frequency: 30_000, gain: 3, bandwidth: 9, bandIndex: 1),
            EQBand(id: 1, presetId: 1, frequency: 5, gain: -3, bandwidth: 0.01, bandIndex: 0),
        ]
        let values = EQBandMath.values(from: bands)

        #expect(values.frequencies == [EQBandMath.minFrequency, EQBandMath.maxFrequency])
        #expect(values.gains == [-3, 3])
        #expect(values.bandwidths == [EQBandMath.minBandwidth, EQBandMath.maxBandwidth])
    }

    @Test func clampGainRespectsInjectedRange() {
        #expect(EQBandMath.clampGain(-30, in: -18.0 ... 18.0) == -18.0)
        #expect(EQBandMath.clampGain(30, in: -18.0 ... 18.0) == 18.0)
        #expect(EQBandMath.clampGain(3.5, in: -18.0 ... 18.0) == 3.5)
    }

    // MARK: - EQBandMath：Q ↔ bandwidth 已知点

    @Test func qFactorAndBandwidthAreInverseAtKnownPoint() {
        // bandwidth 1 octave → Q = sqrt(2) / (2 - 1) = √2
        let q = EQBandMath.qFactor(fromBandwidth: 1.0)
        #expect(abs(q - 1.414_213_562_373_095_1) < 1e-9)
        #expect(abs(EQBandMath.bandwidth(fromQFactor: q) - 1.0) < 1e-6)
    }

    @Test func qAndBandwidthStayInsideProductBounds() {
        #expect(EQBandMath.qFactor(fromBandwidth: 0.01) == EQBandMath.maxQ)
        for bandwidth in [0.05, 0.5, 2.0, 5.0, 9.0] {
            let q = EQBandMath.qFactor(fromBandwidth: bandwidth)
            #expect((EQBandMath.minQ ... EQBandMath.maxQ).contains(q))
        }
        for q in [0.01, 0.1, 1.0, 10.0, 100.0] {
            let bandwidth = EQBandMath.bandwidth(fromQFactor: q)
            #expect((EQBandMath.minBandwidth ... EQBandMath.maxBandwidth).contains(bandwidth))
        }
    }

    @Test func logFrequencyAxisRoundTripsAndFormats() {
        let frequency = 440.0
        let roundTrip = EQBandMath.frequency(fromLogValue: EQBandMath.logFrequencyValue(for: frequency))
        #expect(abs(roundTrip - frequency) < 1e-6)
        #expect(EQBandMath.formatFrequency(20) == "20Hz")
        #expect(EQBandMath.formatFrequency(1000) == "1.0kHz")
    }

    // MARK: - ManualEQEditorModel：加载 / 编辑 / 保存

    @Test func loadKeepsAllBandsBeyondDefaultTable() async throws {
        let store = FakeBandStore()
        store.loadedBands = makeBands(count: 20)
        let model = ManualEQEditorModel(gainRange: -18.0 ... 18.0)

        try await model.loadBands(for: makePreset(), from: store)

        #expect(!model.isLoading)
        #expect(model.editableBandCount == 20)
        #expect(model.selectedBandIndex == 0)
    }

    @Test func addBandStopsAtSixteenAndRemoveKeepsSelectionValid() {
        let model = ManualEQEditorModel(gainRange: -18.0 ... 18.0)
        for _ in 0 ..< 20 { model.addBand() }
        #expect(model.editableBandCount == EQBandMath.maxBands)

        model.selectedBandIndex = 0
        model.removeSelectedBand()
        #expect(model.editableBandCount == EQBandMath.maxBands - 1)
        #expect(model.selectedBandIndex == 0)

        model.selectedBandIndex = model.editableBandCount - 1
        model.removeSelectedBand()
        #expect(model.selectedBandIndex == model.editableBandCount - 1)
    }

    @Test func resetToFlatDoesNotIndexPastDefaultTable() async throws {
        let store = FakeBandStore()
        store.loadedBands = makeBands(count: 20)
        let model = ManualEQEditorModel(gainRange: -18.0 ... 18.0)
        try await model.loadBands(for: makePreset(), from: store)
        let originalFrequencies = model.bandFrequencies

        model.resetToFlat()

        #expect(model.bandGains == Array(repeating: 0.0, count: 20))
        #expect(model.bandBandwidths == Array(repeating: 1.0, count: 20))
        #expect(model.bandFrequencies[0] == EQBandMath.minFrequency)
        // > 16 的下标保留旧频率（默认表只有 16 个），不崩不越界。
        #expect(model.bandFrequencies[19] == originalFrequencies[19])
    }

    @Test func saveSortsByFrequencyAndSendsThreeArrays() async throws {
        let store = FakeBandStore()
        let model = ManualEQEditorModel(gainRange: -18.0 ... 18.0)
        model.apply(EQBandValues(frequencies: [4000, 100, 1000], gains: [4, 1, 2], bandwidths: [1.5, 0.5, 1]))
        model.selectedBandIndex = 0

        try await model.save(preset: makePreset(), to: store)

        #expect(store.savedFrequencies == [100, 1000, 4000])
        #expect(store.savedGains == [1, 2, 4])
        #expect(store.savedBandwidths == [0.5, 1, 1.5])
    }

    @Test func manualEditsClampGainFrequencyAndQ() {
        let model = ManualEQEditorModel(gainRange: -12.0 ... 12.0)
        model.apply(EQBandValues(frequencies: [1000], gains: [0], bandwidths: [1]))

        model.setGain(30, at: 0)
        #expect(model.gain(at: 0) == 12.0)

        model.setFrequency(30_000, at: 0)
        #expect(model.frequencyDisplay(at: 0) == "20.0kHz")

        model.setQFactor(0.001, at: 0)
        #expect((EQBandMath.minBandwidth ... EQBandMath.maxBandwidth).contains(model.bandBandwidths[0]))

        // 越界下标一律 no-op，不崩。
        model.setGain(5, at: 9)
        model.setFrequency(500, at: 9)
    }

    @Test func normalizeSelectionClampsToLastBand() {
        let model = ManualEQEditorModel(gainRange: -18.0 ... 18.0)
        model.apply(EQBandValues(frequencies: [100, 200, 400], gains: [0, 0, 0], bandwidths: [1, 1, 1]))
        model.selectedBandIndex = 7
        model.normalizeSelection()
        #expect(model.selectedBandIndex == 2)

        model.apply(EQBandValues(frequencies: [], gains: [], bandwidths: []))
        model.normalizeSelection()
        #expect(model.selectedBandIndex == nil)
    }

    // MARK: - GraphicEQEditorModel：增益归一 / 恢复

    @Test func graphicModelClampsGainsAndResetsFlat() {
        let model = GraphicEQEditorModel(frequencies: [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000])
        #expect(model.gains == Array(repeating: 0.0, count: 10))

        model.setGain(99, at: 3)
        #expect(model.gains[3] == 12.0)
        model.setGain(-99, at: 3)
        #expect(model.gains[3] == -12.0)
        model.setGain(5, at: 99)
        #expect(model.gains == [0, 0, 0, -12, 0, 0, 0, 0, 0, 0])

        model.resetToFlat()
        #expect(model.gains.allSatisfy { $0 == 0.0 })
    }

    @Test func graphicModelRestoresCustomGainsOnlyWhenCountMatches() {
        let frequencies = [31.0, 62.0, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0]
        let model = GraphicEQEditorModel(frequencies: frequencies)

        model.loadInitialGains(isCustom: true, currentGains: Array(repeating: 30.0, count: 10))
        #expect(model.gains.allSatisfy { $0 == 12.0 })

        // 长度不符时按「补齐/截断 → 平坦」处理，不越界也不留半截。
        model.loadInitialGains(isCustom: true, currentGains: [1, 2, 3])
        #expect(model.gains == Array(repeating: 0.0, count: 10))

        model.loadInitialGains(isCustom: false, currentGains: Array(repeating: 4.0, count: 10))
        #expect(model.gains.allSatisfy { $0 == 0.0 })
    }

    @Test func graphicModelLabelsBands() {
        let model = GraphicEQEditorModel(frequencies: [31, 1000, 16000])
        #expect(model.bandLabel(at: 0) == "31 Hz")
        #expect(model.bandLabel(at: 1) == "1 kHz")
        #expect(model.bandLabel(at: 2) == "16 kHz")
        #expect(model.bandLabel(at: 9).isEmpty)
    }
}
