//
//  ActionButtonStyleTests.swift
//  TingFiTests
//
//  动作条按钮外观（图标 / 文字 / 图标+文字）持久化防回归（2026-12-02）：
//  默认 .icon、非法原始值回落 .icon、@AppStorage 同键写读往返。
//  UserDefaults 用独立 suite，不污染标准域。
//

import Foundation
import Testing

@testable import TingFi

@Suite("动作条按钮外观")
struct ActionButtonStyleTests {
    /// 独立 suite：测试之间隔离，且不写标准域。
    private static let suiteName = "ActionButtonStyleTests"

    private func makeDefaults() -> UserDefaults {
        let defaults = UserDefaults(suiteName: Self.suiteName) ?? .standard
        defaults.removePersistentDomain(forName: Self.suiteName)
        return defaults
    }

    @Test("无持久值：默认图标")
    func defaultsToIcon() {
        #expect(ActionButtonStyle.resolved(from: nil) == .icon)
        #expect(ActionButtonStyle.defaultStyle == .icon)
    }

    @Test("非法原始值：读取回落图标")
    func invalidRawValueFallsBackToIcon() {
        #expect(ActionButtonStyle.resolved(from: "bogus") == .icon)
        #expect(ActionButtonStyle.resolved(from: "") == .icon)
    }

    @Test("合法原始值：原样解析三档")
    func validRawValuesResolve() {
        #expect(ActionButtonStyle.resolved(from: "icon") == .icon)
        #expect(ActionButtonStyle.resolved(from: "text") == .text)
        #expect(ActionButtonStyle.resolved(from: "iconAndText") == .iconAndText)
        #expect(ActionButtonStyle.allCases.count == 3)
    }

    @Test("写读往返：@AppStorage 同键读取")
    func storageKeyRoundTrip() {
        let defaults = makeDefaults()
        // @AppStorage 就是 UserDefaults 的 String 存取：写 rawValue → 读回仍是同一档。
        defaults.set(ActionButtonStyle.iconAndText.rawValue, forKey: ActionButtonStyle.storageKey)
        let raw = defaults.string(forKey: ActionButtonStyle.storageKey)
        #expect(ActionButtonStyle.resolved(from: raw) == .iconAndText)
    }
}
