//
//  LastFMScrobbleService.swift
//  TingFi
//
//  Last.fm scrobbling 协调器（双端共用）。
//
//  职责：
//  - 接收播放链路的「开始 / 暂停 / 结束」信号（由 PlayHistoryRecorder 调用）。
//  - 用 1s 观察循环跟踪 isPlaying / 播放位置：暂停归零重新累计、seek 归零、
//    达到门槛（50% 或 4 分钟取短者）即 scrobble 一次。
//  - 断网 / 失败：条目写本地 JSON 队列，指数退避重试；成功即删；24h 过期丢弃。
//  - Now Playing 开关打开时，播放开始调用 track.updateNowPlaying（静默失败）。
//
//  视图层不直接引用本单例（走 LastFMSettingsModel）。
//

import Foundation

@MainActor
@Observable
final class LastFMScrobbleService {
    static let shared = LastFMScrobbleService()

    /// 最近一次状态（本地化 key，由设置页展示）。
    private(set) var lastStatusKey: String?
    private(set) var lastStatusDate: Date?

    private var session: LastFMScrobbleSession?
    private var observerTask: Task<Void, Never>?
    private var flushTask: Task<Void, Never>?
    private var isFlushing = false
    private var lastPosition: Double = 0
    private var lastTickDate = Date()

    private var client: LastFMScrobbleClient
    private let queueURL: URL?
    private let defaults: UserDefaults

    init(
        client: LastFMScrobbleClient = LastFMScrobbleClient(),
        queueURL: URL? = LastFMScrobbleQueue.defaultURL(),
        defaults: UserDefaults = .standard
    ) {
        self.client = client
        self.queueURL = queueURL
        self.defaults = defaults
    }

    // MARK: - 播放链路信号

    func trackStarted(_ track: Track, at date: Date = Date()) {
        finishCurrentSession(at: date)

        let enabled = LastFMScrobbleSettings.isScrobblingEnabled(defaults)
        let nowPlaying = LastFMScrobbleSettings.isNowPlayingEnabled(defaults)
        guard enabled || nowPlaying else { return }

        let artist = resolvedArtistName(for: track)
        let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let artist, !artist.isEmpty, !title.isEmpty else {
            AppLog.debug(.general, "Last.fm: 跳过缺少 artist/title 的曲目")
            return
        }

        let duration = track.durationMs.map { Double($0) / 1000 }
        session = LastFMScrobbleSession(
            trackKey: track.stableId,
            artist: artist,
            title: title,
            album: nil,
            startedAt: date,
            durationSeconds: duration
        )
        lastPosition = PlayerEngine.shared.playbackTime
        lastTickDate = date
        startObserver()

        if nowPlaying {
            sendNowPlaying(artist: artist, title: title, durationSeconds: duration)
        }
    }

    func playbackPaused(at date: Date = Date()) {
        guard var session else { return }
        session.pause(at: date)
        self.session = session
    }

    func playbackResumed(at date: Date = Date()) {
        guard var session else { return }
        session.resume(at: date)
        self.session = session
    }

    func trackEnded(at date: Date = Date()) {
        finishCurrentSession(at: date)
    }

    /// 队列有积压时重试（设置页 onAppear / 启动时调用）。
    func resumeQueueIfNeeded() {
        let items = LastFMScrobbleQueue.load(from: queueURL)
        guard !items.isEmpty else { return }
        scheduleFlush(delay: 0)
    }

    // MARK: - 会话结算

    private func finishCurrentSession(at date: Date = Date()) {
        guard var session else { return }
        session.accumulate(until: date)
        if !session.isScrobbled, session.hasReachedThreshold(at: date) {
            session.markScrobbled()
            submitScrobble(session)
        }
        self.session = nil
        stopObserver()
    }

    // MARK: - 观察循环

