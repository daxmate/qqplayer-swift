//
//  DisplayScriptNormalizer.swift
//  QQPlayer
//
//  显示层简繁字形归一的**唯一入口**（曲名/专辑名/流派/歌词/歌手名全走这里）。
//  只转换"显示出来的字符串"，数据库里的原始 tag 一个字都不动。
//
//  规则（2026-09-13 用户拍板）：
//  - 只有 UI 语言选繁体中文时显示繁体（zh-Hant/zh-HK/zh-TW/zh-MO → toTraditional）；
//    其余全部（zh-Hans、en、fr、ru、空、未知）→ toSimplified（英文界面也显示简体）。
//  - 日文豁免：文本含假名（平假名/片假名/半角片假名）视为日文，**两个方向都原样返回**。
//  - toTraditional：逐字查表后套词级修正（复用歌手名的通用词保护 + 本文件的"干"类语境词条）；
//    不做姓氏保护——姓氏是"人名"语境，曲名/歌词首字命中姓氏会误伤（如「干杯」）。
//  - toSimplified：逐字查表（反向）+ 词级保护位（著 zhù / 祇 qí）。
//
//  映射表数据只有一份：SimplifiedTraditionalMap.swift（3895 行 OpenCC STCharacters 数据，
//  Apache-2.0 + 台→台 特例）；繁→简映射由它反转生成，运行时构建一次。
//  另：除 OpenCC 表外，还有一张 77 条人工校订的补充字形表 + 「著/祇」词级保护（见文件内对应声明处注释）。
//

import Foundation

enum DisplayScriptNormalizer {
    /// 归一方向
    enum Direction: Equatable, Sendable {
        /// 目标字形为简体（zh-Hans/en/fr/ru/未知/空）
        case toSimplified
        /// 目标字形为繁体（zh-Hant/zh-HK/zh-TW/zh-MO）
        case toTraditional
        /// 不转换（显式传入时使用；方向判定不再产出此值）
        case identity
    }

    // MARK: - 方向

    /// App 内语言选择的 UserDefaults 键；值必须与 `AppLanguage.storageKey` 一致。
    /// 本文件同时编进 Siri 扩展 / Mac target（那两个 target 没有 AppLanguage.swift），
    /// 故这里不能引用 AppLanguage —— 由 `DisplayScriptNormalizerTests` 断言两边一致。
    static let appLanguageDefaultsKey = "qqplayer.appLanguage"

    /// 启动期的系统语言偏好 = 「跟随系统」时的回退值。
    /// AppleLanguages 的改动只对下次启动生效，进程内不会变，故可安全缓存；
    /// 真正需要现算的是上面的 App 内选择（用户可在设置里热切换）。
    private static let systemPreferredLocalizations = Bundle.main.preferredLocalizations

    /// 当前 UI 语言决定的方向。**每次现算，不能缓存**：
    /// 设置里切语言后同一进程内必须立刻生效（2026-11-21 修复：此前 static let
    /// 在启动时锁死，热切换后歌词 / 播放条曲名仍按旧字形显示）。
    static var current: Direction {
        direction(
            forUI: storedLanguageCode(),
            preferredLocalizations: systemPreferredLocalizations
        )
    }

    /// 读 App 内语言选择（nil = 跟随系统）。默认参数便于测试注入独立 UserDefaults。
    static func storedLanguageCode(defaults: UserDefaults = .standard) -> String? {
        guard let stored = defaults.string(forKey: appLanguageDefaultsKey),
              !stored.isEmpty else {
            return nil
        }
        return stored
    }

    /// 纯函数：App 内语言选择优先（非空即用），nil / 空串 → 回退 preferredLocalizations。
    static func direction(
        forUI code: String?,
        preferredLocalizations: [String]
    ) -> Direction {
        if let code, !code.isEmpty {
            return direction(for: [code])
        }
        return direction(for: preferredLocalizations)
    }

    /// 纯函数：由 preferredLocalizations 首位决定方向，便于测试（不依赖宿主语言）。
    /// zh-Hant*/zh-HK/zh-TW/zh-MO → toTraditional；其余（含空列表、未知语言）→ toSimplified。
    static func direction(for preferredLocalizations: [String]) -> Direction {
        guard let first = preferredLocalizations.first?.lowercased() else { return .toSimplified }
        if first.hasPrefix("zh-hant")
            || first.hasPrefix("zh-hk")
            || first.hasPrefix("zh-tw")
            || first.hasPrefix("zh-mo") {
            return .toTraditional
        }
        return .toSimplified
    }

    // MARK: - 映射

