//
//  CrossfadeStateMachineTests.swift
//  TingFiTests
//
//  交叉淡化状态机（批 1）：正常迁移 / 取消 / 重复 tick & commit 幂等 /
//  迟到回调不复活 / pause / seek / 中断迁移。
//

import Testing
@testable import TingFi

struct CrossfadeStateMachineTests {
    @Test("正常迁移：idle → preloading → armed → fading → committed")
    func happyPath() {
        var machine = CrossfadeStateMachine()
        #expect(machine.phase == .idle)

        #expect(machine.handle(.play) == true)
        #expect(machine.phase == .preloading)

        #expect(machine.handle(.ready) == true)
        #expect(machine.phase == .armed)

        #expect(machine.handle(.trigger) == true)
        #expect(machine.phase == .fading)

        #expect(machine.handle(.tick) == false)
        #expect(machine.phase == .fading)

        #expect(machine.handle(.commit) == true)
        #expect(machine.phase == .committed)

        // 下一首
        #expect(machine.handle(.play) == true)
        #expect(machine.phase == .preloading)
    }

    @Test("取消：任意阶段回到 idle")
    func cancel() {
        var machine = CrossfadeStateMachine()
        machine.handle(.play)
        machine.handle(.ready)
        machine.handle(.trigger)
        #expect(machine.phase == .fading)

        #expect(machine.handle(.cancel) == true)
        #expect(machine.phase == .idle)
    }

    @Test("迟到回调不复活：cancel 后 ready/trigger/commit 都被忽略")
    func lateCallbacksDoNotRevive() {
        var machine = CrossfadeStateMachine()
        machine.handle(.play)
        machine.handle(.cancel)

        #expect(machine.handle(.ready) == false)
        #expect(machine.phase == .idle)

        #expect(machine.handle(.trigger) == false)
        #expect(machine.phase == .idle)

        #expect(machine.handle(.commit) == false)
        #expect(machine.phase == .idle)

        #expect(machine.handle(.tick) == false)
        #expect(machine.phase == .idle)
    }

    @Test("重复 tick / commit 幂等")
    func repeatedEventsAreIdempotent() {
        var machine = CrossfadeStateMachine()
        machine.handle(.play)
        machine.handle(.ready)
        machine.handle(.trigger)

        #expect(machine.handle(.tick) == false)
        #expect(machine.handle(.tick) == false)
        #expect(machine.phase == .fading)

        #expect(machine.handle(.commit) == true)
        #expect(machine.handle(.commit) == false)
        #expect(machine.handle(.commit) == false)
        #expect(machine.phase == .committed)
    }

    @Test("重复 ready / trigger 不会跨阶段跳跃")
    func duplicateReadyAndTriggerIgnored() {
        var machine = CrossfadeStateMachine()
        #expect(machine.handle(.ready) == false)
        #expect(machine.phase == .idle)

        machine.handle(.play)
        machine.handle(.ready)
        #expect(machine.handle(.ready) == false)
        #expect(machine.phase == .armed)

        machine.handle(.trigger)
        #expect(machine.handle(.trigger) == false)
        #expect(machine.phase == .fading)
    }

    @Test("pause：fading → armed；armed / preloading 保持")
    func pauseTransition() {
        var machine = CrossfadeStateMachine()
        machine.handle(.play)
        machine.handle(.ready)
        machine.handle(.trigger)

        #expect(machine.handle(.pause) == true)
        #expect(machine.phase == .armed)

        #expect(machine.handle(.pause) == false)
        #expect(machine.phase == .armed)

        var preloading = CrossfadeStateMachine()
        preloading.handle(.play)
        #expect(preloading.handle(.pause) == false)
        #expect(preloading.phase == .preloading)
    }

    @Test("seek：非 idle 一律取消回 idle")
    func seekCancels() {
        var machine = CrossfadeStateMachine()
        machine.handle(.play)
        machine.handle(.ready)
        machine.handle(.trigger)

        #expect(machine.handle(.seek) == true)
        #expect(machine.phase == .idle)

        #expect(machine.handle(.seek) == false)
        #expect(machine.phase == .idle)
    }

    @Test("中断：preloading / fading 都回 idle")
    func interruptionCancels() {
        var preloading = CrossfadeStateMachine()
        preloading.handle(.play)
        #expect(preloading.handle(.interruption) == true)
        #expect(preloading.phase == .idle)

        var fading = CrossfadeStateMachine()
        fading.handle(.play)
        fading.handle(.ready)
        fading.handle(.trigger)
        #expect(fading.handle(.interruption) == true)
        #expect(fading.phase == .idle)
    }

    @Test("trackChange：任意阶段回 idle")
    func trackChangeResets() {
        var machine = CrossfadeStateMachine()
        machine.handle(.play)
        machine.handle(.ready)
        machine.handle(.trigger)
        machine.handle(.commit)

        #expect(machine.handle(.trackChange) == true)
        #expect(machine.phase == .idle)
    }
}
