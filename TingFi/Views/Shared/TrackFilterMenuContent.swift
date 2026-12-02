import SwiftUI

//
//  TrackFilterMenuContent.swift
//  TingFi
//
//  iOS 筛选菜单条目（iOS-only；曲库与歌单共用的唯一 UI 入口）。
//  结构：顶部「清除筛选」（仅激活时出现）→ 四字段子菜单，当前选中值打勾。
//  宿主自己提供 Menu 的 label（工具栏图标 / 歌单表头图标各不相同）。
//
//  onPrepare：菜单展开时按需加载上下文（专辑年份 / 播放次数），由宿主实现。
//

struct TrackFilterMenuContent: View {
    @Binding var filter: TrackFilter?
    /// 每个字段的候选值（宿主用当前曲目 + 上下文构建）。
    let options: (TrackFilterField) -> [TrackFilterOption]
    /// 选中后回调（宿主用它持久化 / 重算列表）。
    let onChange: () -> Void
    /// 菜单展开时回调（按需加载上下文）。
    let onPrepare: () -> Void

    var body: some View {
        Group {
            if filter != nil {
                Button {
                    filter = nil
                    onChange()
                } label: {
                    Label("filter_clear".localized, systemImage: "xmark.circle")
                }
                Divider()
            }
            ForEach(TrackFilterField.allCases, id: \.self) { field in
                Menu {
                    ForEach(options(field)) { option in
                        Button {
                            select(field: field, value: option.value)
                        } label: {
                            HStack {
                                Text(option.title)
                                if filter?.field == field, filter?.value == option.value {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack {
                        Text(field.localizedTitle)
                        if filter?.field == field {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        }
        .onAppear { onPrepare() }
    }

    private func select(field: TrackFilterField, value: TrackFilterValue) {
        guard let newFilter = TrackFilter(field: field, value: value) else { return }
        filter = newFilter
        onChange()
    }
}
