import AppKit
import Network
import XCTest
@testable import Findx

final class FeatureCompletionTests: XCTestCase {
    @MainActor func testRemoteLocationValidationNavigationAndCrossServerTransfer() async throws {
        let fromDir = FileManager.default.temporaryDirectory.appendingPathComponent("Findx-remote-src-" + UUID().uuidString)
        let toDir = FileManager.default.temporaryDirectory.appendingPathComponent("Findx-remote-dst-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: fromDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: toDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: fromDir)
            try? FileManager.default.removeItem(at: toDir)
        }
        try Data("hello-remote".utf8).write(to: fromDir.appendingPathComponent("note.txt"))

        let loc = try XCTUnwrap(RemoteLocation.parse("findx-remote://src/folder/sub"))
        XCTAssertEqual(loc.remote, "src")
        XCTAssertEqual(loc.path, "folder/sub")
        XCTAssertEqual(loc.parent.path, "folder")
        XCTAssertEqual(loc.breadcrumbs.map(\.title), ["src", "folder", "sub"])
        XCTAssertEqual(RemoteLocation.parseAddress("src:/a/b", knownRemotes: ["src"]), RemoteLocation(remote: "src", path: "a/b"))
        XCTAssertNil(RemoteLocation.parse("findx-remote://src/../secret"))

        var state = SessionState.initial()
        state.workspaces[0].panes[0].tabs[0].path = loc.url.absoluteString
        XCTAssertNoThrow(try state.validate())

        let pane = PaneModel(PaneState(path: loc.url.absoluteString))
        XCTAssertTrue(pane.isRemote)
        XCTAssertEqual(pane.remoteLocation, loc)
        pane.goUp()
        XCTAssertEqual(pane.remoteLocation?.path, "folder")

        // Cross-server drag ticket via NSPasteboard
        let item = RemoteItem(Path: "note.txt", Name: "note.txt", Size: 12, IsDir: false)
        let drag = RemoteDrag()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        let pbItem = drag.pasteboardItem(RemoteSelection(remote: "src", path: "", files: [item]))
        XCTAssertTrue(board.writeObjects([pbItem]))
        XCTAssertTrue(drag.canRead(from: board))
        let taken = try XCTUnwrap(drag.take(from: board))
        XCTAssertEqual(taken.files, [item])
        XCTAssertNil(drag.take(from: board))

        // Verify rclone cross-remote transfer argument generation and real execution
        let rclonePath = "/opt/homebrew/bin/rclone"
        if FileManager.default.isExecutableFile(atPath: rclonePath) {
            let conf = fromDir.deletingLastPathComponent().appendingPathComponent("Findx-test-rclone-\(UUID().uuidString).conf")
            defer { try? FileManager.default.removeItem(at: conf) }
            try "[src]\ntype = alias\nremote = \(fromDir.path)\n[dst]\ntype = alias\nremote = \(toDir.path)\n".write(to: conf, atomically: true, encoding: .utf8)
            let args = try taken.transferArguments(item, to: "dst", folder: "", existing: [], move: false)
            _ = try ProcessRunner.checked(rclonePath, args + ["--config", conf.path])
            XCTAssertEqual(try String(contentsOf: toDir.appendingPathComponent("note.txt"), encoding: .utf8), "hello-remote")
        }
    }

    @MainActor func testCustomKeybindingsConflictsAndGlobalHotkeys() throws {
        var prefs = Preferences()
        let custom = KeyBinding(key: "k", command: true, shift: true, option: true, control: false)
        prefs.setBinding(custom, for: "rename")
        XCTAssertEqual(prefs.binding(for: "rename"), custom)
        XCTAssertEqual(prefs.shortcuts["rename"], "k")
        XCTAssertEqual(custom.displayString, "⌥⇧⌘K")
        XCTAssertNotNil(custom.carbonKeyCode)

        // Conflict detection
        prefs.setBinding(KeyBinding(key: "t", command: true), for: "save") // conflicts with newTab
        let conflicts = CommandHotkeyCatalog.conflicts(in: prefs)
        XCTAssertTrue(conflicts.values.contains(where: { $0.contains("newTab") && $0.contains("save") }))

        // Global hotkey registration & clean teardown
        let globalBinding = KeyBinding(key: "f12", command: false, shift: false, option: true, control: true)
        prefs.setGlobalHotkey(globalBinding, for: .globalSpotlight)
        GlobalHotkeyManager.shared.apply(preferences: prefs)
        XCTAssertTrue(GlobalHotkeyManager.shared.activeActions.contains(.globalSpotlight))
        GlobalHotkeyManager.shared.unregisterAll()
        XCTAssertTrue(GlobalHotkeyManager.shared.activeActions.isEmpty)
    }

