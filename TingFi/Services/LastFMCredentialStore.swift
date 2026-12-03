//
//  LastFMCredentialStore.swift
//  TingFi
//
//  Last.fm 凭据的钥匙串实现：api_key / api_secret / session_key 三个 account，
//  共用 `com.daxmate.qqplayer.lastfm` service（与推荐 v3 的 api_key 兼容）。
//
//  - 读取失败 / 条目不存在 = nil（视为未连接），不抛错、不打日志。
//  - secret / session key **绝不落日志、绝不拼进 URL**。
//

import Foundation

struct KeychainLastFMCredentials: LastFMCredentialProviding {
    static let service = KeychainLastFMKeyStore.service
    static let apiKeyAccount = KeychainLastFMKeyStore.account
    static let apiSecretAccount = "api_secret"
    static let sessionKeyAccount = "session_key"

    private let keychain: any SyncKeychainStoring

    init(keychain: any SyncKeychainStoring = SystemKeychainStore()) {
        self.keychain = keychain
    }

    func apiKey() -> String? { value(account: Self.apiKeyAccount) }
    func apiSecret() -> String? { value(account: Self.apiSecretAccount) }
    func sessionKey() -> String? { value(account: Self.sessionKeyAccount) }

    /// 保存 api key（空串 = 删除）。
    func saveAPIKey(_ value: String) throws {
        try save(value, account: Self.apiKeyAccount)
    }

    /// 保存 api secret（空串 = 删除）。
    func saveAPISecret(_ value: String) throws {
        try save(value, account: Self.apiSecretAccount)
    }

    /// 保存 session key（空串 = 删除）。
    func saveSessionKey(_ value: String) throws {
        try save(value, account: Self.sessionKeyAccount)
    }

    /// 只断开 session（保留 API key / secret）。
    func clearSession() throws {
        try keychain.deleteData(service: Self.service, account: Self.sessionKeyAccount)
    }

    /// 清空全部凭据。
    func clearAll() throws {
        try keychain.deleteData(service: Self.service, account: Self.sessionKeyAccount)
        try keychain.deleteData(service: Self.service, account: Self.apiSecretAccount)
        try keychain.deleteData(service: Self.service, account: Self.apiKeyAccount)
    }

    // MARK: - 内部

    private func value(account: String) -> String? {
        guard let data = try? keychain.loadData(service: Self.service, account: account),
              let text = String(data: data, encoding: .utf8)
        else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func save(_ text: String, account: String) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try keychain.deleteData(service: Self.service, account: account)
            return
        }
        guard let data = trimmed.data(using: .utf8) else { return }
        try keychain.saveData(data, service: Self.service, account: account)
    }
}
