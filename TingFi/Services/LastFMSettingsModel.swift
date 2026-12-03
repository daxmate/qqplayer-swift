//
//  LastFMSettingsModel.swift
//  TingFi
//
//  Last.fm 设置页的双端共享视图模型：
//  - 凭据保存 / 清除（只进钥匙串，不回显 secret）
//  - auth.getToken → 浏览器授权 → auth.getSession 换 session key
//  - scrobbling / Now Playing 开关（UserDefaults 持久化）
//  - 连接状态与最近 scrobble 状态展示
//
//  视图层只持有本模型，不直连单例。
//

import Foundation

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

@MainActor
@Observable
final class LastFMSettingsModel {
    var apiKeyDraft = ""
    var apiSecretDraft = ""
    var statusMessage: String?
    var isBusy = false
    var pendingToken: String?

    private(set) var username: String?
    private(set) var isConnected: Bool

    var scrobblingEnabled: Bool {
        didSet {
            defaults.set(scrobblingEnabled, forKey: LastFMScrobbleSettings.scrobblingEnabledKey)
        }
    }

    var nowPlayingEnabled: Bool {
        didSet {
            defaults.set(nowPlayingEnabled, forKey: LastFMScrobbleSettings.nowPlayingEnabledKey)
        }
    }

    let service: LastFMScrobbleService

    private let credentials: KeychainLastFMCredentials
    private let client: LastFMScrobbleClient
    private let defaults: UserDefaults

    init(
        credentials: KeychainLastFMCredentials = KeychainLastFMCredentials(),
        transport: any NetworkTransport = URLSessionNetworkTransport(),
        service: LastFMScrobbleService? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.credentials = credentials
        self.client = LastFMScrobbleClient(transport: transport, credentials: credentials)
        self.service = service ?? .shared
        self.defaults = defaults
        self.username = LastFMScrobbleSettings.storedUsername(defaults)
        self.isConnected = credentials.sessionKey() != nil
        self.scrobblingEnabled = LastFMScrobbleSettings.isScrobblingEnabled(defaults)
        self.nowPlayingEnabled = LastFMScrobbleSettings.isNowPlayingEnabled(defaults)
        self.service.resumeQueueIfNeeded()
    }

    var hasAPIKey: Bool { credentials.apiKey() != nil }
    var hasAPISecret: Bool { credentials.apiSecret() != nil }
    var lastStatusKey: String? { service.lastStatusKey }

    // MARK: - 凭据

    /// 同时保存 api key + secret（iOS 设置页使用）。
    func saveCredentials() {
        let key = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = apiSecretDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !secret.isEmpty else {
            statusMessage = "lastfm_credentials_missing".localized
            return
        }
        do {
            try credentials.saveAPIKey(key)
            try credentials.saveAPISecret(secret)
            apiSecretDraft = ""
            statusMessage = "lastfm_status_saved".localized
        } catch {
            statusMessage = "lastfm_status_failed".localized
        }
    }

    /// 只保存 api secret（macOS 推荐页已有 api key 输入）。
    func saveSecret() {
        let secret = apiSecretDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty else {
            statusMessage = "lastfm_credentials_missing".localized
            return
        }
        do {
            try credentials.saveAPISecret(secret)
            apiSecretDraft = ""
            statusMessage = "lastfm_status_saved".localized
        } catch {
            statusMessage = "lastfm_status_failed".localized
        }
    }

    func clearCredentials() {
        do {
            try credentials.clearAll()
            defaults.removeObject(forKey: LastFMScrobbleSettings.usernameKey)
            username = nil
            isConnected = false
            pendingToken = nil
            statusMessage = nil
        } catch {
            statusMessage = "lastfm_status_failed".localized
        }
    }

    // MARK: - 授权

    func beginAuthorization() async {
        guard hasAPIKey, hasAPISecret else {
            statusMessage = "lastfm_credentials_missing".localized
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            let token = try await client.requestToken()
            pendingToken = token
            statusMessage = "lastfm_authorize_hint".localized
            openAuthorizationPage(token: token)
        } catch {
            statusMessage = "lastfm_status_failed".localized
        }
    }

    func completeAuthorization() async {
        guard let token = pendingToken else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let session = try await client.requestSession(token: token)
            try credentials.saveSessionKey(session.sessionKey)
            defaults.set(session.username, forKey: LastFMScrobbleSettings.usernameKey)
            username = session.username
            isConnected = true
            pendingToken = nil
            statusMessage = "lastfm_status_auth_ok".localized
        } catch {
            statusMessage = "lastfm_status_failed".localized
        }
    }

    func disconnect() {
        do {
            try credentials.clearSession()
            defaults.removeObject(forKey: LastFMScrobbleSettings.usernameKey)
            username = nil
            isConnected = false
            pendingToken = nil
        } catch {
            statusMessage = "lastfm_status_failed".localized
        }
    }

    func refresh() {
        username = LastFMScrobbleSettings.storedUsername(defaults)
        isConnected = credentials.sessionKey() != nil
        scrobblingEnabled = LastFMScrobbleSettings.isScrobblingEnabled(defaults)
        nowPlayingEnabled = LastFMScrobbleSettings.isNowPlayingEnabled(defaults)
        service.resumeQueueIfNeeded()
    }

    // MARK: - 内部

    private func openAuthorizationPage(token: String) {
        guard let apiKey = credentials.apiKey() else { return }
        var components = URLComponents(string: "https://www.last.fm/api/auth/")
        components?.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "token", value: token),
        ]
        guard let url = components?.url else { return }
        #if os(macOS)
            NSWorkspace.shared.open(url)
        #else
            UIApplication.shared.open(url)
        #endif
    }
}
