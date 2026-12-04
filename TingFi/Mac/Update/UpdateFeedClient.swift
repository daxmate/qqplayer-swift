//  ⚠️ 2026-12-04 起更新入口由 Sparkle 接管（见 SparkleUpdater.swift），本文件保留待真机验证后移除。
//
//  UpdateFeedClient.swift
//  TingFi
//
//  并发查询 GitHub Release 与站点清单，合并成一次检查结果。
//  两路各自独立超时/失败：一路成功即可给出结果；两路都失败才报错。
//

import Foundation

struct UpdateFeedClient: Sendable {
    struct Endpoints: Sendable {
        var site: URL
        var github: URL
        var siteTimeout: TimeInterval
        var githubTimeout: TimeInterval

        static let live = Endpoints(
            site: URL(string: "https://www.daxmate.cn/downloads/latest.json")!,
            github: URL(string: "https://api.github.com/repos/daxmate/tingfi/releases/latest")!,
            siteTimeout: 5,
            githubTimeout: 3
        )
    }

    private let endpoints: Endpoints
    private let session: URLSession

    init(endpoints: Endpoints = .live, session: URLSession = .shared) {
        self.endpoints = endpoints
        self.session = session
    }

    func check(currentVersion: UpdateVersion, architecture: UpdateArchitecture) async -> UpdateCheckResult {
        async let sitePayload = fetchData(url: endpoints.site, timeout: endpoints.siteTimeout, headers: [:])
        async let githubPayload = fetchData(
            url: endpoints.github,
            timeout: endpoints.githubTimeout,
            headers: ["Accept": "application/vnd.github+json", "User-Agent": "TingFi-Mac"]
        )
        let siteData = await sitePayload
        let githubData = await githubPayload

        var siteFeed: UpdateFeedParser.SiteFeed?
        var githubFeed: UpdateFeedParser.GitHubFeed?
        var parseFailure: UpdateCheckFailure?

        if let siteData {
            do {
                siteFeed = try UpdateFeedParser.parseSiteFeed(siteData, architecture: architecture)
            } catch {
                parseFailure = UpdateCheckFailure(reason: .invalidResponse, detail: "site: " + String(describing: error))
            }
        }
        if let githubData {
            do {
                githubFeed = try UpdateFeedParser.parseGitHubFeed(githubData, architecture: architecture)
            } catch {
                if parseFailure == nil {
                    parseFailure = UpdateCheckFailure(reason: .invalidResponse, detail: "github: " + String(describing: error))
                }
            }
        }
        guard siteFeed != nil || githubFeed != nil else {
            return .failed(parseFailure ?? UpdateCheckFailure(reason: .network, detail: "no response"))
        }

        // GitHub 资产需要同名 sha256 旁文件才能校验；取不到就不作为可用主源。
        var githubSHA256: String?
        let highest = [siteFeed?.version, githubFeed?.version].compactMap { $0 }.max()
        if let githubFeed, githubFeed.version == highest, let shaURL = githubFeed.sha256URL {
            if let data = await fetchData(url: shaURL, timeout: endpoints.githubTimeout, headers: [:]) {
                githubSHA256 = UpdateFeedParser.sha256(fromSidecar: String(data: data, encoding: .utf8) ?? "")
            }
        }

        return UpdateFeedParser.resolve(
            current: currentVersion,
            architecture: architecture,
            site: siteFeed,
            github: githubFeed,
            githubSHA256: githubSHA256
        )
    }

    private func fetchData(url: URL, timeout: TimeInterval, headers: [String: String]) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        // 检查更新必须拿线上最新结果，不能吃 URLCache 的旧响应。
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }
}
