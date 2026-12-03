//
//  LastFMScrobbleClient.swift
//  TingFi
//
//  Last.fm 写接口（auth / track.updateNowPlaying / track.scrobble）。
//
//  - 所有请求统一走签名 POST（application/x-www-form-urlencoded）。
//  - api_sig 由 LastFMSignature 计算；secret 只参与本地计算，**不进 URL / 日志**。
//  - scrobble 单批 <= 50 条，超出自动分批串行发送。
//  - 失败抛 LastFMError（调用方决定静默 / 入队重试）。
//

import Foundation

struct LastFMScrobbleClient: Sendable {
    static let maxBatchSize = 50
    static let defaultEndpoint = URL(string: "https://ws.audioscrobbler.com/2.0/")!

    var transport: any NetworkTransport
    var credentials: any LastFMCredentialProviding
    var endpoint: URL
    var timeout: TimeInterval

    init(
        transport: any NetworkTransport = URLSessionNetworkTransport(),
        credentials: any LastFMCredentialProviding = KeychainLastFMCredentials(),
        endpoint: URL = LastFMScrobbleClient.defaultEndpoint,
        timeout: TimeInterval = 10
    ) {
        self.transport = transport
        self.credentials = credentials
        self.endpoint = endpoint
        self.timeout = timeout
    }

    /// auth.getToken：拿到临时 token 后让用户在浏览器授权。
    func requestToken() async throws -> String {
        let keys = try apiKeys()
        let object = try await signedPost(
            method: "auth.getToken",
            parameters: [:],
            apiKey: keys.key,
            secret: keys.secret
        )
        guard let token = object["token"] as? String, !token.isEmpty else {
            throw LastFMError.invalidResponse
        }
        return token
    }

    /// auth.getSession：用已授权的 token 换取长期 session key。
    func requestSession(token: String) async throws -> LastFMSession {
        let keys = try apiKeys()
        let object = try await signedPost(
            method: "auth.getSession",
            parameters: ["token": token],
            apiKey: keys.key,
            secret: keys.secret
        )
        guard let session = object["session"] as? [String: Any],
              let name = session["name"] as? String,
              let key = session["key"] as? String,
              !key.isEmpty
        else { throw LastFMError.invalidResponse }
        return LastFMSession(username: name, sessionKey: key)
    }

    /// track.updateNowPlaying：失败由调用方静默。
    func updateNowPlaying(
        artist: String,
        title: String,
        album: String?,
        durationSeconds: Int?
    ) async throws {
        let keys = try apiKeys()
        guard let sessionKey = credentials.sessionKey() else {
            throw LastFMError.missingCredentials
        }
        var parameters = ["artist": artist, "track": title, "sk": sessionKey]
        if let album, !album.isEmpty { parameters["album"] = album }
        if let durationSeconds, durationSeconds > 0 {
            parameters["duration"] = String(durationSeconds)
        }
        _ = try await signedPost(
            method: "track.updateNowPlaying",
            parameters: parameters,
            apiKey: keys.key,
            secret: keys.secret
        )
    }

    /// track.scrobble：按 <= 50 条分批发送；任一失败即抛出（整批留在本地队列）。
    func scrobble(items: [LastFMScrobbleItem]) async throws {
        guard !items.isEmpty else { return }
        let keys = try apiKeys()
        guard let sessionKey = credentials.sessionKey() else {
            throw LastFMError.missingCredentials
        }
        var index = 0
        while index < items.count {
            let end = min(index + Self.maxBatchSize, items.count)
            let chunk = Array(items[index ..< end])
            var parameters: [String: String] = ["sk": sessionKey]
            for (offset, item) in chunk.enumerated() {
                parameters["artist[\(offset)]"] = item.artist
                parameters["track[\(offset)]"] = item.title
                parameters["timestamp[\(offset)]"] = String(item.timestamp)
                if let album = item.album, !album.isEmpty {
                    parameters["album[\(offset)]"] = album
                }
                if let duration = item.durationSeconds, duration > 0 {
                    parameters["duration[\(offset)]"] = String(duration)
                }
            }
            _ = try await signedPost(
                method: "track.scrobble",
                parameters: parameters,
                apiKey: keys.key,
                secret: keys.secret
            )
            index = end
        }
    }

    // MARK: - 内部

    private func apiKeys() throws -> (key: String, secret: String) {
        guard let key = credentials.apiKey(), !key.isEmpty,
              let secret = credentials.apiSecret(), !secret.isEmpty
        else { throw LastFMError.missingCredentials }
        return (key, secret)
    }

    private func signedPost(
        method: String,
        parameters: [String: String],
        apiKey: String,
        secret: String
    ) async throws -> [String: Any] {
        var all = parameters
        all["method"] = method
        all["api_key"] = apiKey
        all["format"] = "json"
        all["api_sig"] = LastFMSignature.signature(for: all, secret: secret)

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue(
            "application/x-www-form-urlencoded; charset=utf-8",
            forHTTPHeaderField: "Content-Type"
        )
        request.httpBody = Data(Self.formEncoded(all).utf8)

        let (data, http) = try await transport.data(for: request)
        guard (200 ... 299).contains(http.statusCode) else {
            throw LastFMError.invalidResponse
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LastFMError.invalidResponse
        }
        if let code = object["error"] as? Int {
            throw LastFMError.api(code: code, message: object["message"] as? String ?? "")
        }
        return object
    }

    /// 表单编码：按 key 排序，RFC 3986 百分号编码（不把 secret 打进日志）。
    static func formEncoded(_ parameters: [String: String]) -> String {
        parameters
            .sorted { $0.key < $1.key }
            .map { key, value in
                "\(percentEncode(key))=\(percentEncode(value))"
            }
            .joined(separator: "&")
    }

    private static func percentEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
}
