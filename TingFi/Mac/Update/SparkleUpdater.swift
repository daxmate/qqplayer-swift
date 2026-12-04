//
//  SparkleUpdater.swift
//  TingFi
//  TingFiMac target only.
//
//  Sparkle 2.10.1 接入（2026-12-04 试验批）：应用内检查更新的唯一入口。
//  整个 App 生命周期只持有一个 SPUStandardUpdaterController（startingUpdater: true），
//  Sparkle 自己负责后台排期、下载、签名校验与替换安装；本文件不参与这些流程。
//
//  与旧更新器的关系：TingFi/Mac/Update/* 暂留（含 2.3.0 自研检查/下载/DMG 打开逻辑），
//  但 UI 与 App 启动入口已全部切到本类；真机验证通过后再整体删除旧实现。
//

import Sparkle

@MainActor
final class SparkleUpdater {
    static let shared = SparkleUpdater()

    /// 标准更新控制器：startingUpdater = true 即随控制器创建开始 Sparkle 的后台检查排期。
    /// 保持强引用贯穿 App 生命周期；释放控制器会停掉 Sparkle 的定时器。
    private let controller = SPUStandardUpdaterController(
        startingUpdater: true,
        updaterDelegate: nil,
        userDriverDelegate: nil
    )

    private init() {}

    /// 手动检查更新（菜单「检查更新…」与设置「关于」按钮共用；忽略后台检查间隔）。
    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }
}
