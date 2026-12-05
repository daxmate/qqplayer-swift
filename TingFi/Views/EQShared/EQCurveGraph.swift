//
//  EQCurveGraph.swift
//  TingFi
//
//  EQ 曲线绘制（iOS / macOS 共用）。
//  - EQCurveGraph：参数式曲线，可交互（拖节点改频率/增益）
//  - EQ10BandCurveGraph：10 段图形 EQ 的只读曲线
//  背景/强调色由平台视图注入（iOS .secondarySystemBackground / macOS controlBackgroundColor）——
//  平台只保留容器、控件与材质，绘制与命中计算只有一份。
//

import SwiftUI

/// 曲线坐标换算（对数 x 轴、线性 y 轴）。
struct EQCurveScale {
    let minFrequency: Double
    let maxFrequency: Double
    let minGain: Double
    let maxGain: Double

    func point(frequency: Double, gain: Double, plotRect: CGRect) -> CGPoint {
        let clampedFrequency = max(minFrequency, min(maxFrequency, frequency))
        let clampedGain = max(minGain, min(maxGain, gain))

        let xRatio = (log10(clampedFrequency) - log10(minFrequency)) / (log10(maxFrequency) - log10(minFrequency))
        let yRatio = (maxGain - clampedGain) / (maxGain - minGain)

        return CGPoint(
            x: plotRect.minX + CGFloat(xRatio) * plotRect.width,
            y: plotRect.minY + CGFloat(yRatio) * plotRect.height
        )
    }

    func frequency(forX x: CGFloat, plotRect: CGRect) -> Double {
        let clampedX = max(plotRect.minX, min(plotRect.maxX, x))
        let ratio = Double((clampedX - plotRect.minX) / plotRect.width)
        let logFrequency = log10(minFrequency) + ratio * (log10(maxFrequency) - log10(minFrequency))
        return pow(10, logFrequency)
    }

    func gain(forY y: CGFloat, plotRect: CGRect) -> Double {
        let clampedY = max(plotRect.minY, min(plotRect.maxY, y))
        let ratio = Double((clampedY - plotRect.minY) / plotRect.height)
        return maxGain - ratio * (maxGain - minGain)
    }
}

struct EQCurveGraph: View {
    let frequencies: [Double]
    let gains: [Double]
    let selectedIndex: Int?
    let minFrequency: Double
    let maxFrequency: Double
    let minGain: Double
    let maxGain: Double
    let background: Color
    let accentColor: Color
    let onSelect: (Int) -> Void
    let onDrag: (_ index: Int, _ frequency: Double, _ gain: Double) -> Void

    private var scale: EQCurveScale {
        EQCurveScale(
            minFrequency: minFrequency,
            maxFrequency: maxFrequency,
            minGain: minGain,
            maxGain: maxGain
        )
    }

    var body: some View {
        GeometryReader { geometry in
            let plotRect = Self.plotRect(in: geometry.size)
            let points = frequencies.enumerated()
                .map { index, frequency in
                    (
                        index: index,
                        point: scale.point(
                            frequency: frequency,
                            gain: gains[safeIndex: index] ?? 0.0,
                            plotRect: plotRect
                        )
                    )
                }
                .sorted { $0.point.x < $1.point.x }

            ZStack {
                RoundedRectangle(cornerRadius: DesignTokens.radius12)
                    .fill(background)

                Path { path in
                    for tick in 0 ... 6 {
                        let ratio = CGFloat(tick) / 6.0
                        let y = plotRect.minY + ratio * plotRect.height
                        path.move(to: CGPoint(x: plotRect.minX, y: y))
                        path.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                    }
                }
                .stroke(Color.secondary.opacity(0.2), lineWidth: 0.5)

                Path { path in
                    guard let firstPoint = points.first?.point else { return }
                    path.move(to: firstPoint)
                    for point in points.dropFirst() {
                        path.addLine(to: point.point)
                    }
                }
                .stroke(accentColor.opacity(0.85), lineWidth: 2)

                ForEach(points, id: \.index) { item in
                    Circle()
                        .fill(selectedIndex == item.index ? Color.orange : accentColor)
                        .frame(
                            width: selectedIndex == item.index ? 14 : 12,
                            height: selectedIndex == item.index ? 14 : 12
                        )
                        .position(item.point)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    onSelect(item.index)
                                    onDrag(
                                        item.index,
                                        scale.frequency(forX: value.location.x, plotRect: plotRect),
                                        scale.gain(forY: value.location.y, plotRect: plotRect)
                                    )
                                }
                        )
                        .onTapGesture {
                            onSelect(item.index)
                        }
                }
            }
        }
    }

    static func plotRect(in size: CGSize) -> CGRect {
        CGRect(
            x: 12,
            y: 12,
            width: max(size.width - 24, 1),
            height: max(size.height - 24, 1)
        )
    }
}

/// 10 段图形 EQ 的只读曲线（固定频点，对数 x 轴、线性 y 轴，0dB 中线高亮）。
struct EQ10BandCurveGraph: View {
    let frequencies: [Double]
    let gains: [Double]
    let minGain: Double
    let maxGain: Double
    let background: Color
    let accentColor: Color

    var body: some View {
        GeometryReader { geometry in
            let plotRect = EQCurveGraph.plotRect(in: geometry.size)
            let minLog = log10(frequencies.first ?? 31.0)
            let maxLog = log10(frequencies.last ?? 16_000.0)
            let logSpan = max(maxLog - minLog, 0.001)

            let mapped = frequencies.enumerated().map { index, frequency in
                let xRatio = (log10(frequency) - minLog) / logSpan
                let clampedGain = max(minGain, min(maxGain, index < gains.count ? gains[index] : 0.0))
                let yRatio = (maxGain - clampedGain) / (maxGain - minGain)
                return CGPoint(
                    x: plotRect.minX + CGFloat(xRatio) * plotRect.width,
                    y: plotRect.minY + CGFloat(yRatio) * plotRect.height
                )
            }

            ZStack {
                RoundedRectangle(cornerRadius: DesignTokens.radius12)
                    .fill(background)

                Path { path in
                    for tick in 0 ... 6 {
                        let ratio = CGFloat(tick) / 6.0
                        let y = plotRect.minY + ratio * plotRect.height
                        path.move(to: CGPoint(x: plotRect.minX, y: y))
                        path.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                    }
                }
                .stroke(Color.secondary.opacity(0.2), lineWidth: 0.5)

                let zeroY = plotRect.minY + CGFloat(maxGain / (maxGain - minGain)) * plotRect.height
                Path { path in
                    path.move(to: CGPoint(x: plotRect.minX, y: zeroY))
                    path.addLine(to: CGPoint(x: plotRect.maxX, y: zeroY))
                }
                .stroke(Color.secondary.opacity(0.5), lineWidth: 0.5)

                Path { path in
                    guard let first = mapped.first else { return }
                    path.move(to: first)
                    for point in mapped.dropFirst() {
                        path.addLine(to: point)
                    }
                }
                .stroke(accentColor.opacity(0.85), lineWidth: 2)

                ForEach(Array(mapped.enumerated()), id: \.offset) { _, point in
                    Circle()
                        .fill(accentColor)
                        .frame(width: 8, height: 8)
                        .position(point)
                }
            }
        }
    }
}

private extension Array {
    subscript(safeIndex index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
