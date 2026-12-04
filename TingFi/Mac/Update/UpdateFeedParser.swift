//  ⚠️ 2026-12-04 起更新入口由 Sparkle 接管（见 SparkleUpdater.swift），本文件保留待真机验证后移除。
//
//  UpdateFeedParser.swift
//  TingFi
//
//  两条更新源的 JSON 解析与结果合并（纯函数：只吃 Data / 返回模型，不联网）。
//  契约见任务包 3 节：
//    · 站点 GET https://www.daxmate.cn/downloads/latest.json
//    · GitHub GET /repos/daxmate/tingfi/releases/latest
//  资产名为 TingFi-（旧版 TingFi-）版本-架构.dmg，两类都认；sha256 旁文件同名加 .sha256 后缀。
//

import Foundation

enum UpdateFeedParserError: Error, Equatable {
    case invalidJSON
    case missingVersion
    case missingAsset(String)
}

enum UpdateFeedParser {
    // MARK: - 站点清单

    struct SiteFeed: Equatable, Sendable {
        let version: UpdateVersion
        let notesMarkdown: String
        let releasePageURL: URL?
        let assets: [UpdateArchitecture: UpdateAsset]

        func asset(for architecture: UpdateArchitecture) -> UpdateAsset? {
            assets[architecture]
        }
    }

    // MARK: - GitHub Release

    struct GitHubFeed: Equatable, Sendable {
        let version: UpdateVersion
        let notesMarkdown: String
        let releasePageURL: URL?
        let downloadURL: URL
        /// 同名 .sha256 资产的下载地址（资产清单里没有时为 nil）。
        let sha256URL: URL?
        let byteCount: Int64?
    }

    // MARK: - 解析

