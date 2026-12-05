//
//  EQBandMath.swift
//  TingFi
//
//  参数式 EQ 的纯数学/取值逻辑（无 UI、无 DB 依赖，iOS / macOS 共用，可单测）。
//  2026-12-05 Q9-2：从 iOS ManualEQEditorView / Mac MacManualEQEditorView
//  两份逐行相同的私有方法上收（Q↔bandwidth、对数频率轴、默认频点表、越界安全取值）。
//

import Foundation

/// 一次编辑操作后的一组 band 值（顺序 = band 下标）。
struct EQBandValues: Equatable {
    var frequencies: [Double]
    var gains: [Double]
    var bandwidths: [Double]
}

enum EQBandMath {
    // MARK: - 常量（两端一致的产品口径）

    static let minFrequency = 20.0
    static let maxFrequency = 20_000.0
    static let minBandwidth = 0.05
    static let maxBandwidth = 5.0
    static let minQ = 0.1
    static let maxQ = 10.0
    static let maxBands = 16

    // MARK: - 默认频点表

    /// 20Hz - 20kHz 对数等分的默认频点；bandCount clamp 到 0...16。
    static func defaultFrequencies(for bandCount: Int) -> [Double] {
        let clampedBandCount = max(0, min(maxBands, bandCount))
        guard clampedBandCount > 0 else { return [] }
        guard clampedBandCount > 1 else { return [1000.0] }

        return (0 ..< clampedBandCount).map { index in
            minFrequency * pow(maxFrequency / minFrequency, Double(index) / Double(clampedBandCount - 1))
        }
    }

    // MARK: - 取值 / 裁剪

    static func clampFrequency(_ frequency: Double) -> Double {
        max(minFrequency, min(maxFrequency, frequency))
    }

    static func clampGain(_ gain: Double, in range: ClosedRange<Double>) -> Double {
        max(range.lowerBound, min(range.upperBound, gain))
    }

    static func clampBandwidth(_ bandwidth: Double) -> Double {
        max(minBandwidth, min(maxBandwidth, bandwidth))
    }

    /// DB band 行 → 编辑态三数组。
    ///
    /// 安全取值：只按传入 band 自身下标迭代。旧 Mac 实现用
    /// `defaultFrequencies(for: count)[index]`（该表内部 clamp 到 16）填默认值，
    /// DB 里 band 数 > 16 时下标 16 越界崩溃（iOS 已在 B5 修过，Mac 漏修）。
    static func values(from bands: [EQBand]) -> EQBandValues {
        let sortedBands = bands.sorted { $0.bandIndex < $1.bandIndex }
        var frequencies: [Double] = []
        var gains: [Double] = []
        var bandwidths: [Double] = []
        frequencies.reserveCapacity(sortedBands.count)
        gains.reserveCapacity(sortedBands.count)
        bandwidths.reserveCapacity(sortedBands.count)

        for band in sortedBands {
            frequencies.append(clampFrequency(band.frequency))
            gains.append(band.gain)
            bandwidths.append(clampBandwidth(band.bandwidth))
        }
        return EQBandValues(frequencies: frequencies, gains: gains, bandwidths: bandwidths)
    }

    // MARK: - Q ↔ bandwidth

    static func qFactor(fromBandwidth bandwidth: Double) -> Double {
        let clampedBandwidth = clampBandwidth(bandwidth)
        let twoPowBandwidth = pow(2.0, clampedBandwidth)
        let denominator = max(twoPowBandwidth - 1.0, 0.0001)
        let q = sqrt(twoPowBandwidth) / denominator
        return max(minQ, min(maxQ, q))
    }

    static func bandwidth(fromQFactor qFactor: Double) -> Double {
        let q = max(minQ, min(maxQ, qFactor))
        let reciprocal = 1.0 / (2.0 * q)
        let sqrtTerm = sqrt(1.0 + (1.0 / (4.0 * q * q)))
        let denominator = max(sqrtTerm - reciprocal, 0.0001)
        let bandwidth = log2((sqrtTerm + reciprocal) / denominator)
        guard bandwidth.isFinite else { return 1.0 }
        return clampBandwidth(bandwidth)
    }

    // MARK: - 对数频率轴（滑杆用）

    static func logFrequencyValue(for frequency: Double) -> Double {
        log10(clampFrequency(frequency))
    }

    static func frequency(fromLogValue logValue: Double) -> Double {
        let clampedLogValue = max(log10(minFrequency), min(log10(maxFrequency), logValue))
        return pow(10, clampedLogValue)
    }

    /// 频点显示（< 1000Hz 取整 Hz，否则 1 位小数 kHz）。
    static func formatFrequency(_ frequency: Double) -> String {
        if frequency >= 1000 {
            return String(format: "%.1fkHz", frequency / 1000)
        }
        return String(format: "%.0fHz", frequency)
    }
}