    // 繁→简单字映射不在本文件构造：唯一数据源是 TraditionalToSimplifiedMap.swift 的
    // `traditionalToSimplifiedMap`（OpenCC TSCharacters 数据）。
    // ⚠️ 不要在这里由 simplifiedToTraditionalMap 反转生成——多个简体字对应同一繁体字时
    // （开/𫔭 → 開 共 27 组），反转结果取决于 Dictionary 的迭代顺序（哈希种子每进程随机），
    // 同一首歌在不同次启动可能显示 开 或 𫔭（非 BMP，字体无字形 = 豆腐块 囗）；
    // 且 為/髮/臺/隻 等次选字形在简→繁表里没有反查项，简体界面下会原样露出繁体。
    // 事故与修法记录（2026-09-16）见 TraditionalToSimplifiedMap.swift 文件头。

    // MARK: - 词级修正（toTraditional 方向）

    /// 本文件补充的"干"类文本语境词条（错误繁体词 → 正确繁体词）。
    /// 简→繁单字表把「干」固定映射为「幹」，丢失另外两个读音的字形，需按词回改：
    /// - 乾（gān，空/枯竭义）：乾杯（举杯）· 乾淨（清洁）· 乾脆（直截）· 乾燥（缺水）
    ///   · 乾旱（久不下雨）· 餅乾（面食）· 乾枯 · 乾糧
    /// - 干（gān，犯/盾/天干义）：干涉 · 干預 · 干擾 · 干戈 · 天干 · 干支（干支纪年）
    /// 「幹」（gàn，做事义：幹部/幹活/樹幹）由单字表直接给出，无需修正。
    static let ganWordCorrections: [(wrong: String, correct: String)] = [
        ("幹杯", "乾杯"), ("幹淨", "乾淨"), ("幹脆", "乾脆"), ("幹燥", "乾燥"),
        ("幹旱", "乾旱"), ("餅幹", "餅乾"), ("幹枯", "乾枯"), ("幹糧", "乾糧"),
        ("幹涉", "干涉"), ("幹預", "干預"), ("幹擾", "干擾"), ("幹戈", "干戈"),
        ("天幹", "天干"), ("幹支", "干支"),
    ]

    /// 全部词级修正 = 歌手名通用词保护（里/发/后/复 等语境，人名与文本共用）
    /// + 本文件的"干"类补充。逐条为二字词且互不冲突，顺序替换即安全。
    static let wordCorrections: [(wrong: String, correct: String)] =
        ArtistNameNormalizer.traditionalWordCorrections + ganWordCorrections

    // MARK: - 繁→简补充字形与词级保护

