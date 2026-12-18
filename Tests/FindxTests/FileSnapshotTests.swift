import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Findx

final class FileSnapshotTests: XCTestCase {
    private func item(_ name: String, tags: [String] = [], size: Int = 1) -> FileItem {
        FileItem(metadata: ["kMDItemUserTags": tags, "kMDItemFSSize": size], url: URL(fileURLWithPath: "/tmp/" + name, isDirectory: false))
    }
    func testFirstClickSelectsImmediatelyAndOnlyMatchingSecondClickOpens() {
        var clicks = FileClickSequence()
        func opens(_ t: Double, _ name: String = "a", x: CGFloat = 0, modified: Bool = false) -> Bool {
            clicks.shouldOpen(item(name).url, at: CGPoint(x: x, y: 0), time: t, interval: 0.4, modified: modified)
        }
        XCTAssertFalse(opens(0))
        XCTAssertTrue(opens(0.2, x: 2))
        XCTAssertFalse(opens(0.3))
        XCTAssertFalse(opens(0.4, "b"))
        XCTAssertFalse(opens(0.5, "b", x: 12))
        XCTAssertFalse(opens(1.0, "b", x: 12))
        XCTAssertFalse(opens(1.1, "b", x: 12, modified: true))
        XCTAssertFalse(opens(1.2, "b", x: 12))
        XCTAssertTrue(opens(1.3, "b", x: 12))
    }
    @MainActor func testNestedColumnActionsAndViewSwitch() async {
        let app = AppModel(state:.initial(), loadDirectories:false, persistSession:false)
        let pane = app.activePane
        let root = item("root"), child = item("root/nested")
        pane.items = [root]
        pane.tab.view = .columns
        pane.selectColumnItem(child)
        XCTAssertEqual(pane.selected, [child])
        XCTAssertTrue(pane.controls.hasSelection)
        pane.selection = [root.url]
        XCTAssertEqual(pane.selected, [root])
        pane.selectColumnItem(child)
        pane.tab.view = .icons
        XCTAssertTrue(pane.selected.isEmpty)
        XCTAssertTrue(pane.selection.isEmpty)
        XCTAssertFalse(pane.controls.hasSelection)
    }
    @MainActor func testNestedColumnDoesNotOverwriteIncomingTabHistory() async {
        let app = AppModel(state:.initial(), loadDirectories:false, persistSession:false)
        let pane = app.activePane
        pane.tab.view = .columns
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        var other = TabState(path:path)
        other.navigation = TabNavigation(current:BrowseState(path:path, query:"keep", selectedPaths:[path + "/match"]))
        pane.state.tabs.append(other)
        pane.selectColumnItem(item("root/nested"))
        pane.activate(other.id)
        XCTAssertEqual(pane.query,"keep")
        XCTAssertEqual(pane.selection.first?.path,path + "/match")
        XCTAssertTrue(pane.selected.isEmpty)
        pane.stopObserving()
    }
    @MainActor func testVisibleIndexTracksSortingGroupingAndFilter() async throws {
        let app = AppModel(state:.initial(), loadDirectories:false, persistSession:false)
        let pane = app.activePane
        let a = item("aaa.txt"), b = item("bbb.png")
        pane.items = [b,a]
        pane.selection = [b.url]
        while pane.presenting { try await Task.sleep(nanoseconds:1_000_000) }
        XCTAssertEqual(pane.firstVisibleSelection,1)
        pane.tab.grouping = .kind
        while pane.presenting { try await Task.sleep(nanoseconds:1_000_000) }
        XCTAssertEqual(pane.firstVisibleSelection,pane.displayedItems.firstIndex(of:b))
        pane.query = "aaa"
        while pane.presenting { try await Task.sleep(nanoseconds:1_000_000) }
        XCTAssertNil(pane.firstVisibleSelection)
    }
    @MainActor func testDividerAndSelectionOnlyPublishNecessaryChanges() async throws {
        let app = AppModel(state:.initial(),loadDirectories:false,persistSession:false)
        let pane = app.activePane
        let key = app.workspace.tree.layoutKey
        let revision = app.layoutRevision
        var roots = 0, controls = 0
        let subscriptions = [app.objectWillChange.sink { roots += 1 }, pane.controls.objectWillChange.sink { controls += 1 }]
        for index in 1...50 {
            let fraction = 0.2 + Double(index) / 100
            app.rememberDivider([fraction,1 - fraction],key:key,revision:revision)
            pane.selection = [item("row-\(index)").url]
        }
        XCTAssertEqual(roots,0)
        XCTAssertEqual(controls,1)
        XCTAssertTrue(pane.controls.hasSelection)
        XCTAssertEqual(try XCTUnwrap(app.workspace.splitWeights?[key]?.first),0.7,accuracy:0.001)
        app.balancePanes()
        app.rememberDivider([0.8,0.2],key:key,revision:revision)
        XCTAssertEqual(app.workspace.splitWeights,[:])
        pane.selection = []
        XCTAssertFalse(pane.controls.hasSelection)
        pane.tab.path = "/tmp"
        XCTAssertEqual(pane.controls.path,"/tmp")
        withExtendedLifetime(subscriptions) {}
    }
    func testDuplicateTagsCollapseAndDragHaveStableIdentity() {
        let a = item("a", tags: ["red","green"]), b = item("b", tags: ["red"])
        let groups = FileGrouping.sections([a,b], mode: .tag)
        let table = FileTableSnapshot(groups)
        let selected = table.selectedRows([a.url])
        XCTAssertEqual(selected.count, 2)
        XCTAssertEqual(selected.compactMap { table[$0].item }, [a,a])
        XCTAssertEqual(table.firstSelectedDuplicate(a.url, in: selected), selected.first)
        let folded = FileTableSnapshot(groups, collapsed: ["tag:red"])
        XCTAssertEqual(folded.selectedRows([a.url,b.url]).count, 1)
        XCTAssertNil(folded.firstRow[b.url])
        XCTAssertEqual(folded[folded.firstRow[a.url]!].item, a)
    }
    @MainActor func testReconcileLargeSelectionAfterRefreshAndFocusActiveTab() async throws {
        let files = (0..<2000).map { item("file-\($0)") }
        let pane = PaneModel(PaneState(path: "/tmp"))
        pane.install(DirectorySnapshot(files))
        pane.selection = Set(files.reversed().map(\.url))
        XCTAssertEqual(pane.selected, files)
        pane.activate(pane.tab.id)
        XCTAssertFalse(pane.loading)
        XCTAssertEqual(pane.items.count, files.count)
        let changed = item("file-1", size: 104)
        pane.install(DirectorySnapshot([changed,files[0]]))
        XCTAssertEqual(pane.selected, [changed,files[0]])
        XCTAssertEqual(pane.selection.count, 2)
        pane.selection = [files[0].url]
        XCTAssertEqual(pane.selected, [files[0]])
    }
    @MainActor func testNativeTableSelectionSortAndFilterWithLargeSnapshot() async throws {
        _ = NSApplication.shared
        let app = AppModel(state: .initial(), loadDirectories: false, persistSession: false)
        let pane = app.activePane
        let files = (0..<10000).map { item(String(format:"file-%05d.txt", $0)) }
        pane.install(DirectorySnapshot(files))
        func waitForRows() async throws {
            for _ in 0..<1000 where pane.presenting { try await Task.sleep(nanoseconds: 5_000_000) }
            XCTAssertFalse(pane.presenting)
        }
        try await waitForRows()
        let host = NSHostingView(rootView: NativeFileList(pane: pane).environmentObject(app))
        let window = NSWindow(contentRect: NSRect(x:0,y:0,width:800,height:560), styleMask:[.borderless], backing:.buffered, defer:false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        func locate(_ view: NSView) -> FileTableView? {
            if let table = view as? FileTableView { return table }
            for child in view.subviews { if let found = locate(child) { return found } }
            return nil
        }
        let table = try XCTUnwrap(locate(host))
        XCTAssertEqual(table.numberOfRows, files.count)
        let start = CFAbsoluteTimeGetCurrent()
        for i in 0..<100 { table.selectRowIndexes(IndexSet(integer:i), byExtendingSelection:false) }
        print(String(format:"Native table 100 selection changes / 10000 rows: %.2f ms", (CFAbsoluteTimeGetCurrent()-start)*1000))
        XCTAssertEqual(pane.selected, [files[99]])
        pane.tab.ascending = false
        try await waitForRows()
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(table.selectedRow, 9900)
        pane.query = "file-003"
        pane.query = "file-000"
        try await waitForRows()
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(table.numberOfRows,100)
        XCTAssertEqual(table.selectedRow, 0)
        XCTAssertEqual(pane.selected, [files[99]])
    }
}
