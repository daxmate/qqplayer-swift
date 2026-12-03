//
//  DatabaseManager+PathNormalization.swift
//  TingFi
//
//  路径标准化（storage form）从 DatabaseManager.swift 原样搬出（纯搬家，2026-12-03 B10）。
//

import Foundation

extension DatabaseManager {
    static func standardizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    /// **存储形态**（`track.path`）的标准化：相对路径不做 fileURL 标准化——
    /// 那会按 cwd 把 `A.flac` 拼成 `<cwd>/A.flac` 这种垃圾绝对路径。
    /// 凡拿 `track.path` 当键比对（查重 / 查曲目 / 迁移）都走本函数。
    static func standardizedStoredPath(_ path: String) -> String {
        LibraryRoot.isRelativeStoredPath(path)
            ? (LibraryRoot.normalizedRelativePath(path) ?? path)
            : standardizedPath(path)
    }
}