    private func startObserver() {
        guard observerTask == nil else { return }
        observerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.tick()
            }
        }
    }

    private func stopObserver() {
        observerTask?.cancel()
        observerTask = nil
    }

    private func tick() {
        guard var session else {
            stopObserver()
            return
        }
        let player = PlayerEngine.shared
        let now = Date()

        guard let current = player.currentTrack, current.stableId == session.trackKey else {
            finishCurrentSession(at: now)
            if let current = player.currentTrack, player.isPlaying {
                trackStarted(current, at: now)
            }
            return
        }

        if player.isPlaying {
            let position = player.playbackTime
            let positionDelta = position - lastPosition
            let wallDelta = now.timeIntervalSince(lastTickDate)
            if positionDelta < -1 || abs(positionDelta - wallDelta) > 2.5 {
                session.resetAccumulation(at: now)
            }
            session.resume(at: now)
            session.accumulate(until: now)
            if !session.isScrobbled, session.hasReachedThreshold(at: now) {
                session.markScrobbled()
                submitScrobble(session)
            }
        } else {
            session.pause(at: now)
        }

        self.session = session
        lastPosition = player.playbackTime
        lastTickDate = now
    }

    // MARK: - Now Playing

    private func sendNowPlaying(artist: String, title: String, durationSeconds: Double?) {
        guard LastFMScrobbleSettings.isNowPlayingEnabled(defaults) else { return }
        guard client.credentials.sessionKey() != nil else { return }
        let duration = durationSeconds.map { Int($0.rounded()) }
        Task { [client] in
            do {
                try await client.updateNowPlaying(
                    artist: artist,
                    title: title,
                    album: nil,
                    durationSeconds: duration
                )
            } catch {
                // Now Playing 失败静默（不阻塞播放）。
            }
        }
    }

    // MARK: - Scrobble 与队列

    private func submitScrobble(_ session: LastFMScrobbleSession) {
        guard LastFMScrobbleSettings.isScrobblingEnabled(defaults) else { return }
        let item = LastFMScrobbleItem(
            artist: session.artist,
            title: session.title,
            album: session.album,
            durationSeconds: session.durationSeconds.map { Int($0.rounded()) },
            timestamp: Int(session.startedAt.timeIntervalSince1970)
        )
        var items = LastFMScrobbleQueue.load(from: queueURL)
        items = LastFMScrobbleQueue.enqueue(item, in: items)
        do {
            try LastFMScrobbleQueue.save(items, to: queueURL)
        } catch {
            AppLog.warn(.general, "Last.fm: 写入 scrobble 队列失败")
        }
        lastStatusKey = "lastfm_status_pending"
        lastStatusDate = Date()
        scheduleFlush(delay: 0)
    }

    private func scheduleFlush(delay: TimeInterval) {
        flushTask?.cancel()
        flushTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            await self.flush()
        }
    }

    private func flush() async {
        guard !isFlushing else { return }
        guard LastFMScrobbleSettings.isScrobblingEnabled(defaults) else { return }
        guard client.credentials.sessionKey() != nil else { return }
        var items = LastFMScrobbleQueue.load(from: queueURL)
        guard !items.isEmpty else { return }

        isFlushing = true
        defer { isFlushing = false }

        do {
            try await client.scrobble(items: items)
            try? LastFMScrobbleQueue.save([], to: queueURL)
            lastStatusKey = "lastfm_status_scrobbled"
            lastStatusDate = Date()
        } catch {
            items = items.map { item in
                var updated = item
                updated.attempts += 1
                return updated
            }
            try? LastFMScrobbleQueue.save(items, to: queueURL)
            lastStatusKey = "lastfm_status_pending"
            lastStatusDate = Date()
            let attempts = items.map(\.attempts).max() ?? 1
            scheduleFlush(delay: LastFMScrobbleQueue.backoffSeconds(attempts: attempts))
        }
    }

    // MARK: - 元数据

    private func resolvedArtistName(for track: Track) -> String? {
        (try? DatabaseManager.shared.getArtistDisplayName(
            forTrackStableId: track.stableId,
            fallbackArtistId: track.artistId
        )) ?? nil
    }
}
