//  ⚠️ 2026-12-04 起更新入口由 Sparkle 接管（见 SparkleUpdater.swift），本文件保留待真机验证后移除。
//
//  MacUpdateVerifier.swift
//  TingFi
//  TingFiMac target only.
//
//  下载完成后的两道校验与安装包操作：
//    1. SHA-256 与清单一致（不一致由控制器删文件）；
//    2. Gatekeeper 对 DMG 的签名评估（失败保留文件，允许用户自行打开）。
//  打开/显示安装包也只能在这里发生（视图层不直连系统单例）。
//

import AppKit
import Foundation

enum MacUpdateVerifier {
    struct SignatureVerdict: Equatable, Sendable {
        let ok: Bool
        let detail: String
    }

    /// 异步执行 spctl 评估（Process 不阻塞主线程）。
    static func verifyGatekeeper(dmgURL: URL) async -> SignatureVerdict {
        await Task.detached(priority: .userInitiated) { () -> SignatureVerdict in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/spctl")
            process.arguments = [
                "-a", "-t", "open",
                "--context", "context:primary-signature",
                "-v", dmgURL.path,
            ]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            do {
                try process.run()
            } catch {
                return SignatureVerdict(ok: false, detail: error.localizedDescription)
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let output = (String(data: data, encoding: .utf8) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return SignatureVerdict(ok: process.terminationStatus == 0, detail: output)
        }.value
    }

    static func openInstaller(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    static func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func openURL(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}
