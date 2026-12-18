import XCTest
@testable import Findx

final class WindowTests: XCTestCase {
    func fixture() -> SessionState {
        let a = Workspace(name: "A", paths: ["/tmp", "/Applications"]), b = Workspace(name: "B", paths: ["/tmp"])
        return SessionState(workspaces: [a,b], currentWorkspace: a.id)
    }
    func testLegacySessionRestoresOneWindowWithoutDuplicatingWorkspace() throws {
        let state = fixture(), records = WindowSession.restoration(state)
        XCTAssertEqual(records.count, 1); XCTAssertEqual(records[0].workspace, state.currentWorkspace)
        var copy = state; copy.openWindows = records; copy.activeWindow = records[0].id; try copy.validate()
        let decoded = try JSONDecoder().decode(SessionState.self, from: JSONEncoder().encode(copy))
        XCTAssertEqual(WindowSession.restoration(decoded), records)
    }
    func testWindowValidationRejectsDuplicateOwnersInvalidFramesAndDanglingReferences() throws {
        var state = fixture(); let window = WorkspaceWindowRecord(workspace: state.currentWorkspace)
        state.openWindows = [window, WorkspaceWindowRecord(workspace: state.currentWorkspace)]; XCTAssertThrowsError(try state.validate())
        state.openWindows = [WorkspaceWindowRecord(workspace: UUID())]; XCTAssertThrowsError(try state.validate())
        var invalid = window; invalid.frame = WindowRectangle(CGRect(x: 0, y: 0, width: -1, height: 800)); state.openWindows = [invalid]; XCTAssertThrowsError(try state.validate())
        state.openWindows = [window]; state.activeWindow = UUID(); XCTAssertThrowsError(try state.validate())
        state.openWindows = []; state.activeWindow = nil; try state.validate()
    }
    func testNativeWindowTabMetadataRoundTrips() throws {
        var state = fixture(); let group = UUID()
        state.openWindows = state.workspaces.enumerated().map { index, workspace in
            WorkspaceWindowRecord(workspace: workspace.id, frame: WindowRectangle(CGRect(x: 100, y: 100, width: 1280, height: 800)), tabGroup: group, tabIndex: index, minimized: false, selected: index == 1)
        }
        state.activeWindow = state.openWindows![1].id; try state.validate()
        let decoded = try JSONDecoder().decode(SessionState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decoded.openWindows, state.openWindows); XCTAssertEqual(decoded.activeWindow, state.activeWindow)
    }
    func testCrossWorkspaceMovePreservesTabIdentityHistoryAndViewAndClosesEmptyPane() throws {
        var state = fixture(); let source = state.workspaces[0].id, destination = state.workspaces[1].id
        var tab = state.workspaces[0].panes[0].tabs[0]; tab.view = .gallery; tab.pinned = true; tab.title = "项目"
        tab.navigation = TabNavigation(current: BrowseState(path: "/tmp", query: "report"), back: [BrowseState(path: "/Applications")])
        state.workspaces[0].panes[0].tabs[0] = tab
        try WindowSession.transfer(&state, tab: tab.id, from: source, to: destination, pane: state.workspaces[1].activePane)
        try state.validate(); XCTAssertEqual(state.workspaces[0].panes.count, 1)
        XCTAssertEqual(state.workspaces[1].panes[0].tabs.last, tab)
        XCTAssertFalse(state.workspaces[0].panes.flatMap(\.tabs).contains { $0.id == tab.id })
    }
    func testMovingLastWindowTabRetainsUsableSourceWorkspaceWithNewIdentity() throws {
        var state = fixture(); state.workspaces[0] = Workspace(name: "one", paths: ["/tmp"])
        state.currentWorkspace = state.workspaces[0].id
        let original = state.workspaces[0].panes[0].tabs[0]
        try WindowSession.transfer(&state, tab: original.id, from: state.workspaces[0].id, to: state.workspaces[1].id, pane: state.workspaces[1].activePane)
        try state.validate(); XCTAssertEqual(state.workspaces[0].panes[0].tabs.count, 1)
        XCTAssertNotEqual(state.workspaces[0].panes[0].tabs[0].id, original.id)
        XCTAssertEqual(state.workspaces[0].panes[0].tabs[0].path, original.path)
        XCTAssertEqual(state.workspaces[1].panes[0].tabs.last?.id, original.id)
    }
    func testCrossWorkspaceFailureAtPaneLimitIsAtomic() throws {
        var state = fixture(); state.workspaces[1] = Workspace(name: "full", paths: Array(repeating: "/tmp", count: 12))
        let original = try JSONEncoder().encode(state)
        XCTAssertThrowsError(try WindowSession.transfer(&state, tab: state.workspaces[0].panes[0].activeTab, from: state.workspaces[0].id, to: state.workspaces[1].id, pane: state.workspaces[1].activePane, edge: .left))
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let decoded = try JSONDecoder().decode(SessionState.self, from: original)
        XCTAssertEqual(try encoder.encode(state), try encoder.encode(decoded)); try state.validate()
    }
    func testOptionCopyToOtherWindowCreatesNewUnpinnedIdentity() throws {
        var state = fixture(); let tab = state.workspaces[0].panes[0].tabs[0]
        state.workspaces[0].panes[0].tabs[0].pinned = true
        try WindowSession.transfer(&state, tab: tab.id, from: state.workspaces[0].id, to: state.workspaces[1].id, pane: state.workspaces[1].activePane, edge: .bottom, copy: true)
        try state.validate(); XCTAssertEqual(state.workspaces[0].panes.count, 2); XCTAssertTrue(state.workspaces[0].panes[0].tabs[0].pinned)
        let copied = state.workspaces[1].panes.last!.tabs[0]
        XCTAssertNotEqual(copied.id, tab.id); XCTAssertEqual(copied.path, tab.path); XCTAssertFalse(copied.pinned)
    }
    func testDetachCreatesIndependentWorkspaceAndKeepsOriginalTabState() throws {
        var state = fixture(); let original = state.workspaces[0].panes[0].tabs[0]
        let detached = try WindowSession.detach(&state, tab: original.id, from: state.workspaces[0].id)
        try state.validate(); XCTAssertEqual(state.workspaces.count, 3)
        XCTAssertEqual(state.workspaces.first { $0.id == detached }?.panes[0].tabs, [original])
    }
    @MainActor func testTwoModelsShareSettingsWithoutOverwritingEachOthersWorkspace() throws {
        let state = fixture(), hub = SessionHub(state: state, persist: false)
        let a = AppModel(loadDirectories: false, hub: hub, workspaceID: state.workspaces[0].id), b = AppModel(loadDirectories: false, hub: hub, workspaceID: state.workspaces[1].id)
        a.activePane.tab.title = "A changed"; b.activePane.tab.title = "B changed"
        a.preferences.iconSize = 92; b.session.stash.append("/tmp/example")
        XCTAssertEqual(b.preferences.iconSize, 92); XCTAssertEqual(a.session.stash, ["/tmp/example"])
        XCTAssertEqual(a.workspace.panes[0].tabs[0].title, "A changed"); XCTAssertEqual(b.workspace.panes[0].tabs[0].title, "B changed")
        a.session.currentWorkspace = b.workspaceID
        XCTAssertEqual(a.workspaceID, state.workspaces[0].id); XCTAssertEqual(a.workspace.panes.count, 2); try hub.state.validate()
        a.clipboardMove = true; a.clipboardChange = 123; XCTAssertTrue(b.clipboardMove); XCTAssertEqual(b.clipboardChange, 123)
    }
    @MainActor func testFileJobsFromDifferentWindowsUseOneSerialQueueAndSharedUndo() async throws {
        let state = fixture(), hub = SessionHub(state: state, persist: false)
        let a = AppModel(loadDirectories: false, hub: hub, workspaceID: state.workspaces[0].id), b = AppModel(loadDirectories: false, hub: hub, workspaceID: state.workspaces[1].id)
        var order: [Int] = []
        a.enqueue("A") { _ in order.append(1); try await Task.sleep(nanoseconds: 10_000_000); order.append(2); return [.trash(URL(fileURLWithPath: "/tmp/not-created"))] }
        b.enqueue("B") { _ in order.append(3); return [] }
        await hub.queueTail?.value
        XCTAssertEqual(order, [1,2,3]); XCTAssertEqual(a.jobs.count, 2); XCTAssertTrue(b.jobs.allSatisfy(\.finished)); XCTAssertEqual(b.undoRecords.count, 1)
    }
    @MainActor func testCoordinatorFocusesExistingWorkspaceInsteadOfCreatingDuplicateOwner() throws {
        var state = fixture(); let first = WorkspaceWindowRecord(workspace: state.workspaces[0].id), second = WorkspaceWindowRecord(workspace: state.workspaces[1].id)
        state.openWindows = [first, second]; state.activeWindow = first.id
        let coordinator = WorkspaceWindows(state: state, persist: false, loadDirectories: false)
        let a = coordinator.model(for: first.id), b = coordinator.model(for: second.id)
        var opened: [UUID] = []; coordinator.openWindow = { opened.append($0) }
        coordinator.switchWorkspace(b.workspaceID, from: a)
        XCTAssertEqual(opened, [second.id]); XCTAssertEqual(a.workspaceID, first.workspace); XCTAssertEqual(coordinator.hub.state.openWindows?.count, 2)
        try coordinator.hub.state.validate()
    }
    @MainActor func testCrossWindowTransactionRebuildsBothModelsWithoutDiscardingOtherEdits() throws {
        var state = fixture(); let first = WorkspaceWindowRecord(workspace: state.workspaces[0].id), second = WorkspaceWindowRecord(workspace: state.workspaces[1].id)
        state.openWindows = [first,second]
        let coordinator = WorkspaceWindows(state: state, persist: false, loadDirectories: false)
        let a = coordinator.model(for: first.id), b = coordinator.model(for: second.id)
        a.activePane.tab.title = "moved"; b.activePane.tab.title = "kept"
        let tab = a.activePane.state.activeTab
        coordinator.transferTab(tab, from: a.workspaceID, to: b.workspaceID, pane: b.activePane.id)
        XCTAssertFalse(a.panes.flatMap { $0.state.tabs }.contains { $0.id == tab })
        XCTAssertEqual(b.activePane.tab.id, tab); XCTAssertEqual(b.activePane.tab.title, "moved")
        XCTAssertTrue(b.activePane.state.tabs.contains { $0.title == "kept" }); try coordinator.hub.state.validate()
    }
    @MainActor func testImportRebindsSourceAndReopensImportedWindowRecords() throws {
        var state = fixture(); let first = WorkspaceWindowRecord(workspace: state.workspaces[0].id), second = WorkspaceWindowRecord(workspace: state.workspaces[1].id)
        state.openWindows = [first,second]
        let coordinator = WorkspaceWindows(state: state, persist: false, loadDirectories: false)
        let source = coordinator.model(for: first.id); _ = coordinator.model(for: second.id)
        var imported = fixture(); imported.workspaces[0].name = "Imported"
        imported.openWindows = imported.workspaces.map { WorkspaceWindowRecord(workspace: $0.id) }
        var opened: [UUID] = []; coordinator.openWindow = { opened.append($0) }
        try coordinator.importSession(imported, from: source)
        XCTAssertEqual(source.workspace.name, "Imported"); XCTAssertEqual(coordinator.models.count, 1)
        XCTAssertEqual(coordinator.hub.state.activeWindow, first.id); XCTAssertEqual(opened.count, 1)
        XCTAssertEqual(coordinator.hub.state.openWindows?.count, 2); try coordinator.hub.state.validate()
    }
    @MainActor func testImportRefusesActiveFileJobsAndOtherOpenToolsWithoutChangingSession() throws {
        var state = fixture(); let first = WorkspaceWindowRecord(workspace: state.workspaces[0].id), second = WorkspaceWindowRecord(workspace: state.workspaces[1].id)
        state.openWindows = [first,second]
        let coordinator = WorkspaceWindows(state: state, persist: false, loadDirectories: false)
        let source = coordinator.model(for: first.id), other = coordinator.model(for: second.id)
        other.sheet = .rename
        XCTAssertThrowsError(try coordinator.importSession(SessionState.initial(), from: source))
        XCTAssertEqual(coordinator.hub.state.workspaces.map(\.id), state.workspaces.map(\.id))
        other.sheet = nil; coordinator.hub.jobs = [FileJob("waiting")]
        XCTAssertThrowsError(try coordinator.importSession(SessionState.initial(), from: source))
        XCTAssertEqual(coordinator.hub.state.workspaces.map(\.id), state.workspaces.map(\.id))
    }
}
