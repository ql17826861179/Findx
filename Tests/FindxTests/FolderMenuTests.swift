import AppKit
import XCTest
@testable import Findx

final class FolderMenuTests: XCTestCase {
    @MainActor func testBlankMenuAfterSelectionInAnotherPane() throws {
        _ = NSApplication.shared
        let workspace = Workspace(name: "Test", paths: ["/tmp", "/Users"])
        let state = SessionState(workspaces: [workspace], currentWorkspace: workspace.id)
        let app = AppModel(state: state, loadDirectories: false, persistSession: false)
        let pane = app.panes[1]
        pane.selection = [URL(fileURLWithPath: "/Users/Shared")]
        let owner = NativeFileList.Coordinator(app: app, pane: pane)
        let table = FileTableView()
        owner.table = table
        let menu = NSMenu()
        table.menu = menu
        owner.menuNeedsUpdate(menu)
        XCTAssertTrue(app.activePane === pane)
        XCTAssertTrue(pane.selection.isEmpty)
        XCTAssertEqual(menu.items.first?.title, "新建文件夹")
        for name in ["显示简介", "使用群组", "分组方式", "排序方式", "查看显示选项", "复制路径"] {
            XCTAssertNotNil(menu.item(withTitle: name))
        }
        XCTAssertNil(menu.item(withTitle: "移到废纸篓"))
        let group = try XCTUnwrap(menu.item(withTitle: "分组方式")?.submenu?.item(withTitle: "种类") as? FileMenuItem)
        group.callback()
        XCTAssertEqual(pane.tab.grouping, .kind)
        XCTAssertNotEqual(app.panes[0].tab.grouping, .kind)
    }

    @MainActor func testColumnInfoUsesNestedFolder() async throws {
        let workspace = Workspace(name: "Test", paths: ["/tmp"])
        let app = AppModel(state: SessionState(workspaces: [workspace], currentWorkspace: workspace.id), loadDirectories: false, persistSession: false)
        let nested = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: nested) }
        let context = FolderMenu(app: app, pane: app.activePane, folder: nested)
        context.perform(try XCTUnwrap(context.entries.first { $0.title == "显示简介" }))
        for _ in 0..<100 where app.detailText == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(app.detailText?.contains(nested.path) == true)
        XCTAssertEqual(app.activePane.tab.path, "/tmp")
    }
}