    /// 繁→简单字补充表（OpenCC TSCharacters.txt 未收录的繁体/异体字形）。
    ///
    /// 为什么单独一张表、不进生成的 TSV：
    /// 1. SimplifiedToTraditional.tsv / TraditionalToSimplified.tsv 是生成产物
    ///    （scripts/gen-traditional-to-simplified.py，CI 会 --check 比对），手改会被冲掉；
    /// 2. 这批字的依据不是 OpenCC，而是「Big5 常用字 × 无映射 × 大陆正字」的人工校订，
    ///    数量小、可枚举，放在唯一的转换入口里最直观。
    ///
    /// 收录判据：在 Big5 一级常用字内、OpenCC 无映射、且简体正字明确。
    /// 明确排除（有真实反例）：迺→乃（迺夜市）、槃→盘（涅槃）、祐→佑（桑田佳祐）、
    /// 濬→浚 / 珪→圭 / 縯→演（人名）、祂 / 祢（简体基督教文献本来就写）。
    static let supplementSimplifiedMap: [Character: Character] = [
        "伕": "夫",   // U+4F15
        "倣": "仿",   // U+5023
        "偺": "咱",   // U+507A
        "傚": "效",   // U+509A
        "儅": "当",   // U+5105
        "勗": "勖",   // U+52D7
        "勣": "绩",   // U+52E3
        "勦": "剿",   // U+52E6
        "啗": "啖",   // U+5557
        "啣": "衔",   // U+5563
        "妳": "你",   // U+59B3
        "姪": "侄",   // U+59EA
        "嬝": "袅",   // U+5B1D
        "彊": "强",   // U+5F4A
        "徬": "彷",   // U+5FAC
        "慇": "殷",   // U+6147
        "揹": "背",   // U+63F9
        "搆": "构",   // U+6406
        "搾": "榨",   // U+643E
        "撢": "掸",   // U+64A2
        "暱": "昵",   // U+66B1
        "暸": "了",   // U+66B8
        "梱": "捆",   // U+68B1
        "櫂": "棹",   // U+6AC2
        "櫺": "棂",   // U+6AFA
        "毬": "球",   // U+6BEC
        "沍": "冱",   // U+6C8D
        "炤": "照",   // U+70A4
        "煖": "暖",   // U+7156
        "燄": "焰",   // U+71C4
        "燐": "磷",   // U+71D0
        "牠": "它",   // U+7260
        "玆": "兹",   // U+7386
        "玨": "珏",   // U+73A8
        "瑯": "琅",   // U+746F
        "瓖": "镶",   // U+74D6
        "甦": "苏",   // U+7526
        "甽": "畎",   // U+753D
        "痲": "麻",   // U+75F2
        "痺": "痹",   // U+75FA
        "瘉": "愈",   // U+7609
        "睪": "睾",   // U+776A
        "瞇": "眯",   // U+7787
        "瞭": "了",   // U+77AD
        "砲": "炮",   // U+7832
        "祇": "只",   // U+7947
        "箠": "棰",   // U+7BA0
        "篛": "箬",   // U+7BDB
        "簷": "檐",   // U+7C37
        "籐": "藤",   // U+7C50
        "籣": "兰",   // U+7C63
        "糢": "模",   // U+7CE2
        "縯": "演",   // U+7E2F
        "繈": "襁",   // U+7E48
        "繙": "翻",   // U+7E59
        "耑": "专",   // U+8011
        "蔆": "菱",   // U+8506
        "藷": "薯",   // U+85F7
        "衹": "只",   // U+8879
        "覜": "眺",   // U+899C
        "觔": "斤",   // U+89D4
        "譆": "嘻",   // U+8B46
        "賸": "剩",   // U+8CF8
        "跼": "局",   // U+8DFC
        "踡": "蜷",   // U+8E21
        "踫": "碰",   // U+8E2B
        "迆": "迤",   // U+8FC6
        "遝": "沓",   // U+905D
        "銲": "焊",   // U+92B2
        "鎗": "枪",   // U+9397
        "鑤": "刨",   // U+9464
        "阬": "坑",   // U+962C
        "隄": "堤",   // U+9684
        "霤": "溜",   // U+9724
        "頫": "俯",   // U+982B
        "餽": "馈",   // U+993D
        "鼇": "鳌",   // U+9F07
    ]

    /// 「著」读 zhù（著作/著名/显著…）时简体仍写「著」，其余读音（zhe/zháo/zhuó）写「着」。
    /// 这是纯词表判定，不做语法分析：zhù 义是封闭集合，可枚举。
    /// 繁体与简体写法都要列（toSimplified 也作用于已归一的简体文本，必须幂等）。
    static let zhuKeepWords: Set<String> = [
        "著作", "著名", "著者", "著書", "著述", "著錄", "著稱", "著文", "著有",
        "原著", "顯著", "昭著", "卓著", "土著", "遺著", "巨著", "名著",
        "編著", "論著", "譯著", "專著", "拙著", "合著", "撰著", "鉅著",
        "新著", "舊著", "近著",
        // 简体写法
        "著书", "著录", "著称", "显著", "遗著", "论著", "译著", "专著",
        "编著", "钜著", "旧著",
    ]

    /// 「祇」在神祇义（qí）时必须保留，其余场合（zhǐ = 只）转「只」；「衹」同理。
    static let deityKeepWords: Set<String> = ["神祇", "地祇", "祇園", "祇陀", "祇樹"]
    // MARK: - 日文豁免

