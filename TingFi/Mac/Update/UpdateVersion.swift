//  ⚠️ 2026-12-04 起更新入口由 Sparkle 接管（见 SparkleUpdater.swift），本文件保留待真机验证后移除。
//
//  UpdateVersion.swift
//  TingFi
//
//  更新检查的版本号解析与比较（纯逻辑：无 UI / 无网络 / 无磁盘）。
//  口径：x.y.z 任意段数，按**数字段**逐段比较（2.2.10 > 2.2.9，不是字典序）；
//  容忍 tag 的 v 前缀与 -beta 之类后缀（每段只取前导数字）。
//

import Foundation

struct UpdateVersion: Comparable, Equatable, Sendable, CustomStringConvertible {
    /// 规范化后的数字段（至少一段）。
    let components: [Int]
    /// 原始字符串（日志与展示用；保留 tag 的 v 前缀形态）。
    let raw: String

    init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var body = Substring(trimmed)
        if body.first == "v" || body.first == "V" { body = body.dropFirst() }
        var components: [Int] = []
        for part in body.split(separator: ".", omittingEmptySubsequences: false) {
            let digits = part.prefix { $0.isASCII && $0.isNumber }
            guard let value = Int(digits) else { break }
            components.append(value)
        }
        guard !components.isEmpty else { return nil }
        self.components = components
        self.raw = trimmed
    }

    /// 展示形态（不带 v 前缀与后缀）：2.2.4
    var displayString: String {
        components.map(String.init).joined(separator: ".")
    }

    var description: String { raw }

    /// 按段比较，短的一侧补 0（2.2 == 2.2.0）。
    static func < (lhs: UpdateVersion, rhs: UpdateVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0 ..< count {
            let left = lhs.component(at: index)
            let right = rhs.component(at: index)
            if left != right { return left < right }
        }
        return false
    }

    /// 语义相等：忽略 v 前缀、后缀与末尾的缺省 0 段。
    static func == (lhs: UpdateVersion, rhs: UpdateVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0 ..< count where lhs.component(at: index) != rhs.component(at: index) {
            return false
        }
        return true
    }

    private func component(at index: Int) -> Int {
        index < components.count ? components[index] : 0
    }
}
