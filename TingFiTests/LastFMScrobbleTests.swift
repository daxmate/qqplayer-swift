//
//  LastFMScrobbleTests.swift
//  TingFiTests
//
//  Last.fm scrobbling 纯逻辑与请求形状测试：
//  api_sig 已知向量 / 参数排序 / 批量分片 / 阈值（50% 或 4 分钟）/ 暂停重置 /
//  单次播放只记一次 / 队列去重与退避 / 凭据缺失不崩。
//

import Foundation
import Testing
@testable import TingFi

// MARK: - 测试替身

private struct TestCredentials: LastFMCredentialProviding {
    var key: String?
    var secret: String?
    var session: String?

    func apiKey() -> String? { key }
    func apiSecret() -> String? { secret }
    func sessionKey() -> String? { session }
}

private final class BodyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [String] = []

    func append(_ body: String) {
        lock.lock()
        bodies.append(body)
        lock.unlock()
    }

    var all: [String] {
        lock.lock()
        defer { lock.unlock() }
        return bodies
    }
}

private final class EmptyKeychain: SyncKeychainStoring, @unchecked Sendable {
    private var storage: [String: Data] = [:]

    func loadData(service: String, account: String) throws -> Data? {
        storage["\(service)|\(account)"]
    }

    func saveData(_ data: Data, service: String, account: String) throws {
        storage["\(service)|\(account)"] = data
    }

    func deleteData(service: String, account: String) throws {
        storage.removeValue(forKey: "\(service)|\(account)")
    }
}

private func item(_ index: Int) -> LastFMScrobbleItem {
    LastFMScrobbleItem(
        artist: "Artist \(index)",
        title: "Track \(index)",
        album: nil,
        durationSeconds: 200,
        timestamp: 1_700_000_000 + index
    )
}

// MARK: - 签名

@Suite("Last.fm api_sig")
struct LastFMSignatureTests {
    @Test("已知向量：api_key + method + secret 的 MD5 小写十六进制")
    func knownVector() {
        let signature = LastFMSignature.signature(
            for: ["method": "auth.getToken", "api_key": "abc123"],
            secret: "s3cr3t"
        )
        #expect(signature == "e8e6d2d54c34e0a9ca296798d9d0525a")
    }

    @Test("参数按 key 排序；format / api_sig / callback 不参与签名")
    func sortingAndExclusions() {
        let a = LastFMSignature.signature(
            for: ["method": "auth.getToken", "api_key": "abc123", "format": "json"],
            secret: "s3cr3t"
        )
        let b = LastFMSignature.signature(
            for: ["api_key": "abc123", "method": "auth.getToken", "api_sig": "ignored"],
            secret: "s3cr3t"
        )
        #expect(a == b)
        #expect(a == "e8e6d2d54c34e0a9ca296798d9d0525a")
    }
}

// MARK: - 阈值与会话

@Suite("Last.fm scrobble 阈值")
struct LastFMScrobblePolicyTests {
    @Test("阈值 = min(时长 50%, 4 分钟)")
    func threshold() {
        #expect(LastFMScrobblePolicy.thresholdSeconds(durationSeconds: 200) == 100)
        #expect(LastFMScrobblePolicy.thresholdSeconds(durationSeconds: 600) == 240)
        #expect(LastFMScrobblePolicy.thresholdSeconds(durationSeconds: nil) == 240)
        #expect(LastFMScrobblePolicy.thresholdSeconds(durationSeconds: 0) == 240)
    }

    @Test("累计不到 50% 不 scrobble")
    func belowThreshold() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var session = LastFMScrobbleSession(
            trackKey: "t1",
            artist: "A",
            title: "T",
            album: nil,
            startedAt: start,
            durationSeconds: 200
        )
        #expect(!session.hasReachedThreshold(at: start.addingTimeInterval(99)))
        #expect(session.hasReachedThreshold(at: start.addingTimeInterval(100)))
    }

    @Test("暂停后累计归零；恢复后从零重新计时")
    func pauseResetsAccumulation() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var session = LastFMScrobbleSession(
            trackKey: "t1",
            artist: "A",
            title: "T",
            album: nil,
            startedAt: start,
            durationSeconds: 200
        )
        session.accumulate(until: start.addingTimeInterval(60))
        session.pause(at: start.addingTimeInterval(60))
        #expect(session.playedSeconds(at: start.addingTimeInterval(60)) == 0)
        session.resume(at: start.addingTimeInterval(120))
        #expect(session.playedSeconds(at: start.addingTimeInterval(180)) == 60)
    }

    @Test("同一曲目一次播放只 scrobble 一次")
    func singleScrobblePerPlay() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var session = LastFMScrobbleSession(
            trackKey: "t1",
            artist: "A",
            title: "T",
            album: nil,
            startedAt: start,
            durationSeconds: 200
        )
        #expect(!session.isScrobbled)
        session.markScrobbled()
        #expect(session.isScrobbled)
    }
}

