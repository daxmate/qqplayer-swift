//
//  SmartPlaylistRuleTests.swift
//  TingFiTests
//
//  用户自定义智能歌单规则（P1-B6）单测：
//  - JSON 往返（含未知字段 / 版本降级回落空集）
//  - all / any 组合求值
//  - 每类操作符边界（空值、大小写、between 端点、playCount=0、未知 format）
//  - 空条件 / 空名称被拒
//

import Foundation
import Testing

@testable import TingFi

@Suite("智能歌单规则（P1-B6）")
struct SmartPlaylistRuleTests {
    // MARK: - Fixtures

    private func makeTrack(
        stableId: String = "t1",
        albumId: Int64? = 1,
        artistId: Int64? = 1,
        title: String = "Song",
        genre: String? = "Rock",
        durationMs: Int? = 180_000,
        path: String = "/m/song.flac"
    ) -> Track {
        Track(
            id: 1,
            stableId: stableId,
            albumId: albumId,
            artistId: artistId,
            title: title,
            genre: genre,
            trackNo: nil,
            discNo: nil,
            durationMs: durationMs,
            sampleRate: nil,
            bitDepth: nil,
            channels: nil,
            path: path,
            fileSize: nil,
            modificationDate: nil,
            contentHash: nil,
            replaygainTrackGain: nil,
            replaygainAlbumGain: nil,
            replaygainTrackPeak: nil,
            replaygainAlbumPeak: nil,
            replaygainSource: nil,
            replaygainAnalysisState: nil,
            replaygainAnalyzedAt: nil,
            replaygainAlbumAnalysisAt: nil
        )
    }

    private func makeContext(playCount: Int? = 5) -> SmartPlaylistRuleContext {
        var context = SmartPlaylistRuleContext()
        context.albumYearsById = [1: 1980]
        context.albumTitlesById = [1: "Great Album"]
        context.artistNamesById = [1: "The Artist"]
        if let playCount {
            context.playCountsByStableId = ["t1": playCount]
        }
        return context
    }

    // MARK: - JSON

    @Test("JSON 往返保留 id / 名称 / 组合模式 / 条件")
    func jsonRoundTrip() throws {
        let rule = SmartPlaylistRule(
            name: "80s Rock",
            matchMode: .any,
            conditions: [
                SmartPlaylistRuleCondition(field: .genre, matchOperator: .isExactly, text: "Rock"),
                SmartPlaylistRuleCondition(field: .year, matchOperator: .between, number: 1980, upperNumber: 1989),
            ]
        )
        let data = try JSONEncoder().encode(rule)
        let decoded = try JSONDecoder().decode(SmartPlaylistRule.self, from: data)
        #expect(decoded == rule)
    }

