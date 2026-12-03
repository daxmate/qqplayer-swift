//
//  LastFMSignature.swift
//  TingFi
//
//  Last.fm API 签名（api_sig）。
//
//  协议口径：把所有参与签名的参数按 key 升序排列，拼成 `key + value` 的
//  连续字符串，末尾接 API secret，做 MD5 后取小写十六进制。
//  `api_sig` / `format` / `callback` 不参与签名（Last.fm 文档口径）。
//
//  - 统一用 CryptoKit 的 Insecure.MD5（Last.fm 只支持 MD5，属协议要求）。
//  - 本文件只做纯计算，不读钥匙串、不打日志。
//

import CryptoKit
import Foundation

enum LastFMSignature {
    /// 不参与签名的参数（协议规定）。
    static let excludedKeys: Set<String> = ["api_sig", "format", "callback"]

    /// 计算 api_sig（小写十六进制 MD5）。
    static func signature(for parameters: [String: String], secret: String) -> String {
        let payload = parameters
            .filter { !excludedKeys.contains($0.key) }
            .sorted { $0.key < $1.key }
            .map { $0.key + $0.value }
            .joined() + secret
        let digest = Insecure.MD5.hash(data: Data(payload.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
