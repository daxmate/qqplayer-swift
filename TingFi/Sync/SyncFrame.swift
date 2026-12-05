//
//  SyncFrame.swift
//  TingFi
//
//  局域网同步（S2, M2a）帧协议编解码——纯函数、无 IO、全面单测。
//
//  线上格式（与 docs/lan-sync-design.md §5 对齐，头部恒明文）：
//    magic(4B "QQP1") | length(4B big-endian = payload 字节数)
//    | type(1B) | flags(1B) | payload(N)
//  - flags bit0(0x01) = encrypted：握手/配对帧（type 0/1/2）在会话密钥建立前
//    以明文帧发送；建立后业务帧（type ≥ 3）一律置位并加密 payload。
//  - payload 加密采用 ChaCha20-Poly1305，AAD = 完整 10B 帧头（见 SyncCrypto）。
//  - 最大帧 16MB（解码越界保护 + 编码拒绝），防止恶意 length 前缀撑爆内存。
//
//  类型表（v1）：0=handshake 1=pair_request 2=pair_response 3=ping
//   4=file_meta 5=file_chunk 6=file_ack 7=bye（4-6 由 M2b 文件传输使用，
//   M2a 会话层只转发给 onApplicationFrame 回调）。
//  类型表（v2，M4-1 增量追加）：8=change_log_pull 9=change_log_push（播放数据
//  同步增量拉取/推送；payload 为 JSON，会话层解密后同样经 onApplicationFrame
//  转发，由 SyncChangeLogPeer 解码并接 LWW 对账，见 SyncChangeLogPeer.swift）。
//  类型表（v3，M3-3a 增量追加）：10=manifest_request 11=manifest_response（文件
//  同步 manifest 拉取/应答；payload 为 JSON，会话层解密后经 onApplicationFrame
//  转发，由 SyncManifestPeer 解码，见 SyncManifestPeer.swift）。
//  类型表（v4，M3-3b 增量追加）：12=sync_fetch_request 13=sync_fetch_result（文件
//  同步「按路径拉取」请求/结果；payload 为 JSON，会话层解密后同样经
//  onApplicationFrame 转发，Host 侧由 SyncLibraryFetchResponder 应答、发起侧（Mac）由
//  SyncLibraryPullController 消费，见 SyncLibrarySyncModels.swift）。
//  类型表（v5，T9 增量追加）：15=peer_library_request 16=peer_library_response（对端
//  **内容清单**：歌单列表 / 曲目列表 + 摘要；payload 为 JSON，会话层解密后经
//  onApplicationFrame 转发，被动端由 SyncPeerLibraryResponder 应答、Mac 侧由
//  SyncPeerLibraryClient 消费，见 SyncPeerLibraryModels.swift）。

import Foundation

/// 帧协议错误。
enum SyncFrameError: Error, Equatable, Sendable {
    /// 前 4B 不是 "QQP1"
    case invalidMagic
    /// 数据不足 10B 帧头
    case truncatedHeader
    /// payload 未收全（length 前缀声明了 N 字节）
    case truncatedPayload(declared: Int, available: Int)
    /// 声明的 payload 超过 16MB 上限
    case payloadTooLarge(Int)
    /// type 不在 SyncFrameType 枚举内
    case invalidType(UInt8)
    /// 待编码 payload 超过 16MB 上限
    case encodePayloadTooLarge(Int)
}

/// 帧类型（线上 1B 值，见文件头注释）。
enum SyncFrameType: UInt8, Equatable, Sendable, CaseIterable {
    case handshake = 0
    case pairRequest = 1
    case pairResponse = 2
    case ping = 3
    case fileMeta = 4
    case fileChunk = 5
    case fileAck = 6
    case bye = 7
    case changeLogPull = 8
    case changeLogPush = 9
    case manifestRequest = 10
    case manifestResponse = 11
    case syncFetchRequest = 12
    case syncFetchResult = 13
    /// R1b-1（2026-09-11）Mac 推送声明：Mac → 设备，声明即将推送的文件与目标相对路径。
    /// 载荷 `SyncLibraryPushAnnounce`（Sync/SyncLibraryPushModels.swift）。10-13 保持不动，新增从 14 起。
    case libraryPushAnnounce = 14
    /// T9（2026-09-12）对端内容清单请求：请求对端的歌单列表 / 曲目列表（+ 摘要）。
    /// 载荷 `SyncPeerLibraryRequestPayload`（Sync/SyncPeerLibraryModels.swift）。10-14 保持不动。
    case peerLibraryRequest = 15
    /// T9（2026-09-12）对端内容清单响应：一页条目 + 曲库摘要（恒返回）。
    /// 载荷 `SyncPeerLibraryResponsePayload`（Sync/SyncPeerLibraryModels.swift）。
    case peerLibraryResponse = 16
}

