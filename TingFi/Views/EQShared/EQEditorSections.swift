//
//  EQEditorSections.swift
//  TingFi
//
//  手动/图形 EQ 编辑器的共享表单内容（iOS / macOS 共用）。
//  平台壳只留容器、导航、header 与材质；这些 Section 的排版与绑定只有一份。
//

import SwiftUI

/// 参数式曲线 + 增删 band 按钮。
struct EQParametricEditorSection: View {
    @Bindable var model: ManualEQEditorModel
    let accentColor: Color
    let graphBackground: Color
    let graphHeight: CGFloat
    let usesBorderedButtons: Bool

    var body: some View {
        Section(Localized.eqParametricEditor) {
            EQCurveGraph(
                frequencies: model.bandFrequencies,
                gains: model.bandGains,
                selectedIndex: model.selectedBandIndex,
                minFrequency: EQBandMath.minFrequency,
                maxFrequency: EQBandMath.maxFrequency,
                minGain: model.gainRange.lowerBound,
                maxGain: model.gainRange.upperBound,
                background: graphBackground,
                accentColor: accentColor,
                onSelect: { model.selectedBandIndex = $0 },
                onDrag: { index, frequency, gain in
                    model.setFrequency(frequency, at: index)
                    model.setGain(gain, at: index)
                }
            )
            .frame(height: graphHeight)

            HStack {
                addBandButton
                removeBandButton
            }
        }
    }

    @ViewBuilder
    private var addBandButton: some View {
        let button = Button(Localized.eqAddBand) {
            model.addBand()
        }
        .disabled(model.editableBandCount >= model.maxBands)
        if usesBorderedButtons {
            button.buttonStyle(.bordered)
        } else {
            button
        }
    }

    @ViewBuilder
    private var removeBandButton: some View {
        let button = Button(Localized.eqRemoveBand) {
            model.removeSelectedBand()
        }
        .disabled(model.editableBandCount == 0)
        if usesBorderedButtons {
            button.buttonStyle(.bordered)
        } else {
            button
        }
    }
}

/// 选中 band 的频率/增益/Q 滑杆。
struct EQSelectedBandSection: View {
    @Bindable var model: ManualEQEditorModel
    let accentColor: Color

    var body: some View {
        if let index = model.selectedBandIndex, index < model.editableBandCount {
            Section(Localized.eqSelectedBand) {
                Text(Localized.eqBandNumber(index + 1))
                    .font(.headline)

                HStack {
                    Text(Localized.eqFrequency)
                    Spacer()
                    Text(model.frequencyDisplay(at: index))
                        .foregroundColor(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { model.logFrequencyValue(at: index) },
                        set: { model.setFrequency(logValue: $0, at: index) }
                    ),
                    in: log10(EQBandMath.minFrequency) ... log10(EQBandMath.maxFrequency)
                )
                .tint(.orange)

                HStack {
                    Text(Localized.eqGain)
                    Spacer()
                    Text("\(model.bandGains[index], specifier: "%.1f") dB")
                        .foregroundColor(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { model.bandGains[index] },
                        set: { model.setGain($0, at: index) }
                    ),
                    in: model.gainRange,
                    step: 0.1
                )
                .tint(accentColor)

                HStack {
                    Text(Localized.eqQ)
                    Spacer()
                    Text("\(model.qFactor(at: index), specifier: "%.2f")")
                        .foregroundColor(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { model.qFactor(at: index) },
                        set: { model.setQFactor($0, at: index) }
                    ),
                    in: EQBandMath.minQ ... EQBandMath.maxQ,
                    step: 0.01
                )
                .tint(.purple)
            }
        }
    }
}

/// 10 段图形 EQ：曲线 + 10 个滑杆 + Reset。
struct EQGraphicBandsSection: View {
    @Bindable var model: GraphicEQEditorModel
    let accentColor: Color
    let graphBackground: Color
    let graphHeight: CGFloat
    let onGainsChanged: () -> Void

    var body: some View {
        Section {
            EQ10BandCurveGraph(
                frequencies: model.frequencies,
                gains: model.gains,
                minGain: model.gainRange.lowerBound,
                maxGain: model.gainRange.upperBound,
                background: graphBackground,
                accentColor: accentColor
            )
            .frame(height: graphHeight)
        }

        Section(Localized.frequencyBands) {
            ForEach(0 ..< model.bandCount, id: \.self) { index in
                HStack {
                    Text(model.bandLabel(at: index))
                        .font(.subheadline)
                        .frame(width: 76, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { model.gains[index] },
                            set: {
                                model.setGain($0, at: index)
                                onGainsChanged()
                            }
                        ),
                        in: model.gainRange,
                        step: model.gainStep
                    )
                    .tint(accentColor)

                    Text("\(model.gains[index], specifier: "%+.1f") dB")
                        .font(.subheadline.monospacedDigit())
                        .foregroundColor(.secondary)
                        .frame(width: 64, alignment: .trailing)
                }
            }
        }

        Section {
            Button(Localized.resetToFlat) {
                model.resetToFlat()
                onGainsChanged()
            }
        }
    }
}
