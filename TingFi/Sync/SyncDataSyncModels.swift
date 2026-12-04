//
//  SyncDataSyncModels.swift
//  TingFi
//
//  局域网同步（S2, M4-1）播放数据 LWW 同步模型：outbox 变更日志 / per-peer
//  游标 / 线载荷模型。纯声明层（Codable + GRDB Record），无 IO 无业务逻辑；
//  存储与对账逻辑见 SyncChangeLogStore.swift + SyncLWWReconcile.swift。
//
//  语义（docs/lan-sync-design.md §6.2，v1 简化）：
//  - 每端一张变更日志表 sync_outbox：所有被同步实体（收藏/播放历史/歌单结构/
//    播放位置上下文）的本地写入点先落 outbox，再异步同步给 peer。
//  - LWW 键 = (entity, row_key)；同键冲突用 updated_at(毫秒) 大者胜。
//  - row_key 使用本地 stableId 或业务行唯一键（v1）；跨端 content_hash 映射
//    已收口（M4-2a：载荷 contentHash 字段承载跨端身份，收发两侧双向映射，本地
//    缺歌时挂起至歌曲到位重放，见 SyncChangeLogMapping / SyncChangeLogPendingStore）。
//
//  新增表对齐 DatabaseManager.createTables（幂等 IF NOT EXISTS，旧库启动自动
//  补表，同 sync_device 模式）；模型 struct 独立于此文件，不动 DatabaseModels.swift
//  （并行线 M3-1 正在改 Track 模型）。
//

import Combine
import Foundation
@preconcurrency import GRDB

// MARK: - 被同步实体

/// outbox 记录的实体类型（sync_outbox.entity 列）。
enum SyncChangeEntity: String, Codable, CaseIterable, Sendable {
    case favorite
    case playHistory = "play_history"
    case playlist
    case playlistItem = "playlist_item"
    case playbackPosition = "playback_position"

    // v1 参与同步的实体清单。**派生自唯一声明处 `SyncEntityRegistry`**（不要再在这里
    // 手写清单：同一件事多处维护、漏一处即静默，2026-09-14 事故的形状）。
    // 口径 = 注册表里 `syncMode == .synced`（无条件承诺）的实体；门控实体
    // （`playbackPosition`，默认关）不在其中。
    // swiftlint:disable:next todo
    // TODO: 设置白名单同步（M4-2，产品定白名单字段后实现）
    static var v1Synced: [SyncChangeEntity] { SyncEntityRegistry.v1SyncedEntities }
}

/// outbox 操作类型（sync_outbox.op 列）。
enum SyncChangeOp: String, Codable, Sendable {
    case upsert
    case delete
}

// MARK: - 变更日志行（sync_outbox）

/// sync_outbox 一行：本地一次业务写入的变更记录。
/// payload_json 存该行完整数据快照（JSON 字符串），对端 LWW 胜出后可直接应用。
struct SyncChangeLogRow: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    var id: Int64?
    var entity: String
    var rowKey: String
    var op: String
    var updatedAtMs: Int64
    var payloadJSON: String?

    static let databaseTableName = "sync_outbox"

    enum CodingKeys: String, CodingKey {
        case id, entity
        case rowKey = "row_key"
        case op
        case updatedAtMs = "updated_at"
        case payloadJSON = "payload_json"
    }

    init(
        id: Int64? = nil,
        entity: SyncChangeEntity,
        rowKey: String,
        op: SyncChangeOp,
        updatedAtMs: Int64,
        payloadJSON: String? = nil
    ) {
        self.id = id
        self.entity = entity.rawValue
        self.rowKey = rowKey
        self.op = op.rawValue
        self.updatedAtMs = updatedAtMs
        self.payloadJSON = payloadJSON
    }

    var entityValue: SyncChangeEntity? { SyncChangeEntity(rawValue: entity) }
    var opValue: SyncChangeOp? { SyncChangeOp(rawValue: op) }
}

// MARK: - per-peer 游标（sync_cursor）

/// sync_cursor 一行：某 peer 已消费到的本端 outbox 最大 id。
/// 拉取 = peer 带自己游标来取增量；推送到对端后推进对端游标。
struct SyncPeerCursor: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    var peerID: String
    var lastOutboxID: Int64

    static let databaseTableName = "sync_cursor"

    enum CodingKeys: String, CodingKey {
        case peerID = "peer_id"
        case lastOutboxID = "last_outbox_id"
    }
}

// MARK: - per-peer 推送游标（sync_push_cursor）

