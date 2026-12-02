//
//  MacTrackTableRow.swift
//  TingFi
//
//  macOS Table 行包装（TingFiMac target only）。
//
//  Table / SortDescriptor 都要求行类型继承 NSObject 且排序 KeyPath 指向
//  @objc 存储属性（OC runtime 内省）；计算属性会运行期 fatal（2026-09-02 用户实测）。
//  2026-12-02 排序补齐：新增 fileSize / dateAdded / year / format / sampleRate 排序键；
//  未知值用 XxxIsKnown 标志 + 主键两个 descriptor 组合，保证升/降序都排在末尾。
//  本文件从 MacTrackListView.swift 原样搬出（纯搬家 + 新排序键）。
//

import Foundation

final class MacTrackTableRow: NSObject, Identifiable {
    let id: String
    let track: Track

    /// 显示字段（@objc 存储属性）。
    @objc let title: String
    @objc let artistName: String
    @objc let albumName: String
    /// 时长排序键（毫秒；未知 = -1，配合 durationIsKnown 排末尾）。
    @objc let durationMs: Int
    /// 时长展示文案（m:ss；未知为空串）——只用于显示，不参与排序。
    let durationText: String

    /// 排序键：文本已按共享口径归一化；IsKnown = 0 表示未知（无论升降序都排末尾）。
    @objc let sortTitle: String
    @objc let titleIsKnown: Int
    @objc let sortArtist: String
    @objc let artistIsKnown: Int
    @objc let sortAlbum: String
    @objc let albumIsKnown: Int
    @objc let durationIsKnown: Int
    @objc let fileSize: Int64
    @objc let fileSizeIsKnown: Int
    @objc let dateAdded: Int64
    @objc let dateAddedIsKnown: Int
    @objc let albumYear: Int
    @objc let albumYearIsKnown: Int
    @objc let format: String
    @objc let formatIsKnown: Int
    @objc let sampleRate: Int
    @objc let sampleRateIsKnown: Int
    @objc let playCount: Int
    @objc let playCountIsKnown: Int

    init(id: String, track: Track, artistName: String, albumName: String, albumYear: Int?, playCount: Int?) {
        self.id = id
        self.track = track
        let displayTitle = DisplayScriptNormalizer.display(track.title)
        self.title = displayTitle
        self.artistName = artistName
        self.albumName = albumName
        let milliseconds = track.durationMs ?? -1
        self.durationMs = milliseconds
        self.durationText = milliseconds > 0 ? MacTimeFormat.format(Double(milliseconds) / 1000) : ""

        let normalizedTitle = TrackSorting.normalizedText(displayTitle)
        self.sortTitle = normalizedTitle
        self.titleIsKnown = normalizedTitle.isEmpty ? 0 : 1
        let normalizedArtist = TrackSorting.normalizedText(artistName)
        self.sortArtist = normalizedArtist
        self.artistIsKnown = normalizedArtist.isEmpty ? 0 : 1
        let normalizedAlbum = TrackSorting.normalizedText(albumName)
        self.sortAlbum = normalizedAlbum
        self.albumIsKnown = normalizedAlbum.isEmpty ? 0 : 1

        self.durationIsKnown = track.durationMs == nil ? 0 : 1
        self.fileSize = track.fileSize ?? 0
        self.fileSizeIsKnown = track.fileSize == nil ? 0 : 1
        self.dateAdded = track.id ?? 0
        self.dateAddedIsKnown = track.id == nil ? 0 : 1
        self.albumYear = albumYear ?? 0
        self.albumYearIsKnown = albumYear == nil ? 0 : 1
        let format = TrackSorting.formatDisplay(forPath: track.path) ?? ""
        self.format = format
        self.formatIsKnown = format.isEmpty ? 0 : 1
        self.sampleRate = track.sampleRate ?? 0
        self.sampleRateIsKnown = track.sampleRate == nil ? 0 : 1
        self.playCount = playCount ?? 0
        self.playCountIsKnown = playCount == nil ? 0 : 1
    }
}
