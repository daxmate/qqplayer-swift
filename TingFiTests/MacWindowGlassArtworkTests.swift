//
//  MacWindowGlassArtworkTests.swift
//  TingFiTests
//
//  主窗玻璃底图来源选择（2026-12-01）：真实播放曲目优先，空闲回退「上次播放」占位。
//  只覆盖纯逻辑；玻璃视觉效果由真机验收。
//

import Foundation
import Testing

@testable import TingFi

struct MacWindowGlassArtworkTests {
    private func makeTrack(_ stableId: String, title: String = "花海") -> Track {
        Track(stableId: stableId, title: title, path: "/tmp/\(stableId).flac")
    }

    @Test("有 currentTrack 时优先用 currentTrack（即使占位也有值）")
    func prefersCurrentTrack() {
        let selection = MacWindowGlassArtwork.select(
            currentTrack: makeTrack("current"),
            idleTrack: makeTrack("idle")
        )
        #expect(selection?.track.stableId == "current")
        #expect(selection?.source == .current)
    }

    @Test("无 currentTrack 时回退「上次播放」占位")
    func fallsBackToIdlePlaceholder() {
        let selection = MacWindowGlassArtwork.select(
            currentTrack: nil,
            idleTrack: makeTrack("idle")
        )
        #expect(selection?.track.stableId == "idle")
        #expect(selection?.source == .idle)
    }

    @Test("两者都没有 ⇒ nil（普通玻璃，无模糊封面）")
    func nilWhenNoTrack() {
        #expect(MacWindowGlassArtwork.select(currentTrack: nil, idleTrack: nil) == nil)
    }

    @Test("同一首同时是 current 与占位 ⇒ 来源记 current（不误报 idle）")
    func sameTrackPrefersCurrentSource() {
        let track = makeTrack("same")
        let selection = MacWindowGlassArtwork.select(currentTrack: track, idleTrack: track)
        #expect(selection?.track == track)
        #expect(selection?.source == .current)
    }
}