    @Test("未知字段被忽略，已知字段照常解码")
    func jsonIgnoresUnknownFields() throws {
        let json = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "name": "Imported",
          "matchMode": "all",
          "conditions": [
            {
              "id": "22222222-2222-2222-2222-222222222222",
              "field": "title",
              "operator": "contains",
              "text": "Love",
              "futureField": 42
            }
          ],
          "unknownTopLevel": true
        }
        """
        let decoded = try JSONDecoder().decode(SmartPlaylistRule.self, from: Data(json.utf8))
        #expect(decoded.name == "Imported")
        #expect(decoded.conditions.count == 1)
        #expect(decoded.conditions[0].text == "Love")
    }

    @Test("版本高于当前：load 回落空集且不崩")
    func versionDowngradeFallsBackToEmpty() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("smart-rule-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("rules.json")

        let futureDocument = SmartPlaylistRuleDocument(
            version: SmartPlaylistRuleStore.currentVersion + 1,
            rules: [SmartPlaylistRule(name: "Future", conditions: [SmartPlaylistRuleCondition()])]
        )
        let encoder = JSONEncoder()
        try encoder.encode(futureDocument).write(to: url)

        #expect(SmartPlaylistRuleStore.load(from: url).isEmpty)

        #expect(SmartPlaylistRuleStore.load(from: directory.appendingPathComponent("missing.json")).isEmpty)
    }

    @Test("保存后可读回（含增删改查纯数组操作）")
    func saveAndLoad() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("smart-rule-save-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("rules.json")

        let rule = SmartPlaylistRule(name: "Saved", conditions: [
            SmartPlaylistRuleCondition(field: .title, matchOperator: .contains, text: "a"),
        ])
        #expect(SmartPlaylistRuleStore.save([rule], to: url))
        #expect(SmartPlaylistRuleStore.load(from: url) == [rule])

        let updated = SmartPlaylistRuleStore.upserting(rule, into: [rule, SmartPlaylistRule(name: "Other")])
        #expect(updated.count == 2)
        let removed = SmartPlaylistRuleStore.removing(id: rule.id, from: updated)
        #expect(removed.count == 1)
    }

    // MARK: - 求值

    @Test("all：全部条件满足才命中")
    func allMode() {
        let rule = SmartPlaylistRule(matchMode: .all, conditions: [
            SmartPlaylistRuleCondition(field: .genre, matchOperator: .isExactly, text: "rock"),
            SmartPlaylistRuleCondition(field: .year, matchOperator: .atLeast, number: 1970),
        ])
        let track = makeTrack()
        #expect(rule.evaluate(track: track, context: makeContext()))
        #expect(!rule.evaluate(track: makeTrack(title: "Song", genre: "Jazz"), context: makeContext()))
    }

    @Test("any：任一条件满足即命中")
    func anyMode() {
        let rule = SmartPlaylistRule(matchMode: .any, conditions: [
            SmartPlaylistRuleCondition(field: .genre, matchOperator: .isExactly, text: "Jazz"),
            SmartPlaylistRuleCondition(field: .playCount, matchOperator: .atLeast, number: 5),
        ])
        #expect(rule.evaluate(track: makeTrack(), context: makeContext(playCount: 5)))
        #expect(!rule.evaluate(track: makeTrack(), context: makeContext(playCount: 0)))
    }

    @Test("文本：大小写不敏感、空值不命中、空条件值非法")
    func textOperators() {
        let track = makeTrack(title: "Love Story")
        let contains = SmartPlaylistRuleCondition(field: .title, matchOperator: .contains, text: "LOVE")
        #expect(contains.matches(track: track, context: makeContext()))

        let empty = SmartPlaylistRuleCondition(field: .title, matchOperator: .contains, text: "   ")
        #expect(!empty.isValid)
        #expect(!empty.matches(track: track, context: makeContext()))

        let isNot = SmartPlaylistRuleCondition(field: .title, matchOperator: .isNot, text: "Another Song")
        #expect(isNot.matches(track: track, context: makeContext()))
        let isSame = SmartPlaylistRuleCondition(field: .title, matchOperator: .isExactly, text: "love story")
        #expect(isSame.matches(track: track, context: makeContext()))
    }

    @Test("artist / album 走上下文批量数据")
    func artistAndAlbumUseContext() {
        let track = makeTrack()
        let artist = SmartPlaylistRuleCondition(field: .artist, matchOperator: .contains, text: "artist")
        let album = SmartPlaylistRuleCondition(field: .album, matchOperator: .isExactly, text: "great album")
        #expect(artist.matches(track: track, context: makeContext()))
        #expect(album.matches(track: track, context: makeContext()))
        #expect(!album.matches(track: makeTrack(albumId: 99), context: makeContext()))
    }

    @Test("format 走 TrackSorting 派生值；未知格式在 isNot 下视为不相等")
    func formatOperators() {
        let flac = makeTrack(path: "/m/song.flac")
        let contains = SmartPlaylistRuleCondition(field: .format, matchOperator: .isExactly, text: "flac")
        #expect(contains.matches(track: flac, context: makeContext()))

        let unknown = makeTrack(path: "/m/noext")
        #expect(!contains.matches(track: unknown, context: makeContext()))
        let isNot = SmartPlaylistRuleCondition(field: .format, matchOperator: .isNot, text: "FLAC")
        #expect(isNot.matches(track: unknown, context: makeContext()))
    }

    @Test("数值：between 端点包含、atMost / atLeast 边界、playCount=0")
    func numericOperators() {
        let track = makeTrack(durationMs: 120_000)
        let between = SmartPlaylistRuleCondition(field: .durationSec, matchOperator: .between, number: 120, upperNumber: 180)
        #expect(between.matches(track: track, context: makeContext()))

        let outside = SmartPlaylistRuleCondition(field: .year, matchOperator: .between, number: 1990, upperNumber: 1999)
        #expect(!outside.matches(track: track, context: makeContext()))

        let atLeast = SmartPlaylistRuleCondition(field: .year, matchOperator: .atLeast, number: 1980)
        #expect(atLeast.matches(track: track, context: makeContext()))
        let atMost = SmartPlaylistRuleCondition(field: .year, matchOperator: .atMost, number: 1979)
        #expect(!atMost.matches(track: track, context: makeContext()))

        let zeroPlays = SmartPlaylistRuleCondition(field: .playCount, matchOperator: .atMost, number: 0)
        #expect(zeroPlays.matches(track: track, context: makeContext(playCount: 0)))
        let onePlay = SmartPlaylistRuleCondition(field: .playCount, matchOperator: .atLeast, number: 1)
        #expect(!onePlay.matches(track: track, context: makeContext(playCount: 0)))
    }

    @Test("非法规则：空条件 / 空名称 / 反向 between 都不合法，且求值为 false")
    func invalidRules() {
        let emptyConditions = SmartPlaylistRule(name: "Empty")
        #expect(!emptyConditions.isValid)
        #expect(!emptyConditions.evaluate(track: makeTrack(), context: makeContext()))

        let emptyName = SmartPlaylistRule(name: "   ", conditions: [
            SmartPlaylistRuleCondition(field: .title, matchOperator: .contains, text: "a"),
        ])
        #expect(!emptyName.isValid)

        let reversed = SmartPlaylistRuleCondition(field: .year, matchOperator: .between, number: 2000, upperNumber: 1990)
        #expect(!reversed.isValid)

        let numericOperatorOnText = SmartPlaylistRuleCondition(field: .title, matchOperator: .atLeast, number: 1)
        #expect(!numericOperatorOnText.isValid)
    }
}
