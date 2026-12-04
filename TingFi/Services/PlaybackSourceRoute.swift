//
//  PlaybackSourceRoute.swift
//  TingFi
//
//  交叉淡化批 4 · B1b：iOS 播放格式的**单一路由判据**（纯函数，可单测）。
//
//  批 4 方案 B 把 ogg / opus / vorbis（以及其余「SFB 可解、非 DSD」的扩展名）从
//  SFBAudioEngine 播放栈迁到原生 AVAudioEngine 双 deck + DecodedTrackSource。
//  路由只留这一处判据：载入接线（PlayerEngine+PlaybackControl）按它分支；
//  解码路由的淡化门禁按它否决。`SFBAudioEngineManager.canHandle` 语义保持不变
//  （其它消费点仍在用，且 B2 之前不改）。
//
//  纯 Foundation（无 AVFoundation / 无平台 API），便于 swiftc 直编自测。
//
// target: ios-only

import Foundation

/// 当前曲目的播放源路由（iOS 播放链消费）。
enum PlaybackSourceRoute: Equatable, Sendable {
    /// 原生 AVAudioFile 直读（AVAudioEngine，既有路径）。
    case nativeFile
    /// 解码源：SFB 的 `PCMDecoding` 解码后转成引擎格式，走原生双 deck。
    case decodedSFB
    /// DSD：保持既有 SFBAudioEngine 委托播放（行为不变）。
    case sfbDSD

    /// 原生 AVAudioFile 可直读的扩展名（与 `SFBAudioEngineManager.canHandle` 的
    /// nativeFormats 一致；后者不改，这里只是路由的镜像清单）。
    static let nativeExtensions: Set<String> = ["wav", "flac", "mp3", "m4a", "aac"]
    /// DSD 扩展名：仍由 SFBAudioEngine 播放（DoP / PCM 转换由它内部决定）。
    static let dsdExtensions: Set<String> = ["dsf", "dff"]

    static func route(for url: URL) -> PlaybackSourceRoute {
        route(forPathExtension: url.pathExtension)
    }

    /// 扩展名 → 路由（大小写不敏感；空 / 未知扩展名归解码路由）。
    static func route(forPathExtension pathExtension: String) -> PlaybackSourceRoute {
        let ext = pathExtension.lowercased()
        if nativeExtensions.contains(ext) { return .nativeFile }
        if dsdExtensions.contains(ext) { return .sfbDSD }
        return .decodedSFB
    }
}