    @MainActor func testExternalDragWakeupAndRemoteLinkShelfDownload() async throws {
        let app = AppModel(state: .initial(), loadDirectories: false, persistSession: false)
        let shelf = FloatingShelf()
        defer { shelf.close() }

        // Should NOT wake when drag pasteboard has no droppable types
        XCTAssertFalse(shelf.handleExternalDragSample(point: .zero, time: 0.0, pasteboardChange: 10, hasDroppableTypes: false, app: app))
        XCTAssertFalse(shelf.handleExternalDragSample(point: CGPoint(x: 100, y: 0), time: 0.1, pasteboardChange: 10, hasDroppableTypes: false, app: app))
        XCTAssertFalse(shelf.handleExternalDragSample(point: CGPoint(x: 0, y: 0), time: 0.2, pasteboardChange: 10, hasDroppableTypes: false, app: app))
        XCTAssertFalse(shelf.handleExternalDragSample(point: CGPoint(x: 100, y: 0), time: 0.3, pasteboardChange: 10, hasDroppableTypes: false, app: app))
        XCTAssertFalse(shelf.visible)

        // Should wake when drag pasteboard change has droppable types and user shakes
        XCTAssertFalse(shelf.handleExternalDragSample(point: .zero, time: 1.0, pasteboardChange: 11, hasDroppableTypes: true, app: app))
        XCTAssertFalse(shelf.handleExternalDragSample(point: CGPoint(x: 90, y: 0), time: 1.1, pasteboardChange: 11, hasDroppableTypes: true, app: app))
        XCTAssertFalse(shelf.handleExternalDragSample(point: CGPoint(x: 0, y: 0), time: 1.2, pasteboardChange: 11, hasDroppableTypes: true, app: app))
        XCTAssertTrue(shelf.handleExternalDragSample(point: CGPoint(x: 90, y: 0), time: 1.3, pasteboardChange: 11, hasDroppableTypes: true, app: app))
        XCTAssertTrue(shelf.visible)
        shelf.close()

        // Remote link extraction and local loopback HTTP download
        let extracted = ShelfStorage.extractRemoteLinks(from: "See https://example.com/archive.zip and ignore file:///tmp/a")
        XCTAssertEqual(extracted.map(\.absoluteString), ["https://example.com/archive.zip"])
        app.stash(extracted)
        XCTAssertEqual(app.session.stashLinks?.count, 1)
        XCTAssertEqual(app.session.stashLinks?.first?.title, "archive.zip")

        let listener = try NWListener(using: .tcp, on: .any)
        let queue = DispatchQueue(label: "Findx.test.http")
        listener.newConnectionHandler = { conn in
            conn.start(queue: queue)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in
                let payload = Data("remote-link-payload".utf8)
                let header = "HTTP/1.1 200 OK\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
                conn.send(content: Data(header.utf8) + payload, completion: .contentProcessed { _ in conn.cancel() })
            }
        }
        let boundPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                if case .ready = state, let port = listener.port?.rawValue {
                    continuation.resume(returning: port)
                } else if case .failed(let err) = state {
                    continuation.resume(throwing: err)
                }
            }
            listener.start(queue: queue)
        }
        defer { listener.cancel() }

        let downloadDir = FileManager.default.temporaryDirectory.appendingPathComponent("Findx-link-dl-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: downloadDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: downloadDir) }

        let link = StashedLink(url: "http://127.0.0.1:\(boundPort)/hello.txt", title: "hello.txt")
        app.hub.refreshWindows = {}
        app.downloadStashedLinks([link], to: downloadDir)
        await app.hub.queueTail?.value
        XCTAssertEqual(try String(contentsOf: downloadDir.appendingPathComponent("hello.txt"), encoding: .utf8), "remote-link-payload")
    }

    @MainActor func testMultiLevelContextMenuTreeOperationsAndRendering() throws {
        var tree = CommandLayout.defaultContextTree()
        let level1 = ContextMenuNode.submenu("高级工具", children: [.action("hash")])
        let level2 = ContextMenuNode.submenu("媒体子菜单", children: [.action("media")])
        tree = CommandLayout.append(level1, toSubmenu: nil, in: tree)
        tree = CommandLayout.append(level2, toSubmenu: level1.id, in: tree)
        tree = CommandLayout.moveNode(id: "act:rename", intoSubmenu: level2.id, in: tree)

        // Prevent moving a parent submenu into its own descendant
        let beforeCycleAttempt = tree
        tree = CommandLayout.moveNode(id: level1.id, intoSubmenu: level2.id, in: tree)
        XCTAssertEqual(tree, beforeCycleAttempt)

        var state = SessionState.initial()
        state.preferences.contextMenuTree = tree
        let decoded = try JSONDecoder().decode(SessionState.self, from: JSONEncoder().encode(state))
        let resolved = CommandLayout.resolvedContextTree(in: decoded)
        let submenus = CommandLayout.allSubmenus(in: resolved)
        XCTAssertEqual(submenus.map(\.depth), [0, 1])
        XCTAssertEqual(submenus.map(\.title), ["高级工具", "媒体子菜单"])

        // Verify NSTableView Coordinator renders nested submenus
        let app = AppModel(state: decoded, loadDirectories: false, persistSession: false)
        let coordinator = NativeFileList.Coordinator(app: app, pane: app.activePane)
        let menu = NSMenu()
        coordinator.populate(resolved, into: menu, urls: [URL(fileURLWithPath: "/tmp/example.png")])
        let topSubmenu = try XCTUnwrap(menu.items.first(where: { $0.title == "高级工具" })?.submenu)
        let nestedSubmenu = try XCTUnwrap(topSubmenu.items.first(where: { $0.title == "媒体子菜单" })?.submenu)
        let rename = try XCTUnwrap(nestedSubmenu.items.first { $0.title == "重命名" } as? FileMenuItem)
        let file = FileItem(URL(fileURLWithPath: "/tmp/example.png"))
        app.activePane.items = [file]
        app.activePane.selection = [file.url]
        rename.invoke()
        XCTAssertEqual(app.activePane.renameURL, file.url)
        XCTAssertNil(app.sheet)
    }

    @MainActor func testAppleScriptServicesAndTouchBarIntegration() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sdef = root.appendingPathComponent("Resources/Findx.sdef")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sdef.path))
        let doc = try XMLDocument(contentsOf: sdef, options: [.nodePreserveWhitespace])
        XCTAssertEqual(doc.rootElement()?.name, "dictionary")

        let coordinator = WorkspaceWindows(state: .initial(), persist: false, loadDirectories: false)
        FindxScriptBridge.coordinator = coordinator
        let delegate = FindxDelegate()
        delegate.windows = coordinator
        XCTAssertTrue(delegate.application(NSApp, delegateHandlesKey: "currentFolder"))
        XCTAssertEqual(delegate.workspaceName, coordinator.activeModel.workspace.name)

        XCTAssertTrue(FindxScriptBridge.openLocation("/tmp", newTab: true))
        XCTAssertEqual(coordinator.activeModel.activePane.state.tabs.count, 2)
        XCTAssertEqual(coordinator.activeModel.activePane.url.path, "/tmp")

        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("Findx-script-" + UUID().uuidString + ".txt")
        try Data("ok".utf8).write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }
        XCTAssertEqual(FindxScriptBridge.addToStash([tempFile.path]), 1)
        XCTAssertTrue(coordinator.hub.state.stash.contains(tempFile.path))

        // Expanded Services: open, rename, archive
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        XCTAssertTrue(board.writeObjects([tempFile as NSURL]))
        let model = coordinator.activeModel
        try FindxDelegate.performService(board, action: "rename", app: model)
        XCTAssertEqual(model.sheet, .shelfRename)
        model.sheet = nil
        try FindxDelegate.performService(board, action: "archive", app: model)
        XCTAssertEqual(model.sheet, .archive)

        // Touch Bar items
        let barController = FindxTouchBarController(model: model)
        let bar = barController.makeTouchBar()
        XCTAssertEqual(bar.defaultItemIdentifiers.count, 9)
        let navItem = barController.touchBar(bar, makeItemForIdentifier: .findxNav)
        let viewItem = barController.touchBar(bar, makeItemForIdentifier: .findxViews)
        XCTAssertNotNil(navItem)
        XCTAssertNotNil(viewItem)
    }

    @MainActor func testDesktopModelAndInlineRenamePlaceholders() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Findx-desktop-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("sample.jpg")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil))
        let img = try XCTUnwrap(CGContext(data: nil, width: 24, height: 18, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage())
        CGImageDestinationAddImage(dest, img, [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "FindxCam"]] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("FolderA"), withIntermediateDirectories: true)

        let desktop = DesktopModel(desktopURL: dir)
        desktop.reload()
        for _ in 0..<100 where desktop.items.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(desktop.items.map(\.name), ["FolderA", "sample.jpg"])
        desktop.foldersFirst = false
        desktop.ascending = false
        XCTAssertEqual(desktop.items.map(\.name), ["sample.jpg", "FolderA"])
        _ = FinderDesktopControl.isHidden()

        var recipe = RenameRecipe()
        recipe.base = "{camera}-{dimensions}"
        let plan = try await FileEngine.mediaRenamePlan([file], recipe: recipe)
        XCTAssertEqual(plan.first?.1.lastPathComponent, "FindxCam-24x18.jpg")
    }
}
