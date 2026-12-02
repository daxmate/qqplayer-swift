//
//  TrackSortMenuContent.swift
//  TingFi
//
//  iOS 排序菜单条目（iOS-only；曲库与歌单共用的唯一 UI 入口）。
//  字段 → 升序 / 降序 二级菜单；手动顺序没有方向，直接作为一项。
//  宿主自己提供 Menu 的 label（图标 / 边距各不相同），只复用这里的条目逻辑。
//

import SwiftUI

struct TrackSortMenuContent: View {
    /// 可用字段（歌单含 manualOrder，曲库不含）。
    let fields: [TrackSortField]
    @Binding var spec: TrackSortSpec
    /// 选中后回调（宿主用它持久化偏好）。
    let onSelect: () -> Void

    var body: some View {
        ForEach(fields, id: \.self) { field in
            if field == .manualOrder {
                Button {
                    select(TrackSortSpec(field: .manualOrder))
                } label: {
                    fieldLabel(field)
                }
            } else {
                Menu {
                    Button {
                        select(TrackSortSpec(field: field, direction: .ascending))
                    } label: {
                        directionLabel(field, .ascending)
                    }
                    Button {
                        select(TrackSortSpec(field: field, direction: .descending))
                    } label: {
                        directionLabel(field, .descending)
                    }
                } label: {
                    fieldLabel(field)
                }
            }
        }
    }

    private func select(_ newSpec: TrackSortSpec) {
        spec = newSpec
        onSelect()
    }

    private func fieldLabel(_ field: TrackSortField) -> some View {
        HStack {
            Text(field.localizedTitle)
            if spec.field == field && field == .manualOrder {
                Image(systemName: "checkmark")
            }
        }
    }

    private func directionLabel(_ field: TrackSortField, _ direction: TrackSortDirection) -> some View {
        HStack {
            Text(direction == .ascending ? "sort_ascending".localized : "sort_descending".localized)
            if spec == TrackSortSpec(field: field, direction: direction) {
                Image(systemName: "checkmark")
            }
        }
    }
}
