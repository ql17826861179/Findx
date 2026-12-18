import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Findx

final class PerformanceTests: XCTestCase {
    @MainActor func testSidebarEdgeDrag() throws {
        let container = SidebarContainerView(visible: true, sidebarWidth: 194, appID: ObjectIdentifier(self),
                                             sidebar: AnyView(Color.clear), detail: AnyView(Color.clear))
        container.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        container.layoutSubtreeIfNeeded()
        let handle = container.resizeHandle
        XCTAssertTrue(container.hitTest(NSPoint(x: 194, y: 300)) === handle)
        var saved: [CGFloat] = []
        container.onResize = { saved.append($0) }
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 300),
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1))
        }
        handle.mouseDown(with: try mouse(.leftMouseDown, 194))
        for (x, width) in [(100, 160), (400, 280), (212, 212)] {
            handle.mouseDragged(with: try mouse(.leftMouseDragged, CGFloat(x)))
            XCTAssertEqual(handle.frame.midX, CGFloat(width), accuracy: 0.5)
        }
        XCTAssertTrue(saved.isEmpty)
        handle.mouseUp(with: try mouse(.leftMouseUp, 212))
        XCTAssertEqual(saved, [212])
        container.setSidebarVisible(false, animated: false)
        XCTAssertTrue(handle.isHidden)
    }

    func testSidebarOrderSurvivesHiddenAndNewLocations() {
        var order = ["桌面", "下载", "应用程序"]
        XCTAssertTrue(SidebarReorder.move(&order, from: "应用程序", to: "桌面", id: { $0 }))
        XCTAssertEqual(order, ["应用程序", "桌面", "下载"])
        XCTAssertFalse(SidebarReorder.move(&order, from: "桌面", to: "桌面", id: { $0 }))
        let visible = SidebarReorder.ordered(["桌面", "新位置", "应用程序"], savedOrder: order, id: { $0 })
        XCTAssertEqual(visible, ["应用程序", "桌面", "新位置"])
    }

    @MainActor func testFileLabelRecoversFullWidthAfterCompression() throws {
        let cell = FileListCell(identifier: NSUserInterfaceItemIdentifier("name"), icon: true)
        let font = NSFont.systemFont(ofSize: 13)
        for name in ["Codex", "下载", "Quarterly financial reconciliation 2026 附件明细.xlsx"] {
            cell.configureLabel(name, font: font)
            let label = try XCTUnwrap(cell.textField)
            for width in [640, 110, 640] {
                cell.frame = NSRect(x: 0, y: 0, width: width, height: 24)
                cell.layoutSubtreeIfNeeded()
                XCTAssertLessThanOrEqual(label.frame.maxX, cell.bounds.maxX)
                XCTAssertEqual(label.lineBreakMode, .byTruncatingMiddle)
                if width == 640 {
                    XCTAssertGreaterThanOrEqual(label.frame.width, label.attributedStringValue.size().width + 4)
                }
            }
        }
    }

    @MainActor func testDraggingOnlyTabLeavesNoSourcePixels() async throws {
        let workspace = Workspace(name: "Drag", paths: ["/tmp"])
        let app = AppModel(state: SessionState(workspaces: [workspace], currentWorkspace: workspace.id), loadDirectories: false, persistSession: false)
        let pane = app.activePane
        let host = NSHostingController(rootView: FilePaneView(pane: pane).environmentObject(app))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 760, height: 400))
        let session = TabDragSession.shared
        defer { session.end(); window.close() }

        func paintedPixels() async throws -> Int {
            try await Task.sleep(for: .milliseconds(60))
            let view = host.view
            view.layoutSubtreeIfNeeded()
            let rect = NSRect(x: 0, y: view.isFlipped ? 0 : view.bounds.height - 37, width: view.bounds.width, height: 37)
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: rect))
            view.cacheDisplay(in: rect, to: bitmap)
            // The white selected fill matches the pane. Sample the gray rim as well as the title.
            return [7, 18, 30].reduce(0) { count, offset in
                let y = bitmap.pixelsHigh * offset / 37
                let background = bitmap.colorAt(x: 1, y: y)
                return count + (0..<bitmap.pixelsWide).filter { bitmap.colorAt(x: $0, y: y) != background }.count
            }
        }

        let before = try await paintedPixels()
        XCTAssertGreaterThan(before, 500)
        session.begin(tab: pane.tab.id, pane: pane.id, title: pane.tabTitle)
        let during = try await paintedPixels()
        XCTAssertEqual(during, 0)
        session.end()
        let restored = try await paintedPixels()
        XCTAssertEqual(restored, before)
    }

    @MainActor func testFloatingTabClearsBreadcrumbsInEmptyAndPopulatedLists() async throws {
        let workspace = Workspace(name: "Tabs", paths: ["/tmp"])
        var state = SessionState(workspaces: [workspace], currentWorkspace: workspace.id)
        state.preferences.showPathBar = true
        state.preferences.showListColumns = false
        let app = AppModel(state: state, loadDirectories: false, persistSession: false)
        let pane = app.panes[0]
        pane.tab.view = .list
        let host = NSHostingController(rootView: FilePaneView(pane: pane).environmentObject(app))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setContentSize(NSSize(width: 640, height: 480))
        func breadcrumb(_ view: NSView) -> NSView? {
            if view is BreadcrumbDropButton { return view }
            for child in view.subviews { if let button = breadcrumb(child) { return button } }
            return nil
        }
        for items in [[], [FileItem(URL(fileURLWithPath: "/tmp"))]] {
            pane.items = items
            for _ in 0..<200 where pane.presenting { try await Task.sleep(for: .milliseconds(3)) }
            window.displayIfNeeded()
            host.view.layoutSubtreeIfNeeded()
            let button = try XCTUnwrap(breadcrumb(host.view))
            let frame = button.convert(button.bounds, to: nil)
            let bottomOffset = frame.minY - host.view.convert(host.view.bounds, to: nil).minY
            XCTAssertGreaterThanOrEqual(bottomOffset, 0)
            XCTAssertLessThan(bottomOffset, 28)
            let point = host.view.convert(NSPoint(x: frame.midX, y: frame.midY), from: nil)
            let hit = host.view.hitTest(host.view.convert(point, to: host.view.superview))
            XCTAssertTrue(hit === button || hit?.isDescendant(of: button) == true, "Unexpected hit: \(String(describing: hit))")
            if !items.isEmpty {
                (hit as? NSButton)?.performClick(nil)
                XCTAssertEqual(pane.tab.path, "/")
                pane.stopObserving()
            }
        }
    }

    @MainActor func testTabBackdropBlurMatchesTopInsetAndScrollState() async throws {
        var workspace = Workspace(name: "TabBlur", paths: ["/tmp"])
        workspace.panes[0].tabs.append(TabState(path: "/Applications"))
        var state = SessionState(workspaces: [workspace], currentWorkspace: workspace.id)
        state.preferences.showPathBar = true
        state.preferences.showListColumns = false
        let app = AppModel(state: state, loadDirectories: false, persistSession: false)
        let pane = app.panes[0]
        pane.tab.view = .list
        let host = NSHostingController(rootView: FilePaneView(pane: pane).environmentObject(app))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setContentSize(NSSize(width: 640, height: 480))
        window.orderFrontRegardless()

        func backdropLayers(in layer: CALayer) -> [CALayer] {
            var found: [CALayer] = []
            if String(describing: type(of: layer)).contains("Backdrop"),
               layer.frame.height > 0, layer.frame.width > 0 {
                found.append(layer)
            }
            for sub in layer.sublayers ?? [] { found.append(contentsOf: backdropLayers(in: sub)) }
            return found
        }
        func firstView<T: NSView>(of type: T.Type, in view: NSView) -> T? {
            if let match = view as? T { return match }
            for child in view.subviews { if let found = firstView(of: type, in: child) { return found } }
            return nil
        }

        // Empty list: scrollUnderTabs is false, so no tab backdrop blur layer is mounted.
        pane.items = []
        for _ in 0..<200 where pane.presenting { try await Task.sleep(for: .milliseconds(3)) }
        window.displayIfNeeded()
        host.view.layoutSubtreeIfNeeded()
        let emptyBackdrops = host.view.layer.map(backdropLayers(in:)) ?? []
        XCTAssertTrue(emptyBackdrops.filter { $0.frame.width >= 600 }.isEmpty)

        // Populated list: 40 pt (6 top + 28 tab strip + 6 fade) pure Gaussian blur backdrop; breadcrumbs stay fixed in the bottom bar.
        pane.items = (0..<40).map { FileItem(URL(fileURLWithPath: "/tmp/file-\($0).txt")) }
        for _ in 0..<200 where pane.presenting { try await Task.sleep(for: .milliseconds(3)) }
        window.displayIfNeeded()
        host.view.layoutSubtreeIfNeeded()
        let activeBackdrops = (host.view.layer.map(backdropLayers(in:)) ?? [])
            .filter { abs($0.frame.height - 40) < 1 && $0.frame.width >= 600 }
        let activeBackdrop = try XCTUnwrap(activeBackdrops.first, "Expected 40 pt Gaussian blur backdrop behind tab bar")
        let mask = try XCTUnwrap(activeBackdrop.mask as? CAGradientLayer)
        XCTAssertEqual(mask.endPoint.y * mask.bounds.height, 12, accuracy: 0.1)
        XCTAssertEqual((mask.colors as? [CGColor])?.first?.alpha, 0)
        let filterDescriptions = (activeBackdrop.filters ?? []).map { String(describing: $0) }
        XCTAssertTrue(filterDescriptions.contains { $0.localizedCaseInsensitiveContains("blur") },
                      "Expected Gaussian blur filter on backdrop, got: \(filterDescriptions)")

        // Scrolling the file list must not move the fixed bottom breadcrumb bar.
        let breadcrumb = try XCTUnwrap(firstView(of: BreadcrumbDropButton.self, in: host.view))
        let beforeScrollFrame = breadcrumb.convert(breadcrumb.bounds, to: nil)
        let scrollView = try XCTUnwrap(firstView(of: FileListScrollView.self, in: host.view))
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 120))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        window.displayIfNeeded()
        host.view.layoutSubtreeIfNeeded()
        let afterScrollFrame = breadcrumb.convert(breadcrumb.bounds, to: nil)
        XCTAssertEqual(afterScrollFrame.minY, beforeScrollFrame.minY, accuracy: 0.5)
        XCTAssertEqual(afterScrollFrame.maxY, beforeScrollFrame.maxY, accuracy: 0.5)

        // A new folder must start at the tab inset, even when it fits in the viewport.
        pane.tab.path = "/Applications"
        pane.tab.scrollAnchor = nil
        pane.items = [FileItem(URL(fileURLWithPath: "/Applications/Utilities"))]
        for _ in 0..<200 where pane.presenting { try await Task.sleep(for: .milliseconds(3)) }
        window.displayIfNeeded()
        host.view.layoutSubtreeIfNeeded()
        let next = try XCTUnwrap(firstView(of: FileListScrollView.self, in: host.view))
        XCTAssertEqual(next.contentView.bounds.minY, -next.contentInsets.top, accuracy: 0.5)

    }

    @MainActor func testSingleTabToTwoTabsKeepsUnifiedTabStripLayout() async throws {
        let workspace = Workspace(name: "TabAnim", paths: ["/tmp"])
        let app = AppModel(state: SessionState(workspaces: [workspace], currentWorkspace: workspace.id), loadDirectories: false, persistSession: false)
        let pane = app.panes[0]
        let host = NSHostingController(rootView: FilePaneView(pane: pane).environmentObject(app))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setContentSize(NSSize(width: 640, height: 480))
        window.displayIfNeeded()
        host.view.layoutSubtreeIfNeeded()

        func tabScrollViews(in view: NSView) -> [NSScrollView] {
            var found: [NSScrollView] = []
            if let sv = view as? NSScrollView, !(sv is FileListScrollView), sv.frame.height <= 32, sv.frame.width > 100 {
                found.append(sv)
            }
            for child in view.subviews { found.append(contentsOf: tabScrollViews(in: child)) }
            return found
        }

        // Non-overflowing 1-tab and 2-tab strips share the exact same non-scrolling HStack (no container swap).
        XCTAssertTrue(tabScrollViews(in: host.view).isEmpty)
        pane.state.tabs.append(TabState(path: "/Applications"))
        try await Task.sleep(for: .milliseconds(40))
        window.displayIfNeeded()
        host.view.layoutSubtreeIfNeeded()
        XCTAssertTrue(tabScrollViews(in: host.view).isEmpty)

        // Adding enough tabs to overflow switches cleanly to the horizontal ScrollView.
        for i in 0..<10 { pane.state.tabs.append(TabState(path: "/tmp/tab-\(i)")) }
        try await Task.sleep(for: .milliseconds(40))
        window.displayIfNeeded()
        host.view.layoutSubtreeIfNeeded()
        XCTAssertFalse(tabScrollViews(in: host.view).isEmpty)
    }

    @MainActor func testInlineRenameSelectsStemCancelsAndCommits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("报表.12.xlsx")
        let renamed = root.appendingPathComponent("新名称.xlsx")
        try Data("fixture".utf8).write(to: file)
        let workspace = Workspace(name: "Rename", paths: [root.path])
        let app = AppModel(state: SessionState(workspaces: [workspace], currentWorkspace: workspace.id), loadDirectories: false, persistSession: false)
        let pane = app.activePane
        defer { pane.stopObserving() }
        pane.tab.view = .list
        pane.items = try FileEngine.list(root, hidden: false)
        pane.selection = [try XCTUnwrap(pane.items.first).url]
        for _ in 0..<200 where pane.presenting { try await Task.sleep(for: .milliseconds(3)) }
        let host = NSHostingController(rootView: NativeFileList(pane: pane).environmentObject(app))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setContentSize(NSSize(width: 640, height: 480))
        host.view.layoutSubtreeIfNeeded()
        for cancel in [true, false] {
            app.beginInlineRename()
            XCTAssertNil(app.sheet)
            try await Task.sleep(for: .milliseconds(60))
            host.view.layoutSubtreeIfNeeded()
            let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
            XCTAssertEqual(editor.string, file.lastPathComponent)
            XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: "报表.12".utf16.count))
            var cursor: NSView? = editor
            while let current = cursor, !(current is InlineNameField) { cursor = current.superview }
            let field = try XCTUnwrap(cursor as? InlineNameField)
            let table = try XCTUnwrap(field.superview as? NSTableView)
            let container = try XCTUnwrap(editor.textContainer)
            let layout = try XCTUnwrap(editor.layoutManager)
            let glyphs = layout.glyphRange(for: container)
            var glyphRect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            glyphRect.origin.x += editor.textContainerOrigin.x
            glyphRect.origin.y += editor.textContainerOrigin.y
            let inTable = table.convert(glyphRect, from: editor)
            let rowRect = table.rect(ofRow: 0)
            let topMargin = inTable.minY - rowRect.minY
            let bottomMargin = rowRect.maxY - inTable.maxY
            XCTAssertEqual(topMargin, bottomMargin, accuracy: 0.5)
            editor.insertText("新名称", replacementRange: editor.selectedRange())
            if cancel { editor.doCommand(by: #selector(NSResponder.cancelOperation(_:))) }
            else { editor.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
            try await Task.sleep(for: .milliseconds(50))
            await app.hub.queueTail?.value
            XCTAssertNil(pane.renameURL)
            XCTAssertEqual(FileManager.default.fileExists(atPath: file.path), cancel)
        }
        XCTAssertEqual(try Data(contentsOf: renamed), Data("fixture".utf8))
        XCTAssertEqual(pane.selection, [try XCTUnwrap(FileEngine.list(root, hidden: false).first).url])
    }

    @MainActor func testSelectionAndLoadingDoNotInvalidateWorkspaceRootsOrOtherWindows() async throws {
        let a = Workspace(name: "A", paths: ["/tmp", "/Applications"]), b = Workspace(name: "B", paths: ["/Users"])
        let hub = SessionHub(state: SessionState(workspaces: [a,b], currentWorkspace: a.id), persist: false)
        let first = AppModel(loadDirectories: false, hub: hub, workspaceID: a.id), second = AppModel(loadDirectories: false, hub: hub, workspaceID: b.id)
        // Let initial empty presentations and draft recovery settle before measuring.
        try await Task.sleep(nanoseconds: 30_000_000)
        var firstChanges = 0, secondChanges = 0, sessionChanges = 0
        let tokens = [first.objectWillChange.sink { firstChanges += 1 }, second.objectWillChange.sink { secondChanges += 1 }, hub.objectWillChange.sink { sessionChanges += 1 }]
        let pane = first.activePane, revision = first.layoutRevision
        let start = CFAbsoluteTimeGetCurrent()
        for index in 0..<1000 { pane.selection = [URL(fileURLWithPath: "/tmp/item-\(index)")] }
        pane.loading = true; pane.loading = false
        XCTAssertEqual(firstChanges, 0); XCTAssertEqual(secondChanges, 0); XCTAssertEqual(sessionChanges, 0)
        XCTAssertEqual(first.layoutRevision, revision)
        XCTAssertEqual(first.workspace.panes[0].tabs[0].navigation?.current?.selectedPaths, ["/tmp/item-999"])
        print(String(format: "Findx isolation: 1000 selections %.4f s; root broadcasts %d/%d; session broadcasts %d", CFAbsoluteTimeGetCurrent() - start, firstChanges, secondChanges, sessionChanges))
        first.preferences.iconSize = 96
        XCTAssertGreaterThan(firstChanges, 0); XCTAssertGreaterThan(secondChanges, 0); XCTAssertEqual(second.preferences.iconSize, 96)
        XCTAssertEqual(first.layoutRevision, revision)
        first.focus(first.panes[1]); XCTAssertEqual(first.workspace.activePane, first.panes[1].id)
        withExtendedLifetime(tokens) {}
    }
    @MainActor func testSplitHostsSurviveUnrelatedUpdatesAndPropagateRealLayoutChanges() {
        let _ = NSApplication.shared
        let view = NSSplitView(frame: CGRect(x: 0, y: 0, width: 1200, height: 700)), c = NativeSplitView.Coordinator()
        view.delegate = c; c.view = view
        let children = [("a", AnyView(Text("A"))), ("b", AnyView(Text("B")))]
        c.update(stacked: false, children: children, weights: [0.4,0.6], contentRevision: 1, onWeights: { _ in })
        let hosts = c.hosts.map(ObjectIdentifier.init)
        for _ in 0..<200 { c.update(stacked: false, children: children, weights: [0.4,0.6], contentRevision: 1, onWeights: { _ in }) }
        XCTAssertEqual(c.hosts.map(ObjectIdentifier.init), hosts); XCTAssertEqual(c.hostingUpdates, 2)
        c.update(stacked: false, children: children, weights: [0.5,0.5], contentRevision: 2, onWeights: { _ in })
        XCTAssertEqual(c.hosts.map(ObjectIdentifier.init), hosts); XCTAssertEqual(c.hostingUpdates, 4); XCTAssertEqual(c.weights, [0.5,0.5])
        XCTAssertEqual(view.arrangedSubviews.count, 2)
    }
    func testRecursiveRenderKeysDistinguishSameFlattenedPaneOrder() {
        let a = UUID(), b = UUID(), c = UUID()
        let x = SplitTree.split(vertical: false, children: [.pane(a), .split(vertical: true, children: [.pane(b), .pane(c)])])
        let y = SplitTree.split(vertical: false, children: [.split(vertical: true, children: [.pane(a), .pane(b)]), .pane(c)])
        XCTAssertEqual(x.layoutKey, y.layoutKey) // legacy persistence remains compatible
        XCTAssertNotEqual(x.renderKey, y.renderKey)
    }
    @MainActor func testSlowSessionSaveKeepsMainActorResponsiveAndPersistsCapturedSnapshot() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Findx-save-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("session.json")
        let writer = SessionWriter { state in
            XCTAssertFalse(Thread.isMainThread)
            Thread.sleep(forTimeInterval: 0.15) // simulate slow disk, not application code
            try Persistence.save(state, to: url)
        }
        var state = SessionState.initial(); state.preferences.autoSave = false
        let hub = SessionHub(state: state, persist: true, writer: writer)
        let saving = Task { try await hub.save() }
        let start = CFAbsoluteTimeGetCurrent()
        try await Task.sleep(nanoseconds: 10_000_000)
        let heartbeat = CFAbsoluteTimeGetCurrent() - start
        hub.state.stash = ["/tmp/newer-change"]
        try await saving.value
        let saved = try JSONDecoder().decode(SessionState.self, from: Data(contentsOf: url))
        XCTAssertTrue(saved.stash.isEmpty); XCTAssertEqual(hub.state.stash, ["/tmp/newer-change"])
        print(String(format: "Findx persistence: 150 ms simulated disk write; main actor resumed after %.1f ms", heartbeat * 1000))
        XCTAssertLessThan(heartbeat, 0.10)
        try await hub.save()
        XCTAssertEqual(try JSONDecoder().decode(SessionState.self, from: Data(contentsOf: url)).stash, ["/tmp/newer-change"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("session.previous.json").path))
    }
    func testOutOfOrderSaveCannotOverwriteNewerSnapshot() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("session.json"), writer = SessionWriter { try Persistence.save($0, to: url) }
        var newer = SessionState.initial(); newer.stash = ["latest"]
        try await writer.write(newer, revision: 2); try await writer.write(SessionState.initial(), revision: 1)
        XCTAssertEqual(try JSONDecoder().decode(SessionState.self, from: Data(contentsOf: url)).stash, ["latest"])
    }
    func testPreparedFiltersMatchUnicodeInvalidRegexAndWildcards() {
        let names = ["报告 2026.txt", "report-1.txt", "report-12.txt", "README.md", "a😀b.txt", "a.b", "REPORT-9.TXT"]
        XCTAssertEqual(names.filter { NameFilter(mode: .words, query: "报告 2026").matches($0) }, ["报告 2026.txt"])
        XCTAssertEqual(names.filter { NameFilter(mode: .wildcard, query: "report-?.txt").matches($0) }, ["report-1.txt", "REPORT-9.TXT"])
        XCTAssertTrue(NameFilter(mode: .regex, query: "😀").matches("a😀b.txt")); XCTAssertFalse(NameFilter(mode: .regex, query: "[").matches("anything"))
        let many = (0..<5000).map { "report-\($0).txt" }, query = "report-*.txt"
        let start = CFAbsoluteTimeGetCurrent(), expected = many.filter { SearchMode.wildcard.matches($0, query: query) }, unprepared = CFAbsoluteTimeGetCurrent() - start
        let prepared = NameFilter(mode: .wildcard, query: query), next = CFAbsoluteTimeGetCurrent(), actual = many.filter { prepared.matches($0) }, elapsed = CFAbsoluteTimeGetCurrent() - next
        XCTAssertEqual(expected, actual)
        print(String(format: "Findx filtering 5000 names: per-entry compile %.4f s; prepared %.4f s", unprepared, elapsed))
    }
    func testFlatDirectoryScanAndSortHonorCancellation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: root) }
        for i in 0..<300 { FileManager.default.createFile(atPath: root.appendingPathComponent("\(i).txt").path, contents: nil) }
        var checks = 0
        let partial = try FileEngine.list(root, hidden: false, cancelled: { checks += 1; return checks > 4 })
        XCTAssertEqual(partial.count, 4)
        let files = try FileEngine.list(root, hidden: false)
        XCTAssertTrue(FileItem.sorted(files, by: .name, ascending: true, foldersFirst: true, cancelled: { true }).isEmpty)
    }
    func testArchiveProjectionKeepsDirectoriesDeduplicatedAndFilterScoped() {
        let entries = [ArchiveEntry(path: "a/one.txt", size: 1, directory: false), ArchiveEntry(path: "a/two.txt", size: 2, directory: false), ArchiveEntry(path: "b.txt", size: 3, directory: false)]
        XCTAssertEqual(ArchiveProjection.rows(entries, prefix: "", query: "").map(\.path), ["a", "b.txt"])
        XCTAssertEqual(ArchiveProjection.rows(entries, prefix: "a/", query: "two").map(\.path), ["a/two.txt"])
    }
    @MainActor func testHostedWindowClickLayoutScrollAndAnimationTiming() async throws {
        _ = NSApplication.shared
        let pane = PaneModel(PaneState(path: "/tmp"))
        pane.items = (0..<10_000).map {
            FileItem(remote: RemoteLocation(remote: "bench", path: ""), item: RemoteItem(Path: "file-\($0).txt", Name: "file-\($0).txt", Size: Int64($0 * 10), IsDir: false))
        }
        for _ in 0..<200 where pane.presenting { try await Task.sleep(nanoseconds: 2_000_000) }

        let app = AppModel(state: .initial(), loadDirectories: false, persistSession: false)
        app.panes[0].items = pane.items
        for _ in 0..<200 where app.panes[0].presenting { try await Task.sleep(nanoseconds: 2_000_000) }

        let host = NSHostingController(rootView: NativeFileList(pane: app.panes[0]).environmentObject(app))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setContentSize(NSSize(width: 960, height: 640))
        host.view.layoutSubtreeIfNeeded()

        func findTable(_ view: NSView) -> FileTableView? {
            if let table = view as? FileTableView { return table }
            for sub in view.subviews { if let found = findTable(sub) { return found } }
            return nil
        }
        let table = try XCTUnwrap(findTable(host.view))
        let scroll = try XCTUnwrap(table.enclosingScrollView)
        XCTAssertEqual(table.numberOfRows, 10_000)

        // Click-to-layout-and-display latency across 50 selections
        let clickStart = CFAbsoluteTimeGetCurrent()
        for row in stride(from: 0, to: 500, by: 10) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            host.view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        let avgClickMs = ((CFAbsoluteTimeGetCurrent() - clickStart) / 50.0) * 1000.0
        XCTAssertLessThan(avgClickMs, 16.0)

        // Large directory scroll frame budget across 60 frames
        var frameTimes: [Double] = []
        let maxScrollY = max(0, table.bounds.height - scroll.contentSize.height)
        for step in 0..<60 {
            let t0 = CFAbsoluteTimeGetCurrent()
            let y = maxScrollY * Double(step) / 59.0
            scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            host.view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            frameTimes.append((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
        }
        let sortedFrames = frameTimes.sorted()
        let avgFrameMs = frameTimes.reduce(0, +) / Double(frameTimes.count)
        let p95FrameMs = sortedFrames[Int(Double(sortedFrames.count - 1) * 0.95)]
        XCTAssertLessThan(avgFrameMs, 16.6)
        XCTAssertLessThan(p95FrameMs, 33.3)
        print(String(format: "Findx window render: 10000-row click-to-display avg %.2f ms; scroll 60 frames avg %.2f ms, p95 %.2f ms", avgClickMs, avgFrameMs, p95FrameMs))
    }

    @MainActor func testSixPaneSidebarToggleIsolationAndFrameBudget() async throws {
        try await exerciseSlide(columns: 3, rows: 2)
    }

    @MainActor func testFourAndNinePaneLiveResize() async throws {
        try await exerciseSlide(columns: 2, rows: 2)
        try await exerciseSlide(columns: 3, rows: 3)
    }

    @MainActor private func exerciseSlide(columns: Int, rows: Int) async throws {
        _ = NSApplication.shared
        let count = columns * rows
        var workspace = Workspace(name: "Slide", paths: Array(repeating: "/tmp", count: count))
        let panes = workspace.panes
        let groups: [SplitTree] = (0..<columns).map { column in
            .split(vertical: true, children: (0..<rows).map { .pane(panes[column * rows + $0].id) })
        }
        workspace.tree = .split(vertical: false, children: groups)
        let app = AppModel(state: SessionState(workspaces: [workspace], currentWorkspace: workspace.id), loadDirectories: false, persistSession: false)
        let sampleItems = (0..<30).map { index in
            let name = index.isMultiple(of: 2)
                ? "Quarterly consolidated financial reconciliation 2026 附件明细-\(index).xlsx"
                : "doc-\(index).xlsx"
            return FileItem(remote: RemoteLocation(remote: "bench", path: ""), item: RemoteItem(Path: name, Name: name, Size: Int64(index * 1024), IsDir: false))
        }
        for pane in app.panes { pane.items = sampleItems }
        for _ in 0..<200 where app.panes.contains(where: { $0.presenting }) { try await Task.sleep(nanoseconds: 2_000_000) }

        let host = NSHostingController(rootView: MainView().environmentObject(app))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setContentSize(NSSize(width: 1440, height: 860))
        window.displayIfNeeded()
        host.view.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 100_000_000)
        host.view.layoutSubtreeIfNeeded()

        func allViews<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
            var found: [T] = []
            if let match = view as? T { found.append(match) }
            for sub in view.subviews { found.append(contentsOf: allViews(type, in: sub)) }
            return found
        }
        let tables = allViews(FileTableView.self, in: host.view)
        let scrolls = allViews(FileListScrollView.self, in: host.view)
        let container = try XCTUnwrap(allViews(SidebarContainerView.self, in: host.view).first)
        XCTAssertEqual(tables.count, count)
        XCTAssertEqual(scrolls.count, count)

        var appBroadcasts = 0
        let token = app.objectWillChange.sink { appBroadcasts += 1 }
        app.showSidebar = false
        try await Task.sleep(nanoseconds: 250_000_000)
        app.showSidebar = true
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(appBroadcasts, 0)
        XCTAssertEqual(allViews(FileTableView.self, in: host.view).map(ObjectIdentifier.init), tables.map(ObjectIdentifier.init))
        withExtendedLifetime(token) {}

        var frameTimes: [Double] = []
        container.finishSlide()
        let initial = scrolls.map { $0.contentSize.width }
        for step in 0..<30 {
            let t0 = CFAbsoluteTimeGetCurrent()
            let t = CGFloat(step + 1) / 30.0
            container.clipWidthConstraint.constant = 194.0 * (1.0 - t)
            window.layoutIfNeeded()
            window.displayIfNeeded()
            frameTimes.append((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
            for (table, scroll) in zip(tables, scrolls) {
                XCTAssertEqual(table.frame.width, scroll.contentSize.width, accuracy: 1)
            }
        }
        for (before, scroll) in zip(initial, scrolls) {
            XCTAssertGreaterThan(scroll.contentSize.width, before + 20)
        }
        container.setSidebarVisible(false, animated: true)
        container.setSidebarVisible(true, animated: false)
        XCTAssertEqual(container.clipWidthConstraint.constant, container.sidebarWidth)
        window.layoutIfNeeded()
        window.displayIfNeeded()

        let avgMs = frameTimes.reduce(0, +) / Double(frameTimes.count)
        let maxMs = frameTimes.max() ?? 0
        XCTAssertLessThan(avgMs, 8.33)
        for (table, scroll) in zip(tables, scrolls) {
            XCTAssertLessThanOrEqual(table.frame.width, scroll.contentSize.width + 0.5)
        }
        print(String(format: "Findx \(count)-pane sidebar slide: avg %.2f ms/frame, max %.2f ms/frame", avgMs, maxMs))
    }
}
