//
//  MacEQEditorModelTests.swift
//  TingFiMacTests
//
//  Q9-2 共享编辑器的状态机测试（随生产源码编入本 target）。
//

import XCTest

@MainActor
final class MacEQEditorModelTests: XCTestCase {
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

    private func makePreset() -> EQPreset {
        EQPreset(
            id: 7,
            name: "Manual",
            isBuiltIn: false,
            isActive: false,
            presetType: .manual,
            createdAt: 0,
            updatedAt: 0
        )
    }

    private func makeBands(count: Int) -> [EQBand] {
        (0 ..< count).map { index in
            EQBand(
                id: Int64(index),
                presetId: 7,
                frequency: 20.0 * pow(1000.0, Double(index) / Double(max(count - 1, 1))),
                gain: Double(index) - 5.0,
                bandwidth: 1.0,
                bandIndex: index
            )
        }
    }

    // MARK: - 加载（含 > 16 段旧数据）

    func testLoadKeepsAllBandsBeyondDefaultTable() async throws {
        let store = FakeBandStore()
        store.loadedBands = makeBands(count: 18)
        let model = ManualEQEditorModel(gainRange: -18.0 ... 18.0)

        try await model.loadBands(for: makePreset(), from: store)

        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.editableBandCount, 18)
        XCTAssertEqual(model.selectedBandIndex, 0)
    }

    func testResetToFlatDoesNotIndexPastDefaultTable() async throws {
        let store = FakeBandStore()
        store.loadedBands = makeBands(count: 18)
        let model = ManualEQEditorModel(gainRange: -18.0 ... 18.0)
        try await model.loadBands(for: makePreset(), from: store)
        let originalFrequencies = model.bandFrequencies

        model.resetToFlat()

        XCTAssertEqual(model.bandGains, Array(repeating: 0.0, count: 18))
        XCTAssertEqual(model.bandBandwidths, Array(repeating: 1.0, count: 18))
        XCTAssertEqual(model.bandFrequencies[0], EQBandMath.minFrequency)
        // > 16 的下标保留旧频率（默认表只有 16 个），不崩不越界
        XCTAssertEqual(model.bandFrequencies[17], originalFrequencies[17])
    }

    // MARK: - 编辑 / 保存

    func testAddAndRemoveBandFollowsSelection() {
        let model = ManualEQEditorModel(gainRange: -12.0 ... 12.0)
        model.apply(EQBandValues(frequencies: [100, 1000], gains: [1, -1], bandwidths: [1, 1]))
        model.selectedBandIndex = 1

        model.addBand()
        XCTAssertEqual(model.editableBandCount, 3)
        // 选中末段时新频点取 "末段 ×1.5"（与旧实现一致）
        XCTAssertEqual(model.bandFrequencies[2], 1500.0)
        XCTAssertEqual(model.selectedBandIndex, 2)

        model.removeSelectedBand()
        XCTAssertEqual(model.editableBandCount, 2)
        XCTAssertEqual(model.selectedBandIndex, 1)
    }

    func testGainClampUsesInjectedPlatformRange() {
        let ios = ManualEQEditorModel(gainRange: -18.0 ... 18.0)
        let mac = ManualEQEditorModel(gainRange: -12.0 ... 12.0)
        ios.apply(EQBandValues(frequencies: [1000], gains: [0], bandwidths: [1]))
        mac.apply(EQBandValues(frequencies: [1000], gains: [0], bandwidths: [1]))

        ios.setGain(30, at: 0)
        mac.setGain(30, at: 0)

        XCTAssertEqual(ios.gain(at: 0), 18.0)
        XCTAssertEqual(mac.gain(at: 0), 12.0)
    }

    func testSaveSortsByFrequency() async throws {
        let store = FakeBandStore()
        let model = ManualEQEditorModel(gainRange: -18.0 ... 18.0)
        model.apply(EQBandValues(frequencies: [4000, 100, 1000], gains: [4, 1, 2], bandwidths: [1, 1, 1]))
        model.selectedBandIndex = 0

        try await model.save(preset: makePreset(), to: store)

        XCTAssertEqual(store.savedFrequencies, [100, 1000, 4000])
        XCTAssertEqual(store.savedGains, [1, 2, 4])
    }

    // MARK: - 10 段图形 EQ 状态

    func testGraphicModelRestoresCustomGainsAndClamps() {
        let model = GraphicEQEditorModel(frequencies: [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000])
        model.loadInitialGains(isCustom: true, currentGains: Array(repeating: 30.0, count: 10))
        XCTAssertTrue(model.gains.allSatisfy { $0 == 12.0 })

        model.setGain(-99, at: 3)
        XCTAssertEqual(model.gains[3], -12.0)

        model.resetToFlat()
        XCTAssertTrue(model.gains.allSatisfy { $0 == 0.0 })
    }

    func testGraphicModelIgnoresMismatchedCurrentGains() {
        let model = GraphicEQEditorModel(frequencies: [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000])
        model.loadInitialGains(isCustom: true, currentGains: [1, 2, 3])
        XCTAssertEqual(model.gains, Array(repeating: 0.0, count: 10))
        XCTAssertEqual(model.bandLabel(at: 0), "31 Hz")
        XCTAssertEqual(model.bandLabel(at: 9), "16 kHz")
    }
}