    /// 文本是否含假名（平假名 U+3041–U+309F、片假名 U+30A0–U+30FF、半角片假名 U+FF66–U+FF9D）。
    /// 含假名视为日文：日文汉字与简繁字形不同（如「学/學」），转换会破坏原文，故两个方向都豁免。
    static func containsKana(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3041 ... 0x309F, 0x30A0 ... 0x30FF, 0xFF66 ... 0xFF9D:
                return true
            default:
                continue
            }
        }
        return false
    }

    // MARK: - 转换原语

    /// 逐字繁→简；词内保护位（著 zhù / 祇 qí）保持原字形。
    static func toSimplified(_ text: String) -> String {
        let chars = Array(text)
        let kept = protectedPositions(in: chars)
        var out = String()
        out.reserveCapacity(chars.count)
        for (index, character) in chars.enumerated() {
            if kept.contains(index) {
                out.append(character)
            } else if character == "著" {
                out.append("着")
            } else {
                out.append(traditionalToSimplifiedMap[character]
                    ?? supplementSimplifiedMap[character]
                    ?? character)
            }
        }
        return out
    }

    /// 保护词命中的字符下标（只标记词内的 著/祇/衹，词内其它字照常转换）。
    /// 按首字建索引后再扫描，避免逐词全串扫描。
    private static let keepWordsByFirstCharacter: [Character: [[Character]]] = {
        let words = zhuKeepWords.union(deityKeepWords).map(Array.init)
        return Dictionary(grouping: words, by: { $0[0] })
    }()

    private static func protectedPositions(in chars: [Character]) -> Set<Int> {
        guard !chars.isEmpty else { return [] }
        var positions: Set<Int> = []
        for (start, character) in chars.enumerated() {
            guard let candidates = keepWordsByFirstCharacter[character] else { continue }
            for word in candidates where start + word.count <= chars.count {
                guard chars[start ..< start + word.count].elementsEqual(word) else { continue }
                for offset in word.indices
                    where word[offset] == "著" || word[offset] == "祇" || word[offset] == "衹" {
                    positions.insert(start + offset)
                }
            }
        }
        return positions
    }

    /// 逐字简→繁（未收录的字形原样保留）+ 词级修正
    static func toTraditional(_ text: String) -> String {
        let converted = String(text.map { simplifiedToTraditionalMap[$0] ?? $0 })
        var result = converted
        for (wrong, correct) in wordCorrections where result.contains(wrong) {
            result = result.replacingOccurrences(of: wrong, with: correct)
        }
        return result
    }

    // MARK: - 显示入口

    /// 按指定方向归一显示字形；空串、identity、含假名（日文）一律原样返回。
    static func display(_ text: String, direction: Direction) -> String {
        guard !text.isEmpty else { return text }
        switch direction {
        case .identity:
            return text
        case .toSimplified:
            guard !containsKana(text) else { return text }
            return toSimplified(text)
        case .toTraditional:
            guard !containsKana(text) else { return text }
            return toTraditional(text)
        }
    }

    /// 按当前 UI 语言方向归一显示字形（渲染路径用这个）
    static func display(_ text: String) -> String {
        display(text, direction: current)
    }

    // MARK: - 库内规范形（入库 / 存量迁移用）

    /// 库内规范形 = **简体**（2026-09-18 用户拍板：「落库全部是简体中文」）。
    ///
    /// 与显示方向**解耦**：这里固定 `.toSimplified`，不跟 `current`（Bundle 语言）走。
    /// 若跟语言走，用户改一次语言设置就会把库内形态重新分叉（旧行繁体 + 新行简体），
    /// 重复行随即再现——这正是本入口存在的理由。
    ///
    /// 实现即本文件的 `display(_:direction:)` 固定方向：同一套映射表、同一套假名豁免，
    /// **不是第二份实现**（契约测试锁 `canonical(t) == display(t, direction: .toSimplified)` 恒等）。
    ///
    /// 允许的调用点只有两类：**入库写入**（upsertArtist / upsertAlbum / upsertTrack）
    /// 与**存量迁移**（migrateCanonicalizeScriptForms）。显示路径不许用它
    /// （显示走 `display(_:)`，否则繁体界面也被拉成简体）。
    static func canonical(_ text: String) -> String {
        display(text, direction: .toSimplified)
    }

    // MARK: - 搜索变体

    /// 搜索变体：query 本身 + 双向字形转换（去重），供 SQL LIKE OR 匹配。
    /// 库里 tag 原文一个字都不动，同一首曲子可能以简体或繁体字形入库；
    /// 单一字形模式会漏召回（简体 UI 下用户输"周杰伦"搜不到库里的"周傑倫"，反之对称）。
    ///
    /// - 首元素恒为 query 本身：用户输入原样优先匹配，行为与加变体前一致。
    /// - identity 方向只返回 `[query]`。
    /// - 不做日文假名豁免：假名不在映射表内，两个方向的转换结果都与 query 相同 → 天然去重
    ///   （假名文本只可能因词级修正产生变体，属无害的超集匹配）。
    /// - 歌手名变体不走这里：`ArtistNameNormalizer.searchVariants` 的人名语境需要姓氏保护
    ///   （于文文 → 於文文 是误伤），曲名/专辑名按本文件语义不做姓氏保护（如「干杯」）。
    static func searchVariants(of query: String, direction: Direction) -> [String] {
        guard direction != .identity else { return [query] }
        var variants = [query]
        for variant in [toSimplified(query), toTraditional(query)] where !variants.contains(variant) {
            variants.append(variant)
        }
        return variants
    }

    /// 当前 UI 语言方向下的搜索变体
    static func searchVariants(of query: String) -> [String] {
        searchVariants(of: query, direction: current)
    }
}
