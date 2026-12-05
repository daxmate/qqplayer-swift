//
//  SyncFileReceiver.swift
//  TingFi
//
//  局域网同步（S2, M2b）接收端：单文件流式 .part 落盘 + 断点续传 + SHA-256 校验。
//
//  语义（v1 定案，见任务包 3.2/3.3）：
//    file_meta（幂等/断点对齐/参数校验 → 初始 ack）：
//      - 目标 {name} 已完整存在且 size+sha 都匹配 → 直接 ack(done)（幂等，不重写）
//      - .part 完整字节对齐到块边界后 == startOffset → 续写（半块残留先 truncate）
//      - 其余状态：startOffset==0 → 删 .part 从头收；startOffset>0 → ack(resumeMismatch)
//      - 参数非法 → ack(protocolError)；totalSize==0 → 直接 done
//      - 传输进行中收到同 fileID 新 meta = 发送端重启（关旧 handle，.part 保留重对齐）
//    file_chunk：offset > 已收完整字节 → ack(protocolError) 中止；offset < 已收（幂等重传）
//      → 不写盘、只补发当前累计 ack；块数据追加 .part
//      （写失败按 ENOSPC 映射 diskFull/ioError）；收齐 → 整文件 SHA-256 →
//      匹配：原子改名去 .part + ack(done)；不匹配：删 .part + ack(checksumMismatch)
//      2026-11-06 提速：每块一条 ack（滑动窗口下会连续来多条），meta 的 ack 带能力协商
//      （maxInFlight / binaryChunks），file_chunk 可走 flags bit1 的原始二进制载荷。
//    file_ack：接收端不收 ack → 静默忽略（有测试锁定）
//    cancel()/会话断连：清理内存状态；.part 保留磁盘（断点数据源，不删）
//
//  块大小**只按 meta 声明值**行事（`Active.chunkSize`；不读 `SyncFileTransfer.chunkSize`
//  常量）——发送端声明多大就按多大校验/对齐/截断，两端才可能各自演进块大小。
//
//  并发：@unchecked Sendable + NSLock。锁内只迁移状态 + 落盘；发 ack / 用户回调
//  一律在锁外执行（内存回环同步投递下对端 ack 会同步重入本对象，持锁发帧必死锁）。
//  会话回调槽位（onApplicationFrame/onClosed）为会话单槽：挂接时链式保留既有
//  handler（先己后彼）；本对象结束用 enabled 开关静默自己，不拆链（避免误伤后挂者）。
//
//  计时诊断（2026-09-18 提速）：本轮实际收完字节的传输记**一行** `SyncTransferMetrics`
//  （字节数 / 块数 / 声明块大小 / 耗时），经 `SyncConnectDiag.log` 落到本端既有诊断
//  通道（iOS：容器 `Documents/sync-diag.log`）。只走完 ack 的幂等/空文件不记（噪声）。
//

import Foundation

/// 诊断：单块处理的分段计时（只在 file_chunk 路径创建；**同一线程顺序读写**，
/// 因为一帧的处理链始终在通道串行队列上：handleInboundFrame → 锁内状态机 → 锁外发 ack）。
final class SyncChunkTimingBox: @unchecked Sendable {
    /// 进入 handleInboundFrame 的时刻（单调时钟秒）
    let entryAt: Double
    /// 本帧 payload 字节数（= 文件字节 + 加密 tag + fileID 前缀；不含 10B 帧头）
    let bytes: Int
    /// 拿到 receiver 锁的时刻（nil = 还没进状态机：坏块 / 协议错误提前返回）
    var lockAt: Double?
    /// 写盘耗时（毫秒）
    var writeMs: Double = 0
    /// 造 ack → 加密 → 入通道的耗时（毫秒）
    var ackEnqueueMs: Double = 0
    /// 本文件已收块序号（1 起；0 = 本次回调没处理到块）
    var index: Int = 0

