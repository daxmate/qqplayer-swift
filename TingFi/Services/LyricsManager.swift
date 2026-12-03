//
//  LyricsManager.swift
//  TingFi
//
//  Manages lyrics fetching from embedded metadata and lrclib.net
//
//  核心：actor 主体、对外接口、决策链路、手动指定歌词。
//  拆分见 LyricsModels/LyricsParsing/LyricsSearch.swift。
//

import Foundation
#if os(iOS)
    import UIKit
#endif

actor LyricsManager {
    static let shared = LyricsManager()

    var cache: [String: Lyrics] = [:]
    /// 内存缓存 LRU 顺序（最近使用在后）；由 cacheLyrics/markCacheAccess 单点维护
    private var cacheRecency: [String] = []
    /// 用户手动指定歌词（搜索页选择）：stableId → Lyrics；优先级高于自动链路
    private var manualOverrides: [String: Lyrics] = [:]
    /// 手动歌词磁盘是否已恢复（init 异步预载与首次 getLyrics 的竞态窗口防护）
    private var didLoadManualOverrides = false
    let baseURL = "https://lrclib.net/api"
    let fileManager = FileManager.default
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    /// 测试注入：手动歌词存储目录（nil = 默认 Documents/lyrics-manual）
    nonisolated(unsafe) static var manualLyricsDirectoryOverride: URL?
    /// 测试注入：歌词网络请求会话（默认共享会话；MockURLProtocol 通过它拦截 lrclib/网易云请求）
    nonisolated(unsafe) static var lyricsURLSession: URLSession = .shared
    /// 测试注入：逐曲歌词缓存目录（nil = 默认 Documents/lyrics-cache/tracks）
    nonisolated(unsafe) static var lyricsCacheDirectoryOverride: URL?

    // MARK: - 缓存上限/TTL 常量

    /// 启动预加载上限：只把最近 N 条缓存载入内存，其余磁盘缓存命中时懒加载
    static let startupCacheLoadLimit = 50
    /// 内存缓存条数上限：超出淘汰最久未使用的（磁盘缓存仍在，命中后懒加载）。
    /// 此前内存缓存无上限，长会话（播放越多）只增不减（审计 🔵-5）。
    static let memoryCacheLimit = 100
    /// 磁盘缓存文件数上限（LRU 淘汰：超出删除最久未使用的；正/负面缓存都算）
    static let diskCacheFileLimit = 200
    /// 负面缓存有效期：确认无歌词的曲目在此期限内跳过全链路（与搜索缓存 TTL 一致）
    static let negativeCacheTTL: TimeInterval = 7 * 24 * 3600
    /// 扫描式标签提取只转换文件头这段（Vorbis 注释/ID3v2 都在文件头部；
    /// 整文件转 String 会让大文件内存翻倍——mapped Data 是懒页，堆上 String 是全量副本）
    static let scanTextHeaderBytes = 2 * 1024 * 1024

    private init() {
        Task {
            #if os(iOS)
                await registerMemoryPressureObservers()
            #endif
            await loadCacheFromDisk()
            await loadManualOverridesFromDisk()
            await markManualOverridesLoaded()
        }
    }

    #if os(iOS)
        /// 内存警告 / 进后台 → 丢弃内存歌词缓存（磁盘缓存与手动歌词仍在，命中后懒加载）。
        /// 上限之外的第二道内存保险（审计 🔵-5：此前 clearCache 全仓无调用者）。
        /// 单例观察者随进程存活，故意不注销。
        private func registerMemoryPressureObservers() {
            let center = NotificationCenter.default
            for name in [UIApplication.didReceiveMemoryWarningNotification,
                         UIApplication.didEnterBackgroundNotification] {
                center.addObserver(forName: name, object: nil, queue: nil) { _ in
                    Task { await LyricsManager.shared.clearMemoryCache() }
                }
            }
        }
    #endif

    /// 内存缓存唯一写入入口：写入 + LRU 上限维护。手动指定歌词不淘汰
    /// （manualOverrides 是强引用来源且 UI 依赖即时命中）。
    func cacheLyrics(_ lyrics: Lyrics, for trackId: String) {
        cache[trackId] = lyrics
        cacheRecency.removeAll { $0 == trackId }
        cacheRecency.append(trackId)
        while cache.count > Self.memoryCacheLimit, let oldest = cacheRecency.first {
            cacheRecency.removeFirst()
            guard manualOverrides[oldest] == nil else { continue }
            cache[oldest] = nil
        }
    }

    /// 命中内存缓存时刷新 LRU 位置（读 = 写入场景的一次）
    private func markCacheAccess(_ trackId: String) {
        guard cache[trackId] != nil else { return }
        cacheRecency.removeAll { $0 == trackId }
        cacheRecency.append(trackId)
    }

    /// 单曲歌词失效（时间轴对齐 / 恢复原时间轴后调用）：
    /// 只丢这一首的内存缓存，下次 getLyrics 按新优先级重新取
    /// （aligned 产物在内存缓存之前被读取，所以必须让它重走一遍链路）。
    func invalidateLyrics(forStableId stableId: String) {
        cache.removeValue(forKey: stableId)
        cacheRecency.removeAll { $0 == stableId }
        AppLog.info(.general, "🗑️ Lyrics cache invalidated for: \(stableId)")
    }

    /// 丢弃内存缓存（磁盘缓存不动；下次命中磁盘后懒加载）
    func clearMemoryCache() {
        cache.removeAll()
        cacheRecency.removeAll()
        AppLog.info(.general, "🗑️ Lyrics memory cache cleared")
    }

    /// 手动歌词磁盘已恢复标记（actor 方法：init 的 Task 是 nonisolated，不能直写属性）
    private func markManualOverridesLoaded() {
        didLoadManualOverrides = true
    }

    // MARK: - Public API

    func getLyrics(for track: Track) async -> Lyrics? {
        // 手动歌词磁盘恢复兜底：init 的异步预载可能晚于首次查询（播放恢复链路
        // 启动即调 getLyrics），不补载会落到自动缓存而非手动指定——2026-09-05
        // 七里香手动 lrclib 歌词不生效实锤（UI 显示网易云头部 credits）。幂等：
        // 只补载一次；与 init 预载并发时重复加载无害（值相同）。
        if !didLoadManualOverrides {
            await loadManualOverridesFromDisk()
            didLoadManualOverrides = true
        }
        // 用户手动指定歌词优先（搜索页选择，持久化；不自动更新，尊重用户选择）
        if let manual = manualOverrides[track.stableId] {
            AppLog.info(.general, "📝 Using manually specified lyrics for: \(track.title)")
            return manual
        }

        // aligned 歌词（时间轴自动对齐结果）优先于普通缓存/网络，低于手动指定：
        // 对齐后即使内存里还躺着旧歌词也必须换新，故放在内存缓存之前。
        // 磁盘读失败不致命（记日志后继续走原链路），不删任何既有优先级。
        // aligned 可能对应旧歌词文本：先用「当前歌词」（磁盘缓存优先，其次内存缓存）
        // 校验源文本指纹，过期就删除产物并继续走原链路；无可比来源时保留。
        var diskCachedForAlignedCheck: Lyrics?
        if let aligned = loadAlignedLyrics(forStableId: track.stableId) {
            var comparable: Lyrics?
            if let disk = await loadLyricsFromDisk(trackId: track.stableId) {
                diskCachedForAlignedCheck = disk
                comparable = disk
            } else if let memory = cache[track.stableId],
                      memory.syncedLyrics.map(\.text) != aligned.syncedLyrics.map(\.text) {
                comparable = memory
            }
            let isStale = comparable.map {
                LyricAlignmentService.isStaleAligned(aligned, for: $0)
            } ?? false
            if isStale {
                try? AlignedLyricsStore.shared.delete(forStableId: track.stableId)
                // 内存里可能还躺着同一份 aligned，一并丢掉，避免下一次又命中。
                cache.removeValue(forKey: track.stableId)
                cacheRecency.removeAll { $0 == track.stableId }
                AppLog.info(.general, "🎯 歌词文本已变化，作废 aligned 产物: \(track.stableId)")
            } else {
                cacheLyrics(aligned, for: track.stableId)
                AppLog.info(.general, "📝 Using aligned lyrics for: \(track.title)")
                return aligned
            }
        }

        // Check memory cache first
        if let cached = cache[track.stableId] {
            markCacheAccess(track.stableId)
            AppLog.info(.general, "📝 Using cached lyrics for: \(track.title)")
            return cached
        }

        // Check disk cache（aligned 校验时已读过就复用，避免重复读盘）
        var diskCachedCandidate = diskCachedForAlignedCheck
        if diskCachedCandidate == nil {
            diskCachedCandidate = await loadLyricsFromDisk(trackId: track.stableId)
        }
        if let diskCached = diskCachedCandidate {
            AppLog.info(.general, "📝 Loaded lyrics from disk for: \(track.title)")
            cacheLyrics(diskCached, for: track.stableId)
            return diskCached
        }

        // 负面缓存：7 天内确认无歌词 → 跳过内嵌/网易云/lrclib 全链路直接返回
        // （此前无歌词曲目每次播放都重走全链路，每次都有网络请求）
        if await isNegativeCached(trackId: track.stableId) {
            AppLog.warn(.general, "⏭️ Negative lyrics cache hit, skipping fetch: \(track.title)")
            return nil
        }

        // Try embedded lyrics first
        if let embedded = await getEmbeddedLyrics(for: track) {
            AppLog.info(.general, "📝 Found embedded lyrics for: \(track.title)")
            cacheLyrics(embedded, for: track.stableId)
            invalidateStaleAlignedLyrics(for: embedded, stableId: track.stableId)
            await saveLyricsToDisk(lyrics: embedded, trackId: track.stableId)
            return embedded
        }

        // Fallback to netease (original + Chinese translation)
        if let fetched = await fetchFromNetease(for: track) {
            // 头部 credits 型坏数据（如部分歌网易云只返回「作词/作曲/编曲」头）
            // 不缓存、继续 lrclib fallback——避免缓存成"歌词不动"的静态几行
            if isHeaderOnlyLyrics(fetched) {
                AppLog.warn(.general, "⚠️ Netease returned header-only lyrics, skipping: \(track.title)")
            } else {
                AppLog.info(.general, "📝 Fetched lyrics from Netease for: \(track.title)")
                cacheLyrics(fetched, for: track.stableId)
                invalidateStaleAlignedLyrics(for: fetched, stableId: track.stableId)
                await saveLyricsToDisk(lyrics: fetched, trackId: track.stableId)
                return fetched
            }
        }

        // Fallback to lrclib.net
        if let fetched = await fetchFromLRCLib(for: track) {
            if isHeaderOnlyLyrics(fetched) {
                // lrclib 已是最后在线源：坏数据不缓存不记负面，下次播放重试
                AppLog.warn(.general, "⚠️ lrclib.net returned header-only lyrics, treating as no lyrics: \(track.title)")
                return nil
            }
            AppLog.info(.general, "📝 Fetched lyrics from lrclib.net for: \(track.title)")
            cacheLyrics(fetched, for: track.stableId)
            invalidateStaleAlignedLyrics(for: fetched, stableId: track.stableId)
            await saveLyricsToDisk(lyrics: fetched, trackId: track.stableId)
            return fetched
        }

        // 全链路无歌词：记录负面缓存（7 天 TTL），避免每次播放重走网络
        await recordNegativeCache(trackId: track.stableId)
        AppLog.warn(.general, "⚠️ No lyrics found for: \(track.title)")
        return nil
    }

    func clearCache() {
        clearMemoryCache()

        // Clear disk cache
        Task {
            await clearDiskCache()
        }

        AppLog.info(.general, "🗑️ Lyrics cache cleared")
    }

    /// 头部 credits 型坏歌词：synced 行全部 ≤0 时间戳且正文缺失（如部分歌曲
    /// 网易云只返回「作词/作曲/编曲」头）→ UI 显示几行静态文本"歌词不动"。
    /// 在线源命中视为不可用（不缓存、继续 fallback）；纯文本/纯音乐不命中。
    private func isHeaderOnlyLyrics(_ lyrics: Lyrics) -> Bool {
        !lyrics.syncedLyrics.isEmpty
            && lyrics.syncedLyrics.allSatisfy { ($0.timestamp ?? 0) <= 0 }
    }

    // MARK: - 手动指定歌词（搜索页选择）

    /// 当前歌曲是否已手动指定歌词（搜索页显示"恢复自动"入口）
    func hasManualLyrics(for track: Track) -> Bool {
        manualOverrides[track.stableId] != nil
    }

    /// 应用搜索候选为当前歌曲歌词（手动指定 + 持久化；getLyrics 优先返回）
    @discardableResult
    func apply(candidate: LyricsSearchCandidate, for track: Track) -> Lyrics? {
        let lyrics: Lyrics
        switch candidate.source {
        case .netease:
            lyrics = makeLyrics(fromLRC: candidate.text, tlyric: candidate.tlyric, romalrc: candidate.romalrc)
        case .lrclib:
            lyrics = parseLyrics(candidate.text, source: .lrclib)
        }
        setManualLyrics(lyrics, for: track)
        return lyrics
    }

    /// 手动指定歌词（内存 + 磁盘持久化；同时写入内存缓存，getLyrics 直接命中）
    func setManualLyrics(_ lyrics: Lyrics, for track: Track) {
        manualOverrides[track.stableId] = lyrics
        invalidateStaleAlignedLyrics(for: lyrics, stableId: track.stableId)
        cacheLyrics(lyrics, for: track.stableId)
        Task {
            await saveManualLyricsToDisk(lyrics: lyrics, trackId: track.stableId)
            await clearNegativeCache(trackId: track.stableId) // 已有歌词：清除负面标记
        }
        AppLog.info(.general, "📝 Manual lyrics saved for: \(track.title) (\(lyrics.source.rawValue))")
    }

    /// 清除手动指定歌词，恢复自动获取
    func clearManualLyrics(for track: Track) {
        manualOverrides[track.stableId] = nil
        cache[track.stableId] = nil
        cacheRecency.removeAll { $0 == track.stableId }
        Task {
            await removeManualLyricsFromDisk(trackId: track.stableId)
            await clearNegativeCache(trackId: track.stableId) // 恢复自动：重走全链路，不残留旧负面标记
        }
        AppLog.info(.general, "📝 Manual lyrics cleared for: \(track.title)")
    }

    // MARK: - 手动歌词磁盘存储（iOS 隐藏布局 `.qqplayer/lyrics/manual/{stableId}.json`）

    private func getManualLyricsDirectory() -> URL? {
        if let override = Self.manualLyricsDirectoryOverride {
            return override
        }
        // 2026-09-22 隐藏布局：手工歌词落 `Documents/.qqplayer/lyrics/manual/`（macOS 仍 `Documents/Lyrics`）。
        guard let dir = LibraryRoot.manualLyricsDirectoryURL(fileManager: fileManager) else {
            return nil
        }
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    /// 旧位置（`Documents/Lyrics/`（v1）与改名前的 `Documents/lyrics-manual/`）——**只读兼容**：
    /// 迁移器未跑到 / 搬迁失败时，用户的手工歌词不能因此看不见（写入一律落新位置）。
    private func legacyManualLyricsDirectories() -> [URL] {
        // 测试注入目录时不参与兼容读取（注入 = 只认注入目录，与改动前行为一致）。
        guard Self.manualLyricsDirectoryOverride == nil else { return [] }
        guard let documentsURL = LibraryRoot.documentsRootURL(fileManager: fileManager) else {
            return []
        }
        return [
            documentsURL.appendingPathComponent(LibraryRoot.lyricsDirectoryName, isDirectory: true),
            documentsURL.appendingPathComponent("lyrics-manual", isDirectory: true),
        ]
    }

    private func getManualLyricsFileURL(trackId: String) -> URL? {
        guard let dir = getManualLyricsDirectory() else { return nil }
        return dir.appendingPathComponent("\(trackId).json")
    }

    private func getLegacyManualLyricsFileURLs(trackId: String) -> [URL] {
        legacyManualLyricsDirectories().map { $0.appendingPathComponent("\(trackId).json") }
    }

    private func saveManualLyricsToDisk(lyrics: Lyrics, trackId: String) async {
        guard let fileURL = getManualLyricsFileURL(trackId: trackId) else {
            AppLog.error(.general, "❌ Failed to get manual lyrics file URL")
            return
        }
        do {
            let data = try encoder.encode(lyrics)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            AppLog.error(.general, "❌ Failed to save manual lyrics to disk: \(error)")
        }
    }

    private func removeManualLyricsFromDisk(trackId: String) async {
        // 新旧两个位置都删：旧位置的残留不能让「清除手工歌词」变成表面成功。
        if let fileURL = getManualLyricsFileURL(trackId: trackId) {
            try? fileManager.removeItem(at: fileURL)
        }
        for legacyURL in getLegacyManualLyricsFileURLs(trackId: trackId)
            where fileManager.fileExists(atPath: legacyURL.path) {
            try? fileManager.removeItem(at: legacyURL)
        }
    }

    private func loadManualOverridesFromDisk() async {
        // 新位置（`.qqplayer/lyrics/manual/`）优先；旧位置（`Documents/Lyrics/`、`Documents/lyrics-manual/`）
        // 兜底，且不覆盖新位置里已读到的同 id（新位置是权威）。
        let directories = [getManualLyricsDirectory()].compactMap { $0 } + legacyManualLyricsDirectories()
        for dir in directories {
            guard let files = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
                continue
            }
            for fileURL in files where fileURL.pathExtension == "json" {
                let trackId = fileURL.deletingPathExtension().lastPathComponent
                guard manualOverrides[trackId] == nil,
                      let data = try? Data(contentsOf: fileURL),
                      let lyrics = try? decoder.decode(Lyrics.self, from: data) else {
                    continue
                }
                manualOverrides[trackId] = lyrics
                cacheLyrics(lyrics, for: trackId)
            }
        }
    }

    // MARK: - Aligned Lyrics（时间轴自动对齐结果）

    /// 读 aligned 歌词库（对齐结果的唯一落库位置）。
    /// 命中即返回；磁盘读失败只记日志、返回 nil，让调用方继续走原链路。
    private func loadAlignedLyrics(forStableId stableId: String) -> Lyrics? {
        let store = AlignedLyricsStore.shared
        guard store.contains(forStableId: stableId) else { return nil }
        do {
            return try store.read(forStableId: stableId)
        } catch {
            AppLog.warn(.general, "⚠️ aligned lyrics read failed for \(stableId): \(error)")
            return nil
        }
    }

    /// 网络/手动歌词变更后作废文本不一致的 aligned 产物（防旧对齐压新歌词）。
    /// 判定统一走 `LyricAlignmentService.isStaleAligned`（含 hash=nil 旧产物）。
    private func invalidateStaleAlignedLyrics(for lyrics: Lyrics, stableId: String) {
        let store = AlignedLyricsStore.shared
        guard let aligned = try? store.read(forStableId: stableId),
              LyricAlignmentService.isStaleAligned(aligned, for: lyrics) else { return }
        do {
            try store.delete(forStableId: stableId)
            AppLog.info(.general, "🎯 歌词文本已变化，作废 aligned 产物: \(stableId)")
        } catch {
            AppLog.warn(.general, "⚠️ 作废 aligned 产物失败: \(stableId): \(error)")
        }
    }

    // MARK: - Embedded Lyrics

    private func getEmbeddedLyrics(for track: Track) async -> Lyrics? {
        let url = LibraryRoot.absoluteURL(forStoredPath: track.path)
        let ext = url.pathExtension.lowercased()

        switch ext {
        case "flac":
            if let lyricsText = await extractFlacLyrics(from: url) {
                return parseLyrics(lyricsText, source: .embedded)
            }
        case "mp3":
            if let lyricsText = await extractID3Lyrics(from: url) {
                return parseLyrics(lyricsText, source: .embedded)
            }
        case "dsf":
            if let lyricsText = await extractDSFLyrics(from: url) {
                return parseLyrics(lyricsText, source: .embedded)
            }
        case "ogg", "opus":
            if let lyricsText = await extractScannedVorbisLyrics(from: url) {
                return parseLyrics(lyricsText, source: .embedded)
            }
        case "dff":
            if let lyricsText = await extractScannedID3Lyrics(from: url) {
                return parseLyrics(lyricsText, source: .embedded)
            }
        default:
            break
        }

        if let lyricsText = await extractAVFoundationLyrics(from: url) {
            return parseLyrics(lyricsText, source: .embedded)
        }

        return nil
    }

    // MARK: - Helper Methods

    func getArtistName(for track: Track) throws -> String? {
        guard let artistId = track.artistId else { return nil }
        return try DatabaseManager.shared.read { db in
            try Artist.fetchOne(db, key: artistId)?.name
        }
    }

    func getAlbumName(for track: Track) throws -> String? {
        guard let albumId = track.albumId else { return nil }
        return try DatabaseManager.shared.read { db in
            try Album.fetchOne(db, key: albumId)?.title
        }
    }
}
