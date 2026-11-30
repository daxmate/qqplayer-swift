//
//  MacUpdatePolicyTests.swift
//  QQPlayerTests
//
//  下载切源判据 / 24h 自动检查 / 跳过版本 / sha256 已知向量 / 偏好键（全部纯逻辑，不 sleep 不联网）。
//

import Foundation
import Testing

@testable import QQPlayer

struct MacUpdateDownloadPolicyTests {
    private let policy = UpdateDownloadPolicy()

    private func sample(elapsed: TimeInterval, speedKBps: Double, silent: TimeInterval) -> UpdateDownloadPolicy.Sample {
        UpdateDownloadPolicy.Sample(
            elapsed: elapsed,
            averageBytesPerSecond: speedKBps * 1024,
            secondsSinceLastData: silent
        )
    }

    @Test("开始 6s 后平均速度低于 80KB/s：切镜像")
    func switchesOnSlowStart() {
        let action = policy.action(
            for: sample(elapsed: 6.2, speedKBps: 50, silent: 0.2),
            hasSwitched: false,
            hasMirror: true
        )
        #expect(action == .switchToMirror)
    }

    @Test("未满观察窗口的慢速不切")
    func doesNotSwitchBeforeWindow() {
        let action = policy.action(
            for: sample(elapsed: 5.9, speedKBps: 10, silent: 0.2),
            hasSwitched: false,
            hasMirror: true
        )
        #expect(action == .continueDownload)
    }

    @Test("速度正常不切")
    func keepsFastDownload() {
        let action = policy.action(
            for: sample(elapsed: 6.5, speedKBps: 500, silent: 0.1),
            hasSwitched: false,
            hasMirror: true
        )
        #expect(action == .continueDownload)
    }

    @Test("12s 无数据：切镜像")
    func switchesOnNoData() {
        let action = policy.action(
            for: sample(elapsed: 12.5, speedKBps: 0, silent: 12.5),
            hasSwitched: false,
            hasMirror: true
        )
        #expect(action == .switchToMirror)
    }

    @Test("只切一次：已切源后不再切")
    func neverSwitchesTwice() {
        let action = policy.action(
            for: sample(elapsed: 20, speedKBps: 1, silent: 20),
            hasSwitched: true,
            hasMirror: true
        )
        #expect(action == .continueDownload)
    }

    @Test("没有镜像源时不切")
    func doesNotSwitchWithoutMirror() {
        let action = policy.action(
            for: sample(elapsed: 20, speedKBps: 1, silent: 20),
            hasSwitched: false,
            hasMirror: false
        )
        #expect(action == .continueDownload)
    }
}

struct MacUpdateSchedulePolicyTests {
    private let policy = UpdateSchedulePolicy()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("从未检查过 = 到期")
    func neverCheckedIsDue() {
        #expect(policy.isDue(lastCheckAt: nil, now: now))
    }

    @Test("未满 24h 不检查；满 24h 检查")
    func intervalGate() {
        let justUnder = now.addingTimeInterval(-(24 * 60 * 60) + 60)
        #expect(!policy.isDue(lastCheckAt: justUnder, now: now))
        let exactly = now.addingTimeInterval(-(24 * 60 * 60))
        #expect(policy.isDue(lastCheckAt: exactly, now: now))
    }

    @Test("跳过版本：忽略 v 前缀比较；不同版本照常提示")
    func skippedVersionGate() throws {
        let version = try #require(UpdateVersion("2.2.5"))
        #expect(!policy.shouldPresent(version: version, skippedVersion: "2.2.5"))
        #expect(!policy.shouldPresent(version: version, skippedVersion: "v2.2.5"))
        #expect(policy.shouldPresent(version: version, skippedVersion: "2.2.4"))
        #expect(policy.shouldPresent(version: version, skippedVersion: nil))
    }
}

struct MacUpdateSHA256Tests {
    @Test("SHA-256 已知向量：abc")
    func knownVector() {
        let digest = UpdateSHA256.hexDigest(of: Data("abc".utf8))
        #expect(digest == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test("文件流式摘要与内存摘要一致")
    func fileDigestMatchesDataDigest() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("qqplayer-update-sha-" + UUID().uuidString + ".bin")
        defer { try? FileManager.default.removeItem(at: url) }
        let payload = Data("QQPlayer update fixture".utf8)
        try payload.write(to: url)
        let fileDigest = try UpdateSHA256.hexDigest(ofFileAt: url)
        #expect(fileDigest == UpdateSHA256.hexDigest(of: payload))
    }
}

struct MacUpdatePreferencesTests {
    @Test("偏好键名与读写（lastCheckAt / skippedVersion）")
    func preferencesRoundTrip() throws {
        let suite = "MacUpdatePreferencesTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let preferences = UpdatePreferences(defaults: defaults)
        #expect(preferences.lastCheckAt == nil)
        #expect(preferences.skippedVersion == nil)

        let checkedAt = Date(timeIntervalSince1970: 1_700_000_000)
        preferences.markChecked(at: checkedAt)
        let stored = try #require(preferences.lastCheckAt)
        #expect(abs(stored.timeIntervalSince(checkedAt)) < 0.001)

        let version = try #require(UpdateVersion("2.2.5"))
        preferences.skip(version: version)
        #expect(preferences.skippedVersion == "2.2.5")
        #expect(defaults.string(forKey: UpdatePreferences.skippedVersionKey) == "2.2.5")
    }
}
