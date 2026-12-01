//
//  MacUpdateFeedTests.swift
//  QQPlayerTests
//
//  更新源解析（不联网，全部 fixture）：
//  站点 latest.json / GitHub releases latest / sha256 旁文本 / 版本合并与说明回退。
//

import Foundation
import Testing

@testable import QQPlayer

struct MacUpdateFeedTests {
    private static let shaArm = String(repeating: "a", count: 64)
    private static let shaIntel = String(repeating: "b", count: 64)

    private static func siteJSON(version: String = "2.2.4", notes: String = "site notes", includeArm: Bool = true) -> Data {
        let arm = includeArm
            ? "{\"url\":\"https://www.daxmate.cn/downloads/QQPlayer-\(version)-arm64.dmg\",\"sha256\":\"\(shaArm)\",\"size\":12345602}"
            : "null"
        let json = """
        {
          "schemaVersion": 1,
          "app": "qqplayer-mac",
          "version": "\(version)",
          "publishedAt": "2026-11-30T05:02:34Z",
          "notesMarkdown": "\(notes)",
          "releasePageURL": "https://github.com/daxmate/qqplayer-swift/releases/tag/v\(version)",
          "assets": {
            "arm64": \(arm),
            "x86_64": {"url":"https://www.daxmate.cn/downloads/QQPlayer-\(version)-x86_64.dmg","sha256":"\(shaIntel)","size":13150363}
          }
        }
        """
        return Data(json.utf8)
    }

    private static func githubJSON(
        version: String = "2.2.5",
        body: String = "### Fixes - Bug",
        includeArm: Bool = true,
        armAssetNames: [String] = []
    ) -> Data {
        var assets: [String] = []
        if includeArm {
            let names = armAssetNames.isEmpty ? ["QQPlayer-\(version)-arm64.dmg"] : armAssetNames
            for name in names {
                assets.append("{\"name\":\"\(name)\",\"browser_download_url\":\"https://github.com/daxmate/qqplayer-swift/releases/download/v\(version)/\(name)\",\"size\":4567}")
                assets.append("{\"name\":\"\(name).sha256\",\"browser_download_url\":\"https://github.com/daxmate/qqplayer-swift/releases/download/v\(version)/\(name).sha256\"}")
            }
        }
        let json = """
        {
          "tag_name": "v\(version)",
          "body": "\(body)",
          "html_url": "https://github.com/daxmate/qqplayer-swift/releases/tag/v\(version)",
          "assets": [\(assets.joined(separator: ","))]
        }
        """
        return Data(json.utf8)
    }

    @Test("站点清单解析：版本 / 说明 / 架构资产与 sha256")
    func parsesSiteFeed() throws {
        let feed = try UpdateFeedParser.parseSiteFeed(Self.siteJSON(), architecture: .arm64)
        #expect(feed.version == UpdateVersion("2.2.4"))
        #expect(feed.notesMarkdown == "site notes")
        let asset = try #require(feed.asset(for: .arm64))
        #expect(asset.sha256 == Self.shaArm)
        #expect(asset.byteCount == 12_345_602)
        #expect(asset.url.lastPathComponent == "QQPlayer-2.2.4-arm64.dmg")
        #expect(feed.asset(for: .x86_64)?.sha256 == Self.shaIntel)
    }

    @Test("GitHub JSON：tag / body / 架构 dmg / 同名 sha256 旁文件")
    func parsesGitHubFeed() throws {
        let feed = try UpdateFeedParser.parseGitHubFeed(Self.githubJSON(), architecture: .arm64)
        #expect(feed.version == UpdateVersion("v2.2.5"))
        #expect(feed.notesMarkdown == "### Fixes - Bug")
        #expect(feed.downloadURL.lastPathComponent == "QQPlayer-2.2.5-arm64.dmg")
        #expect(feed.sha256URL?.lastPathComponent == "QQPlayer-2.2.5-arm64.dmg.sha256")
        #expect(feed.byteCount == 4567)
    }

    @Test("GitHub 资产：仅 TingFi 前缀时选中")
    func parsesTingFiAssetName() throws {
        let json = Self.githubJSON(armAssetNames: ["TingFi-2.2.5-arm64.dmg"])
        let feed = try UpdateFeedParser.parseGitHubFeed(json, architecture: .arm64)
        #expect(feed.downloadURL.lastPathComponent == "TingFi-2.2.5-arm64.dmg")
        #expect(feed.sha256URL?.lastPathComponent == "TingFi-2.2.5-arm64.dmg.sha256")
    }

    @Test("GitHub 资产：TingFi 与旧 QQPlayer 同名并存时优先 TingFi")
    func prefersTingFiOverLegacyQQPlayer() throws {
        let json = Self.githubJSON(armAssetNames: [
            "QQPlayer-2.2.5-arm64.dmg",
            "TingFi-2.2.5-arm64.dmg",
        ])
        let feed = try UpdateFeedParser.parseGitHubFeed(json, architecture: .arm64)
        #expect(feed.downloadURL.lastPathComponent == "TingFi-2.2.5-arm64.dmg")
        #expect(feed.sha256URL?.lastPathComponent == "TingFi-2.2.5-arm64.dmg.sha256")
    }

