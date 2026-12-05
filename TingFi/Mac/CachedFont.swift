//
//  CachedFont.swift
//  TingFi
//
//  极轻字体缓存（TingFiMac target only）：按 size + weight + design 复用 `Font.system(...)`。
//  背景（2026-12-05，Release 2.7.6/111 逐帧开销）：播放 4 分钟 TFPFont 对象 4,739 → 8,050、
//  CGPath[48] 14k 块，桌面歌词 / 歌词页每次 SwiftUI 重建都会重新生成 `.system` 字体。
//  缓存命中后直接返回同一个 `Font` 值，渲染参数完全一致（视觉零变化）。
//
//  仅主线程使用（SwiftUI body / ViewModifier 都在 MainActor）；容量上限 256，
//  超出即整体清空（实际字号集合远小于该值，不会反复清空）。
//

import SwiftUI

@MainActor
enum CachedFont {
    private struct Key: Hashable {
        var size: CGFloat
        var weight: Font.Weight
        var design: Font.Design
    }

    private static var storage: [Key: Font] = [:]

    static func system(
        size: CGFloat,
        weight: Font.Weight = .regular,
        design: Font.Design = .default
    ) -> Font {
        let key = Key(size: size, weight: weight, design: design)
        if let cached = storage[key] { return cached }
        let font = Font.system(size: size, weight: weight, design: design)
        if storage.count >= 256 { storage.removeAll(keepingCapacity: true) }
        storage[key] = font
        return font
    }
}
