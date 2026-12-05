//
//  SyncMemoryHardeningTests.swift
//  TingFiTests
//
//  2026-12-05 sync-mem 回归防线：
//  - 解码侧：超长 length 前缀必须**在收帧体之前**被拒（不得先把整块 append 进缓冲），
//    残缺帧的缓冲只到声明长度；协议错误 / 显式 release 后缓冲归零。
//  - 会话层：关闭（含帧解码失败触发的关闭）必须释放拼帧缓冲与密钥材料。
//  - 重试：指数退避 + 抖动的精确序列（可注入抖动 = 不依赖系统随机源）。
//
//  只做代码级验证（内存回环会话 + 纯函数），不启动模拟器、不做视觉自检。
//

import Foundation
import Testing

@testable import TingFi

struct SyncMemoryHardeningTests {
    // MARK: - 工具

    /// 手工造帧头（10B）：magic + 大端 length + type + flags（不含帧体）。
    private static func header(
        type: SyncFrameType = .fileChunk,
        flags: UInt8 = 0,
        declaredLength: Int
    ) -> Data {
        var data = Data(SyncFrame.magic)
        data.append(UInt8((declaredLength >> 24) & 0xFF))
        data.append(UInt8((declaredLength >> 16) & 0xFF))
        data.append(UInt8((declaredLength >> 8) & 0xFF))
        data.append(UInt8(declaredLength & 0xFF))
        data.append(type.rawValue)
        data.append(flags)
        return data
    }

    // MARK: - 解码侧硬上限

    @Test("超长 length 前缀：帧头即拒绝，不把 8MB 帧体吞进缓冲")
    func oversizePrefixRejectedBeforePayload() {
        let huge = 0x7FFF_FFFF
        var bytes = Self.header(declaredLength: huge)
        bytes.append(Data(count: 8 * 1024 * 1024)) // 模拟对端猛灌帧体
        var decoder = SyncFrameDecoder()
        #expect(throws: SyncFrameError.payloadTooLarge(huge)) {
            _ = try decoder.feed(bytes)
        }
        // 协议错误 = 流已损坏：缓冲必须已释放（不残留帧头，更不残留帧体）
        #expect(decoder.bufferedCount == 0)
    }

    @Test("残缺帧：缓冲只到声明长度，不随喂入次数增长")
    func partialFrameStaysAtDeclaredLength() throws {
        let frame = SyncFrame(type: .fileChunk, payload: Data(repeating: 7, count: 1024))
        let bytes = try frame.encode()
        var decoder = SyncFrameDecoder()

        // 只给帧头 → 缓冲 10B，等帧体
        #expect(try decoder.feed(Data(bytes.prefix(SyncFrame.headerLength))).isEmpty)
        #expect(decoder.bufferedCount == SyncFrame.headerLength)

        // 先给 512B 帧体 → 缓冲 10 + 512
        let half = Data(bytes.dropFirst(SyncFrame.headerLength).prefix(512))
        #expect(try decoder.feed(half).isEmpty)
        #expect(decoder.bufferedCount == SyncFrame.headerLength + 512)

        // 补完 → 解出一帧、缓冲归零
        let rest = Data(bytes.dropFirst(SyncFrame.headerLength + 512))
        #expect(try decoder.feed(rest) == [frame])
        #expect(decoder.bufferedCount == 0)
    }

    @Test("声明长度内的尾块一次喂入仍只解一帧、缓冲归零")
    func exactFrameFeedLeavesNoResidue() throws {
        let frame = SyncFrame(type: .ping, payload: Data(count: 4096))
        let bytes = try frame.encode()
        var decoder = SyncFrameDecoder()
        #expect(try decoder.feed(bytes) == [frame])
        #expect(decoder.bufferedCount == 0)
    }

    @Test("release() 幂等：重复调用缓冲恒为 0，之后仍可正常收帧")
    func releaseClearsBufferIdempotently() throws {
        var decoder = SyncFrameDecoder()
        let frame = SyncFrame(type: .ping, payload: Data(count: 100))
        let bytes = try frame.encode()
        _ = try decoder.feed(Data(bytes.prefix(SyncFrame.headerLength + 10)))
        #expect(decoder.bufferedCount > 0)

        decoder.release()
        #expect(decoder.bufferedCount == 0)
        decoder.release()
        #expect(decoder.bufferedCount == 0)

        #expect(try decoder.feed(bytes) == [frame])
        #expect(decoder.bufferedCount == 0)
    }

    // MARK: - 会话层：失败即释放

    @Test("会话关闭 → 入站拼帧缓冲归零")
    func sessionReleasesDecoderOnClose() {
        let fixture = SessionFixture.pairedHandshake()
        // 声明 1MB 却只给 100B：残缺帧滞留在拼帧缓冲里
        var bytes = Self.header(declaredLength: 1 << 20)
        bytes.append(Data(count: 100))
        fixture.hostSession.handleInboundData(bytes)
        #expect(fixture.hostSession.inboundBufferedBytes == SyncFrame.headerLength + 100)

        fixture.hostSession.cancel()
        #expect(fixture.hostSession.inboundBufferedBytes == 0)
    }

    @Test("帧解码失败 → 会话关闭且缓冲归零（坏流不挂在会话上）")
    func sessionReleasesDecoderOnProtocolError() {
        let fixture = SessionFixture.pairedHandshake()
        var bytes = Self.header(declaredLength: 0x7FFF_FFFF)
        bytes.append(Data(count: 1024))
        fixture.hostSession.handleInboundData(bytes)

        #expect(fixture.hostSession.phaseValue == .closed)
        #expect(fixture.hostSession.inboundBufferedBytes == 0)
    }

    @Test("关闭后入站数据被忽略（缓冲不再增长）")
    func closedSessionIgnoresInboundData() {
        let fixture = SessionFixture.pairedHandshake()
        fixture.clientSession.cancel()
        var bytes = Self.header(declaredLength: 64)
        bytes.append(Data(count: 10))
        fixture.clientSession.handleInboundData(bytes)
        #expect(fixture.clientSession.inboundBufferedBytes == 0)
    }
}