    static func parseSiteFeed(_ data: Data, architecture: UpdateArchitecture) throws -> SiteFeed {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw UpdateFeedParserError.invalidJSON
        }
        guard let versionRaw = root["version"] as? String, let version = UpdateVersion(versionRaw) else {
            throw UpdateFeedParserError.missingVersion
        }
        var assets: [UpdateArchitecture: UpdateAsset] = [:]
        if let rawAssets = root["assets"] as? [String: Any] {
            for arch in UpdateArchitecture.allCases {
                guard let entry = rawAssets[arch.rawValue] as? [String: Any],
                      let urlString = entry["url"] as? String,
                      let url = URL(string: urlString),
                      let shaRaw = entry["sha256"] as? String,
                      let sha = normalizedSHA256(shaRaw)
                else { continue }
                assets[arch] = UpdateAsset(url: url, sha256: sha, byteCount: int64(entry["size"]))
            }
        }
        return SiteFeed(
            version: version,
            notesMarkdown: root["notesMarkdown"] as? String ?? "",
            releasePageURL: url(root["releasePageURL"]),
            assets: assets
        )
    }

    static func parseGitHubFeed(_ data: Data, architecture: UpdateArchitecture) throws -> GitHubFeed {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw UpdateFeedParserError.invalidJSON
        }
        guard let tag = root["tag_name"] as? String, let version = UpdateVersion(tag) else {
            throw UpdateFeedParserError.missingVersion
        }
        let entries: [AssetEntry] = (root["assets"] as? [[String: Any]] ?? []).compactMap { raw in
            guard let name = raw["name"] as? String,
                  let urlString = raw["browser_download_url"] as? String,
                  let url = URL(string: urlString)
            else { return nil }
            return AssetEntry(name: name, url: url, byteCount: int64(raw["size"]))
        }
        guard let dmg = selectDMG(entries, version: version, architecture: architecture) else {
            throw UpdateFeedParserError.missingAsset(architecture.rawValue)
        }
        let sidecar = entries.first { $0.name == dmg.name + ".sha256" }
            ?? entries.first { $0.name.hasSuffix(".sha256") && $0.name.hasPrefix(String(dmg.name.dropLast(4))) }
        return GitHubFeed(
            version: version,
            notesMarkdown: root["body"] as? String ?? "",
            releasePageURL: url(root["html_url"]),
            downloadURL: dmg.url,
            sha256URL: sidecar?.url,
            byteCount: dmg.byteCount
        )
    }

    /// sha256 旁文本解析：取首个 64 位 hex 片段（大小写归一为小写）。
    static func sha256(fromSidecar text: String) -> String? {
        for token in text.split(whereSeparator: { $0.isWhitespace }) {
            if let normalized = normalizedSHA256(String(token)) { return normalized }
        }
        return nil
    }

    // MARK: - 合并

    /// 选版本更高的一路，GitHub body 优先、站点 notes 兜底；两路资产各自保留。
    static func resolve(
        current: UpdateVersion,
        architecture: UpdateArchitecture,
        site: SiteFeed?,
        github: GitHubFeed?,
        githubSHA256: String?
    ) -> UpdateCheckResult {
        guard site != nil || github != nil else {
            return .failed(UpdateCheckFailure(reason: .network, detail: "no feed available"))
        }
        let versions = [site?.version, github?.version].compactMap { $0 }
        guard let highest = versions.max() else {
            return .failed(UpdateCheckFailure(reason: .invalidResponse, detail: "no version"))
        }
        guard highest > current else { return .upToDate(current: current) }

        let siteAsset = (site?.version == highest) ? site?.asset(for: architecture) : nil
        var githubAsset: UpdateAsset?
        if let github, github.version == highest, let sha = githubSHA256 {
            githubAsset = UpdateAsset(url: github.downloadURL, sha256: sha, byteCount: github.byteCount)
        }
        guard githubAsset != nil || siteAsset != nil else {
            return .failed(UpdateCheckFailure(reason: .missingAsset, detail: "version " + highest.displayString))
        }

        let trimmedGitHubBody = github?.notesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedSiteNotes = site?.notesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let notes: String
        if let github, github.version == highest, !trimmedGitHubBody.isEmpty {
            notes = github.notesMarkdown
        } else if !trimmedSiteNotes.isEmpty {
            notes = site?.notesMarkdown ?? ""
        } else {
            notes = github?.notesMarkdown ?? site?.notesMarkdown ?? ""
        }

        let releasePageURL = github?.version == highest ? github?.releasePageURL : site?.releasePageURL
        return .available(
            UpdateRelease(
                version: highest,
                notesMarkdown: notes,
                releasePageURL: releasePageURL,
                githubAsset: githubAsset,
                siteAsset: siteAsset
            )
        )
    }

    // MARK: - 内部

    private struct AssetEntry {
        let name: String
        let url: URL
        let byteCount: Int64?
    }

    /// 资产名优先精确匹配 TingFi-版本-架构.dmg（旧版为 TingFi-版本-架构.dmg，两类都认），
    /// 其次同架构后缀兜底。
    private static func selectDMG(
        _ entries: [AssetEntry],
        version: UpdateVersion,
        architecture: UpdateArchitecture
    ) -> AssetEntry? {
        let nameSuffix = "-" + version.displayString + "-" + architecture.rawValue + ".dmg"
        for prefix in ["TingFi", "TingFi"] {
            let exactName = prefix + nameSuffix
            if let exact = entries.first(where: { $0.name.caseInsensitiveCompare(exactName) == .orderedSame }) {
                return exact
            }
        }
        let dmgEntries = entries.filter { $0.name.lowercased().hasSuffix(".dmg") }
        let arch = architecture.rawValue.lowercased()
        return dmgEntries.first { $0.name.lowercased().hasSuffix("-" + arch + ".dmg") }
            ?? dmgEntries.first { $0.name.lowercased().contains(arch) }
    }

    private static func normalizedSHA256(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.count == 64 else { return nil }
        let hexDigits = CharacterSet(charactersIn: "0123456789abcdef")
        guard trimmed.unicodeScalars.allSatisfy({ hexDigits.contains($0) }) else { return nil }
        return trimmed
    }

    private static func int64(_ raw: Any?) -> Int64? {
        (raw as? NSNumber)?.int64Value
    }

    private static func url(_ raw: Any?) -> URL? {
        (raw as? String).flatMap(URL.init(string:))
    }
}