    @Test("GitHub 资产：仅旧 QQPlayer 前缀时仍兼容选中")
    func fallsBackToLegacyQQPlayerAssetName() throws {
        let json = Self.githubJSON(armAssetNames: ["QQPlayer-2.2.5-arm64.dmg"])
        let feed = try UpdateFeedParser.parseGitHubFeed(json, architecture: .arm64)
        #expect(feed.downloadURL.lastPathComponent == "QQPlayer-2.2.5-arm64.dmg")
        #expect(feed.sha256URL?.lastPathComponent == "QQPlayer-2.2.5-arm64.dmg.sha256")
    }

    @Test("GitHub 资产：名字大小写混写也能命中")
    func matchesAssetNameCaseInsensitively() throws {
        let json = Self.githubJSON(armAssetNames: ["tingfi-2.2.5-ARM64.dmg"])
        let feed = try UpdateFeedParser.parseGitHubFeed(json, architecture: .arm64)
        #expect(feed.downloadURL.lastPathComponent == "tingfi-2.2.5-ARM64.dmg")
        #expect(feed.sha256URL?.lastPathComponent == "tingfi-2.2.5-ARM64.dmg.sha256")
    }

    @Test("GitHub 缺当前架构资产时报错")
    func githubMissingArchitectureAssetThrows() {
        #expect(throws: UpdateFeedParserError.self) {
            try UpdateFeedParser.parseGitHubFeed(Self.githubJSON(includeArm: false), architecture: .arm64)
        }
    }

    @Test("sha256 旁文本解析：取首个 64 位 hex，大小写归一")
    func parsesSidecarText() {
        let text = "  " + Self.shaArm.uppercased() + "  QQPlayer-2.2.5-arm64.dmg\n"
        #expect(UpdateFeedParser.sha256(fromSidecar: text) == Self.shaArm)
        #expect(UpdateFeedParser.sha256(fromSidecar: "abc 123") == nil)
        #expect(UpdateFeedParser.sha256(fromSidecar: String(repeating: "z", count: 64)) == nil)
    }

    @Test("合并：GitHub 版本更高时用其资产，说明空则回退站点 notes")
    func resolvesHigherGitHubAndFallsBackToSiteNotes() throws {
        let site = try UpdateFeedParser.parseSiteFeed(Self.siteJSON(), architecture: .arm64)
        let github = try UpdateFeedParser.parseGitHubFeed(Self.githubJSON(body: ""), architecture: .arm64)
        let result = UpdateFeedParser.resolve(
            current: try #require(UpdateVersion("2.2.3")),
            architecture: .arm64,
            site: site,
            github: github,
            githubSHA256: Self.shaArm
        )
        guard case .available(let release) = result else {
            Issue.record("应判为有更新，实际：\(result)")
            return
        }
        #expect(release.version == UpdateVersion("2.2.5"))
        #expect(release.notesMarkdown == "site notes")
        #expect(release.githubAsset?.sha256 == Self.shaArm)
        #expect(release.siteAsset == nil)
    }

    @Test("合并：GitHub body 非空时优先使用")
    func githubBodyWinsWhenPresent() throws {
        let github = try UpdateFeedParser.parseGitHubFeed(Self.githubJSON(body: "### Fixes"), architecture: .arm64)
        let result = UpdateFeedParser.resolve(
            current: try #require(UpdateVersion("2.2.3")),
            architecture: .arm64,
            site: nil,
            github: github,
            githubSHA256: Self.shaArm
        )
        guard case .available(let release) = result else {
            Issue.record("应判为有更新，实际：\(result)")
            return
        }
        #expect(release.notesMarkdown == "### Fixes")
    }

    @Test("合并：两路都没有可用资产时返回 missingAsset")
    func resolvesMissingAsset() throws {
        let site = try UpdateFeedParser.parseSiteFeed(Self.siteJSON(includeArm: false), architecture: .arm64)
        let result = UpdateFeedParser.resolve(
            current: try #require(UpdateVersion("2.2.3")),
            architecture: .arm64,
            site: site,
            github: nil,
            githubSHA256: nil
        )
        guard case .failed(let failure) = result else {
            Issue.record("应判为失败，实际：\(result)")
            return
        }
        #expect(failure.reason == .missingAsset)
    }

    @Test("合并：最高版本不高于当前时判为已是最新")
    func resolvesUpToDate() throws {
        let site = try UpdateFeedParser.parseSiteFeed(Self.siteJSON(version: "2.2.4"), architecture: .arm64)
        let current = try #require(UpdateVersion("2.2.4"))
        let result = UpdateFeedParser.resolve(
            current: current,
            architecture: .arm64,
            site: site,
            github: nil,
            githubSHA256: nil
        )
        #expect(result == .upToDate(current: current))
    }

    @Test("两路都不可达时返回 network 失败")
    func resolvesNoFeed() throws {
        let result = UpdateFeedParser.resolve(
            current: try #require(UpdateVersion("2.2.4")),
            architecture: .arm64,
            site: nil,
            github: nil,
            githubSHA256: nil
        )
        guard case .failed(let failure) = result else {
            Issue.record("应判为失败，实际：\(result)")
            return
        }
        #expect(failure.reason == .network)
    }
}
