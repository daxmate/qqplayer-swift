//
//  MacUpdateVersionTests.swift
//  QQPlayerTests
//
//  macOS 自动更新的版本比较（纯逻辑防回归）：
//  数字段比较 2.2.10 > 2.2.9；v 前缀/后缀/末尾 0 段按语义相等；非法输入返回 nil。
//

import Foundation
import Testing

@testable import QQPlayer

struct MacUpdateVersionTests {
    @Test("按数字段比较：2.2.10 大于 2.2.9（不是字典序）")
    func comparesNumerically() throws {
        let older = try #require(UpdateVersion("2.2.9"))
        let newer = try #require(UpdateVersion("2.2.10"))
        #expect(older < newer)
        #expect(!(newer < older))
    }

    @Test("语义相等：v 前缀 / 非数字后缀 / 末尾缺省 0 段")
    func equalityNormalizesTagShape() throws {
        let plain = try #require(UpdateVersion("2.2.4"))
        let prefixed = try #require(UpdateVersion("v2.2.4"))
        let suffixed = try #require(UpdateVersion("2.2.4-beta"))
        let padded = try #require(UpdateVersion("2.2.4.0"))
        #expect(plain == prefixed)
        #expect(plain == suffixed)
        #expect(plain == padded)
    }

    @Test("当前版本更高或相等都不算有更新")
    func currentHigherIsNotOlder() throws {
        let current = try #require(UpdateVersion("2.3.0"))
        let latest = try #require(UpdateVersion("2.2.9"))
        #expect(latest < current)
        #expect(!(current < latest))
        #expect(latest != current)
    }

    @Test("displayString 去掉 v 前缀与后缀")
    func displayStringIsNormalized() throws {
        let version = try #require(UpdateVersion("v2.2.4-rc1"))
        #expect(version.displayString == "2.2.4")
    }

    @Test("空串与非数字输入返回 nil")
    func invalidInputsAreRejected() {
        #expect(UpdateVersion("") == nil)
        #expect(UpdateVersion("   ") == nil)
        #expect(UpdateVersion("beta") == nil)
        #expect(UpdateVersion("v") == nil)
    }
}
