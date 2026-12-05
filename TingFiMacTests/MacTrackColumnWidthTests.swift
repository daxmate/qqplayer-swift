//
//  MacTrackColumnWidthTests.swift
//  TingFiMacTests
//
//  迁移自 scripts/run-mac-column-width-tests.sh（50 项断言）：
//  列宽持久化（缺失 / round-trip / 夹紧 / 脏值）+ 渲染期收敛（只压不放 / 保底）
//  + 「写盘唯一入口」源码契约。生产逻辑来自 TingFi/Mac/MacTrackColumn*（不复制实现）。
//

import AppKit
import XCTest

final class MacTrackColumnWidthTests: XCTestCase {
    // MARK: - key 口径

    func testColumnKeysAreStable() {
        XCTAssertEqual(
            MacTrackColumnWidthStore.Column.title.defaultsKey,
            "mac.trackList.columnWidths.v1.title",
            "标题列 key"
        )
        XCTAssertEqual(
            MacTrackColumnWidthStore.Column.artist.defaultsKey,
            "mac.trackList.columnWidths.v1.artist",
            "艺人列 key"
        )
        XCTAssertEqual(
            MacTrackColumnWidthStore.Column.album.defaultsKey,
            "mac.trackList.columnWidths.v1.album",
            "专辑列 key"
        )
    }

    // MARK: - 持久化

    func testMissingKeysFallBackToInitialWidths() {
        let store = MacTrackColumnWidthStore(defaults: MacTestSupport.freshDefaults("column-missing"))
        let widths = store.load()
        XCTAssertEqual(widths, MacTrackColumnWidths(), "缺失时应等于 MacTrackColumnWidths() 默认值")
        XCTAssertEqual(widths.title, MacTrackColumnLayout.titleInitialWidth, "标题列初始宽度")
        XCTAssertEqual(widths.artist, MacTrackColumnLayout.artistInitialWidth, "艺人列初始宽度")
        XCTAssertEqual(widths.album, MacTrackColumnLayout.albumInitialWidth, "专辑列初始宽度")
    }

    func testSaveThenLoadRoundTrip() {
        let defaults = MacTestSupport.freshDefaults("column-roundtrip")
        MacTrackColumnWidthStore(defaults: defaults).save(
            MacTrackColumnWidths(title: 260, artist: 200, album: 240)
        )
        let reloaded = MacTrackColumnWidthStore(defaults: defaults).load()
        XCTAssertEqual(reloaded, MacTrackColumnWidths(title: 260, artist: 200, album: 240), "三列往返")
    }

    func testBelowMinimumClamped() {
        let defaults = MacTestSupport.freshDefaults("column-clamp-min")
        let store = MacTrackColumnWidthStore(defaults: defaults)
        store.save(MacTrackColumnWidths(title: 10, artist: 1, album: 0))
        let widths = store.load()
        XCTAssertEqual(widths.title, MacTrackColumnLayout.titleMinWidth, "标题列抬到最小宽度")
        XCTAssertEqual(widths.artist, MacTrackColumnLayout.artistMinWidth, "艺人列抬到最小宽度")
        XCTAssertEqual(widths.album, MacTrackColumnLayout.albumMinWidth, "专辑列抬到最小宽度")
    }

    func testAboveMaximumClamped() {
        let store = MacTrackColumnWidthStore(defaults: MacTestSupport.freshDefaults("column-clamp-max"))
        store.save(MacTrackColumnWidths(title: 99_999, artist: 99_999, album: 99_999))
        let widths = store.load()
        XCTAssertEqual(widths.title, MacTrackColumnWidthStore.maximumColumnWidth, "标题列上限")
        XCTAssertEqual(widths.artist, MacTrackColumnWidthStore.maximumColumnWidth, "艺人列上限")
        XCTAssertEqual(widths.album, MacTrackColumnWidthStore.maximumColumnWidth, "专辑列上限")
    }

    func testNonFiniteFallsBackPerColumn() {
        let store = MacTrackColumnWidthStore(defaults: MacTestSupport.freshDefaults("column-non-finite"))
        store.save(MacTrackColumnWidths(title: .nan, artist: 200, album: .infinity))
        let widths = store.load()
        XCTAssertEqual(widths.title, MacTrackColumnLayout.titleInitialWidth, "NaN 列回落初始宽度")
        XCTAssertEqual(widths.artist, 200, "正常列保持")
        XCTAssertEqual(widths.album, MacTrackColumnLayout.albumInitialWidth, "∞ 列回落初始宽度")
    }

