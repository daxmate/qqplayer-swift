//
//  LastFMScrobbleModels.swift
//  TingFi
//
//  Last.fm scrobbling 的纯数据模型与纯规则（无网络、无 UI、无单例）：
//  - 凭据读取抽象（生产 = 钥匙串，测试 = 内存桩）
//  - 待发送 scrobble 条目（可 Codable，供本地队列落盘）
//  - 一次播放会话的计时 / 阈值判定（50% 或 4 分钟取短者；暂停 / seek 重置）
//
//  计时口径（任务包明确）：
//  从实际开始播放起计，累计播放 >= min(曲目时长 50%, 4 分钟) 才 scrobble；
//  暂停 / seek 后累计归零重新计时；同一曲目一次播放只 scrobble 一次。
//

import Foundation

// MARK: - 凭据

protocol LastFMCredentialProviding: Sendable {
    func apiKey() -> String?
    func apiSecret() -> String?
    func sessionKey() -> String?
}

struct LastFMSession: Sendable, Equatable {
    var username: String
    var sessionKey: String
}

// MARK: - 待发送条目

struct LastFMScrobbleItem: Codable, Sendable, Equatable {
    var artist: String
    var title: String
    var album: String?
    var durationSeconds: Int?
    /// 开始播放的 Unix 时间戳（Last.fm 要求记录「何时开始听」）。
    var timestamp: Int
    var attempts: Int = 0
    var firstQueuedAt: Date = Date()

    /// 同一曲目同一开始时间视为同一次播放（本地队列去重键）。
    var identityKey: String { "\(artist)|\(title)|\(timestamp)" }
}

// MARK: - 设置开关

enum LastFMScrobbleSettings {
    static let scrobblingEnabledKey = "lastfm.scrobble.enabled"
    static let nowPlayingEnabledKey = "lastfm.nowPlaying.enabled"
    static let usernameKey = "lastfm.username"

    static func isScrobblingEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: scrobblingEnabledKey)
    }

    static func isNowPlayingEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: nowPlayingEnabledKey)
    }

    static func storedUsername(_ defaults: UserDefaults = .standard) -> String? {
        let name = defaults.string(forKey: usernameKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (name?.isEmpty ?? true) ? nil : name
    }
}

// MARK: - 阈值

enum LastFMScrobblePolicy {
    /// 上限 4 分钟。
    static let maximumThresholdSeconds: Double = 240

    /// scrobble 门槛 = min(曲目时长 * 50%, 4 分钟)；时长缺失 / 非法时按 4 分钟。
    static func thresholdSeconds(durationSeconds: Double?) -> Double {
        guard let duration = durationSeconds, duration > 0 else {
            return maximumThresholdSeconds
        }
        return min(maximumThresholdSeconds, duration * 0.5)
    }
}

// MARK: - 单次播放会话

struct LastFMScrobbleSession: Sendable, Equatable {
    let trackKey: String
    let artist: String
    let title: String
    let album: String?
    let startedAt: Date
    let durationSeconds: Double?

    private(set) var accumulatedSeconds: Double = 0
    private(set) var resumedAt: Date?
    private(set) var isScrobbled = false

    init(
        trackKey: String,
        artist: String,
        title: String,
        album: String?,
        startedAt: Date,
        durationSeconds: Double?
    ) {
        self.trackKey = trackKey
        self.artist = artist
        self.title = title
        self.album = album
        self.startedAt = startedAt
        self.durationSeconds = durationSeconds
        self.resumedAt = startedAt
    }

    var thresholdSeconds: Double {
        LastFMScrobblePolicy.thresholdSeconds(durationSeconds: durationSeconds)
    }

    var isPlaying: Bool { resumedAt != nil }

    /// 截至 `date` 的累计播放秒数（把当前正在播放的片段算进去）。
    func playedSeconds(at date: Date) -> Double {
        guard let resumedAt, date > resumedAt else { return accumulatedSeconds }
        return accumulatedSeconds + date.timeIntervalSince(resumedAt)
    }

    func hasReachedThreshold(at date: Date) -> Bool {
        playedSeconds(at: date) >= thresholdSeconds
    }

    mutating func resume(at date: Date) {
        guard resumedAt == nil else { return }
        resumedAt = date
    }

    /// 暂停：结算当前片段后归零（规范要求暂停后重新累计）。
    mutating func pause(at date: Date) {
        accumulate(until: date)
        resumedAt = nil
        accumulatedSeconds = 0
    }

    /// Seek：累计归零，从当前位置重新计时。
    mutating func resetAccumulation(at date: Date) {
        accumulatedSeconds = 0
        if resumedAt != nil {
            resumedAt = date
        }
    }

    mutating func accumulate(until date: Date) {
        guard let resumedAt, date > resumedAt else { return }
        accumulatedSeconds += date.timeIntervalSince(resumedAt)
        self.resumedAt = date
    }

    mutating func markScrobbled() {
        isScrobbled = true
    }
}

// MARK: - 错误

enum LastFMError: Error, Equatable {
    case missingCredentials
    case invalidResponse
    case api(code: Int, message: String)
}