    init(entryAt: Double, bytes: Int) {
        self.entryAt = entryAt
        self.bytes = bytes
    }

    /// 单行明细（nil = 这次回调没处理块，不该记 chunk 行）。
    func line() -> String? {
        guard index > 0 else { return nil }
        let preMs = SyncTransferTiming.deltaMs(from: entryAt, to: lockAt ?? entryAt)
        return SyncTransferTiming.chunkLine(
            idx: index,
            bytes: bytes,
            preMs: preMs,
            writeMs: writeMs,
            ackEnqueueMs: ackEnqueueMs
        )
    }
}

/// 文件接收端（一个 receiver 常驻一个会话，可顺序服务多轮传输）。
final class SyncFileReceiver: @unchecked Sendable {
    /// 一轮传输的本地结论（每轮恰一次，锁外触发）。
    enum Outcome: Equatable, Sendable {
        /// 文件已就绪（幂等 done / 收齐改名后）；带**传输级身份**供上层按身份认领落位
        case received(ReceivedFile)
        case failed(SyncFileTransferError)
    }

    /// 已就绪文件（URL + 传输级身份：`fileID` / 全文件 SHA-256）。
    /// 接收侧上层（推送被动端 / 拉取控制器）据此按身份认领目标路径——**不得只靠文件名**
    /// （同名不同目录会错位，见 2026-09-12 审计 🔴T1）。
    struct ReceivedFile: Equatable, Sendable {
        /// 传输唯一 ID（= `file_meta.fileID`）
        let fileID: String
        /// 全文件 SHA-256 小写 hex（已校验与磁盘一致）
        let sha256Hex: String
        /// 落盘文件 URL（落地目录内）
        let url: URL
    }

    private let session: SyncPeerSession
    /// 落盘目录（纯逻辑层不碰全局路径；测试注入临时目录）
    let directory: URL
    private let lock = NSLock()

    /// 传输结论回调（锁外触发）。
    var onCompletion: (@Sendable (Outcome) -> Void)?
    /// 每次发出 ack 的钩子（诊断/测试断言用）。
    var onAckSent: (@Sendable (FileAckPayload) -> Void)?

    /// 断点对齐实现注入（**测试用**：覆盖 truncate 失败路径；nil = 真实 FileHandle）。
    var partAlignmentHook: (@Sendable (_ partURL: URL, _ offset: Int64) throws -> Void)?
    /// 能力协商注入（**测试用**：模拟不声明能力的旧对端；nil = 生产默认 `.current`）。
    /// 发送端据此决定「窗口深度」与「二进制块 vs base64 JSON」——两条回退分支都要能真跑。
    var capabilityOverride: SyncFileTransferCapabilities?
    /// 探针落盘目录（默认系统临时目录；测试可注入以断言「不落曲库目录」）。
    var probeDirectory: URL = FileManager.default.temporaryDirectory

    /// 接收端上行 keep-alive（收文件期间每 ~30ms 一个 `.ping`，把手机无线钉在唤醒态）。
    /// 见 `SyncRxKeepalive.swift` 文件头（实测数据 / 帧开销 / 生命周期）。
    private let keepalive: SyncRxKeepalivePacer

    /// 本端声明的能力（注入覆盖优先）：探针分支与 `metaAck` 用**同一个**判据。
    var localCapabilities: SyncFileTransferCapabilities { capabilityOverride ?? .current }

    // MARK: 会话槽位链式挂接

    private var priorAppHandler: (@Sendable (SyncFrame) -> Void)?
    private var priorClosedHandler: (@Sendable (SyncSessionCloseReason) -> Void)?
    private var forwardingEnabled = true

    // MARK: 当前传输（锁保护）