/// 帧 flags（bit0 = encrypted，bit1 = 二进制块载荷）。
struct SyncFrameFlags: OptionSet, Equatable, Sendable {
    let rawValue: UInt8

    /// payload 已用会话密钥加密
    static let encrypted = SyncFrameFlags(rawValue: 0x01)

    /// file_chunk 的 payload 是**原始二进制**块（`fileIDLen|fileID|data`），不是 base64 JSON。
    ///
    /// 只在双方协商后置位（接收端在 file_ack 里声明 `binaryChunks`）：旧解码器会把这种
    /// payload 当 JSON 解码失败，故不能无条件发。加解密与 AAD 不受影响——帧头 flags
    /// 本身进 AAD，收端按线上 flags 重组，天然一致。
    static let binaryChunk = SyncFrameFlags(rawValue: 0x02)
}

/// 一帧（值类型，编解码纯函数）。
struct SyncFrame: Equatable, Sendable {
    /// 帧 magic（"QQP1"，ASCII 4B）
    static let magic = Data("QQP1".utf8)
    /// 帧头长度（magic 4 + length 4 + type 1 + flags 1）
    static let headerLength = 10
    /// payload 上限 16MB（解码越界保护 / 编码拒绝共用）
    static let maxPayloadSize = 16 * 1024 * 1024

    let type: SyncFrameType
    let flags: SyncFrameFlags
    let payload: Data

    var isEncrypted: Bool { flags.contains(.encrypted) }

    init(type: SyncFrameType, flags: SyncFrameFlags = [], payload: Data = Data()) {
        self.type = type
        self.flags = flags
        self.payload = payload
    }

    /// 编码为线上字节（magic|len|type|flags|payload）。
    func encode() throws -> Data {
        guard payload.count <= Self.maxPayloadSize else {
            throw SyncFrameError.encodePayloadTooLarge(payload.count)
        }
        var out = Data(capacity: Self.headerLength + payload.count)
        out.append(Self.magic)
        withUnsafeBytes(of: UInt32(payload.count).bigEndian) { out.append(contentsOf: $0) }
        out.append(type.rawValue)
        out.append(flags.rawValue)
        out.append(payload)
        return out
    }

    /// 从字节流前缀解码单帧（data 须含完整一帧；多余字节忽略，流式拼帧用
    /// SyncFrameDecoder）。返回 (帧, 消耗字节数)。数据不足一帧抛 truncated*。
    static func decode(from data: Data) throws -> (frame: SyncFrame, consumed: Int) {
        guard data.count >= headerLength else {
            throw SyncFrameError.truncatedHeader
        }
        guard data.prefix(4) == magic else {
            throw SyncFrameError.invalidMagic
        }
        let length = Int(
            UInt32(data[data.startIndex + 4]) << 24
                | UInt32(data[data.startIndex + 5]) << 16
                | UInt32(data[data.startIndex + 6]) << 8
                | UInt32(data[data.startIndex + 7])
        )
        guard length <= maxPayloadSize else {
            throw SyncFrameError.payloadTooLarge(length)
        }
        let total = headerLength + length
        guard data.count >= total else {
            throw SyncFrameError.truncatedPayload(declared: length, available: data.count - headerLength)
        }
        let typeValue = data[data.startIndex + 8]
        guard let type = SyncFrameType(rawValue: typeValue) else {
            throw SyncFrameError.invalidType(typeValue)
        }
        let flags = SyncFrameFlags(rawValue: data[data.startIndex + 9])
        let payload = data.subdata(in: (data.startIndex + headerLength) ..< (data.startIndex + total))
        return (SyncFrame(type: type, flags: flags, payload: payload), total)
    }
}

/// 流式拼帧解码器（Network 层把任意分块的字节喂进来，输出完整帧）。
///
/// 值类型：跨线程使用时由持有方保证串行（会话锁内调用）。
///
/// **内存纪律（2026-12-05 sync-mem）**：拼帧缓冲「先验帧头、再收帧体」——
///  - 帧头（10B）到齐后立即校验 magic / length / type；长度超过 maxPayloadSize
///    时在**追加任何帧体之前**就抛 payloadTooLarge（旧实现是「先 append 整块，
///    再在 decode 里校验」，坏 length 会先吃掉一整个 receive 块）；
///  - 帧体按**声明长度**截断着收：缓冲最多持有 10B 帧头 + 声明帧体（≤ 16MB），
///    与对端实际灌多少字节无关（超出部分留给下一帧的头部解析）；
///  - 任何协议错误都视为流已损坏 → release() 清空缓冲后再抛错（调用方终结连接，
///    不允许坏流把残料挂在会话对象上）。
struct SyncFrameDecoder {
    /// 单帧线上最大字节数（帧头 + 最大 payload）。
    static var maxFrameSize: Int { SyncFrame.headerLength + SyncFrame.maxPayloadSize }