    func testCorruptValuesFallBack() {
        let defaults = MacTestSupport.freshDefaults("column-corrupt")
        let store = MacTrackColumnWidthStore(defaults: defaults)
        store.save(MacTrackColumnWidths(title: 260, artist: 200, album: 240))
        defaults.set("broken", forKey: MacTrackColumnWidthStore.Column.title.defaultsKey)
        defaults.set(true, forKey: MacTrackColumnWidthStore.Column.artist.defaultsKey)
        let widths = store.load()
        XCTAssertEqual(widths.title, MacTrackColumnLayout.titleInitialWidth, "字符串脏值回落")
        XCTAssertEqual(widths.artist, MacTrackColumnLayout.artistMinWidth, "布尔脏值被夹到最小宽度（不当成 1pt 列）")
        XCTAssertEqual(widths.album, 240, "未受影响的列保持")
    }

    func testPartialValuesKeepOthers() {
        let defaults = MacTestSupport.freshDefaults("column-partial")
        defaults.set(210.0, forKey: MacTrackColumnWidthStore.Column.artist.defaultsKey)
        let widths = MacTrackColumnWidthStore(defaults: defaults).load()
        XCTAssertEqual(widths.title, MacTrackColumnLayout.titleInitialWidth, "缺标题列")
        XCTAssertEqual(widths.artist, 210, "有的艺人列按存的来")
        XCTAssertEqual(widths.album, MacTrackColumnLayout.albumInitialWidth, "缺专辑列")
    }

    // MARK: - 渲染期列宽收敛

    func testRenderTimeFit() {
        let columnMinimums = MacTrackColumnLayout.minimumWidths
        let fixedColumns = MacTrackColumnLayout.fixedColumnsWidth

        // ① 放得下 → 原样（只向下取整）
        let roomy = MacTrackColumnFit.fitted(
            MacTrackColumnWidths(title: 160, artist: 100, album: 90),
            availableWidth: 520,
            fixedWidth: fixedColumns,
            minimums: columnMinimums
        )
        XCTAssertEqual(roomy.title, 160, "F1a 放得下：标题列原样")
        XCTAssertEqual(roomy.artist, 100, "F1b 放得下：艺人列原样")
        XCTAssertEqual(roomy.album, 90, "F1c 放得下：专辑列原样")

        // ② 默认初始宽（300/140/180）在中栏 420 宽：必须压到预算内
        let defaultWidths = MacTrackColumnWidths(
            title: MacTrackColumnLayout.titleInitialWidth,
            artist: MacTrackColumnLayout.artistInitialWidth,
            album: MacTrackColumnLayout.albumInitialWidth
        )
        let budget420 = 420 - fixedColumns
        let fitted420 = MacTrackColumnFit.fitted(
            defaultWidths,
            availableWidth: 420,
            fixedWidth: fixedColumns,
            minimums: columnMinimums
        )
        let fitted420Total = MacTrackColumnFit.total(of: fitted420)
        XCTAssertTrue(fitted420Total <= budget420, "F2a 420 宽：总宽不超预算（\(fitted420Total) ≤ \(budget420)）")
        XCTAssertTrue(fitted420.title >= MacTrackColumnLayout.titleMinWidth, "F2b 420 宽：标题列保住最小宽")
        XCTAssertTrue(fitted420.artist >= MacTrackColumnLayout.artistMinWidth, "F2c 420 宽：艺人列保住最小宽")
        XCTAssertTrue(fitted420.album >= MacTrackColumnLayout.albumMinWidth, "F2d 420 宽：专辑列保住最小宽")
        XCTAssertTrue(fitted420Total < MacTrackColumnFit.total(of: defaultWidths), "F2e 420 宽：确实压缩了")

        // ③ 只压不放：窗口很宽也不把列撑大
        let wide = MacTrackColumnFit.fitted(
            defaultWidths,
            availableWidth: 1_400,
            fixedWidth: fixedColumns,
            minimums: columnMinimums
        )
        XCTAssertEqual(wide, defaultWidths, "F3 只压不放：可用宽富余时列宽不变")

        // ④ 极窄（中栏最小 320）：连最小宽都放不下时按比例硬压，仍不溢出
        let budgetNarrow = 320 - fixedColumns
        let narrow = MacTrackColumnFit.fitted(
            defaultWidths,
            availableWidth: 320,
            fixedWidth: fixedColumns,
            minimums: columnMinimums
        )
        let narrowTotal = MacTrackColumnFit.total(of: narrow)
        XCTAssertTrue(narrowTotal <= budgetNarrow, "F4a 320 宽：总宽不超预算（\(narrowTotal) ≤ \(budgetNarrow)）")
        XCTAssertTrue(narrow.title > 0 && narrow.artist > 0 && narrow.album > 0, "F4b 320 宽：三列都还有宽度（不压成 0）")

        // ⑤ 预算 ≤ 0（窗口被拖得比固定列还窄）→ 全 0，不返回负宽
        let collapsed = MacTrackColumnFit.fitted(
            defaultWidths,
            availableWidth: fixedColumns - 10,
            fixedWidth: fixedColumns,
            minimums: columnMinimums
        )
        XCTAssertEqual(collapsed, MacTrackColumnWidths(title: 0, artist: 0, album: 0), "F5 预算不足：三列归零")

        // ⑥ 脏值（NaN / 负数）不能让夹紧结果变成 NaN
        let dirty = MacTrackColumnFit.fitted(
            MacTrackColumnWidths(title: .nan, artist: -50, album: 180),
            availableWidth: 420,
            fixedWidth: fixedColumns,
            minimums: columnMinimums
        )
        XCTAssertTrue(dirty.title.isFinite && dirty.title >= 0, "F6a NaN → 0")
        XCTAssertTrue(dirty.artist >= 0, "F6b 负数 → 0")
        XCTAssertTrue(MacTrackColumnFit.total(of: dirty) <= budget420, "F6c 脏值输入也不超预算")

        // ⑦ 整数化：向下取整后总宽仍然 ≤ 预算（半像素累积是横向滚动条的常见来源）
        let fractional = MacTrackColumnFit.fitted(
            MacTrackColumnWidths(title: 300.7, artist: 140.7, album: 180.7),
            availableWidth: 421.3,
            fixedWidth: fixedColumns,
            minimums: columnMinimums
        )
        let fractionalValues = [fractional.title, fractional.artist, fractional.album]
        XCTAssertTrue(fractionalValues.allSatisfy { $0 == $0.rounded(.down) }, "F7a 列宽都是整数")
        XCTAssertTrue(
            MacTrackColumnFit.total(of: fractional) <= (421.3 - fixedColumns).rounded(.down),
            "F7b 取整后仍不超预算"
        )
    }

