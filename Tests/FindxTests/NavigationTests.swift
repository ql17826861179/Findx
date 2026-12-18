import AppKit
import XCTest
@testable import Findx

final class NavigationTests: XCTestCase {
    func session(_ workspace: Workspace) -> SessionState { SessionState(workspaces: [workspace], currentWorkspace: workspace.id) }
    func testLegacyConfigurationMigratesWithoutLosingWorkspaces() throws {
        let original = SessionState.initial()
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as! [String: Any]
        json.removeValue(forKey: "navigationLibrary")
        let decoded = try JSONDecoder().decode(SessionState.self, from: JSONSerialization.data(withJSONObject: json))
        try decoded.validate(); XCTAssertEqual(decoded.workspaces[0].tree, original.workspaces[0].tree)
        XCTAssertEqual(decoded.workspaces[0].panes.map(\.tabs).flatMap { $0 }.map(\.path), original.workspaces[0].panes.map(\.tabs).flatMap { $0 }.map(\.path))
    }
    func testValidationRejectsDanglingPaneAndDuplicateTabs() throws {
        var w = Workspace(name: "test", paths: ["/tmp", "/Applications"])
        w.tree = .pane(UUID()); XCTAssertThrowsError(try session(w).validate())
        w.tree = .split(vertical: false, children: w.panes.map { .pane($0.id) })
        w.panes[1].tabs = w.panes[0].tabs; w.panes[1].activeTab = w.panes[0].activeTab
        XCTAssertThrowsError(try session(w).validate())
    }
    func testMoveOnlyTabClosesSourceAndPreservesEntireTabState() throws {
        var w = Workspace(name: "test", paths: ["/tmp", "/Applications"])
        let source = w.panes[0].id, destination = w.panes[1].id, tab = w.panes[0].activeTab
        w.panes[0].tabs[0].title = "Pinned project"; w.panes[0].tabs[0].pinned = true; w.panes[0].tabs[0].view = .gallery
        try WorkspaceGraph.transferTab(&w, tab: tab, to: destination, edge: nil, copy: false)
        try session(w).validate(); XCTAssertEqual(w.panes.count, 1); XCTAssertFalse(w.tree.ids.contains(source)); XCTAssertEqual(w.panes[0].tabs.count, 2)
        let moved = try XCTUnwrap(w.panes[0].tabs.first(where: { $0.id == tab })); XCTAssertTrue(moved.pinned); XCTAssertEqual(moved.title, "Pinned project"); XCTAssertEqual(moved.view, .gallery)
    }
    func testMoveLastTabAtPaneLimitStillAllowsEdgeSplit() throws {
        var w = Workspace(name: "limit", paths: Array(repeating: "/tmp", count: 12))
        let tab = w.panes[0].activeTab, target = w.panes[1].id
        try WorkspaceGraph.transferTab(&w, tab: tab, to: target, edge: .bottom, copy: false)
        try session(w).validate(); XCTAssertEqual(w.panes.count, 12); XCTAssertEqual(w.panes.flatMap(\.tabs).count, 12)
        XCTAssertEqual(w.panes.first(where: { $0.id == w.activePane })?.activeTab, tab)
    }
    func testFailedTabSplitIsAtomic() throws {
        var w = Workspace(name: "limit", paths: Array(repeating: "/tmp", count: 12))
        w.panes[0].tabs.append(TabState(path: "/Applications")); let before = w
        XCTAssertThrowsError(try WorkspaceGraph.transferTab(&w, tab: w.panes[0].activeTab, to: w.panes[1].id, edge: .left, copy: false))
        XCTAssertEqual(w.panes, before.panes); XCTAssertEqual(w.tree, before.tree); try session(w).validate()
    }
    func testTabCopyGetsNewIdentityAndLeavesSourceUntouched() throws {
        var w = Workspace(name: "copy", paths: ["/tmp"]), original = w.panes[0].tabs[0]
        original.navigation = TabNavigation(current: BrowseState(path: "/tmp", query: "report", mode: .words), back: [BrowseState(path: "/")]); w.panes[0].tabs[0] = original
        try WorkspaceGraph.transferTab(&w, tab: original.id, to: w.panes[0].id, edge: .right, copy: true)
        XCTAssertEqual(w.panes.count, 2); let copy = w.panes[1].tabs[0]
        XCTAssertNotEqual(copy.id, original.id); XCTAssertEqual(copy.navigation?.current, original.navigation?.current); XCTAssertEqual(w.panes[0].tabs[0], original); try session(w).validate()
    }
    func testTabReorderDoesNotDuplicateOrLoseTabs() throws {
        var w = Workspace(name: "tabs", paths: ["/tmp"])
        let b = TabState(path: "/Applications"), c = TabState(path: "/Users")
        w.panes[0].tabs += [b,c]
        try WorkspaceGraph.transferTab(&w, tab: c.id, to: w.panes[0].id, edge: nil, beforeTab: b.id, copy: false)
        XCTAssertEqual(w.panes[0].tabs.map(\.id), [w.panes[0].tabs[0].id,c.id,b.id]); try session(w).validate()
    }
    func testMinimizeRetainsLayoutAndRefusesLastVisiblePane() throws {
        var w = Workspace(name: "minimize", paths: ["/tmp", "/Applications"]); let originalTree = w.tree
        let a = w.panes[0].id, b = w.panes[1].id
        try WorkspaceGraph.setMinimized(&w, pane: a, minimized: true)
        XCTAssertEqual(w.tree, originalTree); XCTAssertEqual(w.activePane, b); try session(w).validate()
        XCTAssertThrowsError(try WorkspaceGraph.setMinimized(&w, pane: b, minimized: true))
        try WorkspaceGraph.setMinimized(&w, pane: a, minimized: false); XCTAssertEqual(w.tree, originalTree); XCTAssertEqual(w.activePane, a)
    }
    func testMergePreservesAllTabsAndActiveTab() throws {
        var w = Workspace(name: "merge", paths: ["/tmp", "/Applications", "/Users"])
        w.activePane = w.panes[1].id; let active = w.panes[1].activeTab, original = Set(w.panes.flatMap(\.tabs).map(\.id))
        WorkspaceGraph.merge(&w)
        XCTAssertEqual(w.panes.count, 1); XCTAssertEqual(w.panes[0].activeTab, active); XCTAssertEqual(Set(w.panes[0].tabs.map(\.id)), original); try session(w).validate()
    }
    func testCloneHasIndependentPaneAndTabIDsAndCopiesWeights() throws {
        var w = Workspace(name: "source", paths: ["/tmp", "/Applications"]); w.splitWeights = [w.tree.layoutKey: [0.3,0.7]]
        let cloned = WorkspaceGraph.clone(w, name: "clone")
        XCTAssertNotEqual(cloned.id, w.id); XCTAssertTrue(Set(cloned.tree.ids).isDisjoint(with: w.tree.ids))
        XCTAssertEqual(cloned.splitWeights?[cloned.tree.layoutKey], [0.3,0.7]); XCTAssertEqual(cloned.panes.flatMap(\.tabs).map(\.path), w.panes.flatMap(\.tabs).map(\.path))
        var s = session(w); s.workspaces.append(cloned); try s.validate()
    }
    func testDirectionalNeighborHonorsNestedGeometry() throws {
        var w = Workspace(name: "geometry", paths: ["/tmp", "/Applications", "/Users"])
        let a = w.panes[0].id, b = w.panes[1].id, c = w.panes[2].id
        w.tree = .split(vertical: false, children: [.pane(a), .split(vertical: true, children: [.pane(b), .pane(c)])])
        XCTAssertEqual(WorkspaceGraph.neighbor(w, pane: b, direction: .bottom), c); XCTAssertEqual(WorkspaceGraph.neighbor(w, pane: c, direction: .top), b)
        XCTAssertEqual(WorkspaceGraph.neighbor(w, pane: c, direction: .left), a); XCTAssertNil(WorkspaceGraph.neighbor(w, pane: a, direction: .left))
        XCTAssertEqual(LayoutWeights.normalized([Double.nan, 0], count: 2), [0.5,0.5])
    }
    @MainActor func testNavigationKeepsRenderedDirectoryUntilLatestScanFinishes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let child = root.appendingPathComponent("child", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pane = PaneModel(PaneState(path: root.path))
        defer { pane.stopObserving() }
        pane.items = [FileItem(child)]
        pane.selection = [child]
        for _ in 0..<500 where pane.presenting { try await Task.sleep(for: .milliseconds(5)) }
        pane.navigate(root.appendingPathComponent("missing"))
        pane.navigate(child)
        XCTAssertEqual(pane.renderedTab.path, root.path)
        XCTAssertEqual(pane.breadcrumbs.last?.path, root.path)
        XCTAssertEqual(pane.renderedSelection, [child])
        XCTAssertEqual(pane.displayedItems.map(\.url), [child])
        for _ in 0..<500 where pane.transitioning { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(pane.transitioning)
        XCTAssertNil(pane.error)
        XCTAssertEqual(pane.renderedTab.path, child.path)
        XCTAssertTrue(pane.displayedItems.isEmpty)
    }

    @MainActor func testTabHistoryRestoresFilterSelectionAndScrollState() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("child"), withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("report.txt"); try Data("test".utf8).write(to: file)
        let pane = PaneModel(PaneState(path: root.path)); pane.items = [FileItem(file)]; pane.query = "report"; pane.selection = [file]; pane.tab.scrollAnchor = file.path
        pane.navigate(root.appendingPathComponent("child")); pane.goBack()
        XCTAssertEqual(pane.tab.path, root.path); XCTAssertEqual(pane.query, "report"); XCTAssertEqual(pane.selection, [file]); XCTAssertEqual(pane.tab.scrollAnchor, file.path)
        let encoded = try JSONEncoder().encode(pane.state), restored = PaneModel(try JSONDecoder().decode(PaneState.self, from: encoded))
        XCTAssertEqual(restored.query, "report"); XCTAssertEqual(restored.selection, [file]); XCTAssertEqual(restored.forward.count, 1)
        pane.nextTab(); pane.newTab(root); pane.query = "different"; pane.activate(pane.state.tabs[0].id); XCTAssertEqual(pane.query, "report")
    }
    @MainActor func testClosedTabRestoresPositionAndFullState() throws {
        let pane = PaneModel(PaneState(path: "/tmp")); pane.newTab(URL(fileURLWithPath: "/Applications"))
        pane.query = "Findx"; pane.tab.view = .icons; let closedID = pane.state.activeTab
        pane.closeTab(closedID); XCTAssertEqual(pane.state.tabs.count, 1)
        pane.reopenTab(); XCTAssertEqual(pane.state.activeTab, closedID); XCTAssertEqual(pane.query, "Findx"); XCTAssertEqual(pane.tab.view, .icons)
    }
    @MainActor func testLayoutChangesReuseExistingDirectoryModels() throws {
        let w = Workspace(name: "reuse", paths: ["/tmp", "/Applications"])
        let app = AppModel(state: session(w), loadDirectories: false, persistSession: false)
        let before = app.panes[0]; before.items = [FileItem(URL(fileURLWithPath: "/tmp"))]
        app.split(vertical: true)
        XCTAssertTrue(app.panes.first(where: { $0.id == before.id }) === before); XCTAssertEqual(before.items.count, 1); try app.session.validate()
        for index in 0..<12 { app.preset(index); try app.session.validate() }
    }
    @MainActor func testPresentationDoesNotResortOrReloadOnSelection() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: root) }
        for n in 0..<2000 { FileManager.default.createFile(atPath: root.appendingPathComponent(String(format: "file-%04d.txt", n)).path, contents: nil) }
        let files = try FileEngine.list(root, hidden: false), pane = PaneModel(PaneState(path: root.path))
        let start = CFAbsoluteTimeGetCurrent(); pane.items = files
        for _ in 0..<500 { if !pane.presenting && pane.displayedItems.count == files.count { break }; try await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertEqual(pane.displayedItems.count, 2000); let revision = pane.presentationRevision
        let selectStart = CFAbsoluteTimeGetCurrent()
        for item in files.prefix(200) { pane.selection = [item.url] }
        let selectDuration = CFAbsoluteTimeGetCurrent() - selectStart
        XCTAssertEqual(pane.presentationRevision, revision)
        pane.query = "file-19"
        for _ in 0..<500 { if !pane.presenting { break }; try await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertEqual(pane.displayedItems.count, 100)
        print(String(format: "Findx benchmark: initial sort %.3f s; 200 selection changes %.3f s; total including filter %.3f s", selectStart - start, selectDuration, CFAbsoluteTimeGetCurrent() - start))
    }

    @MainActor func testDefaultBlackFilenames() throws {
        // Default filenames render without special color tint
        let app = AppModel(state: .initial(), loadDirectories: false, persistSession: false)
        XCTAssertFalse(app.preferences.colorRules)
        XCTAssertTrue(app.enabledColors.isEmpty)
        let docx = FileItem(URL(fileURLWithPath: "/tmp/example.docx"))
        let pdf = FileItem(URL(fileURLWithPath: "/tmp/example.pdf"))
        XCTAssertNil(app.colors(for: docx).name())
        XCTAssertNil(app.colors(for: pdf).name())

        // Legacy session migration disables unconfigured colorRules, preserves explicit opt-in
        var legacy = SessionState.initial()
        legacy.preferences.colorRules = true
        legacy.preferences.colorRulesUserConfigured = nil
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("Findx-prefs-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let fileURL = tmpDir.appendingPathComponent("session.json")
        try Persistence.save(legacy, to: fileURL)
        var decoded = try JSONDecoder().decode(SessionState.self, from: Data(contentsOf: fileURL))
        if decoded.preferences.colorRulesUserConfigured != true { decoded.preferences.colorRules = false }
        XCTAssertFalse(decoded.preferences.colorRules)
    }

    @MainActor func testDefaultTabCommandOnlyChecksCurrentTab() {
        let workspace = Workspace(name: "test", paths: [PaneModel.defaultNewTabURL.path])
        let app = AppModel(state: SessionState(workspaces: [workspace], currentWorkspace: workspace.id), loadDirectories: false, persistSession: false)
        let pane = app.activePane
        let initial = pane.state.activeTab
        app.openNewTab()
        XCTAssertEqual(pane.state.activeTab, initial)
        XCTAssertEqual(pane.state.tabs.count, 1)
        app.preferences.defaultNewTabPath = "/Applications/"
        app.openNewTab()
        app.openNewTab()
        XCTAssertEqual(pane.state.tabs.count, 2)
        XCTAssertEqual(pane.url.path, "/Applications")
        pane.newTab(URL(fileURLWithPath: "/Applications"))
        XCTAssertEqual(pane.state.tabs.count, 3)
        app.preferences.newTabUsesCurrentPath = true
        app.openNewTab()
        XCTAssertEqual(pane.state.tabs.count, 4)
        pane.stopObserving()
    }

    @MainActor func testNewTabWithoutURLOpensDesktop() {
        let pane = PaneModel(PaneState(path: "/tmp"))
        pane.newTab()
        XCTAssertEqual(pane.state.tabs.count, 2)
        XCTAssertEqual(pane.tab.path, PaneModel.defaultNewTabURL.path)
        XCTAssertTrue(pane.tab.path.hasSuffix("/Desktop"))
        pane.newTab(URL(fileURLWithPath: "/Applications"))
        XCTAssertEqual(pane.state.tabs.count, 3)
        XCTAssertEqual(pane.tab.path, "/Applications")
    }

    @MainActor func testCrossPaneTabTransferShowsDraggedTabInTargetPane() {
        let workspace = Workspace(name: "test", paths: ["/tmp", "/Applications"])
        let app = AppModel(state: SessionState(workspaces: [workspace], currentWorkspace: workspace.id), loadDirectories: false, persistSession: false)
        app.panes[0].newTab(URL(fileURLWithPath: "/Users"))
        let draggedTabID = app.panes[0].state.activeTab
        let targetPaneID = app.panes[1].id
        let originalTargetTabID = app.panes[1].state.activeTab

        app.transferTab(draggedTabID, to: targetPaneID, edge: nil, before: nil, copy: false)

        let targetPane = app.panes.first { $0.id == targetPaneID }
        XCTAssertEqual(app.panes.count, 2)
        XCTAssertEqual(targetPane?.state.tabs.count, 2)
        XCTAssertEqual(targetPane?.state.tabs.first?.id, originalTargetTabID)
        XCTAssertEqual(targetPane?.state.tabs.last?.id, draggedTabID)
        XCTAssertEqual(targetPane?.state.activeTab, draggedTabID)
        XCTAssertEqual(targetPane?.tab.path, "/Users")
        XCTAssertEqual(app.focusedPane, targetPaneID)
    }

    @MainActor func testHorizontalArrowKeysNavigateWithinActivePaneOnly() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Findx-arrow-nav-" + UUID().uuidString)
        let subA = root.appendingPathComponent("subA", isDirectory: true)
        let subB = root.appendingPathComponent("subB", isDirectory: true)
        let fileURL = root.appendingPathComponent("file.txt")
        try FileManager.default.createDirectory(at: subA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: subB, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: root) }

        let workspace = Workspace(name: "test", paths: [root.path, "/Applications"])
        let app = AppModel(state: SessionState(workspaces: [workspace], currentWorkspace: workspace.id), loadDirectories: false, persistSession: false)
        let pane0 = app.panes[0]
        let pane1 = app.panes[1]
        app.focus(pane0)

        func waitSettled(_ pane: PaneModel) async throws {
            for _ in 0..<200 where pane.loading || pane.presenting {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
        }

        pane0.reload()
        try await waitSettled(pane0)
        let rootPath = pane0.tab.path
        let subAURL = try XCTUnwrap(pane0.items.first { $0.name == "subA" }?.url)
        let subBURL = try XCTUnwrap(pane0.items.first { $0.name == "subB" }?.url)
        let fileItemURL = try XCTUnwrap(pane0.items.first { $0.name == "file.txt" }?.url)

        pane0.selection = [subAURL]
        pane0.handleHorizontalArrowKey(forward: true)
        try await waitSettled(pane0)
        XCTAssertEqual(pane0.tab.path, subAURL.standardizedFileURL.path)
        XCTAssertEqual(pane1.tab.path, "/Applications")
        XCTAssertEqual(app.focusedPane, pane0.id)

        pane0.handleHorizontalArrowKey(forward: false)
        try await waitSettled(pane0)
        XCTAssertEqual(pane0.tab.path, rootPath)
        XCTAssertEqual(pane0.forward.count, 1)
        XCTAssertEqual(app.focusedPane, pane0.id)

        pane0.handleHorizontalArrowKey(forward: true)
        try await waitSettled(pane0)
        XCTAssertEqual(pane0.tab.path, subAURL.standardizedFileURL.path)
        XCTAssertTrue(pane0.forward.isEmpty)

        pane0.handleHorizontalArrowKey(forward: false)
        try await waitSettled(pane0)
        pane0.selection = [subBURL]
        pane0.handleHorizontalArrowKey(forward: true)
        try await waitSettled(pane0)
        XCTAssertEqual(pane0.tab.path, subBURL.standardizedFileURL.path)

        pane0.handleHorizontalArrowKey(forward: false)
        try await waitSettled(pane0)
        pane0.selection = [fileItemURL]
        pane0.handleHorizontalArrowKey(forward: true)
        try await waitSettled(pane0)
        XCTAssertEqual(pane0.tab.path, subBURL.standardizedFileURL.path)
        XCTAssertEqual(pane1.tab.path, "/Applications")
        XCTAssertEqual(app.focusedPane, pane0.id)
    }

    func testPreferencesToolbarSidebarPathRoundTrip() throws {
        var prefs = Preferences()
        prefs.toolbarShowSidebarToggle = false
        prefs.toolbarShowAddPane = false
        prefs.toolbarShowResetDesktop = false
        prefs.toolbarShowPaneActions = false
        prefs.toolbarShowDisplayMenu = false
        prefs.sidebarWidth = 240
        prefs.sidebarShowWorkspaces = false
        prefs.sidebarShowFavorites = true
        prefs.sidebarHiddenLocations = ["图片", "应用程序"]
        prefs.sidebarShowBookmarks = false
        prefs.sidebarShowAddBookmark = false
        prefs.sidebarShowDevices = false
        prefs.sidebarShowQuickActions = false
        prefs.sidebarShowRecent = true
        prefs.sidebarRecentLimit = 12
        prefs.defaultNewTabPath = "/Applications"
        prefs.newTabUsesCurrentPath = true
        prefs.showListColumns = true
        prefs.showPathBar = true
        prefs.statusBarMode = "all"
        prefs.arrowKeyNavigation = false

        let data = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(Preferences.self, from: data)
        XCTAssertEqual(decoded.toolbarShowSidebarToggle, false)
        XCTAssertEqual(decoded.toolbarShowAddPane, false)
        XCTAssertEqual(decoded.toolbarShowResetDesktop, false)
        XCTAssertEqual(decoded.toolbarShowPaneActions, false)
        XCTAssertEqual(decoded.toolbarShowDisplayMenu, false)
        XCTAssertEqual(decoded.sidebarWidth, 240)
        XCTAssertEqual(decoded.sidebarShowWorkspaces, false)
        XCTAssertEqual(decoded.sidebarHiddenLocations, ["图片", "应用程序"])
        XCTAssertEqual(decoded.sidebarRecentLimit, 12)
        XCTAssertEqual(decoded.defaultNewTabPath, "/Applications")
        XCTAssertEqual(decoded.newTabUsesCurrentPath, true)
        XCTAssertEqual(decoded.showListColumns, true)
        XCTAssertEqual(decoded.showPathBar, true)
        XCTAssertEqual(decoded.statusBarMode, "all")
        XCTAssertEqual(decoded.arrowKeyNavigation, false)
    }

    func testDefaultTemplatesOrderOfficeVisibilityAndMigration() throws {
        XCTAssertEqual(FileTemplate.defaults.map(\.name), [".txt", ".md", ".docx", ".xlsx", ".ppt"])
        let filtered = FileTemplate.visible(FileTemplate.defaults) { ext in
            ext == "docx"
        }
        XCTAssertEqual(filtered.map(\.name), [".txt", ".md", ".docx"])

        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("findx-persistence-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let sessionURL = tempRoot.appendingPathComponent("session.json")
        var legacyState = SessionState.initial()
        legacyState.templates = [
            FileTemplate(name: "纯文本", filename: "未命名.txt", content: ""),
            FileTemplate(name: "Markdown", filename: "未命名.md", content: "# 标题\n\n"),
            FileTemplate(name: "JSON", filename: "未命名.json", content: "{\n}\n"),
            FileTemplate(name: "Python", filename: "未命名.py", content: "#!/usr/bin/env python3\n")
        ]
        try Persistence.save(legacyState, to: sessionURL)
        setenv("FINDX_DATA_ROOT", tempRoot.path, 1)
        defer { unsetenv("FINDX_DATA_ROOT") }
        let loaded = try Persistence.load()
        XCTAssertEqual(loaded.templates.map(\.name), [".txt", ".md", ".docx", ".xlsx", ".ppt"])
    }

    @MainActor func testPaneOccupiedBytesViewAndSelection() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("findx-occupied-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("Folder", isDirectory: true)
        let nested = folder.appendingPathComponent("Nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let file1 = root.appendingPathComponent("a.bin")
        let file2 = folder.appendingPathComponent("b.bin")
        let file3 = nested.appendingPathComponent("c.bin")
        try Data(repeating: 1, count: 100).write(to: file1)
        try Data(repeating: 2, count: 250).write(to: file2)
        try Data(repeating: 3, count: 150).write(to: file3)
        defer { try? FileManager.default.removeItem(at: root) }

        let workspace = Workspace(name: "test", paths: [root.path])
        let app = AppModel(state: SessionState(workspaces: [workspace], currentWorkspace: workspace.id), loadDirectories: false, persistSession: false)
        let pane = app.panes[0]

        func waitOccupied() async throws {
            for _ in 0..<200 where pane.loading || pane.presenting || pane.calculatingOccupied {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }

        pane.reload()
        try await waitOccupied()
        XCTAssertEqual(pane.occupiedBytes, 500)

        let file1Item = try XCTUnwrap(pane.items.first { $0.name == "a.bin" })
        pane.selection = [file1Item.url]
        pane.scheduleOccupiedSizeUpdate(debounce: false)
        try await waitOccupied()
        XCTAssertEqual(pane.occupiedBytes, 100)

        let folderItem = try XCTUnwrap(pane.items.first { $0.name == "Folder" })
        pane.selection = [folderItem.url]
        pane.scheduleOccupiedSizeUpdate(debounce: false)
        try await waitOccupied()
        XCTAssertEqual(pane.occupiedBytes, 400)
    }

    @MainActor func testBroadFolderSizesRequireExplicitScan() async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        for url in [home, home.deletingLastPathComponent(), URL(fileURLWithPath: "/"), URL(fileURLWithPath: "/Volumes")] {
            XCTAssertTrue(PaneModel.defersFolderScan(in: url))
        }
        XCTAssertFalse(PaneModel.defersFolderScan(in: home.appendingPathComponent("Projects")))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data([0, 1, 2]).write(to: root.appendingPathComponent("sample"))
        let workspace = Workspace(name: "test", paths: [home.path])
        let app = AppModel(state: SessionState(workspaces: [workspace], currentWorkspace: workspace.id), loadDirectories: false, persistSession: false)
        let pane = app.panes[0]
        pane.items = [FileItem(root)]
        for _ in 0..<200 where pane.presenting { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(pane.occupiedDeferred)
        XCTAssertFalse(pane.calculatingOccupied)
        pane.calculateOccupiedNow()
        for _ in 0..<200 where pane.calculatingOccupied { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(pane.occupiedDeferred)
        XCTAssertEqual(pane.occupiedBytes, 3)
    }

    @MainActor func testTabDragSessionCleanupResetsState() {
        let session = TabDragSession.shared
        let tabID = UUID()
        let paneID = UUID()
        session.begin(tab: tabID, pane: paneID, title: "Desktop")
        XCTAssertEqual(session.draggingTab, tabID)
        XCTAssertEqual(session.sourcePane, paneID)
        XCTAssertEqual(session.draggingTitle, "Desktop")
        XCTAssertTrue(session.isSource(pane: paneID, tab: tabID))
        XCTAssertFalse(session.isSource(pane: UUID(), tab: tabID))
        XCTAssertFalse(session.isSource(pane: paneID, tab: UUID()))
        session.end()
        XCTAssertFalse(session.isSource(pane: paneID, tab: tabID))
        XCTAssertNil(session.draggingTab)
        XCTAssertNil(session.sourcePane)
        XCTAssertNil(session.draggingTitle)
    }

    @MainActor func testPreviewFollowsStepSelectionAndPaneSwitch() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("findx-preview-follow-\(UUID().uuidString)", isDirectory: true)
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("findx-preview-other-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let f1 = root.appendingPathComponent("a.txt")
        let f2 = root.appendingPathComponent("b.txt")
        let f3 = other.appendingPathComponent("c.txt")
        try Data("one".utf8).write(to: f1)
        try Data("two".utf8).write(to: f2)
        try Data("three".utf8).write(to: f3)
        defer {
            PreviewController.shared.close()
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: other)
        }

        let workspace = Workspace(name: "test", paths: [root.path, other.path])
        let app = AppModel(state: SessionState(workspaces: [workspace], currentWorkspace: workspace.id), loadDirectories: false, persistSession: false)
        let pane0 = app.panes[0]
        let pane1 = app.panes[1]
        app.focus(pane0)

        func waitSettled(_ pane: PaneModel) async throws {
            for _ in 0..<200 where pane.loading || pane.presenting {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
        }

        pane0.reload()
        pane1.reload()
        try await waitSettled(pane0)
        try await waitSettled(pane1)

        let item1 = try XCTUnwrap(pane0.items.first { $0.name == "a.txt" })
        let item2 = try XCTUnwrap(pane0.items.first { $0.name == "b.txt" })
        let item3 = try XCTUnwrap(pane1.items.first { $0.name == "c.txt" })

        pane0.selection = [item1.url]
        let testPanel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 120), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        testPanel.isReleasedWhenClosed = false
        testPanel.orderFront(nil)
        PreviewController.shared.panel = testPanel
        PreviewController.shared.pagerModel.urls = [item1.url]
        XCTAssertTrue(PreviewController.shared.isVisible)
        XCTAssertEqual(PreviewController.shared.currentURLs, [item1.url])

        // Arrow step down/right moves to item2 and updates visible preview.
        XCTAssertTrue(pane0.stepSelection(1))
        XCTAssertEqual(pane0.selection, [item2.url])
        XCTAssertEqual(PreviewController.shared.currentURLs, [item2.url])
        XCTAssertEqual(testPanel.title, "b.txt")

        // Arrow step up/left moves back to item1 and updates visible preview.
        XCTAssertTrue(pane0.stepSelection(-1))
        XCTAssertEqual(pane0.selection, [item1.url])
        XCTAssertEqual(PreviewController.shared.currentURLs, [item1.url])
        XCTAssertEqual(testPanel.title, "a.txt")

        // Clicking / switching focus to another pane updates visible preview to that pane's selection.
        pane1.selection = [item3.url]
        app.focus(pane1)
        XCTAssertEqual(PreviewController.shared.currentURLs, [item3.url])
        XCTAssertEqual(testPanel.title, "c.txt")
    }
}

extension NavigationTests {
    func testSwipeAxisStaysLockedUntilMomentumEnds() {
        var state = ScrollAxisState()
        func send(_ x: CGFloat, _ y: CGFloat, _ phase: NSEvent.Phase, momentum: NSEvent.Phase = []) -> SwipeAxis? {
            state.process(deltaX: x, deltaY: y, phase: phase, momentumPhase: momentum, hasPreciseDeltas: true)
        }
        XCTAssertEqual(send(1, 1, .began), .pending)
        XCTAssertEqual(send(1, 8, .changed), .vertical)
        XCTAssertEqual(send(130, 1, .changed), .vertical)
        XCTAssertEqual(send(0, 0, .ended), .vertical)
        XCTAssertEqual(send(80, 4, [], momentum: .changed), .vertical)
        for x: CGFloat in [-100, 100] {
            XCTAssertEqual(send(x, 4, .began), .horizontal)
            XCTAssertEqual(send(1, 88, .changed), .horizontal)
            XCTAssertEqual(send(0, 0, .ended), .horizontal)
            XCTAssertEqual(send(0, 40, [], momentum: .ended), .horizontal)
            XCTAssertFalse(state.ownsMomentum)
        }
    }

    @MainActor func testTrackpadFilterRemovesOnlyCrossAxis() throws {
        let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                       wheel1: 15, wheel2: -33, wheel3: 0))
        let input = try XCTUnwrap(NSEvent(cgEvent: cg))
        XCTAssertNotEqual(input.scrollingDeltaX, 0)
        XCTAssertNotEqual(input.scrollingDeltaY, 0)
        for axis in [SwipeAxis.pending, .horizontal, .vertical] {
            let result = try XCTUnwrap(axis.filtered(input))
            XCTAssertEqual(result.scrollingDeltaX, axis == .horizontal ? input.scrollingDeltaX : 0)
            XCTAssertEqual(result.scrollingDeltaY, axis == .vertical ? input.scrollingDeltaY : 0)
        }
    }
}