// MARK: - 批量分片与请求形状

@Suite("Last.fm 写接口请求")
struct LastFMScrobbleClientTests {
    @Test("scrobble 超过 50 条自动拆成两批")
    func batchSplitting() async throws {
        let box = BodyBox()
        let transport = MockNetworkTransport(
            dataHandler: { request in
                let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                box.append(body)
                return (
                    Data("{}".utf8),
                    MockNetworkTransport.httpResponse()
                )
            },
            redirectHandler: { _ in (statusCode: 200, headers: [:], body: Data()) },
            downloadHandler: { _, _ in }
        )
        let client = LastFMScrobbleClient(
            transport: transport,
            credentials: TestCredentials(key: "abc123", secret: "s3cr3t", session: "sess")
        )
        let items = (0 ..< 51).map { item($0) }
        try await client.scrobble(items: items)

        let bodies = box.all
        #expect(bodies.count == 2)
        #expect(bodies[0].contains("artist%5B49%5D"))
        #expect(!bodies[0].contains("artist%5B50%5D"))
        #expect(bodies[1].contains("artist%5B0%5D"))
    }

    @Test("表单编码：key 排序 + 百分号编码")
    func formEncoding() {
        let encoded = LastFMScrobbleClient.formEncoded(["b": "x y", "a": "1"])
        #expect(encoded == "a=1&b=x%20y")
    }

    @Test("凭据缺失：抛 missingCredentials，不崩")
    func missingCredentials() async {
        let client = LastFMScrobbleClient(
            transport: MockNetworkTransport(
                dataHandler: { _ in (Data(), MockNetworkTransport.httpResponse()) },
                redirectHandler: { _ in (statusCode: 200, headers: [:], body: Data()) },
                downloadHandler: { _, _ in }
            ),
            credentials: TestCredentials(key: nil, secret: nil, session: nil)
        )
        await #expect(throws: LastFMError.missingCredentials) {
            _ = try await client.requestToken()
        }
    }

    @Test("钥匙串缺失时读取返回 nil，不崩")
    func keychainMissing() {
        let store = KeychainLastFMCredentials(keychain: EmptyKeychain())
        #expect(store.apiKey() == nil)
        #expect(store.apiSecret() == nil)
        #expect(store.sessionKey() == nil)
    }
}

// MARK: - 队列

@Suite("Last.fm scrobble 队列")
struct LastFMScrobbleQueueTests {
    @Test("同一 artist + title + timestamp 只入队一次")
    func dedupesIdentity() {
        let first = item(0)
        var items = LastFMScrobbleQueue.enqueue(first, in: [])
        items = LastFMScrobbleQueue.enqueue(first, in: items)
        #expect(items.count == 1)
        items = LastFMScrobbleQueue.enqueue(item(1), in: items)
        #expect(items.count == 2)
    }

    @Test("指数退避：30 / 60 / 120 … 封顶 3600")
    func backoff() {
        #expect(LastFMScrobbleQueue.backoffSeconds(attempts: 0) == 30)
        #expect(LastFMScrobbleQueue.backoffSeconds(attempts: 1) == 60)
        #expect(LastFMScrobbleQueue.backoffSeconds(attempts: 2) == 120)
        #expect(LastFMScrobbleQueue.backoffSeconds(attempts: 20) == 3600)
    }

    @Test("超过 24 小时视为过期；未超过保留")
    func expiry() {
        let now = Date()
        var old = item(0)
        old.firstQueuedAt = now.addingTimeInterval(-25 * 60 * 60)
        var fresh = item(1)
        fresh.firstQueuedAt = now.addingTimeInterval(-23 * 60 * 60)
        #expect(LastFMScrobbleQueue.isExpired(old, at: now))
        #expect(!LastFMScrobbleQueue.isExpired(fresh, at: now))
    }

    @Test("落盘 / 读取往返")
    func roundTrip() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lastfm-queue-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let items = [item(0), item(1)]
        try LastFMScrobbleQueue.save(items, to: url)
        let loaded = LastFMScrobbleQueue.load(from: url)
        #expect(loaded.count == 2)
        #expect(loaded[0].artist == items[0].artist)
    }
}