// MARK: - 退避

struct SyncRetryBackoffTests {
    @Test("无抖动序列：1 / 2 / 4 / 8 / 16 / 32 / 60 / 60（封顶 60s）")
    func deterministicSequence() {
        let backoff = SyncRetryBackoff(jitterRatio: 0)
        let delays = (1 ... 8).map { backoff.delay(afterAttempt: $0, jitterUnit: 0.5) }
        #expect(delays == [1, 2, 4, 8, 16, 32, 60, 60])
    }

    @Test("抖动有界：±20%，且封顶不超过 60s")
    func jitterBounds() {
        let backoff = SyncRetryBackoff(jitterRatio: 0.2)
        let low = backoff.delay(afterAttempt: 1, jitterUnit: 0) ?? -1
        let high = backoff.delay(afterAttempt: 1, jitterUnit: 1) ?? -1
        #expect(abs(low - 0.8) < 1e-9)
        #expect(abs(high - 1.2) < 1e-9)
        #expect((backoff.delay(afterAttempt: 20, jitterUnit: 1) ?? 0) <= 60)
        #expect((backoff.delay(afterAttempt: 20, jitterUnit: 1) ?? 0) > 0)
    }

    @Test("非法 attempt → nil（调用方按次数用尽处理）")
    func invalidAttemptReturnsNil() {
        let backoff = SyncRetryBackoff.standard
        #expect(backoff.delay(afterAttempt: 0, jitterUnit: 0.5) == nil)
        #expect(backoff.delay(afterAttempt: -3, jitterUnit: 0.5) == nil)
    }

    @Test("编排的清单重发用的就是标准退避（1 / 2 / 4 / 8）")
    func coordinatorUsesStandardBackoff() {
        let backoff = SyncCollectionSyncCoordinator.manifestResendBackoff
        let seq = (1 ... 4).map { backoff.delay(afterAttempt: $0, jitterUnit: 0.5) }
        #expect(seq == [1, 2, 4, 8])
    }
}
