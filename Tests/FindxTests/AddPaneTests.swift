import XCTest
@testable import Findx

final class AddPaneTests: XCTestCase {
    func testRepeatedAddBalancesGridAndRespectsLimit() throws {
        var w = Workspace(name: "Grid", paths: ["/tmp"])
        try WorkspaceGraph.addPane(&w)
        XCTAssertEqual(WorkspaceGraph.frames(w)[w.activePane], CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        try WorkspaceGraph.addPane(&w)
        XCTAssertEqual(WorkspaceGraph.frames(w)[w.activePane]?.minY, 0.5)
        w.panes[2].tabs[0].path = "/Users"
        try WorkspaceGraph.addPane(&w)
        XCTAssertEqual(w.panes.last?.tabs.first?.path, "/Users")
        XCTAssertTrue(WorkspaceGraph.frames(w).values.allSatisfy { $0.width == 0.5 && $0.height == 0.5 })
        for _ in 4..<12 { try WorkspaceGraph.addPane(&w) }
        XCTAssertThrowsError(try WorkspaceGraph.addPane(&w))
        XCTAssertEqual(Set(w.tree.ids).count, 12)
    }

    @MainActor func testResetToDesktop() throws {
        var w = Workspace(name: "Grid", paths: ["/tmp", "/Users", "/Applications"])
        let other = Workspace(name: "Other", paths: ["/Library"])
        try WorkspaceGraph.setMinimized(&w, pane: w.panes[1].id, minimized: true)
        let app = AppModel(state: SessionState(workspaces: [w, other], currentWorkspace: w.id),
                           loadDirectories: false, persistSession: false)
        app.maximized = w.activePane
        for _ in 0..<2 {
            app.activePane.newTab(URL(fileURLWithPath: "/Users"))
            app.resetPanesToDesktop()
            XCTAssertEqual(app.panes.count, 1)
            XCTAssertEqual(app.workspace.id, w.id)
            XCTAssertEqual(app.workspace.tree.ids, [app.activePane.id])
            XCTAssertEqual(app.activePane.state.tabs.count, 1)
            XCTAssertEqual(app.activePane.url.path, URL.desktopDirectory.path)
            XCTAssertNil(app.maximized)
            XCTAssertEqual(app.session.workspaces.last?.activePane, other.activePane)
            try app.session.validate()
        }
    }

    func testStackedAndMinimized() throws {
        var w = Workspace(name: "Stack", paths: ["/tmp"])
        let first = w.activePane
        _ = try WorkspaceGraph.split(&w, at: first, edge: .bottom)
        try WorkspaceGraph.addPane(&w)
        XCTAssertEqual(WorkspaceGraph.frames(w)[w.activePane]?.minX, 0.5)
        try WorkspaceGraph.setMinimized(&w, pane: first, minimized: true)
        try WorkspaceGraph.addPane(&w)
        XCTAssertNil(WorkspaceGraph.frames(w)[first])
        XCTAssertEqual(WorkspaceGraph.frames(w)[w.activePane]?.minY, 0.5)
    }
}
