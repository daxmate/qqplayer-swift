//
//  EQManager+BandStore.swift
//  TingFi
//
//  EQManager 作为 ManualEQEditorModel 数据入口的装配点（app 侧专用文件；
//  Mac 单测 target 不编它，避免拉入 AVAudioEngine / SFBAudioEngine 依赖）。
//

import Foundation

@MainActor
extension EQManager: EQBandStore, EQActivationHost {}
