//
//  LyricAlignmentTextNormalizer.swift
//  TingFi
//
//  对齐前的文本归一化：NFKC + 小写 + 去空白/标点/符号 + 中文繁→简。
//  只用于「比较」；落库永远是原始歌词文本。
//

import CryptoKit
import Foundation

enum LyricAlignmentTextNormalizer {
    // MARK: - 公开入口

    /// 归一化后的完整字符串（保留空白与标点，仅做等价化）。
    static func normalizedText(of text: String, simplifyChinese: Bool) -> String {
        var value = text.precomposedStringWithCompatibilityMapping
        if simplifyChinese {
            value = simplified(value)
        }
        return value.lowercased()
    }

    /// 逐字符归一化结果：只保留字母/数字（空白、标点、符号、emoji 全丢）。
    ///
    /// 用 Character（字形簇）而不是 Unicode.Scalar：emoji / 组合音标是多个
    /// scalar，按 scalar 切会把一个显示字符拆成多个匹配单位。
    static func normalizedCharacters(of text: String, simplifyChinese: Bool) -> [Character] {
        normalizedText(of: text, simplifyChinese: simplifyChinese).filter(isMeaningful)
    }

    /// 该字符是否参与匹配（含任一个字母或数字即可）。
    ///
    /// 用 Unicode 通用类别白名单，而不是 CharacterSet.letters：
    /// 后者会把 ❤️（U+2764，Other Symbol）也算成「字母」，emoji 会污染匹配。
    static func isMeaningful(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter,
                 .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber:
                return true
            default:
                return false
            }
        }
    }

    // MARK: - 繁→简

    /// 繁→简。
    ///
    /// 复用项目唯一数据源 DisplayScriptNormalizer.toSimplified（OpenCC TSCharacters，
    /// 已由 CharacterMapResourceTests 逐键校验），**不另建映射表、也不用 ICU
    /// StringTransform**：两套映射会让「显示字形」和「对齐归一化」漂移，
    /// 而且 iOS 18 上 ICU 繁简 transform 的可用性没有工程内保证。
    static func simplified(_ text: String) -> String {
        DisplayScriptNormalizer.toSimplified(text)
    }

    // MARK: - 非歌词行

    /// credits 行行首关键词（中英双语，含繁简两体）。
    static let creditsPrefixes: [String] = [
        "作词", "作詞", "作曲", "编曲", "編曲", "制作人", "製作人", "配唱",
        "制作协力", "製作協力", "键盘", "鍵盤", "吉他", "贝斯", "貝斯", "鼓",
        "和声", "和聲", "录音", "錄音", "混音", "母带", "母帶", "出品",
        "监制", "監製", "发行", "發行", "统筹", "統籌", "策划", "策劃",
        "op", "sp",
        "producer", "composer", "lyricist", "arranger", "mixing", "mastering",
    ]

    /// 对齐产物的源文本指纹：逐行归一化（繁→简、小写、去标点空白）后按换行拼接的 SHA256。
    /// 时间戳不参与，因此「对齐前后」同一份文本的指纹相同。
    static func sourceTextHash(ofLines texts: [String]) -> String {
        let joined = texts
            .map { normalizedText(of: $0, simplifyChinese: true) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let digest = SHA256.hash(data: Data(joined.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 该行不参与对齐：空行，或「关键词 + 冒号」的 credits 短行。
    /// 只匹配行首且限制长度（≤60 字符），避免误杀正文。
    static func isNonLyricLine(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        guard trimmed.count <= 60 else { return false }
        let lowered = trimmed.lowercased()
        for prefix in creditsPrefixes where lowered.hasPrefix(prefix) {
            let rest = lowered.dropFirst(prefix.count).drop(while: { $0 == " " || $0 == "\t" })
            if rest.first == ":" || rest.first == "：" { return true }
        }
        return false
    }
}
