//
//  MacTrackSortMenu.swift
//  TingFi
//
//  macOS 歌曲列表的工具条「排序」菜单（TingFiMac target only）。
//
//  背景（2026-11-23）：列表为纯净观感隐藏了表头（MacTrackListView 的
//  .tableColumnHeaders(.hidden)），点列头排序的入口随之消失；排序状态
//  sortOrder 与 .onChange(of: sortOrder) 的重排逻辑仍在。本视图把「字段 + 方向」
//  翻译成 SortDescriptor 数组写回 sortOrder —— 排序实现完全复用既有链路
//  （Table 原生排序 + displayedRows 镜像），不另起一套排序代码。
//
//  ⚠️ 排序 KeyPath 必须指向 MacTrackTableRow 的 @objc 存储属性：SortDescriptor
//  经 OC runtime 内省，计算属性会运行期 fatal（见 MacTrackTableRow.swift）。
//
//  2026-12-02 排序补齐：字段改用共享 TrackSortField（与 iOS 同一套）；
//  未知值排末尾靠「IsKnown 逆序 + 字段键」两条 descriptor 组合（SortDescriptor
//  单条无法同时满足升/降序的未知末尾）。
//

import SwiftUI

/// 共享规则 → Table 排序描述符（唯一翻译入口）。
enum MacTrackSortDescriptors {
    static func descriptors(for spec: TrackSortSpec) -> [SortDescriptor<MacTrackTableRow>] {
        let ascending = spec.direction == .ascending
        switch spec.field {
        case .manualOrder:
            return []
        case .title:
            return pair(\.titleIsKnown, \.sortTitle, ascending: ascending)
        case .artist:
            return pair(\.artistIsKnown, \.sortArtist, ascending: ascending)
        case .album:
            return pair(\.albumIsKnown, \.sortAlbum, ascending: ascending)
        case .duration:
            return pair(\.durationIsKnown, \.durationMs, ascending: ascending)
        case .dateAdded:
            return pair(\.dateAddedIsKnown, \.dateAdded, ascending: ascending)
        case .playCount:
            return pair(\.playCountIsKnown, \.playCount, ascending: ascending)
        case .fileSize:
            return pair(\.fileSizeIsKnown, \.fileSize, ascending: ascending)
        case .year:
            return pair(\.albumYearIsKnown, \.albumYear, ascending: ascending)
        case .format:
            return pair(\.formatIsKnown, \.format, ascending: ascending)
        case .sampleRate:
            return pair(\.sampleRateIsKnown, \.sampleRate, ascending: ascending)
        }
    }

    /// IsKnown 逆序（1 在前 = 未知排末尾）+ 字段键按方向排序。
    private static func pair<Value: Comparable>(
        _ known: KeyPath<MacTrackTableRow, Int>,
        _ value: KeyPath<MacTrackTableRow, Value>,
        ascending: Bool
    ) -> [SortDescriptor<MacTrackTableRow>] {
        [
            SortDescriptor(known, order: .reverse),
            SortDescriptor(value, order: ascending ? .forward : .reverse),
        ]
    }
}

/// 工具条「排序」菜单：字段 → 升/降序 + 「默认顺序」复位。
/// 当前生效项靠菜单勾选标出（表头已隐藏，没有列头指示器）。
struct MacTrackSortMenu: View {
    @Binding var sortOrder: [SortDescriptor<MacTrackTableRow>]
    /// nil = 默认顺序。
    @Binding var spec: TrackSortSpec?

    private let fields = TrackSortField.menuOrder.filter { $0 != .manualOrder }

    var body: some View {
        Menu {
            Button {
                apply(nil)
            } label: {
                HStack {
                    Text("sort_default".localized)
                    if spec == nil { Image(systemName: "checkmark") }
                }
            }
            Divider()
            ForEach(fields, id: \.self) { field in
                Menu {
                    Button {
                        apply(TrackSortSpec(field: field, direction: .ascending))
                    } label: {
                        directionLabel(field, .ascending)
                    }
                    Button {
                        apply(TrackSortSpec(field: field, direction: .descending))
                    } label: {
                        directionLabel(field, .descending)
                    }
                } label: {
                    HStack {
                        Text(field.localizedTitle)
                        if spec?.field == field { Image(systemName: "checkmark") }
                    }
                }
            }
        } label: {
            MacActionLabel(title: "sort".localized, systemImage: "arrow.up.arrow.down")
                .font(.callout)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("sort".localized)
    }

    private func directionLabel(_ field: TrackSortField, _ direction: TrackSortDirection) -> some View {
        HStack {
            Text(direction == .ascending ? "sort_ascending".localized : "sort_descending".localized)
            if spec == TrackSortSpec(field: field, direction: direction) {
                Image(systemName: "checkmark")
            }
        }
    }

    /// 写回 sortOrder（触发 Table 重排）+ 持久化。默认顺序 = 清空 sortOrder。
    private func apply(_ newSpec: TrackSortSpec?) {
        spec = newSpec
        sortOrder = newSpec.map(MacTrackSortDescriptors.descriptors(for:)) ?? []
        TrackSortPreference.save(newSpec, key: TrackSortPreference.macKey)
    }
}