/// sync_push_cursor 一行：**本端已推给某 peer 的本端 outbox 位置**（推送游标）。
///
/// ⚠️ 与 `SyncPeerCursor`（sync_cursor）**方向相反，绝不可复用同一张表**：
/// - `SyncPeerCursor` = 本端**已消费的对端** outbox 位置（拉取游标）：
///   `SyncChangeLogPeer.handlePush` 写入、`sendPull` 读取。
/// - `SyncPeerPushCursor` = 本端**已推给对端**的本端 outbox 位置（推送游标）：
///   `SyncChangeLogPeer.sendIncrement` 写入并读取（增量推送的起点）。
///
/// 两表键同为 peer_id 却指向两条完全不同的变更流，合表 = 推/拉互相把对方的
/// 位置当自己的起点（重复推或漏推）。
struct SyncPeerPushCursor: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    var peerID: String
    var lastOutboxID: Int64

    static let databaseTableName = "sync_push_cursor"

    enum CodingKeys: String, CodingKey {
        case peerID = "peer_id"
        case lastOutboxID = "last_outbox_id"
    }
}

// MARK: - carry 推送已推行账（sync_playback_carry_state）

/// sync_playback_carry_state 一行：**某行播放数据已推给某 peer** 的账目（INV-35）。
///
/// 粒度是 (peer_id, entity, row_key)（对账键），`last_pushed_outbox_id` = 该行
/// 最后一次推送时的**帧 9 游标**（= 那批的 max(已推高水位, 本批末行 id)）。
///
/// 与另外两张表的分工（三张表都不能合）：
/// - `sync_cursor`：本端已消费的**对端** outbox 位置（拉取游标）。
/// - `sync_push_cursor`：本端 outbox **整体**已推给该 peer 的位置（增量推送起点）。
/// - 本表：**逐行**「这一行已经给过该 peer」的账本；`MAX(last_pushed_outbox_id)`
///   即 carry 推送的高水位（帧 9 游标下界），也是「不再重推」的判据来源。
struct SyncPlaybackCarryPushState: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    var peerID: String
    var entity: String
    var rowKey: String
    var lastPushedOutboxID: Int64
    var updatedAtMs: Int64

    static let databaseTableName = "sync_playback_carry_state"

    enum CodingKeys: String, CodingKey {
        case peerID = "peer_id"
        case entity
        case rowKey = "row_key"
        case lastPushedOutboxID = "last_pushed_outbox_id"
        case updatedAtMs = "updated_at_ms"
    }
}

// MARK: - 线载荷（changeLogPull / changeLogPush）

/// changeLogPull 请求：对端带自己已消费的本端 outbox id（cursor）来拉增量。
/// 应答 = changeLogPush（服务端取 id > cursor 的批）。
struct SyncChangeLogPullRequest: Codable, Equatable, Sendable {
    /// 请求方已消费到的**本端** outbox 最大 id（0 = 全量拉）。
    var cursor: Int64
    /// 本次 pull 的请求标识（2026-11-12 T1，加性可选字段）：应答原样回带，
    /// **只用于诊断与去重**——绝不用「id 不匹配」拒收应答（迟到 / 跨代际应答
    /// 必须被幂等接受，见 INV-36）。旧端解新载荷忽略本键，新端解旧载荷得 nil。
    var requestID: String?
}

/// changeLogPush 载荷：一批 outbox 行 + 该批末尾 id（供对端推进游标）。
/// 本端主动推送（推自己 > peer 游标 的增量）与 pull 应答共用同一帧。
struct SyncChangeLogPushPayload: Codable, Equatable, Sendable {
    /// 线上行（含服务端自增 id，对端用它推进游标）。
    var entries: [SyncChangeLogWireEntry]
    /// 本批末尾的本端 outbox id（= 对端应记下的游标）。
    var lastOutboxID: Int64
    /// 对端「未就绪」的显式回答（2026-11-03）：应答端曲库索引未到终态 / 正在整理上一批
    /// 数据时不再沉默（沉默 = 发起端只能等满整个应答窗口），而是回一条本字段为 true 的
    /// 空批：entries 必为空、lastOutboxID = 请求里的 cursor（**不推进游标**）。
    /// 缺省 nil = 旧端行为（旧载荷解码为 nil；旧端解码本字段会忽略未知键）。
    var notReady: Bool?
    /// notReady 的原因（"importing" = 正在导入曲库 / "tidying" = 曲库整理中）。
    /// 加性可选：旧端忽略；新端解旧载荷得 nil → 面板回落到笼统「未就绪」文案。
    var notReadyReason: String?
    /// 应答回带的 pull 请求标识（与 `SyncChangeLogPullRequest.requestID` 同值）。
    /// **只用于诊断与去重**：不匹配 = 迟到 / 重发应答，照常幂等应用。
    var requestID: String?
}

