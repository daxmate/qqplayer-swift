//
//  ID3v2Frame.swift
//  TingFi
//
//  ID3 收敛层的值类型：一帧 = 4 字节 ID + 16 位标志 + 已切好的负载。
//  iOS / macOS 共用，只依赖 Foundation（不含平台图片类型）。
//

import Foundation

/// ID3v2 帧（v2.3 / v2.4 帧格式）。
struct ID3v2Frame: Equatable, Sendable {
    /// 4 字节帧 ID（ASCII，如 TIT2 / APIC / USLT）。
    let id: String
    /// 帧标志（v2.3 的 16 位标志位；本层不解释，仅透传）。
    let flags: UInt16
    /// 帧负载（不含 10 字节帧头）。
    let payload: Data
}
