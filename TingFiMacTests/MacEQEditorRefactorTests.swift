//
//  MacEQEditorRefactorTests.swift
//  TingFiMacTests
//
//  Q9-2：EQ 编辑器双端共享的回归测试。
//  ① iOS 导入预设曾只设 currentPreset → applyEQSettings 在内置分支早返回（导入不生效）；
//  ② Mac 手动 EQ 曾用 defaultFrequencies(for:)[index] → band 数 > 16 越界崩溃。
//  生产实现以源码方式编入本测试 target（与本 target 其它用例一致）。
//

import XCTest

final class MacEQEditorRefactorTests: XCTestCase {
    @MainActor
    private final class FakeActivationHost: EQActivationHost {
        var isEnabled = false
        var currentPreset: EQPreset?
        private(set) var clearBuiltinCalls = 0
        private(set) var applyCalls = 0

        func clearBuiltin() {
            clearBuiltinCalls += 1
        }

        func applyEQSettings() {
            applyCalls += 1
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

    // MARK: - ① 预设激活顺序（iOS 导入不生效的修复）

    @MainActor
    func testActivateClearsBuiltinThenSelectsAndEnables() {
        let host = FakeActivationHost()
        let preset = makePreset(id: 42)

        EQActivation.activate(preset, on: host)

        XCTAssertEqual(host.clearBuiltinCalls, 1, "必须先清内置态，否则 applyEQSettings 早返回内置曲线")
        XCTAssertTrue(host.isEnabled)
        XCTAssertEqual(host.currentPreset?.id, 42)
    }

    @MainActor
    func testReactivatingSamePresetFromBuiltinStillApplies() {
        // 内置预设 → 切回原来那个 DB 预设：id 相同，currentPreset 的 didSet 不触发，
        // 只清内置态不会重新下发曲线（UI 显示预设、实际还在播内置）。
        let host = FakeActivationHost()
        let preset = makePreset(id: 42)
        host.currentPreset = preset
        host.isEnabled = true

        EQActivation.activate(preset, on: host)

        XCTAssertEqual(host.clearBuiltinCalls, 1)
        XCTAssertEqual(host.applyCalls, 1, "同一预设重选也必须重新应用，否则残留内置曲线")
    }

    // MARK: - ① 预设激活路由

    func testBuiltinStateStillRoutesToBuiltin() {
        // 旧行为固化：内置预设激活后只设 currentPreset，仍走 .builtin（= 导入不生效的根因）
        let state = EQActivationState(activeBuiltinKey: "rock", isEnabled: true, currentPresetId: 42)
        XCTAssertEqual(state.applyRoute, .builtin)
    }

    func testActivatingPresetClearsBuiltinAndEnables() {
        let state = EQActivationState.activating(presetId: 42)
        XCTAssertNil(state.activeBuiltinKey)
        XCTAssertTrue(state.isEnabled)
        XCTAssertEqual(state.currentPresetId, 42)
        XCTAssertEqual(state.applyRoute, .preset, "激活导入/新建预设后必须走 DB 预设分支，不能早返回内置曲线")
    }

    func testDisabledOrEmptyPresetStillBypasses() {
        XCTAssertEqual(EQActivationState(activeBuiltinKey: nil, isEnabled: false, currentPresetId: 42).applyRoute, .disabled)
        XCTAssertEqual(EQActivationState(activeBuiltinKey: nil, isEnabled: true, currentPresetId: nil).applyRoute, .disabled)
    }

    // MARK: - ② 手动 EQ band 取值

    func testBandMappingHandlesMoreBandsThanDefaultFrequencyTable() {
        // 默认频点表 clamp 到 16；20 段时必须按 band 自身下标取值，不越界
        let bands = (0 ..< 20).map { index in
            EQBand(
                id: Int64(index),
                presetId: 1,
                frequency: Double(20 + index * 500),
                gain: Double(index) - 10.0,
                bandwidth: 1.0,
                bandIndex: index
            )
        }
        let values = EQBandMath.values(from: bands)
        XCTAssertEqual(values.frequencies.count, 20)
        XCTAssertEqual(values.gains.count, 20)
        XCTAssertEqual(values.bandwidths.count, 20)
        XCTAssertEqual(values.frequencies[19], 20 + 19 * 500)
        XCTAssertEqual(values.gains[19], 9.0)
    }

    func testBandMappingSortsByBandIndexAndClampsRange() {
        let bands = [
            EQBand(id: 2, presetId: 1, frequency: 30_000, gain: 3, bandwidth: 9, bandIndex: 1),
            EQBand(id: 1, presetId: 1, frequency: 5, gain: -3, bandwidth: 0.01, bandIndex: 0),
        ]
        let values = EQBandMath.values(from: bands)
        XCTAssertEqual(values.frequencies, [EQBandMath.minFrequency, EQBandMath.maxFrequency])
        XCTAssertEqual(values.gains, [-3, 3])
        XCTAssertEqual(values.bandwidths, [EQBandMath.minBandwidth, EQBandMath.maxBandwidth])
    }

    func testDefaultFrequencyTableClampsTo16() {
        XCTAssertTrue(EQBandMath.defaultFrequencies(for: 0).isEmpty)
        XCTAssertEqual(EQBandMath.defaultFrequencies(for: 1), [1000.0])
        XCTAssertEqual(EQBandMath.defaultFrequencies(for: 16).count, 16)
        XCTAssertEqual(EQBandMath.defaultFrequencies(for: 20).count, 16)
    }

    // MARK: - Q ↔ bandwidth（两端共享后行为不变）

    func testQAndBandwidthRoundTripStaysInBounds() {
        // 0.05 处 Q 会被 clamp 到 10，旧公式本就不是该端点的逆变换（保持既有行为）
        for bandwidth in [0.5, 1.0, 2.0, 5.0] {
            let q = EQBandMath.qFactor(fromBandwidth: bandwidth)
            XCTAssertTrue((EQBandMath.minQ ... EQBandMath.maxQ).contains(q))
            let roundTrip = EQBandMath.bandwidth(fromQFactor: q)
            XCTAssertEqual(roundTrip, bandwidth, accuracy: 0.01)
        }
        XCTAssertEqual(EQBandMath.qFactor(fromBandwidth: 0.01), EQBandMath.maxQ)
        XCTAssertGreaterThanOrEqual(EQBandMath.bandwidth(fromQFactor: 100), EQBandMath.minBandwidth)
    }
}
