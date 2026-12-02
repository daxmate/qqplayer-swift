//
//  CrossfadeEnvelopeTests.swift
//  TingFiTests
//
//  交叉淡化包络（批 1）：端点 / 中点 / 单调性 / dB 换算与 -96dB clamp。
//

import Foundation
import Testing
@testable import TingFi

struct CrossfadeEnvelopeTests {
    private let envelope = CrossfadeEnvelope(curve: .equalPower)

    @Test("等功率端点：0 → 1/0，1 → 0/1")
    func endpoints() {
        let start = envelope.gains(at: 0)
        #expect(abs(start.outgoing - 1) < 1e-6)
        #expect(abs(start.incoming - 0) < 1e-6)

        let end = envelope.gains(at: 1)
        #expect(abs(end.outgoing - 0) < 1e-6)
        #expect(abs(end.incoming - 1) < 1e-6)
    }

    @Test("中点：两端均为 1/√2")
    func midpoint() {
        let mid = envelope.gains(at: 0.5)
        let expected = Float(1.0 / 2.0.squareRoot())
        #expect(abs(mid.outgoing - expected) < 1e-6)
        #expect(abs(mid.incoming - expected) < 1e-6)
    }

    @Test("等功率：重叠期 outgoing² + incoming² ≈ 1")
    func constantPower() {
        for step in 0 ... 20 {
            let p = Double(step) / 20
            let gains = envelope.gains(at: p)
            let power = gains.outgoing * gains.outgoing + gains.incoming * gains.incoming
            #expect(abs(power - 1) < 1e-5)
        }
    }

    @Test("单调：outgoing 不增，incoming 不减")
    func monotonic() {
        var previous = envelope.gains(at: 0)
        for step in 1 ... 100 {
            let p = Double(step) / 100
            let current = envelope.gains(at: p)
            #expect(current.outgoing <= previous.outgoing + 1e-6)
            #expect(current.incoming >= previous.incoming - 1e-6)
            previous = current
        }
    }

    @Test("进度越界自动 clamp 到 0...1")
    func progressClamped() {
        #expect(envelope.gains(at: -1) == envelope.gains(at: 0))
        #expect(envelope.gains(at: 2) == envelope.gains(at: 1))
        #expect(envelope.gains(at: .infinity) == envelope.gains(at: 0))
    }

    @Test("dB 换算：1 → 0dB，0.5 → -6.02dB，0 → -96dB")
    func decibelConversion() {
        #expect(abs(CrossfadeEnvelope.decibels(forGain: 1) - 0) < 1e-6)
        #expect(abs(CrossfadeEnvelope.decibels(forGain: 0.5) - (-6.0206)) < 0.001)
        #expect(CrossfadeEnvelope.decibels(forGain: 0) == CrossfadeEnvelope.silenceDecibels)
    }

    @Test("dB clamp：低于 -96dB 一律按 -96dB 表示，反向有界")
    func decibelClamp() {
        #expect(CrossfadeEnvelope.decibels(forGain: 1e-9) == CrossfadeEnvelope.silenceDecibels)
        #expect(CrossfadeEnvelope.decibels(forGain: -1) == CrossfadeEnvelope.silenceDecibels)

        let silenceGain = CrossfadeEnvelope.gain(forDecibels: -200)
        let floorGain = CrossfadeEnvelope.gain(forDecibels: -96)
        #expect(abs(silenceGain - floorGain) < 1e-7)
        #expect(CrossfadeEnvelope.gain(forDecibels: 6) == 1)
    }

    @Test("线性曲线仅预留：端点同样为 1/0 与 0/1")
    func linearEndpoints() {
        let linear = CrossfadeEnvelope(curve: .linear)
        #expect(abs(linear.outgoingGain(at: 0) - 1) < 1e-6)
        #expect(abs(linear.incomingGain(at: 1) - 1) < 1e-6)
    }
}
