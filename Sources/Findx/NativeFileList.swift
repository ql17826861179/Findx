import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct FileListOverrides {
    var open: (FileItem) -> Void
    var menu: ([FileItem], NSMenu) -> Void
}
struct NativeFileList: NSViewRepresentable {
    @EnvironmentObject var app: AppModel
    @ObservedObject var pane: PaneModel
    @ObservedObject private var iconChanges = IconChanges.shared
    var overrides: FileListOverrides? = nil
    var iconSize: CGFloat = FinderMetrics.columnIcon
    var topInset: CGFloat = 0
    var tabClearance: CGFloat = 0
    var pathHeader: AnyView?
    func makeCoordinator() -> Coordinator { let value = Coordinator(app: app, pane: pane); value.overrides = overrides; value.iconSize = iconSize; return value }
    func makeNSView(context: Context) -> FileListContainer {
        let scroll = FileListScrollView(); scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true; scroll.borderType = .noBorder; scroll.drawsBackground = false
        let table = FileTableView()
        table.marqueeInset = overrides == nil ? 13 : 5
        table.style = .plain; table.rowHeight = FinderMetrics.fileRowHeight; table.intercellSpacing = NSSize(width: 5, height: 0)
        table.allowsMultipleSelection = true; table.allowsEmptySelection = true; table.usesAlternatingRowBackgroundColors = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.floatsGroupRows = false
        var columns: [(String, String, CGFloat, CGFloat)] = [("name", "名称", 245, 105)]
        if overrides != nil {
            columns += [("modified", "修改日期", 90, 75), ("size", "大小", 70, 55), ("kind", "种类", 105, 65)]
        }
        for (key, title, width, minimum) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key)); column.title = title; column.width = width; column.minWidth = minimum
            column.resizingMask = key == "name" ? [.autoresizingMask, .userResizingMask] : [.userResizingMask]
            column.headerCell = QuietHeaderCell(textCell: title); column.headerCell.font = .systemFont(ofSize: 11, weight: .medium)
            column.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: true)
            table.addTableColumn(column)
        }
        if overrides != nil { let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("location")); column.title = "所在位置"; column.width = 230; column.minWidth = 100; column.headerCell = QuietHeaderCell(textCell: "所在位置"); column.headerCell.font = .systemFont(ofSize: 11, weight: .medium); table.addTableColumn(column) }
        if overrides == nil {
            table.headerView = nil
            table.cornerView = nil
        } else {
            table.headerView?.frame.size.height = 24
        }
        table.delegate = context.coordinator; table.dataSource = context.coordinator
        table.target = context.coordinator; table.doubleAction = #selector(Coordinator.openSelection)
        table.focusHandler = { [weak coordinator = context.coordinator] in guard let coordinator, coordinator.overrides == nil else { return }; coordinator.app.focus(coordinator.pane) }
        table.registerForDraggedTypes([.fileURL, RemoteDrag.pasteboardType]); table.setDraggingSourceOperationMask([.copy, .move], forLocal: true); table.setDraggingSourceOperationMask(.copy, forLocal: false)
        let menu = NSMenu(); menu.delegate = context.coordinator; table.menu = menu
        let container = FileListContainer(scroll: scroll, topInset: topInset)
        if overrides == nil {
            let background = NSMenu()
            background.delegate = context.coordinator
            scroll.menu = background
            scroll.contentView.menu = background
            container.menu = background
        }
        scroll.documentView = table
        container.configureHeader(pathHeader, clearance: tabClearance, path: pane.renderedTab.path)
        context.coordinator.table = table; context.coordinator.scroll = scroll
        scroll.contentView.postsBoundsChangedNotifications = true
        context.coordinator.observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak c = context.coordinator] _ in MainActor.assumeIsolated { c?.scrolled() } }
        context.coordinator.update()
        return container
    }
    func updateNSView(_ view: FileListContainer, context: Context) {
        view.configureHeader(pathHeader, clearance: tabClearance, path: pane.renderedTab.path)
        view.topInset = topInset; context.coordinator.app = app; context.coordinator.pane = pane; context.coordinator.overrides = overrides; context.coordinator.iconSize = iconSize; let _ = iconChanges.generation; context.coordinator.update() }
    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        var app: AppModel
        var pane: PaneModel
        var overrides: FileListOverrides?
        var iconSize: CGFloat = FinderMetrics.columnIcon
        var renderedIconSize: CGFloat = 0
        weak var table: NSTableView?
        weak var scroll: NSScrollView?
        var observer: NSObjectProtocol?
        var scrollWork: DispatchWorkItem?
        var rows = FileTableSnapshot()
        var collapsed = Set<String>()
        var grouping = GroupMode.none
        var renderedRules: [ColorRule] = []
        var revision = -1
        var iconRevision = -1
        var location = ""
        var fontSize = 0.0
        var renderedDetailColumns = false
        var syncing = false
        static let date: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy/MM/dd"; return f }()
        init(app: AppModel, pane: PaneModel) { self.app = app; self.pane = pane }
        deinit { if let observer { NotificationCenter.default.removeObserver(observer) }; scrollWork?.cancel() }
        private weak var editor: InlineNameField?
        private var editingURL: URL?
        private func syncEditor(_ table: NSTableView) {
            guard overrides == nil else { return }
            if editingURL == pane.renameURL, editor?.window != nil { return }
            if let editor {
                editor.removeFromSuperview()
                (table as? FileTableView)?.inlineEditingRow = nil
            }
            editingURL = nil
            guard let url = pane.renameURL, let row = rows.firstRow[url], let file = item(at: row) else { return }
            table.scrollRowToVisible(row)
            let column = table.column(withIdentifier: .init("name"))
            guard column >= 0, let cell = table.view(atColumn: column, row: row, makeIfNecessary: true) as? FileListCell,
                  let label = cell.textField else { return }
            cell.layoutSubtreeIfNeeded()
            let field = InlineNameField(file, size: fontSize) { [weak self, weak table] name in
                guard let self else { return }
                app.finishInlineRename(file, in: pane, name: name)
                if let table, table.window?.firstResponder == table.window { table.window?.makeFirstResponder(table) }
            }
            field.fitLabel(label, in: table)
            (table as? FileTableView)?.inlineEditingRow = row
            table.addSubview(field)
            editor = field
            editingURL = url
        }
        func update() {
            guard let table else { return }
            if pane.renameURL == nil, editor != nil { syncEditor(table) }
            guard overrides != nil || !pane.transitioning else { return }
            syncing = true
            let showDetail = overrides != nil || app.preferences.showListColumns == true
            var changedColumns = false
            if overrides == nil && renderedDetailColumns != showDetail {
                renderedDetailColumns = showDetail
                changedColumns = true
                if showDetail {
                    let extras: [(String, String, CGFloat, CGFloat)] = [("modified", "修改日期", 90, 75), ("size", "大小", 70, 55), ("kind", "种类", 105, 65)]
                    for (key, title, width, minimum) in extras where table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(key)) == nil {
                        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key)); column.title = title; column.width = width; column.minWidth = minimum
                        column.resizingMask = [.userResizingMask]
                        column.headerCell = QuietHeaderCell(textCell: title); column.headerCell.font = .systemFont(ofSize: 11, weight: .medium)
                        column.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: true)
                        table.addTableColumn(column)
                    }
                    table.headerView = NSTableHeaderView(frame: NSRect(x: 0, y: 0, width: max(100, table.bounds.width), height: 24))
                } else {
                    for col in table.tableColumns where col.identifier.rawValue != "name" { table.removeTableColumn(col) }
                    table.headerView = nil
                    table.cornerView = nil
                }
                (scroll as? FileListScrollView)?.invalidateColumnFit()
            }
            let nextLocation = pane.renderedTab.id.uuidString + pane.renderedTab.path
            let changedLocation = location != nextLocation
            let changedFiles = revision != pane.presentationRevision
            let nextGrouping = pane.tab.grouping ?? GroupMode.none
            let regrouped = grouping != nextGrouping && !changedLocation
            let size = FinderMetrics.columnText
            let nextCollapsed = pane.tab.collapsedGroups ?? []
            if changedColumns || renderedRules != app.enabledColors || changedFiles || changedLocation || size != fontSize || collapsed != nextCollapsed || iconRevision != IconChanges.shared.generation || renderedIconSize != iconSize {
                let anchor = pane.tab.scrollAnchor
                if changedLocation { scrollWork?.cancel() }
                if changedFiles || changedLocation || collapsed != nextCollapsed {
                    collapsed = nextCollapsed
                    rows = pane.tableSnapshot.collapsed == collapsed ? pane.tableSnapshot : FileTableSnapshot(pane.displayedGroups, collapsed: collapsed)
                }
                if changedFiles || changedLocation { grouping = nextGrouping }
                renderedRules = app.enabledColors
                revision = pane.presentationRevision; location = nextLocation; fontSize = size; iconRevision = IconChanges.shared.generation
                if renderedIconSize != iconSize,
                   let header = table.tableColumn(withIdentifier: .init("name"))?.headerCell as? QuietHeaderCell {
                    header.leadingOffset = iconSize + 5
                    table.headerView?.needsDisplay = true
                }
                renderedIconSize = iconSize
                table.reloadData()
                scroll?.layoutSubtreeIfNeeded()
                table.layoutSubtreeIfNeeded()
                let container = scroll?.superview as? FileListContainer
                let top = -(scroll?.contentInsets.top ?? 0)
                if regrouped {
                    container?.scrollToPosition(top)
                } else if let anchor, let row = rows.firstRow[URL(fileURLWithPath: anchor, isDirectory: false)] ?? rows.firstRow[URL(fileURLWithPath: anchor, isDirectory: true)] {
                    let rect = table.rect(ofRow: row)
                    container?.scrollToPosition(rect.minY + top)
                } else if changedLocation {
                    container?.scrollToPosition(top)
                } else {
                    container?.clampScrollPositionIfNeeded()
                }
            }
            let selected = rows.selectedRows(pane.selection)
            if table.selectedRowIndexes != selected {
                table.selectRowIndexes(selected, byExtendingSelection: false)
                if selected.count == 1, let row = selected.first {
                    table.scrollRowToVisible(row)
                }
            }
            let key = pane.tab.sort.rawValue
            if table.sortDescriptors.first?.key != key || table.sortDescriptors.first?.ascending != pane.tab.ascending { table.sortDescriptors = [NSSortDescriptor(key: key, ascending: pane.tab.ascending)] }
            syncing = false
            syncEditor(table)
        }
        func item(at row: Int) -> FileItem? { (0..<rows.count).contains(row) ? rows[row].item : nil }
        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
        func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { (0..<rows.count).contains(row) && rows[row].item == nil }
        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { item(at: row) != nil }
        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { item(at: row) == nil ? 27 : (overrides == nil ? FinderMetrics.fileRowHeight : max(24, iconSize + 8)) }
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard (0..<rows.count).contains(row) else { return nil }
            if case .group(let id, let title, let count) = rows[row] {
                let identifier = NSUserInterfaceItemIdentifier("group")
                let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? FileGroupCell) ?? FileGroupCell()
                cell.configure(title: title, count: count, collapsed: collapsed.contains(id)) { [weak self] in guard let self else { return }; if overrides == nil { app.focus(pane) }; pane.toggleGroup(id) }
                return cell
            }
            guard let column = tableColumn, let file = item(at: row) else { return nil }
            let key = column.identifier.rawValue
            let cell = (tableView.makeView(withIdentifier: column.identifier, owner: self) as? FileListCell) ?? FileListCell(identifier: column.identifier, icon: key == "name")
            let text: String
            switch key { case "modified": text = Self.date.string(from: file.modified); case "size": text = file.sizeText; case "kind": text = file.kind; case "location": text = file.url.deletingLastPathComponent().path; default: text = file.name }
            cell.textField?.isHidden = key == "name" && editingURL == file.url
            cell.configureLabel(text, font: .systemFont(ofSize: key == "name" ? fontSize : max(10, fontSize - 1)))
            if key == "name" { cell.applyColors(app.colors(for:file)) } else { cell.normalColor = .secondaryLabelColor }
            cell.representedURL = file.url
            if key == "name" {
                cell.configureIconSize(iconSize, inset: overrides == nil ? 13 : 5)
                cell.configureFolder(file.isFolder && !file.isRemote ? file.url : nil)
                if file.isRemote {
                    let type: UTType = file.isFolder ? .folder : (UTType(filenameExtension: file.url.pathExtension) ?? .data)
                    cell.imageView?.image = IconCache.cached(file.url) ?? NSWorkspace.shared.icon(for: type)
                } else {
                    cell.imageView?.image = IconCache.cached(file.url) ?? NSImage(systemSymbolName: file.isFolder ? "folder.fill" : "doc", accessibilityDescription: nil)
                    if !file.isFolder, IconCache.cached(file.url) == nil { let generation = IconChanges.shared.generation; Task { [weak cell] in let image = await IconCache.load(file.url); if cell?.representedURL == file.url, IconChanges.shared.generation == generation { cell?.imageView?.image = image } } }
                }
            }
            cell.alphaValue = file.isHidden ? 0.5 : 1
            return cell
        }
        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let identifier = NSUserInterfaceItemIdentifier("row")
            let view = (tableView.makeView(withIdentifier: identifier, owner: self) as? FileTableRowView) ?? {
                let created = FileTableRowView()
                created.identifier = identifier
                return created
            }()
            view.backgroundColor = .textBackgroundColor
            return view
        }
        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !syncing, let table else { return }
            if overrides == nil { app.focus(pane) }; let selected = Set(table.selectedRowIndexes.compactMap { item(at: $0)?.url })
            if selected != pane.selection { pane.selection = selected }
        }
        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !syncing, let descriptor = tableView.sortDescriptors.first, let mode = SortMode(rawValue: descriptor.key ?? "") else { return }
            if overrides == nil, app.preferences.customSortEnabled == true { app.preferences.customSortEnabled = false }
            pane.tab.sort = mode; pane.tab.ascending = descriptor.ascending
        }
        @objc func openSelection() {
            guard let table, let item = item(at: table.clickedRow) else { return }; if let overrides { overrides.open(item) } else { app.open(item, pane: pane) }
        }
        func scrolled() {
            guard !syncing, !pane.transitioning, let table, let scroll, table.numberOfRows > 0 else { return }
            if (scroll.superview as? FileListContainer)?.hasPendingScroll == true { return }
            let visibleTopY = scroll.contentView.bounds.minY + scroll.contentInsets.top
            if visibleTopY <= 1 {
                scrollWork?.cancel()
                if pane.tab.scrollAnchor != nil {
                    let tab = pane.state.activeTab, pathAtScroll = pane.tab.path
                    let work = DispatchWorkItem { [weak self] in
                        guard let self, pane.state.activeTab == tab, pane.tab.path == pathAtScroll, pane.tab.scrollAnchor != nil else { return }
                        pane.tab.scrollAnchor = nil
                        pane.rememberLocation()
                    }
                    scrollWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
                }
                return
            }
            let row = table.row(at: CGPoint(x: 1, y: visibleTopY + 1))
            var index = max(0, row)
            while index < rows.count && item(at: index) == nil { index += 1 }
            guard let file = item(at: index) else { return }; let path = file.url.path
            scrollWork?.cancel(); let tab = pane.state.activeTab, pathAtScroll = pane.tab.path
            let work = DispatchWorkItem { [weak self] in guard let self, pane.state.activeTab == tab, pane.tab.path == pathAtScroll, pane.tab.scrollAnchor != path else { return }; pane.tab.scrollAnchor = path; pane.rememberLocation() }
            scrollWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        }
        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
            app.windowCoordinator?.floatingShelf.beginDrag(from: app)
        }
        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            app.windowCoordinator?.floatingShelf.endDrag()
        }
        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard let file = item(at: row) else { return nil }
            if let first = rows.firstSelectedDuplicate(file.url, in: tableView.selectedRowIndexes), first != row { return nil }
            if file.isRemote, let loc = pane.remoteLocation {
                let selectedRows = tableView.selectedRowIndexes
                let primaryRow = selectedRows.contains(row) ? selectedRows.first : row
                if row == primaryRow {
                    let selectedFiles = pane.selection.contains(file.url) ? pane.selected : [file]
                    return app.hub.remoteDrag.pasteboardItem(RemoteSelection(remote: loc.remote, path: loc.path, files: selectedFiles.map(\.remoteItem)))
                }
                let marker = NSPasteboardItem()
                marker.setString(file.name, forType: NSPasteboard.PasteboardType("com.levyqian.Findx.remote-row"))
                return marker
            }
            return file.url as NSURL
        }
        func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
            guard overrides == nil else { return [] }
            let hasFiles = info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            let hasRemote = app.hub.remoteDrag.canRead(from: info.draggingPasteboard)
            guard hasFiles || hasRemote else { return [] }
            if item(at: row)?.isFolder != true || dropOperation != .on { tableView.setDropRow(-1, dropOperation: .on) }
            return NSEvent.modifierFlags.contains(.command) ? .move : .copy
        }
        func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
            guard overrides == nil else { return false }
            let file = item(at: row)
            let destination = file?.isFolder == true && dropOperation == .on ? file!.url : pane.url
            let move = NSEvent.modifierFlags.contains(.command)
            if let remoteSelection = app.hub.remoteDrag.take(from: info.draggingPasteboard) {
                if let remoteDest = destination.remoteLocation {
                    app.dropRemote(remoteSelection, to: remoteDest, move: move)
                } else {
                    app.downloadRemote(remoteSelection, to: destination, move: move)
                }
                return true
            }
            guard let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return false }
            app.dropFiles(urls, to: destination, modifiers: NSEvent.modifierFlags); return true
        }
        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems(); guard let table else { return }
            if overrides == nil, menu !== table.menu || item(at: table.clickedRow) == nil {
                app.focus(pane)
                table.deselectAll(nil)
                if !pane.selection.isEmpty { pane.selection = [] }
                FolderMenu(app: app, pane: pane, folder: pane.url).populate(menu)
                return
            }
            if item(at: table.clickedRow) != nil, !table.selectedRowIndexes.contains(table.clickedRow) { table.selectRowIndexes(IndexSet(integer: table.clickedRow), byExtendingSelection: false) }
            if let overrides { overrides.menu(pane.selected,menu); return }
            if pane.isRemote, let loc = pane.remoteLocation {
                app.focus(pane)
                let selected = pane.selected
                if selected.isEmpty {
                    add("粘贴", to: menu) { self.app.focus(self.pane); self.app.paste() }
                    add("新建文件夹…", to: menu) { self.app.focus(self.pane); self.app.create(directory: true) }
                    add("刷新", to: menu) { self.pane.reload() }
                    return
                }
                let urls = selected.map(\.url)
                add("打开", to: menu) { selected.forEach { self.app.open($0, pane: self.pane) } }
                if app.panes.count > 1 {
                    add("复制到另一窗格", to: menu) { self.app.opposite(move: false) }
                    add("移动到另一窗格", to: menu) { self.app.opposite(move: true) }
                }
                let selection = RemoteSelection(remote: loc.remote, path: loc.path, files: selected.map(\.remoteItem))
                add("下载到…", to: menu) { self.app.chooseFolder { self.app.downloadRemote(selection, to: $0) } }
                menu.addItem(.separator())
                add("复制", to: menu) { self.app.copy() }
                add("剪切", to: menu) { self.app.copy(move: true) }
                if selected.count == 1 { add("重命名…", to: menu) { self.app.renameRemoteSelection(self.pane) } }
                add("复制远程路径", to: menu) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(selected.map { RemoteEngine.endpoint(loc.remote, RemoteEngine.child(loc.path, $0.name)) }.joined(separator: "\n"), forType: .string)
                }
                menu.addItem(.separator())
                add("删除远程项目…", to: menu) { self.app.trash(urls) }
                return
            }
            let urls = pane.selected.map(\.url); guard !urls.isEmpty else { add("粘贴", to: menu) { self.app.focus(self.pane); self.app.paste() }; add("新建文件夹…", to: menu) { self.app.focus(self.pane); self.app.create(directory: true) }; return }
            app.focus(pane)
            populate(CommandLayout.resolvedContextTree(in: app.session), into: menu, urls: urls)
        }
        func populate(_ nodes: [ContextMenuNode], into targetMenu: NSMenu, urls: [URL]) {
            for node in nodes {
                switch node.kind {
                case .divider:
                    if !targetMenu.items.isEmpty && targetMenu.items.last?.isSeparatorItem != true {
                        targetMenu.addItem(.separator())
                    }
                case .submenu:
                    let child = NSMenu()
                    populate(node.children ?? [], into: child, urls: urls)
                    if !child.items.isEmpty {
                        submenu(node.title ?? "子菜单", menu: child, to: targetMenu)
                    }
                case .action:
                    guard let commandID = node.commandID else { continue }
                    addCommand(commandID, to: targetMenu, urls: urls)
                }
            }
            while targetMenu.items.last?.isSeparatorItem == true {
                targetMenu.removeItem(at: targetMenu.items.count - 1)
            }
        }
        func addCommand(_ id: String, to menu: NSMenu, urls: [URL]) {
            switch id {
            case "open":
                add("打开", to: menu) { self.pane.selected.forEach { self.app.open($0, pane: self.pane) } }
                if urls.count == 1, let folder = pane.selected.first, folder.isFolder {
                    add("在新标签页中打开", to: menu) { self.pane.newTab(folder.url) }
                } else if urls.count == 1, let url = urls.first {
                    let apps = NSMenu()
                    for target in NSWorkspace.shared.urlsForApplications(toOpen: url) {
                        add(target.deletingPathExtension().lastPathComponent, to: apps) { self.app.openItem(url, with: target) }
                    }
                    if !apps.items.isEmpty { apps.addItem(.separator()) }
                    add("其他…", to: apps) { self.app.openItem(url, with: nil) }
                    submenu("打开方式", menu: apps, to: menu)
                }
                add("在访达中显示", to: menu) { NSWorkspace.shared.activateFileViewerSelecting(urls) }
                add("显示简介", to: menu) { self.app.showItemInfo(urls) }
            case "quicklook": add("快速查看", to: menu) { PreviewController.shared.show(urls) }
            case "copy": add("制作副本", to: menu) { self.app.duplicateItems(urls) }; add("复制", to: menu) { self.app.copy() }; add("复制到另一窗格", to: menu) { self.app.opposite(move: false) }; add("复制到…", to: menu) { self.app.chooseFolder { self.app.transfer(urls, to: $0, move: false) } }; add("复制路径", to: menu) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string) }
            case "move": add("剪切", to: menu) { self.app.copy(move: true) }; add("移动到…", to: menu) { self.app.chooseFolder { self.app.transfer(urls, to: $0, move: true) } }
            case "rename": add(urls.count == 1 ? "重命名" : "批量重命名…", to: menu) {
                if urls.count == 1 && self.overrides == nil { self.app.focus(self.pane); self.app.beginInlineRename() }
                else { self.app.sheet = .rename }
            }
            case "stash": add("添加到暂存架", to: menu) { self.app.stash(urls) }
            case "archive": add("压缩／浏览归档…", to: menu) { self.app.sheet = .archive }
            case "hash": add("计算哈希值", to: menu) { self.app.hashes() }
            case "tag":
                let tags = NSMenu(); for color in ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray"] { add(color, to: tags) { self.app.setTag(color) } }; add("移除标签", to: tags) { self.app.setTag(nil) }; submenu("访达标签", menu: tags, to: menu)
            case "link": add("创建符号链接", to: menu) { self.app.link() }; add("制作替身", to: menu) { self.app.createAliases() }
            case "trash": add("移到废纸篓", to: menu) { self.app.trash(urls) }
            case "editText":
                if urls.count == 1, let url = urls.first, TextFileEngine.canEdit(url) { add("编辑文本／Markdown…", to: menu) { self.app.editText(url) } }
            case "media":
                let mediaActions = MediaAction.allCases.filter { $0.accepts(urls) }
                if !mediaActions.isEmpty {
                    let sub = NSMenu()
                    for action in mediaActions { add(action.title + "…", to: sub) { self.app.presentMedia(action, urls: urls) } }
                    submenu("图像与 PDF", menu: sub, to: menu)
                }
            case "fileIcon":
                let icons = NSMenu(); add("设置文件图标…", to: icons) { self.app.chooseFileIcon(urls) }; add("还原默认图标", to: icons) { self.app.changeFileIcon(urls, source: nil) }; submenu("文件图标", menu: icons, to: menu)
            case "quickLaunch":
                let launch = NSMenu(); add("在终端打开", to: launch) { self.app.launch(terminal: true) }; add("在编辑器打开", to: launch) { self.app.launch(terminal: false) }
                for action in app.session.quickActions { add(action.name, to: launch) { self.app.run(action) } }; submenu("快捷启动", menu: launch, to: menu)
            case "share":
                let picker = NSSharingServicePicker(items: urls); menu.addItem(picker.standardShareMenuItem)
            case "icloudDownload":
                if let url = urls.first, url.path.contains("/Library/Mobile Documents/") {
                    add("iCloud 立即下载", to: menu) { Task { do { try await Task.detached { try FileManager.default.startDownloadingUbiquitousItem(at: url) }.value } catch { self.app.notice = error.localizedDescription } } }
                }
            default:
                if let command = app.session.quickActions.first(where: { "action:" + $0.id.uuidString == id }) {
                    add(command.name, to: menu) { self.app.run(command) }
                }
            }
        }
        func add(_ title: String, to menu: NSMenu, action: @escaping () -> Void) { menu.addItem(FileMenuItem(title: title, callback: action)) }
        func submenu(_ title: String, menu child: NSMenu, to menu: NSMenu) { let item = NSMenuItem(title: title, action: nil, keyEquivalent: ""); item.submenu = child; menu.addItem(item) }
    }
}
/// Hosts the file table plus a fixed blank strip above it; dragging in that strip starts a marquee selection.
final class FileListContainer: NSView {
    let scroll: FileListScrollView
    private var header: NSHostingView<AnyView>?
    private var headerPath: String?
    private var pendingScrollY: CGFloat?
    var hasPendingScroll: Bool { pendingScrollY != nil }