    private var buffer = Data()
    /// 已通过校验、正在等帧体的 payload 字节数（nil = 还没收齐帧头）。
    private var expectedPayloadLength: Int?

    init() {}

    /// 追加一块字节，解出其中所有完整帧。残缺帧留在缓冲等下一块。
    /// 帧头/长度校验失败（magic 错 / 超 16MB / type 非法）抛错并**清空缓冲**——
    /// 流的损坏不可恢复，由调用方终结连接。
    mutating func feed(_ chunk: Data) throws -> [SyncFrame] {
        guard !chunk.isEmpty else { return [] }
        do {
            return try consume(chunk)
        } catch {
            release()
            throw error
        }
    }

    /// 剩余缓冲字节数（诊断/测试用）。
    var bufferedCount: Int { buffer.count }

    /// 释放拼帧缓冲（会话关闭 / 传输失败 / 协议错误时显式调用）。
    /// 幂等；调用后 bufferedCount == 0，下一次 feed 从空缓冲重新开始。
    mutating func release() {
        buffer = Data()
        expectedPayloadLength = nil
    }

    // MARK: - 内部

    private mutating func consume(_ chunk: Data) throws -> [SyncFrame] {
        var frames: [SyncFrame] = []
        var index = chunk.startIndex
        let end = chunk.endIndex
        while index < end {
            if let expected = expectedPayloadLength {
                let received = buffer.count - SyncFrame.headerLength
                let missing = expected - received
                if missing > 0 {
                    let take = min(missing, chunk.distance(from: index, to: end))
                    let next = chunk.index(index, offsetBy: take)
                    buffer.append(chunk[index ..< next])
                    index = next
                    if buffer.count - SyncFrame.headerLength < expected { break }
                }
                frames.append(try Self.finishFrameLocked(from: buffer, payloadLength: expected))
                // 只持有一帧：解出即整块归还（keepingCapacity 复用容量但不再增长）。
                buffer.removeAll(keepingCapacity: true)
                expectedPayloadLength = nil
                continue
            }
            // 帧头：先凑齐 10B，校验通过才允许继续收帧体。
            let take = min(SyncFrame.headerLength - buffer.count, chunk.distance(from: index, to: end))
            let next = chunk.index(index, offsetBy: take)
            buffer.append(chunk[index ..< next])
            index = next
            if buffer.count < SyncFrame.headerLength { break }
            expectedPayloadLength = try Self.validateHeaderLocked(buffer)
        }
        return frames
    }

    /// 帧头校验（10B 已在 buffer 里）：magic / length 上限 / type 合法。
    /// 返回声明 payload 长度；任何一项不合法都抛错（调用方清缓冲 + 终结连接）。
    private static func validateHeaderLocked(_ header: Data) throws -> Int {
        guard header.prefix(4) == SyncFrame.magic else {
            throw SyncFrameError.invalidMagic
        }
        let length = Int(
            UInt32(header[header.startIndex + 4]) << 24
                | UInt32(header[header.startIndex + 5]) << 16
                | UInt32(header[header.startIndex + 6]) << 8
                | UInt32(header[header.startIndex + 7])
        )
        guard length <= SyncFrame.maxPayloadSize else {
            throw SyncFrameError.payloadTooLarge(length)
        }
        let typeValue = header[header.startIndex + 8]
        guard SyncFrameType(rawValue: typeValue) != nil else {
            throw SyncFrameError.invalidType(typeValue)
        }
        return length
    }

    /// 帧体已按声明长度收齐 → 组帧（buffer 恰好是 10B 帧头 + payload）。
    private static func finishFrameLocked(from buffer: Data, payloadLength: Int) throws -> SyncFrame {
        let typeValue = buffer[buffer.startIndex + 8]
        guard let type = SyncFrameType(rawValue: typeValue) else {
            throw SyncFrameError.invalidType(typeValue)
        }
        let flags = SyncFrameFlags(rawValue: buffer[buffer.startIndex + 9])
        let payloadStart = buffer.startIndex + SyncFrame.headerLength
        let payload = buffer.subdata(in: payloadStart ..< (payloadStart + payloadLength))
        return SyncFrame(type: type, flags: flags, payload: payload)
    }
}
