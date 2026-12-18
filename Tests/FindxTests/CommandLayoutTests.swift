import XCTest
import SwiftUI
import AppKit
@testable import Findx

final class CommandLayoutTests: XCTestCase {
    @MainActor func testFileColumnsFitAfterWindowResizeAndRestorePreferredWidths() {
        _ = NSApplication.shared
        let scroll = FileListScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        let table = FileTableView()
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.intercellSpacing = NSSize(width: 5, height: 0)
        for (index, sizes) in [(245.0, 105.0), (90.0, 75.0), (70.0, 55.0), (105.0, 65.0)].enumerated() {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("\(index)"))
            column.width = sizes.0; column.minWidth = sizes.1
            table.addTableColumn(column)
        }
        scroll.documentView = table
        func resize(_ width: CGFloat) {
            scroll.setFrameSize(NSSize(width: width, height: 300))
            scroll.layout()
        }
        resize(600)
        resize(350)
        XCTAssertLessThanOrEqual(table.frame.width, scroll.contentSize.width + 0.5)
        XCTAssertLessThan(table.tableColumns[1].width, 90)
        resize(600)
        XCTAssertEqual(table.tableColumns[1].width, 90, accuracy: 0.5)
        XCTAssertLessThanOrEqual(table.frame.width, scroll.contentSize.width + 0.5)
        resize(250)
        XCTAssertGreaterThan(table.frame.width, scroll.contentSize.width)
    }
    func testCustomizationSurvivesSessionRoundTripAndIgnoresMissingCommands() throws {
        var state = SessionState.initial()
        let command = QuickAction(name: "Open", executable: "/usr/bin/open", arguments: "$folder")
        let action = "action:" + command.id.uuidString
        state.quickActions = [command]
        state.bookmarks = [Bookmark(name: "A", path: "/tmp"), Bookmark(name: "B", path: "/Applications")]
        state.preferences.visibleTools = [action,"bookmarks:收藏","new","refresh","new","unknown"]
        state.preferences.contextActions = ["hash",action,"open"]
        var restored = try JSONDecoder().decode(SessionState.self, from: JSONEncoder().encode(state))
        try restored.validate()
        XCTAssertEqual(CommandLayout.visible(in:restored,toolbar:true).map(\.id), [action,"bookmarks:收藏","new","refresh"])
        XCTAssertEqual(CommandLayout.visible(in:restored,toolbar:false).map(\.id), ["hash",action,"open"])
        restored.quickActions[0].name = "重命名命令"
        XCTAssertEqual(CommandLayout.visible(in:restored,toolbar:true).first?.title, "重命名命令")
        restored.quickActions = []; restored.bookmarks = []
        XCTAssertEqual(CommandLayout.visible(in:restored,toolbar:true).map(\.id), ["new","refresh"])
        XCTAssertEqual(CommandLayout.visible(in:restored,toolbar:false).map(\.id), ["hash","open"])
    }

    @MainActor func testWorkspaceWindowMaintainsNativeTablesAndSelectionAcrossSidebarAndToolbarChanges() async throws {
        _ = NSApplication.shared
        let workspace = Workspace(name: "test", paths: ["/tmp", "/Applications"])
        let state = SessionState(workspaces: [workspace], currentWorkspace: workspace.id)
        let app = AppModel(state: state, loadDirectories: false, persistSession: false)
        for pane in app.panes { pane.items = [FileItem(URL(fileURLWithPath: "/Applications/Findx.app"))] }
        for _ in 0..<200 where app.panes.contains(where: { $0.presenting }) { try await Task.sleep(nanoseconds: 5_000_000) }
        let host = NSHostingController(rootView: MainView().environmentObject(app))
        let window = NSWindow(contentViewController:host)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setContentSize(NSSize(width:1380,height:850))
        func allTables(_ view: NSView) -> [FileTableView] {
            if let table = view as? FileTableView { return [table] }
            return view.subviews.flatMap(allTables)
        }
        func settle() async throws {
            host.view.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 220_000_000)
            host.view.layoutSubtreeIfNeeded()
        }
        try await settle()
        let tables = allTables(host.view)
        XCTAssertEqual(tables.count, 2)
        for table in tables {
            let cell = try XCTUnwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? FileListCell)
            cell.layoutSubtreeIfNeeded()
            XCTAssertEqual(cell.textField?.font, NSFont.systemFont(ofSize: 13, weight: .regular))
            XCTAssertEqual(cell.imageView?.frame.width, 18)
            XCTAssertEqual(table.rect(ofRow: 0).height, 24)
            XCTAssertEqual(cell.imageView?.frame.midY, cell.bounds.midY)
            XCTAssertNil(table.headerView)
            XCTAssertNil(table.cornerView)
            XCTAssertEqual(table.tableColumns.map { $0.identifier.rawValue }, ["name"])
            let name = try XCTUnwrap(table.tableColumns.first)
            XCTAssertEqual(name.width + table.intercellSpacing.width, table.bounds.width, accuracy: 1)
            XCTAssertEqual(table.rect(ofRow: 0).minY, 0, accuracy: 0.5)
            let scroll = try XCTUnwrap(table.enclosingScrollView)
            XCTAssertEqual(scroll.contentView.frame.height, scroll.bounds.height, accuracy: 1)
        }
        let first = try XCTUnwrap(tables.first)
        XCTAssertEqual(first.numberOfRows, 1)
        first.selectRowIndexes(IndexSet(integer:0),byExtendingSelection:false)
        XCTAssertEqual(app.activePane.selected.first?.name,"Findx.app")
        app.showSidebar = false
        app.preferences.visibleTools = ["refresh","layout","quicklook","search"]
        try await settle()
        let updated = allTables(host.view)
        XCTAssertEqual(updated.map(ObjectIdentifier.init), tables.map(ObjectIdentifier.init))
        XCTAssertEqual(first.selectedRow,0)
        XCTAssertGreaterThan(first.bounds.width, 0)
        if updated.count == 2 {
            let left = try XCTUnwrap(first.enclosingScrollView)
            let right = try XCTUnwrap(updated[1].enclosingScrollView)
            XCTAssertEqual(left.convert(left.bounds, to: nil).maxY, right.convert(right.bounds, to: nil).maxY, accuracy: 1)
            XCTAssertLessThanOrEqual(left.convert(left.bounds, to: nil).maxX, right.convert(right.bounds, to: nil).minX + 1)
            XCTAssertEqual(right.bounds.height - left.bounds.height, 28, accuracy: 1)
            app.focus(app.panes[1])
            try await settle()
            XCTAssertEqual(left.bounds.height - right.bounds.height, 28, accuracy: 1)
            XCTAssertEqual(first.selectedRow, 0)
        }
    }

    @MainActor func testToolbarDoesNotAnimateOrRecreateOnSidebarToggle() async throws {
        _ = NSApplication.shared
        let workspace = Workspace(name: "test", paths: ["/tmp"])
        let state = SessionState(workspaces: [workspace], currentWorkspace: workspace.id)
        let app = AppModel(state: state, loadDirectories: false, persistSession: false)
        let host = NSHostingController(rootView: MainView().environmentObject(app))
        let window = NSWindow(contentViewController: host)
        window.styleMask.insert([.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setContentSize(NSSize(width: 1200, height: 800))
        window.displayIfNeeded()
        host.view.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 150_000_000)

        func toolbarViews(_ view: NSView) -> [NSView] {
            var found: [NSView] = []
            if String(describing: type(of: view)).contains("Toolbar") {
                found.append(view)
            }
            for sub in view.subviews { found.append(contentsOf: toolbarViews(sub)) }
            return found
        }
        let initialItems = (window.toolbar?.items ?? []).map { ObjectIdentifier($0) }
        // The flat toolbar lives in the content view, leaving the system toolbar empty.
        XCTAssertTrue(initialItems.isEmpty)

        app.showSidebar.toggle()
        host.view.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 30_000_000)
        if let root = window.contentView?.superview {
            for view in toolbarViews(root) {
                XCTAssertTrue(view.layer?.animationKeys()?.isEmpty ?? true, "Unexpected animation on \(type(of: view))")
            }
        }
        try await Task.sleep(nanoseconds: 250_000_000)
        let afterItems = (window.toolbar?.items ?? []).map { ObjectIdentifier($0) }
        XCTAssertEqual(afterItems, initialItems)
    }

    @MainActor func testTitlebarDoubleClickHitTestingAndZoomAcrossEntireTopBar() async throws {
        _ = NSApplication.shared
        let workspace = Workspace(name: "test", paths: ["/tmp"])
        let state = SessionState(workspaces: [workspace], currentWorkspace: workspace.id)
        let coordinator = WorkspaceWindows(state: state, persist: false, loadDirectories: false)
        let host = NSHostingController(rootView: WorkspaceWindowRoot(id: coordinator.initialWindow, coordinator: coordinator))
        let window = NSWindow(contentViewController: host)
        window.styleMask.insert([.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setContentSize(NSSize(width: 1200, height: 800))
        window.displayIfNeeded()
        host.view.layoutSubtreeIfNeeded()
        coordinator.register(window, id: coordinator.initialWindow)
        try await Task.sleep(nanoseconds: 150_000_000)

        // Check every resize before the next run loop can mask a transient jump.
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let buttons = try kinds.map { try XCTUnwrap(window.standardWindowButton($0)) }
        let expectedCenterFromTop = FinderMetrics.toolbarHeight / 2
        var resizeMismatches = 0
        let resizeToken = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: nil) { _ in
            for (index, button) in buttons.enumerated() {
                let rect = button.convert(button.bounds, to: nil)
                if abs(rect.midX - CGFloat(24 + 23 * index)) > 0.5 || abs((window.frame.height - rect.midY) - expectedCenterFromTop) > 0.5 {
                    resizeMismatches += 1
                }
            }
        }
        defer { NotificationCenter.default.removeObserver(resizeToken) }
        let original = window.frame
        for step in Array(0...12) + (0..<12).reversed() {
            window.setFrame(original.insetBy(dx: CGFloat(step * 6), dy: CGFloat(step * 4)), display: true)
            for (index, button) in buttons.enumerated() {
                let rect = button.convert(button.bounds, to: nil)
                XCTAssertEqual(rect.midX, CGFloat(24 + 23 * index), accuracy: 0.5)
                XCTAssertEqual(window.frame.height - rect.midY, expectedCenterFromTop, accuracy: 0.5)
            }
        }
        XCTAssertEqual(resizeMismatches, 0)
        let topY = window.frame.height - expectedCenterFromTop
        // The native window controls must stay visible, vertically centered in the top bar, and not trigger zoom.
        let close = try XCTUnwrap(window.standardWindowButton(.closeButton))
        XCTAssertFalse(close.isHidden)
        XCTAssertEqual(close.superview?.alphaValue, 1)
        XCTAssertNotEqual(close.superview?.superview?.isHidden, true)
        XCTAssertNil(window.toolbar)
        let closeRect = close.convert(close.bounds, to: nil)
        let toolbarSurface = try XCTUnwrap(window.contentView?.superview?.hitTest(NSPoint(x: 500, y: topY)) as? ToolbarDragArea.Surface)
        let toolbarRect = toolbarSurface.convert(toolbarSurface.bounds, to: nil)
        XCTAssertEqual(toolbarRect.height, FinderMetrics.toolbarHeight, accuracy: 0.5)
        XCTAssertEqual(closeRect.midX, 24, accuracy: 0.5)
        XCTAssertEqual(closeRect.midY, toolbarRect.midY, accuracy: 0.5)
        XCTAssertFalse(WorkspaceWindows.shouldZoomTitlebarClick(at: NSPoint(x: closeRect.midX, y: closeRect.midY), in: window))
        // Sidebar toggle button inside FindxToolbar must NOT trigger double-click zoom.
        XCTAssertFalse(WorkspaceWindows.shouldZoomTitlebarClick(at: NSPoint(x: 100, y: topY), in: window))
        // Content area below titlebar must NOT zoom.
        XCTAssertFalse(WorkspaceWindows.shouldZoomTitlebarClick(at: NSPoint(x: 500, y: 400), in: window))

        // Left sidebar top glass, window title text, and blank detail titlebar area MUST all zoom.
        XCTAssertTrue(WorkspaceWindows.shouldZoomTitlebarClick(at: NSPoint(x: 150, y: topY), in: window))
        XCTAssertTrue(WorkspaceWindows.shouldZoomTitlebarClick(at: NSPoint(x: 220, y: topY), in: window))
        XCTAssertTrue(WorkspaceWindows.shouldZoomTitlebarClick(at: NSPoint(x: 500, y: topY), in: window))

        // Verify double-click fallback zooms when clicking blank detail titlebar.
        let initialZoomed = window.isZoomed
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: NSPoint(x: 500, y: topY),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 2,
            pressure: 0
        ))
        coordinator.handleTitlebarDoubleClick(event)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNotEqual(window.isZoomed, initialZoomed)
    }
}

extension CommandLayoutTests {
    @MainActor func testPaneButtonsOnlyDifferAtTopRight() throws {
        let pair = HStack(spacing: 3) {
            Button {} label: { PaneGridIcon(mark: .add) }
            Button {} label: { PaneGridIcon(mark: .reset) }
            Button {} label: { PaneGridIcon(mark: .layout) }
        }.buttonStyle(FindxFlatButton()).frame(height: 32)
        for scale in [1, 2] {
            let renderer = ImageRenderer(content: pair)
            renderer.scale = CGFloat(scale)
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            XCTAssertEqual(bitmap.pixelsWide, 96 * scale)
            var differences = [0, 0, 0]
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<(30 * scale) {
                    for i in 0..<3 where bitmap.colorAt(x: x + i * 33 * scale, y: y) != bitmap.colorAt(x: x + ((i + 1) % 3) * 33 * scale, y: y) {
                        XCTAssertTrue(x >= 15 * scale && y < 16 * scale, "Unexpected difference at (\(x), \(y))")
                        differences[i] += 1
                    }
                }
            }
            XCTAssertTrue(differences.allSatisfy { $0 > 0 })
        }
    }
}