    struct Active {
        let fileID: String
        let name: String
        let totalSize: Int64
        /// 本轮**声明**的块大小（= file_meta.chunkSize；校验/对齐/截断都用它）
        let chunkSize: Int64
        let sha256Hex: String
        let finalURL: URL
        let partURL: URL
        /// 本轮起点（0 = 从头；> 0 = 断点续传；诊断用）
        let startOffset: Int64
        /// 本轮开始时刻（诊断计时基线）
        let startedAt: Date
        var handle: FileHandle?
        /// .part 当前完整字节数（= 下一块期望 offset）
        var received: Int64
        /// 本轮已写盘块数（诊断用）
        var chunksReceived: Int
        /// 本轮 file_chunk 载荷累计字节（诊断用：与字节数对比即知 base64 膨胀）
        var wireBytes: Int
        /// 占用槽位（0 起；并发日志用）
        let slot: Int
        /// 本文件在途期间观察到的并发文件数峰值（计时行的 conc=）
        var concurrencyObserved: Int
        /// 合成探针（T2 测速）：临时目录 + 不计并发槽 + 收齐即删、不发 `.finish`。
        var isProbe = false
    }

    /// 入站块：JSON 载荷带**显式 offset**（可容忍幂等重传）；二进制载荷（flags bit1）
    /// 没有 offset 字段，按「当前已收完整字节」隐式定位（TCP 有序 + 发送端保序）。
    enum InboundChunk {
        case positioned(FileChunkPayload)
        case sequential(fileID: String, data: Data)
    }

    /// 收尾时的进度快照（诊断用；`completePartLocked` 已脱离 Active，故显式携带）。
    struct Progress {
        let startedAt: Date
        let chunks: Int
        let chunkSize: Int64
        let startOffset: Int64
        /// file_chunk 载荷累计字节（诊断；`var` + 默认值 = 既有构造点无需改动）
        var wireBytes: Int = 0
        /// 收尾时的在途文件数（诊断：`conc=`；nil = 不打印）
        var concurrency: Int?
        /// 本文件占用的并发槽位（诊断：`slot=`；nil = 不打印）
        var slot: Int?
    }

    /// 在途传输（按 fileID 分桶；文件级并发下可同时多个）。
    ///
    /// 为什么按 fileID 分桶：每块本来就自带 fileID（JSON 的 `fileID` / 二进制的
    /// `fileIDLen|fileID|data`），同一会话内两条传输可以自然交织 —— 接收端只要给每个
    /// fileID 各留一份 .part handle / 累计字节 / ack 就成立，**不需要动帧格式**。
    var actives: [String: Active] = [:]

    /// 状态机游标：当前正在处理的 fileID（锁内设置）。
    ///
    /// 为什么用游标 + 下面的 `active` 视图：状态机原本是单文件写法（大量
    /// `guard let current = active` / `active = nil`），改成按 fileID 分桶后只把
    /// 「取/放」换成视图，判定与 IO 顺序一行不重排（锁内单线程语义完全不变）。
    private var activeKey = ""

    /// 锁内视图：读写 `actives[activeKey]`。
    var active: Active? {
        get { actives[activeKey] }
        set { actives[activeKey] = newValue }
    }

    /// 并发文件上限（注入；生产默认 4）。应答 file_meta 的 ack 里作为能力声明发给发送端。
    var maxConcurrentFiles: Int = SyncFileTransfer.maxConcurrentFiles