/// notReady 的原因码（2026-11-12 T1）：对端要能说清「为什么现在不能同步」，
/// 面板据此显示「对端正在导入曲库」/「对端正在整理曲库」，而不是笼统的未就绪。
enum SyncChangeLogNotReadyReason: String, Codable, Equatable, Sendable {
    /// 正在导入 / 扫描曲库（ID3 扫描、AVURLAsset、建歌手等）。
    case importing
    /// 曲库整理中（索引未到终态 / 正在整理上一批数据）。
    case tidying

    /// 解析线上值；未知值（未来新原因）按 nil 处理（面板回落笼统文案）。
    static func parse(_ raw: String?) -> SyncChangeLogNotReadyReason? {
        guard let raw else { return nil }
        return SyncChangeLogNotReadyReason(rawValue: raw)
    }
}

/// 线上 outbox 行（changeLogPush 的 entry）。
/// contentHash：跨端歌曲引用键（M4-2a 已收口：发送侧填本地 track 指纹，接收侧
/// 映射回本地 stableId，缺歌挂起重放，见 SyncChangeLogMapping）。
/// relativePath：**第二身份**（2026-09-15 身份兜底包）：发送侧拿不到指纹（`content_hash`
/// 未回填 / 本地无 track 行）时，改填该歌的曲库相对路径（跨端同名）——接收侧靠它落库，
/// 不再白丢用户的收藏 / 播放历史。
/// 兼容性：**加性可选字段**（L7 加性演进）——老 peer 解码忽略未知键、新 peer 解老载荷
/// 得 nil → 双方行为与今天一致。第一身份可用时**不填**（省字节、防误用）。
struct SyncChangeLogWireEntry: Codable, Equatable, Sendable {
    var id: Int64
    var entity: String
    var rowKey: String
    var op: String
    var updatedAtMs: Int64
    var contentHash: String?
    // swiftlint:disable implicit_optional_initialization
    /// 第二身份：曲库相对路径（仅第一身份缺失时非 nil；解码缺键 = nil = 今天行为）。
    var relativePath: String? = nil
    // swiftlint:enable implicit_optional_initialization
    var payloadJSON: String?
}

// MARK: - 连接后自动跑一次「同步数据」（2026-09-15 用户拍板：触发时机 = 连接后自动）

/// 自动触发的纯判定（可单测；调用方只负责把四个事实递进来）。
///
/// 为什么要把「什么时候自动跑」收成纯函数：跨端同步原本只在用户点「同步数据」时才跑
/// （矩阵三级空格：「点过的设备同步了、没点的没有」）；自动触发的条件一旦散在会话回调里，
/// 就会变成“有时跑有时不跑”。
enum SyncDataAutoRunDecision {
    /// 已连接 + 有会话 + 没有一轮在跑 + 本次连接还没自动跑过 → 才自动跑。
    /// 一次连接只自动一次：重连（断后重连）会由调用方清标记，再跑一次。
    static func shouldStart(
        isConnected: Bool,
        hasActiveSession: Bool,
        isBusy: Bool,
        didAutoRunForCurrentConnection: Bool
    ) -> Bool {
        guard isConnected, hasActiveSession, !isBusy, !didAutoRunForCurrentConnection else { return false }
        return true
    }
}

/// 「同步数据」在飞门：**手动（面板按钮）与自动（连接就绪）共用一个门**。
///
/// 为什么必须有：同一会话上两个协调器并发 = 同一 outbox 两个推送者
/// （游标/账目双写、批次互相越过）。取不到门 = 直接放弃本轮，**不排队**
/// （排队会积压出“点了没反应、过一会儿才跑”的怪行为）。
/// `@MainActor` 隔离：调用点都在主线程（面板按钮 / 会话回调）。
@MainActor
final class SyncDataRunGate {
    static let shared = SyncDataRunGate()
    private var isBusy = false
    /// 持有状态的可观察镜像（2026-12-04）：自动轮占门时手动入口必须能**看见**被挡，
    /// 不能再静默丢弃。语义仍以 `isBusy` 为准，本 subject 只做发布。
    private let isHeldSubject = CurrentValueSubject<Bool, Never>(false)

    private init() {}

    /// 持有状态变化（当前值会立即发出，订阅方无需额外读 `isHeld`）。
    var isHeldPublisher: AnyPublisher<Bool, Never> { isHeldSubject.eraseToAnyPublisher() }

    /// 取门；已被占用 = false。
    func acquire() -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        isHeldSubject.send(true)
        return true
    }

    func release() {
        guard isBusy else { return }
        isBusy = false
        isHeldSubject.send(false)
    }

    /// 当前是否有一轮在跑（诊断/测试读）。
    var isHeld: Bool { isBusy }

    /// 测试用：清掉（避免用例之间相互影响）。
    func resetForTesting() {
        isBusy = false
        isHeldSubject.send(false)
    }
}