    // MARK: - 源码契约：写盘唯一入口

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // TingFiMacTests
            .deletingLastPathComponent() // 仓库根
    }

    private func countOccurrences(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0
        var searchRange = haystack.startIndex ..< haystack.endIndex
        while let found = haystack.range(of: needle, range: searchRange) {
            count += 1
            searchRange = found.upperBound ..< haystack.endIndex
        }
        return count
    }

    func testWritePathContract() throws {
        let viewPath = repoRoot.appendingPathComponent("TingFi/Mac/MacTrackListView.swift").path
        let viewSource = try String(contentsOfFile: viewPath, encoding: .utf8)
        XCTAssertTrue(
            viewSource.contains(".macTrackColumnWidthDrag(widths: $columnWidths)"),
            "列表应走 macTrackColumnWidthDrag 唯一入口"
        )
        XCTAssertFalse(
            viewSource.contains(".save("),
            "MacTrackListView 不得自己写盘（写盘只在 macTrackColumnWidthDrag 的 onCommit 内）"
        )
        XCTAssertTrue(
            viewSource.contains("MacTrackColumnWidthStore().load()"),
            "@State columnWidths 初值应来自 store.load()"
        )
        XCTAssertEqual(
            countOccurrences(of: "@State private var columnWidths", in: viewSource),
            1,
            "列宽只允许一份 @State（单一真相源）"
        )

        let resizerPath = repoRoot.appendingPathComponent("TingFi/Mac/MacTrackColumnResizer.swift").path
        let resizerSource = try String(contentsOfFile: resizerPath, encoding: .utf8)
        XCTAssertTrue(
            resizerSource.contains("func macTrackColumnWidthDrag("),
            "MacTrackColumnResizer.swift 应定义 macTrackColumnWidthDrag 入口"
        )
        XCTAssertEqual(
            countOccurrences(of: "store.save(newWidths)", in: resizerSource),
            1,
            "全仓只允许一个列宽写盘调用"
        )
        if let assign = resizerSource.range(of: "widths.wrappedValue = newWidths"),
           let save = resizerSource.range(of: "store.save(newWidths)")
        {
            XCTAssertTrue(assign.lowerBound < save.lowerBound, "先更新 @State 再写盘（顺序不可反）")
        } else {
            XCTFail("找不到「更新 @State → 写盘」两行")
        }
    }

    func testGroupedListBackdropContract() throws {
        let groupedPath = repoRoot.appendingPathComponent("TingFi/Mac/MacTrackGroupedView.swift").path
        let groupedSource = try String(contentsOfFile: groupedPath, encoding: .utf8)
        XCTAssertTrue(
            groupedSource.contains("\n            .background(MacGlassTableBackdropStripper())"),
            "MacTrackGroupedView.swift 的 ScrollView 必须挂 MacGlassTableBackdropStripper()（防漏接白槽位）"
        )
        XCTAssertEqual(
            countOccurrences(of: ".background(MacGlassTableBackdropStripper())", in: groupedSource),
            1,
            "分组列表只允许一处背板剥离器接线"
        )

        let supportPath = repoRoot.appendingPathComponent("TingFi/Mac/MacGlassBackdropSupport.swift").path
        let supportSource = try String(contentsOfFile: supportPath, encoding: .utf8)
        XCTAssertTrue(
            supportSource.contains("MacGlassBackdropSearch.hostingScrollView(above: self)"),
            "背板剥离器应通过 hostingScrollView 定位滚动容器（兼容非 NSTableView 的 ScrollView）"
        )
    }
}
