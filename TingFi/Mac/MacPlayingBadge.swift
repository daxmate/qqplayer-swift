//
//  MacPlayingBadge.swift
//  TingFi
//
//  「正在播放」的唯一视觉标识（Mac 列表 / 分组两处复用；2026-12-03 方案 C）。
//
//  方案 C 取消了原来的 8% 整行淡底：播放识别交给封面左下角这枚小角标，
//  把「整行」留给选中块，两者不再抢视觉。无边框、无文字、不参与无障碍朗读
//  （行内标题已用 accent 色 + semibold 表达播放态）。
//

import SwiftUI

/// 封面角标：黑色半透明圆底 + 白色小喇叭。
struct MacPlayingBadge: View {
    /// 角标直径（列表 14 / 分组 12，由调用方决定）
    var size: CGFloat = 14

    /// 喇叭字号：以 14 为基准按 size 等比缩放，基准值取 DesignTokens.font8
    private var glyphSize: CGFloat {
        DesignTokens.font8 * (size / 14)
    }

    var body: some View {
        Circle()
            .fill(Color.black.opacity(0.55))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: glyphSize))
                    .foregroundColor(.white)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
