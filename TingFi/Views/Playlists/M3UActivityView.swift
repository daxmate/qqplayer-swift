// target: ios-only
//
//  M3UActivityView.swift
//  TingFi
//
//  UIActivityViewController 的 SwiftUI 包装（M3U 导出分享面板）。
//  仓库此前没有分享面板包装；放在 Views/Playlists 下随 iOS target 自动编译。
//

import SwiftUI
import UIKit

struct M3UActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