    func scrollToPosition(_ y: CGFloat) {
        if scroll.bounds.height <= 1 {
            pendingScrollY = y
            return
        }
        pendingScrollY = nil
        applyClampedScroll(y)
    }

    func clampScrollPositionIfNeeded() {
        guard scroll.bounds.height > 1 else { return }
        let current = scroll.contentView.bounds.minY
        let clamped = clampedScrollY(current)
        if abs(clamped - current) > 0.5 {
            applyClampedScroll(clamped)
        }
    }

    private func clampedScrollY(_ requested: CGFloat) -> CGFloat {
        let minY = -scroll.contentInsets.top
        let documentHeight: CGFloat
        if let table = scroll.documentView as? NSTableView {
            documentHeight = table.numberOfRows > 0 ? table.rect(ofRow: table.numberOfRows - 1).maxY : 0
        } else {
            documentHeight = scroll.documentView?.frame.height ?? 0
        }
        let visibleHeight = scroll.contentView.bounds.height
        let maxY = max(minY, documentHeight - visibleHeight + scroll.contentInsets.bottom)
        return min(max(requested, minY), maxY)
    }

    private func applyClampedScroll(_ requested: CGFloat) {
        let y = clampedScrollY(requested)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func configureHeader(_ content: AnyView?, clearance: CGFloat, path: String) {
        if let content {
            if header == nil {
                let host = NSHostingView(rootView: content)
                host.sizingOptions = []
                addSubview(host)
                header = host
            } else if headerPath != path { header?.rootView = content }
            headerPath = path
            positionHeader()
        } else {
            header?.removeFromSuperview()
            header = nil
            headerPath = nil
        }
        let inset = clearance + (content == nil ? 0 : 29)
        guard scroll.contentInsets.top != inset else { return }
        let atTop = scroll.contentView.bounds.minY <= -scroll.contentInsets.top + 0.5
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: inset, left: 0, bottom: 0, right: 0)
        if atTop { scrollToPosition(-inset) }
        else { clampScrollPositionIfNeeded() }
    }
    var topInset: CGFloat { didSet { if oldValue != topInset { needsLayout = true } } }
    init(scroll: FileListScrollView, topInset: CGFloat) {
        self.scroll = scroll; self.topInset = topInset
        super.init(frame: .zero)
        addSubview(scroll)
        NotificationCenter.default.addObserver(self, selector: #selector(positionHeader),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }
    @objc private func positionHeader() {
        guard let header else { return }
        let y = scroll.frame.minY - scroll.contentView.bounds.minY - 29
        header.frame = NSRect(x: 0, y: y, width: scroll.contentView.bounds.width, height: 29)
        header.isHidden = y <= -29
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        let nextFrame = NSRect(x: 0, y: topInset, width: bounds.width, height: max(0, bounds.height - topInset))
        let resizedFromEmpty = scroll.frame.height <= 1 && nextFrame.height > 1
        scroll.frame = nextFrame
        if let target = pendingScrollY, scroll.bounds.height > 1 {
            pendingScrollY = nil
            applyClampedScroll(target)
        } else if resizedFromEmpty {
            applyClampedScroll(-scroll.contentInsets.top)
        } else {
            clampScrollPositionIfNeeded()
        }
        positionHeader()
    }
    override func mouseDown(with event: NSEvent) {
        guard let table = scroll.documentView as? FileTableView, convert(event.locationInWindow, from: nil).y < topInset else { super.mouseDown(with: event); return }
        table.focusHandler?()
        if event.clickCount == 1, !event.modifierFlags.contains(.control) {
            table.beginMarqueeIfDragged(event, fallback: { table.deselectAll(nil) })
        }
    }
}
final class FileTableRowView: NSTableRowView {
    private var editingName: Bool {
        guard isSelected, window?.isKeyWindow == true, let table = superview as? FileTableView,
              let row = table.inlineEditingRow else { return false }
        return table.row(for: self) == row
    }
    override var isEmphasized: Bool {
        get {
            if editingName || super.isEmphasized { return true }
            guard isSelected, let window, window.isKeyWindow,
                  let table = superview as? NSTableView,
                  let responder = window.firstResponder as? NSView,
                  responder.isDescendant(of: table) else { return false }
            return true
        }
        set {
            super.isEmphasized = newValue
            needsDisplay = true
        }
    }
    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        if editingName {
            NSColor(srgbRed: 0, green: 101.0 / 255, blue: 226.0 / 255, alpha: 1).setFill()
            bounds.fill()
            return
        }
        let color: NSColor = isEmphasized ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor
        color.setFill()
        bounds.fill()
    }
}
final class FileTableView: NSTableView {
    var inlineEditingRow: Int? {
        didSet {
            if let oldValue { rowView(atRow: oldValue, makeIfNecessary: false)?.needsDisplay = true }
            if let inlineEditingRow { rowView(atRow: inlineEditingRow, makeIfNecessary: false)?.needsDisplay = true }
        }
    }
    var focusHandler: (() -> Void)?
    /// Blank leading strip of each row (before the icon) where a drag selects instead of dragging files.
    var marqueeInset: CGFloat = 13
    override func mouseDown(with event: NSEvent) {
        focusHandler?()
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        if event.clickCount == 1, !event.modifierFlags.contains(.control), row >= 0, numberOfColumns > 0,
           delegate?.tableView?(self, shouldSelectRow: row) ?? true,
           point.x < frameOfCell(atColumn: 0, row: row).minX + marqueeInset {
            beginMarqueeIfDragged(event, fallback: { super.mouseDown(with: event) })
            return
        }
        super.mouseDown(with: event)
    }
    /// Peeks at the following events: a plain click falls back to normal behaviour, a real drag runs a marquee selection.
    func beginMarqueeIfDragged(_ event: NSEvent, fallback: () -> Void) {
        guard let window else { fallback(); return }
        let origin = event.locationInWindow
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: false) {
            if next.type == .leftMouseUp { fallback(); return }
            if hypot(next.locationInWindow.x - origin.x, next.locationInWindow.y - origin.y) >= 3 { break }
            _ = window.nextEvent(matching: .leftMouseDragged, until: .distantFuture, inMode: .eventTracking, dequeue: true)
        }
        trackMarquee(from: event)
    }
    private func trackMarquee(from event: NSEvent) {
        guard allowsMultipleSelection, let window else { return }
        window.makeFirstResponder(self)
        let flags = event.modifierFlags
        let toggle = flags.contains(.command)
        let base = toggle || flags.contains(.shift) ? selectedRowIndexes : IndexSet()
        var start = convert(event.locationInWindow, from: nil)
        start.y = max(start.y, visibleRect.minY)
        let overlay = MarqueeOverlay()
        addSubview(overlay, positioned: .above, relativeTo: nil)
        NSEvent.startPeriodicEvents(afterDelay: 0.1, withPeriod: 0.05)
        defer { NSEvent.stopPeriodicEvents(); overlay.removeFromSuperview() }
        var last = event
        func apply() {
            let current = convert(last.locationInWindow, from: nil)
            let rect = NSRect(x: min(start.x, current.x), y: min(start.y, current.y), width: abs(current.x - start.x), height: abs(current.y - start.y))
            overlay.frame = rect.intersection(bounds)
            var hit = IndexSet()
            let range = rows(in: rect)
            if range.length > 0 {
                for row in range.location..<(range.location + range.length) where delegate?.tableView?(self, shouldSelectRow: row) ?? true { hit.insert(row) }
            }
            let next = toggle ? base.symmetricDifference(hit) : base.union(hit)
            if next != selectedRowIndexes { selectRowIndexes(next, byExtendingSelection: false) }
        }
        apply()
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            if next.type == .leftMouseUp { break }
            if next.type == .leftMouseDragged { last = next }
            autoscroll(with: last)
            apply()
        }
    }
    override func drawBackground(inClipRect clipRect: NSRect) { NSColor.textBackgroundColor.setFill(); clipRect.fill() }
}
final class MarqueeOverlay: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.15).cgColor
        layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.7).cgColor
        layer?.borderWidth = 1
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
final class FileListScrollView: NSScrollView {
    private var previousWidth: CGFloat = -1
    private var preferredWidths: [NSUserInterfaceItemIdentifier: CGFloat] = [:]
    private var adjustingColumns = false
    private var columnObserver: NSObjectProtocol?
    deinit { if let columnObserver { NotificationCenter.default.removeObserver(columnObserver) } }

