//
//  LyricAlignmentAlignerTests.swift
//  TingFiTests
//
//  纯逻辑对齐器：完美匹配 / 常数偏移 / 漏句插值 / 重复副歌 / 单调与边界 / 全不匹配。
//

import Foundation
import Testing

@testable import TingFi
struct LyricAlignmentAlignerTests {
    private func line(_ text: String, _ prior: TimeInterval?) -> LyricAlignmentAligner.LineInput {
        LyricAlignmentAligner.LineInput(text: text, priorStart: prior)
    }

    private func token(_ text: String, _ start: TimeInterval, _ end: TimeInterval) -> AsrToken {
        AsrToken(text: text, start: start, end: end)
    }

    @Test("完美匹配：行时间贴 ASR，全部非插值")
    func perfectMatch() throws {
        let lines = [line("第一句歌词", 0), line("第二句歌词", 2)]
        let tokens = [token("第一句歌词", 0.2, 1.8), token("第二句歌词", 2.2, 3.8)]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 10,
            simplifyChinese: false
        )

        #expect(result.matchedCount == 2)
        #expect(abs(result.lines[0].start - 0.2) < 0.02)
        #expect(abs(result.lines[1].start - 2.2) < 0.02)
        #expect(abs(result.lines[0].similarity - 1) < 0.001)
        #expect(result.lines.allSatisfy { !$0.isInterpolated })
    }

    @Test("整体常数偏移：原时间比音频晚 3.7s → offset ≈ −3.7，输出贴 ASR")
    func constantOffset() throws {
        let lines = [line("第一句歌词", 3.7), line("第二句歌词", 5.7)]
        let tokens = [token("第一句歌词", 0, 2), token("第二句歌词", 2, 4)]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 10,
            simplifyChinese: false
        )

        #expect(abs(result.medianOffset + 3.7) < 0.05)
        #expect(abs(result.lines[0].start - 0) < 0.02)
        #expect(abs(result.lines[1].start - 2) < 0.02)
        #expect(result.matchedCount == 2)
    }

    @Test("ASR 漏一整句：该行插值且夹在邻居之间")
    func missingLineInterpolates() throws {
        // 三行用完全不同字面，避免「半句相同」被 DP 判成部分命中。
        let lines = [line("春风吹过山岗", 0), line("夏雨落在窗前", 2), line("秋叶飘零无声", 4)]
        let tokens = [token("春风吹过山岗", 0, 2), token("秋叶飘零无声", 4, 6)]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 10,
            simplifyChinese: false
        )

        #expect(result.matchedCount == 2)
        let middle = result.lines[1]
        #expect(middle.isInterpolated)
        #expect(middle.start >= result.lines[0].end - 0.001)
        #expect(middle.end <= result.lines[2].start + 0.001)
        #expect(result.lines[2].start >= result.lines[0].end)
    }

    @Test("重复副歌（同文本 3 次）按位置单调分配，不塌到第一处")
    func repeatedChorus() throws {
        let chorus = "副歌部分"
        let verse = "尾声段落"
        var lines: [LyricAlignmentAligner.LineInput] = []
        var tokens: [AsrToken] = []
        for round in 0 ..< 3 {
            let base = Double(round) * 10
            lines.append(line(chorus, base))
            lines.append(line(verse, base + 2))
            tokens.append(token(chorus, base, base + 1.8))
            tokens.append(token(verse, base + 2, base + 3.8))
        }

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 30,
            simplifyChinese: false
        )

        #expect(result.matchedCount == 6)
        let starts = result.lines.map(\.start)
        for index in 1 ..< starts.count {
            #expect(starts[index] > starts[index - 1])
        }
        #expect(abs(starts[4] - 20) < 0.02)
    }

    @Test("输出严格单调不重叠，且全部落在 [0, duration]")
    func monotonicWithinDuration() throws {
        let lines = [
            line("第一句歌词", 0),
            line("第二句歌词", 2),
            line("第三句歌词", 4),
            line("第四句歌词", 6),
        ]
        // 一个超长 token 把前两行挤到一起，逼出插值与单调化。
        let tokens = [token("第一句歌词", 0.1, 3.9), token("第四句歌词", 4.1, 6.5)]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 9,
            simplifyChinese: false
        )

        for (index, aligned) in result.lines.enumerated() {
            #expect(aligned.start >= 0)
            #expect(aligned.end <= 9 + 0.001)
            #expect(aligned.end >= aligned.start)
            if index > 0 {
                #expect(aligned.start >= result.lines[index - 1].end - 0.001)
            }
        }
    }

    @Test("完全无匹配：抛 alignmentFailed")
    func noMatchThrows() {
        let lines = [line("完全不同的词句", 0)]
        let tokens = [token("zzz qqq", 0, 2)]

        #expect(throws: LyricAlignmentError.alignmentFailed) {
            _ = try LyricAlignmentAligner.align(
                lines: lines,
                tokens: tokens,
                duration: 10,
                simplifyChinese: false
            )
        }
    }

    @Test("统计字段：命中字符数与字符总数随对齐结果给出")
    func coverageFields() throws {
        let lines = [line("第一句歌词", 0), line("第二句歌词", 2)]
        let tokens = [token("第一句歌词", 0.2, 1.8), token("第二句歌词", 2.2, 3.8)]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 10,
            simplifyChinese: false
        )

        #expect(result.matchedCharacters == 10)
        #expect(result.characterCount == 10)
        #expect(result.matchedCharacters <= result.characterCount)
    }

    @Test("告警：锚点不足（<3 行）时报告覆盖率偏低")
    func warnsWhenTooFewAnchors() throws {
        let lines = [
            line("甲乙丙丁戊己庚辛壬癸", 0),
            line("子丑寅卯辰巳午未申酉", 2),
            line("天地玄黄宇宙洪荒日月", 4),
            line("金木水火土风雨雷电霜", 6),
        ]
        let tokens = [token("甲乙丙丁戊己庚辛壬癸", 0.1, 1.9)]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 20,
            simplifyChinese: false
        )

        #expect(result.matchedCount == 1)
        #expect(result.warnings.contains { $0.contains("低质判据触发") })
    }

    @Test("告警：覆盖率与锚点都够时不提示低质")
    func noWarningWhenCoverageAndAnchorsPass() throws {
        let lines = [
            line("甲乙丙丁戊己庚辛壬癸", 0),
            line("子丑寅卯辰巳午未申酉", 2),
            line("天地玄黄宇宙洪荒日月", 4),
            line("金木水火土风雨雷电霜", 6),
            line("东南西北中春夏秋冬寒", 8),
        ]
        let tokens = [
            token("甲乙丙丁戊己庚辛壬癸", 0.1, 1.9),
            token("子丑寅卯辰巳午未申酉", 2.1, 3.9),
            token("天地玄黄宇宙洪荒日月", 4.1, 5.9),
        ]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 20,
            simplifyChinese: false
        )

        #expect(result.matchedCount == 3)
        #expect(abs(Double(result.matchedCharacters) / Double(result.characterCount) - 0.6) < 0.0001)
        #expect(!result.warnings.contains { $0.contains("低质判据触发") })
    }

    // MARK: - P0-3 最短可读时长与后推

    @Test("连续短行：0.2s 闪烁被后推到 ≥0.8s，且严格单调")
    func shortHitsPushForward() throws {
        let lines = [line("甲乙", 0), line("丙丁", 0.2), line("戊己", 0.4)]
        let tokens = [
            token("甲乙", 0, 0.2),
            token("丙丁", 0.2, 0.4),
            token("戊己", 0.4, 0.6),
        ]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 30,
            simplifyChinese: false
        )

        for index in result.lines.indices {
            let current = result.lines[index]
            if index > 0 {
                #expect(current.start >= result.lines[index - 1].end - 0.001)
            }
            #expect(current.end - current.start >= 0.8 - 0.001)
        }
    }

    @Test("超长行：ASR 只命中开头 0.5s，输出仍给足 0.8s")
    func longLineGetsMinimumDisplayDuration() throws {
        let text = "天地玄黄宇宙洪荒日月盈昃辰宿列张寒来暑往秋收冬藏"
        let result = try LyricAlignmentAligner.align(
            lines: [line(text, 0)],
            tokens: [token(text, 0, 0.5)],
            duration: 30,
            simplifyChinese: false
        )

        #expect(result.lines.count == 1)
        #expect(result.lines[0].end - result.lines[0].start >= 0.8 - 0.001)
    }

    @Test("末段密集：受 duration limit 截断，不越过结尾")
    func denseTailClampsToDuration() throws {
        let lines = [line("甲乙", 8.6), line("丙丁", 8.8), line("戊己", 9.0)]
        let tokens = [
            token("甲乙", 9.0, 9.2),
            token("丙丁", 9.2, 9.4),
            token("戊己", 9.4, 9.6),
        ]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 9.5,
            simplifyChinese: false
        )

        for index in result.lines.indices {
            #expect(result.lines[index].start <= 9.5 + 0.001)
            #expect(result.lines[index].end <= 9.5 + 0.001)
            if index > 0 {
                #expect(result.lines[index].start >= result.lines[index - 1].end - 0.001)
            }
        }
    }
}
