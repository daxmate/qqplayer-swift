//
//  main.swift
//  dup-detector selftest
//
//  DuplicateDetector 纯逻辑自检（无模拟器 / 无 DB）：swiftc 直编生产源码 + 本文件。
//  运行：bash scripts/run-dup-detector-tests.sh
//

import Foundation

var failures = 0

func expect(_ condition: Bool, _ label: String) {
    if condition {
        print("✅ \(label)")
    } else {
        failures += 1
        print("❌ \(label)")
    }
}

func candidate(
    _ stableId: String,
    title: String = "Song",
    artist: String = "Artist",
    durationMs: Int? = 200_000,
    fileSize: Int64? = 10_000_000,
    hash: String? = nil
) -> DuplicateCandidate {
    DuplicateCandidate(
        stableId: stableId,
        title: title,
        artistName: artist,
        albumTitle: "Album",
        path: "/library/\(stableId).flac",
        durationMs: durationMs,
        fileSize: fileSize,
        contentHash: hash
    )
}

// 1) 精确重复
do {
    let groups = DuplicateDetector.groups(from: [
        candidate("a", hash: "h"),
        candidate("b", title: "Copy", hash: "h"),
        candidate("c", title: "Other", hash: "x"),
    ])
    expect(groups.count == 1 && groups[0].kind == .exact && groups[0].tracks.count == 2, "精确重复按哈希分组")
}

// 2) 空白哈希不算精确
do {
    let groups = DuplicateDetector.groups(from: [
        candidate("a", title: "One", hash: "  "),
        candidate("b", title: "Two", artist: "Who", hash: ""),
    ])
    expect(groups.isEmpty, "空白哈希视为未指纹")
}

// 3) 疑似重复归一化
do {
    let groups = DuplicateDetector.groups(from: [
        candidate("a", title: "  Hello   World ", artist: "The  Artist"),
        candidate("b", title: "hello world", artist: "the artist"),
    ])
    expect(groups.count == 1 && groups[0].kind == .likely, "标题/歌手归一化 → 疑似重复")
}

// 4) 歌手不同不合并
do {
    let groups = DuplicateDetector.groups(from: [
        candidate("a", artist: "Artist One"),
        candidate("b", artist: "Artist Two"),
    ])
    expect(groups.isEmpty, "标题同歌手不同不合并")
}

// 5) 时长边界
do {
    let within = DuplicateDetector.groups(from: [
        candidate("a", durationMs: 200_000),
        candidate("b", durationMs: 201_500),
    ])
    let outside = DuplicateDetector.groups(from: [
        candidate("a", durationMs: 200_000),
        candidate("b", durationMs: 201_501),
    ])
    expect(within.count == 1 && outside.isEmpty, "时长差 1500ms 边界")
}

// 6) 传递合并
do {
    let groups = DuplicateDetector.groups(from: [
        candidate("a", hash: "same"),
        candidate("b", title: "Song (Alt)", hash: "same"),
        candidate("c", title: "song", durationMs: 200_100),
    ])
    expect(
        groups.count == 1 && groups[0].kind == .exact && groups[0].tracks.count == 3,
        "exact + likely 并查集传递合并"
    )
}

// 7) 可回收空间 + keeper
do {
    let groups = DuplicateDetector.groups(from: [
        candidate("a", fileSize: 10_000_000, hash: "h"),
        candidate("b", fileSize: 6_000_000, hash: "h"),
        candidate("c", fileSize: 4_000_000, hash: "h"),
    ])
    expect(groups[0].reclaimableBytes == 10_000_000, "可回收空间 = 总和 - 最大")
    expect(groups[0].keeper?.stableId == "a", "keeper = 体积最大")
}

// 8) keeper 同体积看码率
do {
    let groups = DuplicateDetector.groups(from: [
        candidate("long", durationMs: 300_000, fileSize: 10_000_000, hash: "h"),
        candidate("short", durationMs: 200_000, fileSize: 10_000_000, hash: "h"),
    ])
    expect(groups[0].keeper?.stableId == "short", "keeper 同体积取高码率")
}

// 9) 排序
do {
    let groups = DuplicateDetector.groups(from: [
        candidate("a1", title: "A", fileSize: 5_000_000, hash: "ha"),
        candidate("a2", title: "A", fileSize: 5_000_000, hash: "ha"),
        candidate("a3", title: "A", fileSize: 5_000_000, hash: "ha"),
        candidate("b1", title: "B", fileSize: 30_000_000, hash: "hb"),
        candidate("b2", title: "B", fileSize: 20_000_000, hash: "hb"),
    ])
    expect(groups.count == 2 && groups[0].id == "b1" && groups[1].id == "a1", "组按可回收空间降序")
}

// 10) 单曲组不输出
do {
    let groups = DuplicateDetector.groups(from: [candidate("only", title: "Unique", hash: "u")])
    expect(groups.isEmpty, "单曲组不输出")
}

if failures > 0 {
    print("❌ \(failures) 项失败")
    exit(1)
}
print("✅ DuplicateDetector 自检全部通过")