    override func layout() {
        super.layout()
        fitColumnsIfNeeded()
    }

    func invalidateColumnFit() {
        previousWidth = -1
        needsLayout = true
    }

    func fitColumnsIfNeeded() {
        let width = contentSize.width
        guard width > 0, abs(width - previousWidth) > 0.5, let table = documentView as? NSTableView, let name = table.tableColumns.first else { return }
        if table.numberOfColumns > 1, columnObserver == nil {
            for column in table.tableColumns { preferredWidths[column.identifier] = column.width }
            columnObserver = NotificationCenter.default.addObserver(forName: NSTableView.columnDidResizeNotification, object: table, queue: .main) { [weak self, weak table] notification in
                MainActor.assumeIsolated {
                    guard let self, let table, !self.adjustingColumns, let column = notification.userInfo?["NSTableColumn"] as? NSTableColumn, column !== table.tableColumns.first else { return }
                    self.preferredWidths[column.identifier] = column.width
                    self.previousWidth = -1
                    self.needsLayout = true
                }
            }
        }
        previousWidth = width
        adjustingColumns = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer {
            CATransaction.commit()
            adjustingColumns = false
        }
        let spacing = table.intercellSpacing.width * CGFloat(table.numberOfColumns)
        // Single-column panes track the moving divider without rebuilding rows.
        if table.numberOfColumns == 1 {
            let target = max(name.minWidth, width - spacing)
            if abs(name.width - target) > 0.25 { name.width = target }
            let extent = max(width, name.width + spacing)
            if abs(table.frame.width - extent) > 0.5 {
                table.setFrameSize(NSSize(width: extent, height: table.frame.height))
            }
            return
        }
        let others = Array(table.tableColumns.dropFirst())
        let available = max(0, width - spacing - name.minWidth)
        let preferred = others.map { max($0.minWidth, preferredWidths[$0.identifier] ?? $0.width) }
        let minimum = others.reduce(CGFloat.zero) { $0 + $1.minWidth }
        let flexibility = zip(others, preferred).reduce(CGFloat.zero) { $0 + $1.1 - $1.0.minWidth }
        let fraction = flexibility > 0 ? min(1, max(0, (available - minimum) / flexibility)) : 0
        for (column, target) in zip(others, preferred) {
            let targetWidth = column.minWidth + (target - column.minWidth) * fraction
            if abs(column.width - targetWidth) > 0.25 { column.width = targetWidth }
        }
        let otherWidths = others.reduce(CGFloat.zero) { $0 + $1.width }
        let nameWidth = max(name.minWidth, width - otherWidths - spacing)
        if abs(name.width - nameWidth) > 0.25 { name.width = nameWidth }
        let desiredTableWidth = max(width, name.width + otherWidths + spacing)
        if abs(table.frame.width - desiredTableWidth) > 0.5 {
            table.setFrameSize(NSSize(width: desiredTableWidth, height: table.frame.height))
        }
        if table.frame.width <= width + 0.5, contentView.bounds.minX != 0 { contentView.scroll(to: CGPoint(x: 0, y: contentView.bounds.minY)); reflectScrolledClipView(contentView) }
    }
}
final class QuietHeaderCell: NSTableHeaderCell {
    var leadingOffset: CGFloat = 0
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        NSColor.controlBackgroundColor.setFill(); cellFrame.fill()
        var title = cellFrame.insetBy(dx: 4, dy: 0)
        title.origin.x += leadingOffset
        title.size.width = max(0, title.width - leadingOffset)
        drawInterior(withFrame: title, in: controlView)
    }
}
final class FileGroupCell: NSTableCellView {
    private let toggle = NSButton()
    private var callback: (() -> Void)?
    init() {
        super.init(frame: .zero); identifier = NSUserInterfaceItemIdentifier("group")
        toggle.isBordered = false; toggle.alignment = .left; toggle.font = .systemFont(ofSize: 11, weight: .medium)
        toggle.contentTintColor = .secondaryLabelColor; toggle.target = self; toggle.action = #selector(activate)
        toggle.translatesAutoresizingMaskIntoConstraints = false; addSubview(toggle)
        NSLayoutConstraint.activate([toggle.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6), toggle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6), toggle.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
    func configure(title: String, count: Int, collapsed: Bool, action: @escaping () -> Void) {
        toggle.title = title + "  ·  " + String(count)
        toggle.image = NSImage(systemSymbolName: collapsed ? "chevron.right" : "chevron.down", accessibilityDescription: nil)
        toggle.imagePosition = .imageLeading; toggle.setAccessibilityLabel((collapsed ? "展开 " : "收起 ") + title + "，\(count) 个项目")
        callback = action
    }
    @objc private func activate() { callback?() }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
final class FileListCell: NSTableCellView {
    private var tagTask: Task<Void,Never>?
    private var folderURL: URL?
    func configureFolder(_ url: URL?) {
        folderURL = url
        refreshTags()
    }
    @objc private func refreshTags() {
        tagTask?.cancel()
        guard let url = folderURL, url.isFileURL else { return }
        tagTask = Task { [weak self] in
            let image = await IconCache.load(url, isFolder: true)
            guard !Task.isCancelled else { return }
            let tag = await FinderTag.read(url).first
            guard !Task.isCancelled, let self, self.representedURL == url else { return }
            self.imageView?.image = tag?.folderIcon(image, size: self.iconSize) ?? image
        }
    }
    private var tintTask: Task<Void,Never>?
    override func prepareForReuse() {
        tintTask?.cancel()
        tagTask?.cancel()
        representedURL = nil
        folderURL = nil
        super.prepareForReuse()
    }
    func applyColors(_ request:FileColors) {
        tintTask?.cancel()
        normalColor = request.name().map { NSColor(Palette.color($0)) } ?? .labelColor
        guard request.needsMedia else { return }
        tintTask = Task { [weak self] in
            let facts = await MediaFactsCache.shared.facts(request.item)
            guard !Task.isCancelled else { return }
            self?.normalColor = request.name(facts).map { NSColor(Palette.color($0)) } ?? .labelColor
        }
    }
    private let hasIcon: Bool
    private var iconSize: CGFloat = FinderMetrics.columnIcon
    private var labelWidth: CGFloat = 0
    func configureLabel(_ text: String, font: NSFont) {
        guard let label = textField else { return }
        label.stringValue = text
        label.font = font
        // Leave fitting labels untouched when a panel changes the width of every row.
        // A truncating NSTextField can report a compressed intrinsic size.
        // Measure the unwrapped string and leave room for the cell's text insets.
        labelWidth = max(128, ceil((text as NSString).size(withAttributes: [.font: font]).width) + 16)
        needsLayout = true
    }
    private var cachedFont: NSFont?
    private var cachedLineHeight: CGFloat = 16
    private var iconInset: CGFloat = 5
    func configureIconSize(_ value: CGFloat, inset: CGFloat = 5) {
        guard iconSize != value || iconInset != inset else { return }
        iconInset = inset
        iconSize = value
        needsLayout = true
    }
    var representedURL: URL?
    var normalColor: NSColor = .labelColor { didSet { updateColor() } }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { updateColor() } }
    private func updateColor() { textField?.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : normalColor }
    init(identifier: NSUserInterfaceItemIdentifier, icon: Bool) {
        self.hasIcon = icon
        super.init(frame: .zero); self.identifier = identifier
        let label = NSTextField(labelWithString: ""); label.lineBreakMode = .byTruncatingMiddle; addSubview(label); textField = label
        if icon {
            NotificationCenter.default.addObserver(self, selector: #selector(refreshTags), name: NSApplication.didBecomeActiveNotification, object: nil)
            let image = NSImageView(); image.imageScaling = .scaleProportionallyUpOrDown; addSubview(image); imageView = image
        }
    }
    override func layout() {
        super.layout()
        let h = bounds.height
        var x: CGFloat = 4
        if hasIcon, let image = imageView {
            image.frame = CGRect(x: iconInset, y: floor((h - iconSize) * 0.5), width: iconSize, height: iconSize)
            x = image.frame.maxX + 5
        }
        if let label = textField {
            if label.font != cachedFont {
                cachedFont = label.font
                cachedLineHeight = ceil((label.font?.ascender ?? 11) - (label.font?.descender ?? -3) + (label.font?.leading ?? 0))
            }
            let lh = min(h, cachedLineHeight)
            let width = min(labelWidth, max(0, bounds.width - x - 4))
            let rect = CGRect(x: x, y: floor((h - lh) * 0.5), width: width, height: lh)
            if label.frame != rect { label.frame = rect }
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
final class FileMenuItem: NSMenuItem {
    let callback: () -> Void
    init(title: String, callback: @escaping () -> Void) { self.callback = callback; super.init(title: title, action: #selector(invoke), keyEquivalent: ""); target = self }
    @objc func invoke() { callback() }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
