//
//  SyncPeerSession.swift
//  TingFi
//
//  局域网同步（S2, M2a）单连接会话状态机核心。
//
//  状态机总览（处理逻辑见 SyncPeerSession+Frames.swift）：
//    idle → waitingForPeerHello →（已配对）ready
//                          ↘（未配对 Host）waitingForPairRequest
//                             → waitingForPairApproval →（批准）ready
//    client 侧：waitingForPairResponse →（approved）ready
//    任何状态 → closed(原因)
//
//  本文件职责：会话生命周期入口（transport 事件/发送 API/配对决定）、
//  加密发帧、超时调度、效果队列执行。收帧分发与各阶段处理器在
//  SyncPeerSession+Frames.swift（extension）；支撑类型见 SyncSessionModels.swift。
//
//  并发：@unchecked Sendable + NSLock（照现有 Services 并发风格）。网络回调线程入
//  handleInboundData/handleTransportClosed；所有用户回调一律在锁外的 flush 阶段执行
//  ——NSLock 不可重入，回调里再进会话 API 不会死锁。纯逻辑测试走内存回环（不经 NWConnection）。
//

import CryptoKit
import Foundation

/// 单连接会话状态机（见文件头注释与 SyncPeerSession+Frames.swift）。
final class SyncPeerSession: @unchecked Sendable {
    /// 本端角色（host = 服务方；client = 发起方）
    let role: PeerRole
    /// 本端长期身份（Ed25519 + Device ID）
    let localIdentity: SyncIdentity
    /// 对端信任表（pinning 查询 + 配对落库）
    let trustStore: any SyncTrustStore
    /// 主机侧 QR nonce 池（client 角色为 nil）
    let pairingNonces: SyncPairingNonceRegistry?

    /// 底层通道（弱引用：channel 持有 session，session 不反向持有）
    weak var transport: (any SyncPeerTransport)?
    // ⚠️ 下面四个回调一律 `@Sendable`（2026-09-20 全家族收口）：本类在**会话/网络队列**
    // （非主线程）同步调用它们；类型不标 `@Sendable` 时，`@MainActor` 上下文里写的闭包会继承
    // 主线程隔离 → 闭包体内首次隔离访问即 SIGTRAP（真机闪退）。漏标一处 = 该回调一触发就崩。
    /// 阶段变化回调（含 .closed；在状态迁移线程同步触发，UI 层自行跳主线程）
    var onStateChange: (@Sendable (SyncSessionPhase) -> Void)?
    /// 关闭回调（仅一次，携带原因）
    var onClosed: (@Sendable (SyncSessionCloseReason) -> Void)? {
        didSet { closedSlotGeneration &+= 1 }
    }

    /// ready 后业务帧回调（file_meta/file_chunk/file_ack，payload 已解密；M2b 接入点。nil = 忽略）
    var onApplicationFrame: (@Sendable (SyncFrame) -> Void)? {
        didSet { applicationFrameSlotGeneration &+= 1 }
    }

    /// 槽位「代次」：每给槽位赋一次值 +1（读槽位不计数）。
    ///
    /// 用途（2026-11-12 帧链修复）：包装层停用/拆除时要判断「槽位里是否仍是**我**装的那一层」。
    /// 只有代次相等才敢把槽位还原成 `prior`——否则会把**后装**的包装层 / 分发链整层摘掉，
    /// 那比不还更糟。闭包无法比较身份，故用赋值次数当代次。
    private(set) var applicationFrameSlotGeneration: UInt64 = 0
    private(set) var closedSlotGeneration: UInt64 = 0
    /// Host 侧待批准配对回调（验签后触发；UI 弹窗后调 approvePairing/rejectPairing）
    var pairApprovalHandler: (@Sendable (SyncPeerSession, PendingPairRequest) -> Void)?