    /// 当前在途文件数（诊断用）。
    var activeFileID: String? {
        lock.lock()
        defer { lock.unlock() }
        return actives.keys.first
    }

    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !actives.isEmpty
    }

    /// 在途文件数（诊断：写进每文件计时行的 conc=）。
    var activeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return actives.count
    }

    /// 在途文件数峰值（诊断：`SYNCDIAG kind=run` 的 concMax / 计时行的 conc=）。
    var concurrencyPeak = 0

    // MARK: init

    /// - Parameter keepalive: 上行 keep-alive pacer；nil = 按会话队列现建（生产唯一用法）。
    ///   测试注入用于断言「哪种入站帧会把 pacer 拉起来」（夹具没有真实串行队列，默认 pacer 不会启动）。
    init(session: SyncPeerSession, directory: URL, keepalive: SyncRxKeepalivePacer? = nil) {
        self.session = session
        self.directory = directory
        // pacer 跟会话串行队列；队列在 start 时才解析（transport 可能晚于本对象就位），
        // 拿不到队列（内存回环 / 测试夹具）⇒ pacer 不启用，行为与改动前一致。
        self.keepalive = keepalive ?? SyncRxKeepalivePacer(
            queueProvider: { [weak session] in session?.transport?.serialQueue },
            sendPing: { [weak session] in try session?.sendPing() }
        )
        attachHandlers()
    }

    deinit {
        keepalive.stop(reason: .done)
    }

    // MARK: 对外 API

    /// 中止**所有**在途传输（无传输则无操作）：清理内存状态，.part 保留（断点数据源）。
    func cancel() {
        finishAllLocked { SyncFileTransferError.cancelled($0) }
    }

    /// 会话断开（链式 onClosed 转发进来）：与 cancel 同语义（.part 保留）。
    private func handleSessionClosed(_ reason: SyncSessionCloseReason) {
        finishAllLocked { SyncFileTransferError.sessionClosed($0) }
    }

    /// 锁内：把每个在途文件按各自的 fileID 收尾（互不影响；.part 全部保留）。
    private func finishAllLocked(_ makeError: (String) -> SyncFileTransferError) {
        runLocked {
            var actions: [Action] = []
            for key in Array(self.actives.keys) {
                self.activeKey = key
                guard let current = self.active else { continue }
                self.active = nil
                self.closeHandle(current)
                if current.isProbe {
                    // 探针中止：删除临时载荷，且**不发 .finish**（不污染曲库/台账/同步结论）。
                    try? FileManager.default.removeItem(at: current.partURL)
                    self.actives[key] = nil
                    continue
                }
                let error = makeError(current.fileID)
                actions.append(.log(self.metrics(current, succeeded: false, error: error)))
                actions.append(.finish(.failed(error)))
            }
            return actions
        }
    }

    // MARK: 帧入口（会话 onApplicationFrame 转发）

    func handleInboundFrame(_ frame: SyncFrame) {
        switch frame.type {
        case .fileMeta:
            guard let meta = try? SyncFilePayloadCodec.decode(FileMetaPayload.self, from: frame.payload) else {
                // meta 解码失败：与 file_chunk 策略对齐——能从原始 JSON 里取出 fileID 就回
                // protocolError 让发送端干净失败（取不到 → 靠发送端 ack 超时兜底，同样不悬挂）
                guard let fileID = Self.extractFileID(from: frame.payload), !fileID.isEmpty else { return }
                abortActive(fileID: fileID, reason: "file_meta 解码失败")
                return
            }
            runLocked { [meta] in
                self.activeKey = meta.fileID
                return self.processMetaLocked(meta)
            }
        case .fileChunk:
            // 上行 keep-alive：任何一块到账都算「对端还在发」→ 刷新空闲计时（无锁路径，
            // 不进状态机；未在收文件时是空操作）。
            keepalive.touch()
            // flags bit1 = 原始二进制载荷（协商后）；否则是 base64 JSON（旧格式，始终兼容）
            if frame.flags.contains(.binaryChunk) {
                guard let decoded = SyncFileChunkCodec.decodeBinary(frame.payload) else {
                    // 连 fileID 都取不到（载荷长度/前缀损坏）→ 只能整体按协议错误中止
                    abortAllCorruptChunk()
                    return
                }
                let timing = SyncChunkTimingBox(entryAt: SyncTransferTiming.now(), bytes: frame.payload.count)
                runLocked(timing) { [decoded] in
                    self.activeKey = decoded.fileID
                    return self.processChunkLocked(.sequential(fileID: decoded.fileID, data: decoded.data),
                                                   wireBytes: frame.payload.count, timing: timing)
                }
                logChunkTiming(timing)
                return
            }
            guard let chunk = try? SyncFilePayloadCodec.decode(FileChunkPayload.self, from: frame.payload) else {
                // 载荷损坏：能从原始 JSON 里取出 fileID 就只中止该文件，否则整体中止
                if let fileID = Self.extractFileID(from: frame.payload), !fileID.isEmpty {
                    abortCorruptChunk(fileID: fileID)
                } else {
                    abortAllCorruptChunk()
                }
                return
            }
            let timing = SyncChunkTimingBox(entryAt: SyncTransferTiming.now(), bytes: frame.payload.count)
            runLocked(timing) { [chunk] in
                self.activeKey = chunk.fileID
                return self.processChunkLocked(.positioned(chunk), wireBytes: frame.payload.count, timing: timing)
            }
            logChunkTiming(timing)
        case .fileAck:
            // 接收端不收 ack：忽略（有测试锁定该行为）
            break
        default:
            // 上行 keep-alive **提前启动**（2026-11-13 真机：只在 file_meta 启动时，空闲 3.5 分钟后
            // 首块 ackWaitFirst 仍有 212–287ms——meta↔ack 那程无线还没热起来）。
            // 信号来源与「为什么不用更早的 manifest 帧」见 `SyncRxKeepalive.startReason(for:)`；
            // 门控：只有这条信号能启动 pacer，仅仅是连着、没有传输的空闲会话永远收不到它。
            // 信号到了却没有 chunk（对端放弃 / 全部已一致 / 会话关闭）→ 500ms idle 自停。
            if let reason = SyncRxKeepalive.startReason(for: frame.type) {
                runLocked { [.keepalive(.start(fileID: "", reason: reason))] }
            }
        }
    }

    /// 传输进行中收到损坏块（JSON / 二进制都可能是）：回 protocolError 让对端干净失败
    /// （避免双方悬挂——发送端在等 ack）。
    private func abortCorruptChunk(fileID: String) {
        runLocked {
            self.activeKey = fileID
            guard let current = self.active else { return [] }
            self.active = nil
            self.closeHandle(current)
            let error = SyncFileTransferError.protocolError(current.fileID, "块解码失败")
            return [.sendAck(self.ack(fileID: current.fileID, receivedBytes: current.received,
                                      error: .protocolError)),
                    .log(self.metrics(current, succeeded: false, error: error)),
                    .finish(.failed(error))]
        }
    }

    /// 载荷损坏且连 fileID 都取不到：会话已不可信 → 按协议错误中止**所有**在途文件。
    private func abortAllCorruptChunk() {
        runLocked {
            var actions: [Action] = []
            for key in Array(self.actives.keys) {
                self.activeKey = key
                guard let current = self.active else { continue }
                self.active = nil
                self.closeHandle(current)
                let error = SyncFileTransferError.protocolError(current.fileID, "块解码失败")
                actions.append(.sendAck(self.ack(fileID: current.fileID, receivedBytes: current.received,
                                                 error: .protocolError)))
                actions.append(.log(self.metrics(current, succeeded: false, error: error)))
                actions.append(.finish(.failed(error)))
            }
            return actions
        }
    }

    /// 解码失败的 meta：从原始 JSON 里尽量取出 fileID（不可信输入，只取字符串），
    /// 取到则回 protocolError 并中止同 fileID 的进行中传输（发送端据此干净失败）。
    private func abortActive(fileID: String, reason: String) {
        runLocked {
            self.activeKey = fileID
            guard let current = self.active else {
                // 没有同名进行中传输：只回 ack（发送端在等 meta 的 ack）
                return [.sendAck(self.ack(fileID: fileID, receivedBytes: 0, error: .protocolError))]
            }
            self.active = nil
            self.closeHandle(current)
            if current.isProbe { try? FileManager.default.removeItem(at: current.partURL) }
            let error = SyncFileTransferError.protocolError(fileID, reason)
            return [.sendAck(self.ack(fileID: fileID, receivedBytes: current.received, error: .protocolError)),
                    .log(self.metrics(current, succeeded: false, error: error)),
                    .finish(.failed(error))]
        }
    }

    /// 从 meta 原始载荷里局部提取 `fileID`（字段类型损坏时严格解码会整体失败）。
    static func extractFileID(from payload: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let fileID = object["fileID"] as? String
        else { return nil }
        return fileID
    }
    func ack(fileID: String, receivedBytes: Int64, done: Bool = false,
             error: FileTransferErrorCode = .none,
             maxInFlight: Int? = nil, binaryChunks: Bool? = nil,
             maxConcurrentFiles: Int? = nil, probeCapable: Bool? = nil) -> FileAckPayload {
        FileAckPayload(fileID: fileID, receivedBytes: receivedBytes, done: done, error: error,
                       maxInFlight: maxInFlight, binaryChunks: binaryChunks,
                       maxConcurrentFiles: maxConcurrentFiles, probeCapable: probeCapable)
    }

    /// 应答 file_meta 的 ack：**唯一的**能力协商点（窗口深度 + 二进制块）。
    /// 旧发送端会把这两个可选字段当未知键忽略 ⇒ 自动回退停等 + base64。
    func metaAck(fileID: String, receivedBytes: Int64) -> FileAckPayload {
        let capabilities = localCapabilities
        // 并发文件数：注入的 override 优先（模拟旧端 → nil ⇒ 对端串行），否则用本端上限
        let declaredConcurrency: Int?
        if let override = capabilityOverride {
            declaredConcurrency = override.maxConcurrentFiles
        } else {
            declaredConcurrency = maxConcurrentFiles
        }
        return ack(fileID: fileID, receivedBytes: receivedBytes,
                   maxInFlight: capabilities.maxInFlight, binaryChunks: capabilities.binaryChunks,
                   maxConcurrentFiles: declaredConcurrency,
                   probeCapable: capabilities.probeCapable)
    }

    // MARK: 计时诊断（锁内取快照）

    /// 进行中传输的计时快照（锁内调用；只读状态）。
    func metrics(_ current: Active, succeeded: Bool,
                 error: SyncFileTransferError?) -> SyncTransferMetrics {
        metricsLocked(fileID: current.fileID, totalSize: current.totalSize,
                      progress: Progress(startedAt: current.startedAt, chunks: current.chunksReceived,
                                         chunkSize: current.chunkSize, startOffset: current.startOffset,
                                         wireBytes: current.wireBytes,
                                         concurrency: max(1, current.concurrencyObserved),
                                         slot: current.slot),
                      succeeded: succeeded, error: error)
    }

    /// 由显式进度构造计时行（收尾路径 Active 已清，故走这条）。
    func metricsLocked(fileID: String, totalSize: Int64, progress: Progress,
                       succeeded: Bool, error: SyncFileTransferError?) -> SyncTransferMetrics {
        SyncTransferMetrics(
            role: .receive,
            fileID: fileID,
            startOffset: progress.startOffset,
            totalSize: totalSize,
            chunkSize: progress.chunkSize,
            chunks: progress.chunks,
            milliseconds: Int(Date().timeIntervalSince(progress.startedAt) * 1000),
            firstChunkWaitMs: nil,
            lastChunkWaitMs: nil,
            succeeded: succeeded,
            errorLine: error.map { "\($0)" },
            wireBytes: progress.wireBytes,
            concurrency: progress.concurrency,
            slot: progress.slot,
            failureDomain: error?.domainToken
        )
    }

    // MARK: 锁 + 效果执行

    enum Action {
        case sendAck(FileAckPayload)
        case log(SyncTransferMetrics)
        case finish(Outcome)
        /// 接收端 keep-alive 的启停（锁外执行；见 `KeepaliveAction`）
        case keepalive(KeepaliveAction)
    }

    /// keep-alive 动作（锁内只收集、锁外执行；pacer 自己另有锁，但「锁内只迁移状态」
    /// 的纪律不破）。停止不在这里：收尾后统一由 `runLocked` 的 `concluded && !isActive`
    /// 判定（并发收多文件时不能因为一个文件收完就停）。
    enum KeepaliveAction {
        /// 开始接收一个文件（幂等：并发多文件沿用同一 pacer）
        /// - reason: 启动来源（`push_announce` = 声明帧提前启动 / `file_meta` = 兜底）
        case start(fileID: String, reason: SyncRxKeepalivePacer.StartReason = .fileMeta)
    }

    /// 锁内跑状态机，锁外执行效果（发 ack / 日志 / 用户回调）。所有路径的 ack 发送都在锁外，
    /// 保证同步回环下对端 ack 重入本对象不死锁。
    private func runLocked(_ timing: SyncChunkTimingBox? = nil, _ body: () -> [Action]) {
        lock.lock()
        let actions = body()
        lock.unlock()
        var concluded = false
        for action in actions {
            switch action {
            case let .keepalive(keepaliveAction):
                switch keepaliveAction {
                case let .start(fileID, reason): keepalive.start(fileID: fileID, reason: reason)
                }
            case let .sendAck(ack):
                // 诊断：造 ack → 编码 / 加密 / 入通道（这一段是「我们自己发得慢」的那部分）。
                let ackStartedAt = SyncTransferTiming.now()
                sendAck(ack)
                timing?.ackEnqueueMs = SyncTransferTiming.deltaMs(from: ackStartedAt, to: SyncTransferTiming.now())
            case let .log(metrics):
                SyncConnectDiag.log(metrics.logLine)
            case let .finish(outcome):
                concluded = true
                onCompletion?(outcome)
            }
        }
        // 收尾要不要停 keep-alive：**等全部在途文件都结束**才停（并发收多文件时其他
        // 文件还在走）；`isActive` 另取一次锁，故必须在锁外判定。
        if concluded, !isActive {
            keepalive.stop(reason: .done)
        }
    }

    /// 诊断：单块分段计时一行（锁外拼串；无块处理 / 窗口外一律不写）。
    private func logChunkTiming(_ timing: SyncChunkTimingBox) {
        guard SyncConnectDiag.isTransferTracing, let line = timing.line() else { return }
        SyncConnectDiag.log(line)
    }

    private func sendAck(_ ack: FileAckPayload) {
        onAckSent?(ack)
        guard let data = try? SyncFilePayloadCodec.encode(ack) else { return }
        try? session.sendApplicationFrame(type: .fileAck, payload: data)
    }

    // MARK: 会话槽位挂接（链式：先己后彼；结束用开关静默，不拆链）

    private func attachHandlers() {
        // ⚠️ `prior` 必须**强捕获**（局部常量），不得写成 `self?.priorAppHandler?`：
        // 本类被释放后弱 self == nil，旧写法既不转发也不报错 → 整条转发链静默断掉
        // （2026-11-12 真机：iPhone 端换装数据同步端后 manifest 帧全部消失）。
        // 只强捕获 prior，不强捕获 self（否则会话闭包 ↔ 本类成环）。
        let priorApp = session.onApplicationFrame
        let priorClosed = session.onClosed
        priorAppHandler = priorApp
        priorClosedHandler = priorClosed
        session.onApplicationFrame = { [weak self] frame in
            if let self {
                if self.forwardingEnabled {
                    self.handleInboundFrame(frame)
                }
            } else {
                AppLog.debug(.sync, "🧩 SyncFileReceiver 包装层已释放，仅转发 type=\(frame.type)")
            }
            priorApp?(frame)
        }
        session.onClosed = { [weak self] reason in
            if let self, self.forwardingEnabled {
                self.handleSessionClosed(reason)
            }
            priorClosed?(reason)
        }
    }
}
