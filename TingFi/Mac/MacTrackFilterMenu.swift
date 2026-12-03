import SwiftUI

//
//  MacTrackFilterMenu.swift
//  TingFiMac target only.
//
//  macOS 歌曲列表工具条的「筛选」菜单（与 MacTrackSortMenu 并列，2026-12-02 筛选补齐）。
//  结构：顶部「清除筛选」（仅激活时出现）→ 四字段子菜单，当前选中值打勾。
//  单选语义：选新值直接替换旧筛选；偏好持久化由宿主统一做（macFilterPreference）。
//
//  onPrepare：菜单展开时按需加载上下文（播放次数 / 专辑年份），由宿主实现。
//

struct MacTrackFilterMenu: View {
    @Binding var filter: TrackFilter?
    let tracks: [Track]
    let context: TrackFilterContext
    let onChange: () -> Void
    let onPrepare: () -> Void

    var body: some View {
        Menu {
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
                        ForEach(TrackFiltering.options(field: field, tracks: tracks, context: context)) { option in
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
        } label: {
            MacActionLabel(
                title: "filter".localized,
                systemImage: filter == nil
                    ? "line.3.horizontal.decrease.circle"
                    : "line.3.horizontal.decrease.circle.fill"
            )
            .font(.callout)
            .simultaneousGesture(TapGesture().onEnded { onPrepare() })
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("filter".localized)
    }

    private func select(field: TrackFilterField, value: TrackFilterValue) {
        guard let newFilter = TrackFilter(field: field, value: value) else { return }
        filter = newFilter
        onChange()
    }
}