    // 会话握手配置（extension 文件（Frames）与本文件读取 clientDisplayName：
    // 两端发 hello / client 发 PairRequest 携带本机展示名，故 internal）
    let config: SyncSessionConfiguration
    private let lock = NSLock()
    private var frameDecoder = SyncFrameDecoder()

    // 状态/握手内部态（锁保护；帧处理器在 extension 文件直接读写）
    /// 诊断：本次入站回调内所有帧的解密耗时合计（毫秒；handleInboundData 每次清零，
    /// processReadyFrameLocked 累加——同一把锁内，单线程）。
    var inboundDecryptMs: Double = 0
    var phaseValue: SyncSessionPhase = .idle
    var closeReasonValue: SyncSessionCloseReason = .userCancelled
    var myEphemeralPrivateKey: Curve25519.KeyAgreement.PrivateKey?
    var peerHelloValue: SyncHello?

    /// 对端在 hello 里声明的探针能力（nil / 旧端 / 未声明 → false）。
    /// 发送端据此在**发第一个帧之前**决定要不要发探针（旧端会在曲库落 .part）。
    var peerProbeCapable: Bool { peerHelloValue?.probeCapable == true }

    /// 诊断/测试：入站拼帧缓冲当前持有的字节数（会话关闭 / 帧解码失败后必须归零）。
    var inboundBufferedBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return frameDecoder.bufferedCount
    }

    /// 链路事实（INV-37）：转发底层通道的实测值（取不到 = 全未知）。
    var linkFacts: SyncDiagLinkFacts { transport?.linkFacts ?? .unknown }
    var pendingPairRequest: PairRequest?
    var expectedPeerID: String?
    var pairingCandidate: SyncPairingCandidate?
    var sendCipher: SyncCipher?
    var receiveCipher: SyncCipher?
    private var deadlineItem: (any SyncScheduledDeadline)?

    /// 超时调度入口（唯一入口；测试注入手动调度器 = 显式触发，不等真实定时器）
    private let deadlineScheduler: any SyncDeadlineScheduling

    /// 观测：一次连接尝试的诊断记录（纯观测；不影响任何判定/时序）。
    /// 由发起方（`SyncBrowser` 出站 / `SyncListener` 入站）创建并注入；
    /// nil = 该调用方未接入观测（行为与接入前完全一致）。
    let diag: SyncDiagAttempt?

    // MARK: init / 公开查询

    init(
        role: PeerRole,
        localIdentity: SyncIdentity,
        trustStore: any SyncTrustStore,
        config: SyncSessionConfiguration = SyncSessionConfiguration(),
        pairingNonces: SyncPairingNonceRegistry? = nil,
        transport: (any SyncPeerTransport)? = nil,
        deadlineScheduler: any SyncDeadlineScheduling = DispatchSyncDeadlineScheduler.shared,
        diag: SyncDiagAttempt? = nil
    ) {
        self.role = role
        self.localIdentity = localIdentity
        self.trustStore = trustStore
        self.config = config
        self.pairingNonces = pairingNonces
        self.transport = transport
        self.deadlineScheduler = deadlineScheduler
        self.diag = diag
    }

    var phase: SyncSessionPhase {
        lock.lock()
        defer { lock.unlock() }
        return phaseValue
    }

    var closeReason: SyncSessionCloseReason {
        lock.lock()
        defer { lock.unlock() }
        return closeReasonValue
    }

    /// 已配对/密钥就绪。
    var isReady: Bool { phase == .ready }

    // MARK: client 配对预期注入（transport ready 前调用）

    /// client：声明期望的对端（已配对主机 ID / 扫码候选）。二者可同时给，
    /// hello.peerDeviceID 取 expectedPeerDeviceID > candidate.deviceID > 空串。
    func setPairingExpectations(
        expectedPeerDeviceID: String?,
        candidate: SyncPairingCandidate?
    ) {
        lock.lock()
        expectedPeerID = expectedPeerDeviceID
        pairingCandidate = candidate
        lock.unlock()
    }

    // MARK: 传输事件入口（channel 调用）

    /// 连接就绪：发起/等待握手。
    func handleTransportReady() {
        lock.lock()
        var effects: [Effect] = []
        guard phaseValue == .idle else {
            lock.unlock()
            flush(effects)
            return
        }
        phaseValue = .waitingForPeerHello
        // 观测：拨号结束（连接 ready）、握手开始。不改任何时序/判定。
        diag?.end(.dial)
        diag?.begin(.handshake)
        effects.append(.notifyState(phaseValue))
        do {
            switch role {
            case .host:
                scheduleDeadlineLocked()
            case .client:
                let ephemeral = Curve25519.KeyAgreement.PrivateKey()
                myEphemeralPrivateKey = ephemeral
                let peerBinding = expectedPeerID ?? pairingCandidate?.deviceID ?? ""
                let hello = try SyncHandshake.makeHello(
                    role: SyncHello.roleClient,
                    identity: localIdentity,
                    peerDeviceID: peerBinding,
                    ephemeralPublicKeyRaw: ephemeral.publicKey.rawRepresentation,
                    name: config.clientDisplayName,
                    probeCapable: SyncFileTransferCapabilities.current.probeCapable
                )
                effects.append(.send(try encodedHandshakeFrame(hello)))
                scheduleDeadlineLocked()
            }
        } catch {
            effects.append(contentsOf: closeEffectsLocked(.handshakeFailed(mapError(error))))
        }
        lock.unlock()
        flush(effects)
    }

    /// 通道收到原始字节（任意分块；内部拼帧后按阶段分发）。
    func handleInboundData(_ data: Data) {
        lock.lock()
        var effects: [Effect] = []
        // 诊断（分段计时）：锁内只算数，出锁后再拼串落盘（不在锁内做字符串/IO）。
        var timing: SyncInboundTiming?
        defer {
            lock.unlock()
            if let timing { timing.emitLine() }
            flush(effects)
        }
        guard phaseValue != .closed, phaseValue != .idle else { return }
        // 传输层单次交付不应超过一帧（生产 receive 上限 256KB）。超过 = 上游异常
        // （错误的分块策略 / 别的传输实现），直接按协议错误终结：绝不让它进拼帧缓冲。
        guard data.count <= SyncFrameDecoder.maxFrameSize else {
            effects.append(contentsOf: closeEffectsLocked(
                .protocolViolation("入站块过大：\(data.count) 字节")
            ))
            return
        }
        let frames: [SyncFrame]
        let parseStartedAt = SyncTransferTiming.now()
        inboundDecryptMs = 0
        do {
            frames = try frameDecoder.feed(data)
        } catch {
            effects.append(contentsOf: closeEffectsLocked(.protocolViolation("帧解码失败：\(error)")))
            return
        }
        let parseMs = SyncTransferTiming.deltaMs(from: parseStartedAt, to: SyncTransferTiming.now())
        for frame in frames {
            guard phaseValue != .closed else { break }
            effects.append(contentsOf: processFrameLocked(frame))
        }
        timing = SyncInboundTiming(frames: frames.count, bytes: data.count,
                                   parseMs: parseMs, decryptMs: inboundDecryptMs)
    }

    /// 通道断开（EOF/失败/cancel）。会话已关闭时幂等忽略；
    /// 否则视为远端异常断开。
    func handleTransportClosed() {
        lock.lock()
        var effects: [Effect] = []
        if phaseValue != .closed {
            effects.append(contentsOf: closeEffectsLocked(.remoteClosed))
        }
        lock.unlock()
        flush(effects)
    }

    /// 通道进入不可用（`NWConnection` `.waiting`，如断网 / 对端离线）但未显式关闭。
    /// 仅当会话**已 ready**（曾连上、现失活）才按远端断开收尾——这是「僵尸绿点」的
    /// 修复点；连接建立前的瞬时 `.waiting` 不动（交既有超时 / 失败路径），避免误伤
    /// 正在建立中的握手。
    func handleTransportInactive() {
        lock.lock()
        var effects: [Effect] = []
        if phaseValue == .ready {
            effects.append(contentsOf: closeEffectsLocked(.remoteClosed))
        }
        lock.unlock()
        flush(effects)
    }

    /// 本端主动关闭（UI 取消/清理）。
    func cancel(reason: SyncSessionCloseReason = .userCancelled) {
        lock.lock()
        let effects: [Effect] = phaseValue == .closed ? [] : closeEffectsLocked(reason)
        lock.unlock()
        flush(effects)
    }

    // MARK: ready 后发送

    /// 发送业务帧（file_meta/file_chunk/file_ack + change_log_pull/change_log_push
    /// + manifest_request/manifest_response + sync_fetch_request/sync_fetch_result
    /// + library_push_announce + peer_library_request/peer_library_response；加密）。
    /// 未 ready / 类型非法抛错。
    /// ⚠️ 新增业务帧必须同时登记此处（漏登记 → 运行期 invalidType，编译不报错）。
    /// - Parameter extraFlags: 额外帧 flags（如 `.binaryChunk`；加密位由本方法自置）。
    func sendApplicationFrame(type: SyncFrameType, payload: Data,
                              extraFlags: SyncFrameFlags = []) throws {
        guard [
            .fileMeta, .fileChunk, .fileAck, .changeLogPull, .changeLogPush,
            .manifestRequest, .manifestResponse, .syncFetchRequest, .syncFetchResult,
            .libraryPushAnnounce, .peerLibraryRequest, .peerLibraryResponse,
        ].contains(type) else {
            throw SyncFrameError.invalidType(type.rawValue)
        }
        // 诊断：文件帧在本端发出 → 刷新「传输活跃窗口」（逐帧 tx 明细只在窗口内落盘）。
        if type == .fileMeta || type == .fileChunk || type == .fileAck {
            SyncConnectDiag.touchTransferTrace()
        }
        try sendEncryptedFrame(type: type, payload: payload, extraFlags: extraFlags)
    }

    /// 发送 ping（v1 无心跳语义，仅协议占位）。未 ready 抛错。
    func sendPing() throws {
        try sendEncryptedFrame(type: .ping, payload: Data())
    }

    /// 发送 bye 并优雅关闭。
    func sendBye() throws {
        try sendEncryptedFrame(type: .bye, payload: Data())
        cancel(reason: .userCancelled)
    }

    // MARK: 配对决定（Host 侧 UI 调用）

    /// 批准待批准配对：落 client 信任记录 → 回 approved → 派生密钥进 ready。
    func approvePairing(displayName: String?) {
        lock.lock()
        var effects: [Effect] = []
        defer {
            lock.unlock()
            flush(effects)
        }
        guard phaseValue == .waitingForPairApproval, let request = pendingPairRequest else { return }
        let name = displayName.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
            ?? DeviceID.formatted(request.clientDeviceID)
        let device = PeerDevice(
            peerID: request.clientDeviceID,
            peerPublicKey: request.clientPublicKey,
            displayName: name,
            role: .client,
            pairedAt: nowEpoch(),
            lastSeenAt: nowEpoch(),
            notes: nil
        )
        do {
            try trustStore.savePeer(device)
        } catch {
            effects.append(.send(encodedPairResponse(approved: false, reason: "信任表写入失败")))
            effects.append(contentsOf: closeEffectsLocked(.storageError("\(error)")))
            return
        }
        effects.append(.send(encodedPairResponse(approved: true, reason: nil)))
        applyReadyTransitionLocked(effects: &effects)
    }

    /// 拒绝待批准配对。
    func rejectPairing(reason: String?) {
        lock.lock()
        var effects: [Effect] = []
        defer {
            lock.unlock()
            flush(effects)
        }
        guard phaseValue == .waitingForPairApproval else { return }
        effects.append(.send(encodedPairResponse(approved: false, reason: reason)))
        effects.append(contentsOf: closeEffectsLocked(.pairingRejected(reason)))
    }

    // MARK: 观测映射（纯函数，不参与任何判定）

    /// 关闭时所在阶段 → 失败归因阶段；`nil` = 该阶段不算连接尝试失败。
    static func diagStage(for phase: SyncSessionPhase) -> SyncDiagStage? {
        switch phase {
        case .idle: return .dial
        case .waitingForPeerHello: return .handshake
        case .waitingForPairRequest, .waitingForPairApproval, .waitingForPairResponse: return .negotiate
        case .ready, .closed: return nil
        }
    }

    /// 关闭原因的稳定错误码（domain=session；只增不改，便于跨版本聚合）。
    static func diagCloseCode(_ reason: SyncSessionCloseReason) -> Int {
        switch reason {
        case .userCancelled: return 1
        case .remoteClosed: return 2
        case .receivedBye: return 3
        case .handshakeTimeout: return 4
        case .handshakeFailed: return 5
        case .peerUntrusted: return 6
        case .pairingRejected: return 7
        case .storageError: return 8
        case .protocolViolation: return 9
        case .transportError: return 10
        }
    }

    // MARK: 内部辅助（锁内调用；extension 帧处理器共用）

    /// 置 closed 并返回效果（[状态通知, 关闭]；锁内调用）。
    func closeEffectsLocked(_ reason: SyncSessionCloseReason) -> [Effect] {
        guard phaseValue != .closed else { return [] }
        // 观测：就绪前关闭 = 本次连接尝试失败，按**关闭时所在阶段**归因并落一行汇总。
        // 就绪后关闭不属于连接尝试的失败（连接已成立），这里不记录。
        var extraEffects: [Effect] = []
        if let diag, phaseValue != .ready, let stage = Self.diagStage(for: phaseValue) {
            diag.fail(stage, domain: "session", code: Self.diagCloseCode(reason))
            // 落盘排到锁外（见 `flush`）：避免在会话临界区里做文件 IO。
            if let line = diag.finishLine() {
                extraEffects.append(.diagLine(line))
            }
        }
        phaseValue = .closed
        closeReasonValue = reason
        cancelDeadlineLocked()
        // 失败即释放（2026-12-05 sync-mem）：拼帧缓冲显式置空。
        // 关闭后的会话不再可能收帧，却可能被分发链 / 连接池继续持有——不显式释放就会把
        // 残缺帧的缓冲（最大一帧 16MB，1MB 分块下通常是若干块）一直挂住。
        // 注意：peerHelloValue 等握手事实**不清**——关闭回调（SyncHostCenter）还要读对端
        // Device ID 做台账/拆线判定，清了会改观测与接线行为。
        frameDecoder.release()
        return extraEffects + [.notifyState(phaseValue), .close(reason)]
    }

    /// 就绪后加密发送一帧（AAD = 帧头；锁内组装，锁外发送）。
    private func sendEncryptedFrame(type: SyncFrameType, payload: Data,
                                    extraFlags: SyncFrameFlags = []) throws {
        lock.lock()
        var effects: [Effect] = []
        defer {
            lock.unlock()
            flush(effects)
        }
        guard phaseValue == .ready else {
            throw SyncFrameError.invalidType(type.rawValue)
        }
        effects.append(.send(try sealEncryptedFrameLocked(type: type, plaintext: payload,
                                                          extraFlags: extraFlags)))
    }

    /// 锁内加密组帧（ready 后；nonce 计数递增）。combined = nonce(12)+ct+tag(16)，
    /// 故加密后 payload 长度 = plaintext + 28，帧头可在加密前确定（AAD 一致）。
    private func sealEncryptedFrameLocked(type: SyncFrameType, plaintext: Data,
                                          extraFlags: SyncFrameFlags = []) throws -> Data {
        guard var cipher = sendCipher else {
            throw SyncHandshakeError.invalidMessage("会话密钥未就绪")
        }
        let payloadCount = plaintext.count + 28
        let flags = SyncFrameFlags.encrypted.union(extraFlags)
        let header = Self.headerBytes(type: type, flags: flags, payloadCount: payloadCount)
        let sealed = try cipher.seal(plaintext: plaintext, aad: header)
        sendCipher = cipher
        var out = Data(capacity: header.count + sealed.count)
        out.append(header)
        out.append(sealed)
        return out
    }

    // MARK: 超时

    /// 重挂握手超时（走注入的调度入口；手在批准阶段不调用，见 `phaseNeedsHandshakeDeadline`）。
    func scheduleDeadlineLocked() {
        cancelDeadlineLocked()
        deadlineItem = deadlineScheduler.schedule(after: config.handshakeTimeout) { [weak self] in
            self?.handleDeadline()
        }
    }

    func cancelDeadlineLocked() {
        deadlineItem?.cancel()
        deadlineItem = nil
    }

    private func handleDeadline() {
        lock.lock()
        var effects: [Effect] = []
        if Self.phaseNeedsHandshakeDeadline(phaseValue) {
            effects.append(contentsOf: closeEffectsLocked(.handshakeTimeout))
        }
        lock.unlock()
        flush(effects)
    }

    /// 进入 `ready` 之前的等待阶段（需要超时兜底的）：
    /// - `waitingForPeerHello` / `waitingForPairRequest`：等对端 hello / pair_request
    /// - `waitingForPairResponse` **故意不含**（2026-09-13 恢复）：该阶段等的是
    ///   **主机侧用户在批准卡上做决定**（人工节奏），不是对端技术故障——给它加
    ///   握手超时会让人慢一点批准就静默失败（与主机侧 `.waitingForPairApproval`
    ///   同一口径：人工决定不受超时约束）。
    /// - `waitingForPairApproval` **故意不含**：等用户在弹窗上决定，不受超时约束
    static func phaseNeedsHandshakeDeadline(_ phase: SyncSessionPhase) -> Bool {
        switch phase {
        case .waitingForPeerHello, .waitingForPairRequest:
            return true
        default:
            return false
        }
    }

    // MARK: 效果执行（锁外）

    private func flush(_ effects: [Effect]) {
        for effect in effects {
            switch effect {
            case let .send(data):
                guard !data.isEmpty else { continue }
                transport?.sendFrameBytes(data)
            case let .notifyState(phase):
                onStateChange?(phase)
            case let .close(reason):
                onClosed?(reason)
                transport?.closeTransport()
            case let .notifyApproval(pending):
                pairApprovalHandler?(self, pending)
            case let .diagLine(line):
                // 观测：结构化汇总行（已渲染；这里只落盘）。
                AppLog.info(.sync, line)
            case let .notifyAppFrame(frame):
                // 观测（2026-11-12 真机 bug）：帧已到会话层却没有接收者 = 无人处理，对端只会看到超时。
                // 此前这里是**静默**丢弃，两端日志都查不到痕迹（iPhone 端零记录 / Mac 端 20s 超时）。
                // 只补日志，不改判定：槽位 nil 仍按原语义丢弃。
                if let handler = onApplicationFrame {
                    handler(frame)
                } else {
                    AppLog.warn(.sync, "🧩 帧被丢弃 type=\(frame.type) slotNil=true")
                }
            }
        }
        // 握手超时兜底（2026-09-12 审计 🟡T4）：进入 ready 之前的等待阶段必须始终挂着超时——
        // 阶段迁移在 Frames 扩展里各自 cancel/arm，这里是**唯一收口**：漏挂的补上
        // （人工批准阶段除外，见 `phaseNeedsHandshakeDeadline`）。
        lock.lock()
        if deadlineItem == nil, Self.phaseNeedsHandshakeDeadline(phaseValue) {
            scheduleDeadlineLocked()
        }
        lock.unlock()
    }
}
