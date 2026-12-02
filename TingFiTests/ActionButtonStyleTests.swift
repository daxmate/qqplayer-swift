//
//  ActionButtonStyleTests.swift
//  TingFiTests
//
//  动作条按钮外观（图标 / 文字 / 图标+文字）持久化防回归（2026-12-02）：
//  默认 .icon、非法原始值回落 .icon、写读往返。全部用独立 UserDefaults suite，
//  不污染标准域，也不依赖 App 装配。
//

import Foundation
import Testing

@testable import TingFi

@MainActor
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
        let store = ActionButtonStyleStore(defaults: makeDefaults())
        #expect(store.style == .icon)
    }

    @Test("非法原始值：读取回落图标")
    func invalidRawValueFallsBackToIcon() {
        let defaults = makeDefaults()
        defaults.set("bogus", forKey: ActionButtonStyleStore.defaultsKey)
        let store = ActionButtonStyleStore(defaults: defaults)
        #expect(store.style == .icon)
    }

    @Test("写读往返：改档位即持久化")
    func stylePersistsRoundTrip() {
        let defaults = makeDefaults()
        let store = ActionButtonStyleStore(defaults: defaults)
        store.style = .iconAndText
        #expect(defaults.string(forKey: ActionButtonStyleStore.defaultsKey) == "iconAndText")
        let reloaded = ActionButtonStyleStore(defaults: defaults)
        #expect(reloaded.style == .iconAndText)
    }

    @Test("三档 rawValue 稳定（持久化契约）")
    func rawValuesAreStable() {
        #expect(ActionButtonStyle.icon.rawValue == "icon")
        #expect(ActionButtonStyle.text.rawValue == "text")
        #expect(ActionButtonStyle.iconAndText.rawValue == "iconAndText")
        #expect(ActionButtonStyle.allCases.count == 3)
    }
}
