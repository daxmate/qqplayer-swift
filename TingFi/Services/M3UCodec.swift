//
//  M3UCodec.swift
//  TingFi
//
//  M3U / M3U8 歌单文本编解码（导入/导出的纯逻辑，可单测）。
//
//  格式（兼容 Winamp 约定）：
//    #EXTM3U
//    #EXTINF:<秒>,<标题>
//    <路径行>
//  路径行可为绝对路径、相对路径（相对 M3U 文件所在目录）或 file:// URL。
//  编码按 UTF-8（含 BOM）→ GB18030 兜底顺序尝试；全部失败则报错。
//  解码只认 #EXTM3U / #EXTINF，其余 # 行（注释、扩展指令）跳过但不重置待配对条目。
//

import CoreFoundation
import Foundation

/// 一条 M3U 条目：= 一个路径行 + 它前面的 #EXTINF（若有）。
struct M3UEntry: Equatable, Sendable {
    /// #EXTINF 的时长（整数秒；-1 = 未知也是合法值）。nil = 该条目前没有 EXTINF。
    var durationSeconds: Int?
    /// #EXTINF 逗号后的标题原文（常见形态 "Artist - Title"）。
    var title: String?
    /// 路径行原文（绝对路径 / 相对路径 / file:// URL）。
    var location: String
}

enum M3UCodec {
    enum DecodingError: Error, Equatable {
        /// UTF-8 与 GB18030 都解不出来。
        case unreadableText
    }

    /// GB18030 的 NSString 编码值（macOS / iOS 同一口径）。
    static let gb18030Encoding: String.Encoding = {
        let cfEncoding = CFStringEncodings.GB_18030_2000
        let nsEncoding = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cfEncoding.rawValue))
        return String.Encoding(rawValue: nsEncoding)
    }()

    // MARK: - 解码

    static func decode(data: Data) throws -> [M3UEntry] {
        guard let text = decodeText(data) else { throw DecodingError.unreadableText }
        return parse(text: text)
    }

    /// Data → 文本：UTF-8（含 BOM）→ GB18030。都不行返回 nil。
    static func decodeText(_ data: Data) -> String? {
        if var text = String(data: data, encoding: .utf8) {
            // UTF-8 BOM 会被解成 U+FEFF 前缀；协议头必须可见，先剥掉。
            if text.unicodeScalars.first?.value == 0xFEFF {
                text.removeFirst()
            }
            return text
        }
        return String(data: data, encoding: gb18030Encoding)
    }

    // MARK: - 解析

    /// 文本 → 条目列表。空行 / 注释 / 无法识别的行忽略，不抛错也不中断。
    static func parse(text: String) -> [M3UEntry] {
        var entries: [M3UEntry] = []
        var pendingDuration: Int?
        var pendingTitle: String?

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            if line.hasPrefix("#EXTINF:") {
                let body = line.dropFirst("#EXTINF:".count)
                if let comma = body.firstIndex(of: ",") {
                    pendingDuration = parseDuration(body[..<comma])
                    let title = String(body[body.index(after: comma)...])
                        .trimmingCharacters(in: .whitespaces)
                    pendingTitle = title.isEmpty ? nil : title
                } else {
                    pendingDuration = parseDuration(body)
                    pendingTitle = nil
                }
                continue
            }
            // #EXTM3U 头、注释、未知指令（#EXTALBUM 等）都不产出条目，也不打断 EXTINF 配对。
            if line.hasPrefix("#") { continue }

            entries.append(M3UEntry(
                durationSeconds: pendingDuration,
                title: pendingTitle,
                location: line
            ))
            pendingDuration = nil
            pendingTitle = nil
        }
        return entries
    }

    /// "-1" / "123" / "123.7" → 整数秒；非数字 → nil。
    private static func parseDuration(_ text: Substring) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let value = Double(trimmed) else { return nil }
        return Int(value)
    }

    // MARK: - 序列化

    /// 条目列表 → M3U 文本：UTF-8 无 BOM、\n 换行、#EXTM3U 开头。
    /// 未知时长统一写 -1（Winamp 约定），标题为空时 #EXTINF 只留时长。
    static func encode(entries: [M3UEntry]) -> String {
        var lines: [String] = ["#EXTM3U"]
        for entry in entries {
            let seconds = entry.durationSeconds ?? -1
            let title = sanitize(entry.title ?? "")
            lines.append("#EXTINF:\(seconds),\(title)")
            lines.append(sanitize(entry.location))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// 换行/回车会破坏行结构，压成空格。
    private static func sanitize(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }
}
