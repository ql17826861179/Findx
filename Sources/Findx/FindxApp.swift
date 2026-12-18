import AppKit
import SwiftUI
import QuickLookUI

@main struct FindxApp: App {
    @NSApplicationDelegateAdaptor(FindxDelegate.self) var delegate
    @StateObject private var windows = WorkspaceWindows()
    var body: some Scene {
        let _ = { delegate.windows = windows }()
        WindowGroup("Findx", id: "workspace", for: UUID.self) { $id in
            WorkspaceWindowRoot(id: id, coordinator: windows)
                .onAppear { delegate.windows = windows; NSApp.setActivationPolicy(.regular); NSApp.activate(ignoringOtherApps: true) }
        } defaultValue: { windows.defaultWindowID() }
        .defaultSize(width: 1380, height: 850)
        .windowStyle(.hiddenTitleBar)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.presented)
        .commands { WorkspaceCommands(windows: windows) }
    }
}
@MainActor final class FindxDelegate: NSObject, NSApplicationDelegate {
    weak var windows: WorkspaceWindows? { didSet {
        FindxScriptBridge.coordinator = windows
        if windows != nil, !pendingURLs.isEmpty { let urls = pendingURLs; pendingURLs = []; application(NSApp, open: urls) }
    } }
    private var pendingURLs: [URL] = []
    var keyMonitor: Any?
    private var terminationPending = false
    // WorkspaceWindows owns restoration, including the zero-visible-window case.
    func applicationShouldRestoreSecureApplicationState(_ app: NSApplication) -> Bool { false }
    func applicationShouldSaveSecureApplicationState(_ app: NSApplication) -> Bool { false }
    func applicationWillFinishLaunching(_ notification: Notification) { NSApp.setActivationPolicy(.regular) }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        DispatchQueue.main.async { [weak self] in self?.windows?.reopen() }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let previewWindowActive = (NSApp.keyWindow is QLPreviewPanel) || (PreviewController.shared.panel != nil && NSApp.keyWindow === PreviewController.shared.panel)
            if previewWindowActive {
                let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if modifiers.isEmpty && (event.keyCode == 49 || event.keyCode == 53) {
                    if !event.isARepeat {
                        if NSApp.keyWindow is QLPreviewPanel { _ = SpacePreview.shared.dismissIfVisible() }
                        else { PreviewController.shared.close() }
                    }
                    return nil
                }
                let arrowModifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
                if arrowModifiers.isEmpty && (event.keyCode == 123 || event.keyCode == 124 || event.keyCode == 125 || event.keyCode == 126) {
                    let delta = (event.keyCode == 126 || event.keyCode == 123) ? -1 : 1
                    if let self, let searchPanel = self.windows?.hub.searchPanel, SpacePreview.shared.owner === searchPanel.window {
                        searchPanel.model.pane.stepSelection(delta)
                        searchPanel.sourceApp?.updatePreviewIfVisible(searchPanel.model.pane.selected, window: searchPanel.window)
                        return nil
                    }
                    if let self, let model = self.windows?.model(for: SpacePreview.shared.owner) ?? self.windows?.activeModel {
                        model.activePane.stepSelection(delta)
                        return nil
                    }
                }
            }
            if let self, let panel = self.windows?.hub.searchPanel, NSApp.keyWindow === panel.window, NSApp.modalWindow == nil, !(panel.window.firstResponder is NSTextView) {
                let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if modifiers.isEmpty, event.keyCode == 49 {
                    if !event.isARepeat { panel.sourceApp?.previewSelection(panel.model.pane.selected) }
                    return nil
                }
                if modifiers.isEmpty, event.keyCode == 36, let app = panel.sourceApp {
                    let urls = panel.model.pane.selected.map(\.url)
                    if !event.isARepeat, !urls.isEmpty, app.sheet == nil {
                        panel.completeAction()
                        app.shelfRenameInputs = urls
                        app.sheet = .shelfRename
                    }
                    return nil
                }
            }
            guard let self, let model = self.windows?.model(for: NSApp.keyWindow), NSApp.modalWindow == nil, !(NSApp.keyWindow?.firstResponder is NSText), model.sheet == nil, model.editorDocument == nil else { return event }
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let arrowModifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if arrowModifiers.isEmpty && (SpacePreview.shared.isVisible || PreviewController.shared.isVisible) {
                if event.keyCode == 123 || event.keyCode == 124 {
                    model.activePane.stepSelection(event.keyCode == 123 ? -1 : 1)
                    return nil
                }
                if (event.keyCode == 125 || event.keyCode == 126) && !(NSApp.keyWindow?.firstResponder is NSTableView) {
                    model.activePane.stepSelection(event.keyCode == 126 ? -1 : 1)
                    return nil
                }
            }
            if arrowModifiers.isEmpty && (event.keyCode == 123 || event.keyCode == 124),
               model.preferences.arrowKeyNavigation != false {
                if !event.isARepeat {
                    model.activePane.handleHorizontalArrowKey(forward: event.keyCode == 124)
                }
                return nil
            }
            if event.keyCode == 49 && modifiers.isEmpty {
                if !event.isARepeat { model.previewSelection(model.activePane.selected) }
                return nil
            }
            if (event.keyCode == 36 || event.keyCode == 76) && arrowModifiers.isEmpty {
                if !event.isARepeat { model.beginInlineRename() }
                return nil
            }
            if event.keyCode == 48 && (modifiers.isEmpty || modifiers == .shift) { model.cyclePane(reverse: modifiers == .shift); return nil }
            return event
        }
    }
    @objc func findxFiles(_ board: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let windows else { error.pointee = "Findx 正在启动，请稍后重试。"; return }
        do {
            try Self.performService(board, action:userData, app:windows.activeModel)
            windows.reopen()
            NSApp.activate()
        } catch let failure { error.pointee = failure.localizedDescription as NSString }
    }
    static func performService(_ board: NSPasteboard, action:String?, app:AppModel) throws {
        let files = FileDropIntent.urls(board)
        guard !files.isEmpty else { throw FindxError.message("请选择本地文件。") }
        switch action {
        case "open":
            if files.count == 1, FileItem(files[0]).isFolder { app.activePane.navigate(files[0]) }
            else { app.openPaths(files, in: app.activePane) }
        case "stash": app.stash(files)
        case "hash":
            guard app.sheet == nil, app.editorDocument == nil else { throw FindxError.message("请先关闭 Findx 当前面板。") }
            app.hashes(files)
        case "rename":
            guard app.sheet == nil, app.editorDocument == nil else { throw FindxError.message("请先关闭 Findx 当前面板。") }
            app.shelfRenameInputs = files
            app.sheet = .shelfRename
        case "archive":
            guard app.sheet == nil, app.editorDocument == nil else { throw FindxError.message("请先关闭 Findx 当前面板。") }
            let folder = files[0].deletingLastPathComponent()
            app.activePane.navigate(folder)
            app.activePane.selection = Set(files)
            app.sheet = .archive
        default: throw FindxError.message("未知的 Findx 服务。")
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { windows?.reopen() }; return false
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminationPending else { return .terminateLater }
        if windows?.hub.jobs.contains(where: { !$0.finished }) == true {
            let alert = NSAlert(); alert.messageText = "文件任务仍在执行"; alert.informativeText = "请等待任务完成，或先在任务列表停止任务。"; alert.addButton(withTitle: "继续等待"); alert.runModal(); return .terminateCancel
        }
        guard let windows else { return .terminateNow }
        let editors = windows.hub.editors
        if editors.busy || !editors.recoveryFinished {
            let alert = NSAlert(); alert.messageText = "请等待文本读取或保存完成"; alert.addButton(withTitle: "继续等待"); alert.runModal(); return .terminateCancel
        }
        editors.lockingForQuit = true
        var discard = false
        if !editors.modified.isEmpty {
            let alert = NSAlert(); alert.messageText = "保存 \(editors.modified.count) 个文本文件的修改？"
            alert.addButton(withTitle: "保存全部"); alert.addButton(withTitle: "取消退出"); alert.addButton(withTitle: "放弃更改")
            switch alert.runModal() {
            case .alertFirstButtonReturn: break
            case .alertThirdButtonReturn: discard = true
            default: editors.lockingForQuit = false; return .terminateCancel
            }
        }
        terminationPending = true
        Task { @MainActor in
            if !discard, !(await editors.saveAll()) {
                editors.lockingForQuit = false; terminationPending = false; sender.reply(toApplicationShouldTerminate: false)
                let failure = NSAlert(); failure.messageText = "文本未能全部保存，已取消退出"
                failure.informativeText = editors.modified.first(where: { $0.error != nil })?.error ?? "未保存的修改已保留。"
                failure.addButton(withTitle: "好"); failure.runModal(); return
            }
            do {
                windows.captureAll(); try await windows.hub.save()
                if discard { await editors.discardAll() } else { await editors.flushDrafts() }
                windows.hub.searchPanel?.close()
                windows.floatingShelf.close()
                windows.desktopOverlay.hide()
                GlobalHotkeyManager.shared.unregisterAll()
                let mediaUndoRoot = windows.hub.mediaUndoRoot
                await Task.detached { try? FileManager.default.removeItem(at: mediaUndoRoot) }.value
                windows.terminating = true; sender.reply(toApplicationShouldTerminate: true)
            } catch {
                editors.lockingForQuit = false; terminationPending = false; sender.reply(toApplicationShouldTerminate: false)
                windows.activeModel.notice = "退出前保存失败：" + error.localizedDescription
            }
        }
        return .terminateLater
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        guard windows != nil else { pendingURLs += urls; return }
        for url in urls {
            windows?.reopen()
            if url.scheme == "findx", let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "path" })?.value { windows?.activeModel.open(FileItem(URL(fileURLWithPath: path))) }
            else if url.isFileURL { windows?.activeModel.open(FileItem(url)) }
        }
    }
}
struct WorkspaceCommands: Commands {
    @ObservedObject var windows: WorkspaceWindows
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        let _ = { windows.openWindow = { id in openWindow(id: "workspace", value: id) } }()
        if windows.hub.searchIsKey, let panel = windows.hub.searchPanel, let app = panel.sourceApp { SpotlightCommands(search:panel.model,app:app) }
        else { FindxCommands(model: windows.activeModel) }
    }
}
struct FindxCommands: Commands {
    @ObservedObject var model: AppModel
    @ObservedObject var editors: TextDocuments
    init(model: AppModel) { self.model = model; self.editors = model.hub.editors }
    var textUndoManager: UndoManager? {
        if let source = NSApp.keyWindow?.firstResponder as? SourceTextView { return source.document?.undoManager }
        return (NSApp.keyWindow?.firstResponder as? NSTextView)?.undoManager
    }
    func shortcut(_ id: String, _ fallback: Character, modifiers: EventModifiers = .command) -> KeyboardShortcut {
        if let binding = model.preferences.binding(for: id), let sc = binding.keyboardShortcut { return sc }
        return KeyboardShortcut(KeyEquivalent(model.preferences.shortcuts[id]?.first ?? fallback), modifiers: modifiers)
    }
    func keyBinding(_ id: String) -> KeyboardShortcut? {
        model.preferences.binding(for: id)?.keyboardShortcut
    }
    var body: some Commands {
        CommandGroup(after: .appInfo) { Button("设置…") { model.sheet = .settings }.keyboardShortcut(",") }
        CommandGroup(replacing: .newItem) {
            Button("新建标签页") { model.openNewTab() }.keyboardShortcut(shortcut("newTab", "t"))
            Button("新建工作区…") { model.addWorkspace() }.keyboardShortcut(shortcut("newWorkspace", "n"))
            Button("新建窗口") { model.windowCoordinator?.newWindow(from: model) }.keyboardShortcut(shortcut("newWindow", "n", modifiers: [.command, .option]))
            Button("打开文件夹…") { model.chooseFolder() }.keyboardShortcut(shortcut("openFolder", "o", modifiers: [.command, .shift]))
            Divider()
            Button("新建文件夹…") { model.create(directory: true) }.keyboardShortcut(shortcut("newFolder", "n", modifiers: [.command, .shift]))
            Menu("新建文件") { ForEach(FileTemplate.visible(model.session.templates)) { template in Button(template.name) { model.create(directory: false, template: template) } } }
            Divider()
            Button("保存") { model.saveDocumentOrWorkspace() }.keyboardShortcut(shortcut("save", "s"))
            Button("保存所有文本修改") { Task { _ = await editors.saveAll() } }.disabled(editors.modified.isEmpty)
            Menu("未保存的文本") { ForEach(editors.modified) { document in Button(document.url.lastPathComponent) { if let coordinator = model.windowCoordinator { coordinator.showDocument(document, from: model) } else { model.editorDocument = document } }.help(document.url.path) } }.disabled(editors.modified.isEmpty)
            Button("关闭当前标签页") { model.closeCurrentTab() }.keyboardShortcut(shortcut("closeTab", "w"))
            Button("重新打开关闭的标签／窗格") { model.reopenClosed() }.keyboardShortcut(shortcut("reopenClosed", "t", modifiers: [.command, .shift]))
            Button("保存当前标签组…") { model.saveTabGroup(model.activePane) }
            Menu("打开标签组") { ForEach(model.library.groups) { group in Button(group.name) { model.restoreTabGroup(group, in: model.activePane) } } }
            Button("克隆当前工作区") { model.cloneWorkspace() }
        }
        CommandGroup(replacing: .undoRedo) {
            Button("撤销" + (NSApp.keyWindow?.firstResponder is NSTextView ? "" : (model.undoRecords.last.map { "：" + $0.title } ?? ""))) {
                if let source = NSApp.keyWindow?.firstResponder as? SourceTextView { source.document?.undoManager.undo() }
                else { textAction(Selector(("undo:"))) { model.undo() } }
            }.keyboardShortcut("z").disabled(textUndoManager?.canUndo != true && model.undoRecords.isEmpty)
            Button("重做") {
                if let source = NSApp.keyWindow?.firstResponder as? SourceTextView { source.document?.undoManager.redo() }
                else { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) }
            }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(textUndoManager?.canRedo != true)
        }
        CommandGroup(replacing: .pasteboard) {
            Button("剪切") { textAction(#selector(NSText.cut(_:))) { model.copy(move: true) } }.keyboardShortcut("x")
            Button("复制") { textAction(#selector(NSText.copy(_:))) { model.copy() } }.keyboardShortcut("c")
            Button("粘贴") { textAction(#selector(NSText.paste(_:))) { model.paste() } }.keyboardShortcut("v")
            Button("移动粘贴") { model.clipboardMove = true; model.clipboardChange = NSPasteboard.general.changeCount; model.paste() }.keyboardShortcut("v", modifiers: [.command, .option])
            Button("全选") { textAction(#selector(NSText.selectAll(_:))) { model.activePane.selection = Set(model.activePane.displayedItems.map(\.url)) } }.keyboardShortcut("a")
        }
        CommandMenu("文件操作") {
            Button("打开所选项目") { model.activePane.selected.forEach { model.open($0) } }.keyboardShortcut(.downArrow, modifiers: .command)
            Button("快速查看") { PreviewController.shared.show(model.activePane.selected.map(\.url)) }
            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting(model.activePane.selected.map(\.url)) }
            SelectionCommands(model: model, pane: model.activePane)
            Divider()
            Button("复制到另一窗格") { model.opposite(move: false) }.keyboardShortcut(shortcut("copyOpposite", "c", modifiers: [.command, .shift]))
            Button("移动到另一窗格") { model.opposite(move: true) }.keyboardShortcut(shortcut("moveOpposite", "m", modifiers: [.command, .shift]))
            Button("制作副本") { model.transfer(model.activePane.selected.map(\.url), to: model.activePane.url, move: false) }.keyboardShortcut(shortcut("duplicate", "d"))
            Button("批量重命名…") { model.activePane.isRemote ? model.renameRemoteSelection() : (model.sheet = .rename) }.keyboardShortcut(shortcut("rename", "r", modifiers: [.command, .shift]))
            Button("添加到暂存架") { model.stash(model.activePane.selected.map(\.url)) }.keyboardShortcut(shortcut("stash", "j"))
            Button("计算哈希值") { model.hashes() }
            Button("压缩与归档…") { model.sheet = .archive }
            Button("文件夹同步…") { model.sheet = .sync }
            Divider()
            Button("移到废纸篓") { model.trash() }.keyboardShortcut(keyBinding("trash") ?? KeyboardShortcut(.delete, modifiers: .command))
        }
        CommandMenu("显示") {
            let viewKeys = ["viewList", "viewIcons", "viewColumns", "viewGallery"]
            ForEach(Array(ViewMode.allCases.enumerated()), id: \.element) { i, view in
                Button(view.title) { model.activePane.setView(view) }.keyboardShortcut(keyBinding(viewKeys[i]) ?? KeyboardShortcut(KeyEquivalent(Character(String(i + 1)))))
            }
            Divider()
            Menu("分组") { ForEach(GroupMode.allCases) { mode in Button(mode.title) { model.activePane.setGrouping(mode) } } }
            Button("使用／取消分组") { model.activePane.setGrouping((model.activePane.tab.grouping ?? GroupMode.none) == GroupMode.none ? GroupMode.kind : GroupMode.none) }.keyboardShortcut(shortcut("toggleGrouping", "0", modifiers: [.command, .control]))
            Button("显示选项…") { model.sheet = .display }.keyboardShortcut(shortcut("displayOptions", "j", modifiers: [.command, .shift]))
            Divider()
            Button("显示／隐藏边栏") { model.showSidebar.toggle() }.keyboardShortcut(shortcut("toggleSidebar", "s", modifiers: [.command, .option]))
            Button("显示／隐藏预览") { model.preferences.showInspector.toggle() }.keyboardShortcut(shortcut("toggleInspector", "p", modifiers: [.command, .option]))
            Button("显示／隐藏暂存架") { model.preferences.showShelf.toggle() }.keyboardShortcut(shortcut("toggleShelf", "j", modifiers: [.command, .option]))
            Button("显示／隐藏隐藏项目") { model.activePane.tab.showHidden.toggle(); model.activePane.reload() }.keyboardShortcut(shortcut("toggleHidden", ".", modifiers: [.command, .shift]))
            Button("显示／隐藏浮动暂存架") { model.windowCoordinator?.floatingShelf.toggle(model) }
                .keyboardShortcut(shortcut("floatingShelf","j",modifiers:[.command,.control]))
            Button(model.preferences.desktopEnabled == true ? "停用 Findx 桌面接管" : "启用 Findx 桌面接管") {
                model.preferences.desktopEnabled = !(model.preferences.desktopEnabled ?? false)
            }
            if model.preferences.desktopEnabled == true {
                Button((model.preferences.desktopShowIcons ?? true) ? "隐藏桌面图标" : "显示桌面图标") {
                    model.preferences.desktopShowIcons = !(model.preferences.desktopShowIcons ?? true)
                }
            }
            Button("刷新") { model.refresh() }.keyboardShortcut(shortcut("refresh", "r"))
            Button("任务列表") { model.sheet = .tasks }
        }
        CommandMenu("前往") {
            Button("返回") { model.activePane.goBack() }.keyboardShortcut(shortcut("back", "["))
            Button("前进") { model.activePane.goForward() }.keyboardShortcut(shortcut("forward", "]"))
            Button("上层文件夹") { model.activePane.goUp() }.keyboardShortcut(keyBinding("parentFolder") ?? KeyboardShortcut(.upArrow, modifiers: .command))
            Button("前往文件夹…") { model.activePane.address = model.activePane.remoteLocation?.displayPath ?? model.activePane.tab.path; model.activePane.editingAddress = true }.keyboardShortcut(shortcut("goToFolder", "l"))
            Button("主目录") { model.activePane.navigate(FileManager.default.homeDirectoryForCurrentUser) }.keyboardShortcut(shortcut("homeFolder", "h", modifiers: [.command, .shift]))
            Button("连接服务器…") { model.sheet = .servers }.keyboardShortcut(shortcut("servers", "k"))
            Divider()
            Button("查找") {
                if let text = NSApp.keyWindow?.firstResponder as? NSTextView { let sender = NSMenuItem(); sender.tag = NSTextFinder.Action.showFindInterface.rawValue; text.performFindPanelAction(sender) }
                else { model.activePane.searchVisible.toggle() }
            }.keyboardShortcut(shortcut("find", "f"))
            Button("Spotlight 搜索…") { model.openSpotlight() }.keyboardShortcut(shortcut("spotlight", "f", modifiers: [.command, .option]))
            Menu("已保存搜索") { ForEach(model.searchLibrary.saved) { saved in Button(saved.name) { model.openSpotlight(saved) } } }.disabled(model.searchLibrary.saved.isEmpty)
            Button("在终端打开") { model.launch(terminal: true) }.keyboardShortcut(shortcut("terminal", "t", modifiers: [.command, .option]))
            Menu("快捷启动") { ForEach(model.session.quickActions) { action in Button(action.name) { model.run(action) } } }
        }
        CommandGroup(after: .windowArrangement) {
            Button("左右拆分窗格") { model.split(vertical: false) }.keyboardShortcut(shortcut("splitHorizontal", "\\", modifiers: .command))
            Button("上下拆分窗格") { model.split(vertical: true) }.keyboardShortcut(shortcut("splitVertical", "\\", modifiers: [.command, .shift]))
            Button("最大化／恢复窗格") { model.maximized = model.maximized == nil ? model.activePane.id : nil }
            Button("最小化当前窗格") { model.minimize(model.activePane.id) }.disabled(model.visiblePanes.count == 1)
            Menu("恢复窗格") { ForEach(model.panes.filter { $0.state.minimized == true }) { pane in Button(pane.tab.title ?? pane.url.lastPathComponent) { model.minimize(pane.id, false) } } }
            Button("平衡窗格尺寸") { model.balancePanes() }
            Button("合并所有窗格为标签") { model.mergePanes() }.disabled(model.panes.count == 1)
            Button("下一个标签") { model.activePane.nextTab() }.keyboardShortcut(keyBinding("nextTab") ?? KeyboardShortcut(.tab, modifiers: .control))
            Button("上一个标签") { model.activePane.nextTab(reverse: true) }.keyboardShortcut(keyBinding("prevTab") ?? KeyboardShortcut(.tab, modifiers: [.control, .shift]))
            Button("关闭当前窗格") { model.closePane(model.activePane.id) }
        }
        CommandGroup(replacing: .help) {
            Button("Findx 功能与使用说明") {
                model.detailTitle = "欢迎使用 Findx"
                model.detailText = "Findx · 原生多窗格文件管理器\n\n⌘T 新标签 · ⌘N 新工作区\n⌘1–4 切换视图 · Tab 切换窗格\n⌘L 输入路径 · ⌘F 过滤 · ⌥⌘F 聚焦搜索\n空格 快速查看 · 回车 重命名\n⌘C 复制 · ⌘V 粘贴 · ⌥⌘V 移动粘贴\n⇧⌘C 复制到另一窗格 · ⇧⌘M 移动到另一窗格\n⌘J 添加暂存 · ⌘K 远程连接\n\n文件冲突默认保留两者；删除进入系统废纸篓。\n远程云服务需要先配置本人账号；支持 rclone 配置向导。\n更多覆盖范围请参阅项目 docs/QSPACE-RESEARCH.md。"
            }
        }
    }
    func textAction(_ selector: Selector, fallback: () -> Void) {
        if NSApp.keyWindow?.firstResponder is NSTextView { NSApp.sendAction(selector, to: nil, from: nil) } else { fallback() }
    }
}
struct QuickLookView: NSViewRepresentable {
    var url: URL
    var revision: Date? = nil
    final class Coordinator { var revision: Date? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        // SwiftUI dismantles the preview on pane changes and window closure.
        // Let dismantleNSView own close() so Quick Look is never closed twice.
        view.shouldCloseWithWindow = false
        return view
    }
    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) as URL? != url { view.previewItem = url as NSURL }
        else if context.coordinator.revision != revision { view.refreshPreviewItem() }
        context.coordinator.revision = revision
    }
    static func dismantleNSView(_ view: QLPreviewView, coordinator: Coordinator) { view.close() }
}
extension AppModel {
    func previewSelection(_ items: [FileItem]) {
        let preview = SpacePreview.shared
        if preview.dismissIfVisible() { return }
        guard !items.isEmpty, let window = NSApp.keyWindow else { return }
        if !items.contains(where: { $0.isRemote }) {
            preview.present(items.map(\.url), in: window)
            return
        }
        enqueue("预览远程文件") { [weak window] _ in
            var urls: [URL] = []
            for item in items {
                if !item.isRemote { urls.append(item.url); continue }
                guard !item.isFolder, let location = item.url.remoteLocation else { continue }
                let file = item.remoteItem
                let local = try await Task.detached {
                    try RemoteEngine.downloadToTemp(file, remote: location.remote, path: location.parent.path)
                }.value
                urls.append(local)
            }
            if let window, window.isKeyWindow { preview.present(urls, in: window) }
            return []
        }
    }

    func updatePreviewIfVisible(_ items: [FileItem], window: NSWindow? = nil) {
        let space = SpacePreview.shared
        let custom = PreviewController.shared
        guard space.isVisible || custom.isVisible, !items.isEmpty else { return }
        if !items.contains(where: { $0.isRemote }) {
            let urls = items.map(\.url)
            space.cancelRemoteUpdate()
            space.update(urls, in: window)
            custom.update(urls)
            return
        }
        space.cancelRemoteUpdate()
        let snapshot = items
        space.remoteUpdateTask = Task { [weak window] in
            var urls: [URL] = []
            for item in snapshot {
                if Task.isCancelled { return }
                if !item.isRemote { urls.append(item.url); continue }
                guard !item.isFolder, let location = item.url.remoteLocation else { continue }
                let file = item.remoteItem
                if let local = try? await Task.detached(priority: .userInitiated, operation: {
                    try RemoteEngine.downloadToTemp(file, remote: location.remote, path: location.parent.path)
                }).value {
                    urls.append(local)
                }
            }
            guard !Task.isCancelled, !urls.isEmpty else { return }
            space.update(urls, in: window)
            custom.update(urls)
        }
    }
}

@MainActor final class SpacePreview: NSResponder, @MainActor QLPreviewPanelDataSource {
    static let shared = SpacePreview()
    private var urls: [URL] = []
    private(set) weak var owner: NSWindow?
    var remoteUpdateTask: Task<Void, Never>?

    var isVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && (QLPreviewPanel.shared()?.isVisible == true)
    }

    var currentURLs: [URL] { urls }

    func cancelRemoteUpdate() {
        remoteUpdateTask?.cancel()
        remoteUpdateTask = nil
    }

    func dismissIfVisible() -> Bool {
        cancelRemoteUpdate()
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible else { return false }
        panel.orderOut(nil)
        return true
    }

    func present(_ files: [URL], in window: NSWindow) {
        cancelRemoteUpdate()
        guard !files.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        if owner !== window {
            if let owner, owner.nextResponder === self { owner.nextResponder = nextResponder }
            owner = window
            nextResponder = window.nextResponder
            window.nextResponder = self
        }
        urls = files
        panel.updateController()
        if panel.dataSource == nil { panel.dataSource = self }
        panel.reloadData()
        panel.currentPreviewItemIndex = 0
        panel.makeKeyAndOrderFront(nil)
    }

    func update(_ files: [URL], in window: NSWindow? = nil) {
        guard isVisible, !files.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        if let window, owner !== window {
            if let owner, owner.nextResponder === self { owner.nextResponder = nextResponder }
            owner = window
            nextResponder = window.nextResponder
            window.nextResponder = self
        }
        guard urls != files else { return }
        urls = files
        panel.updateController()
        if panel.dataSource == nil { panel.dataSource = self }
        panel.reloadData()
        panel.currentPreviewItemIndex = 0
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { !urls.isEmpty }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = self }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = nil }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        urls.indices.contains(index) ? urls[index] as NSURL : nil
    }
}

@MainActor final class PreviewPagerModel: ObservableObject {
    @Published var urls: [URL] = []
    @Published var index = 0
}

@MainActor final class PreviewController {
    static let shared = PreviewController()
    var panel: NSPanel?
    let pagerModel = PreviewPagerModel()
    var currentURLs: [URL] { pagerModel.urls }
    var isVisible: Bool { panel?.isVisible == true }

    func close() {
        panel?.close()
        panel = nil
        pagerModel.urls = []
        pagerModel.index = 0
    }

    func show(_ urls: [URL]) {
        guard let first = urls.first else { return }
        if let panel, panel.isVisible { close(); return }
        pagerModel.urls = urls
        pagerModel.index = 0
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 800, height: 620), styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        p.isReleasedWhenClosed = false
        p.title = first.lastPathComponent
        p.contentView = NSHostingView(rootView: PreviewPager(model: pagerModel))
        p.center()
        p.makeKeyAndOrderFront(nil)
        panel = p
    }

    func update(_ urls: [URL]) {
        guard let panel, panel.isVisible, let first = urls.first, pagerModel.urls != urls else { return }
        pagerModel.urls = urls
        pagerModel.index = 0
        panel.title = first.lastPathComponent
    }
}
struct PreviewPager: View {
    @ObservedObject var model: PreviewPagerModel
    var body: some View {
        VStack(spacing: 0) {
            if model.urls.indices.contains(model.index) {
                QuickLookView(url: model.urls[model.index])
            }
            if model.urls.count > 1 { HStack { Button { model.index = max(0, model.index - 1) } label: { Image(systemName: "chevron.left") }; Text("\(model.index + 1) / \(model.urls.count)"); Button { model.index = min(model.urls.count - 1, model.index + 1) } label: { Image(systemName: "chevron.right") } }.padding(8) }
        }
    }
}

private struct SelectionCommands: View {
    let model: AppModel
    @ObservedObject var pane: PaneModel
    var body: some View {
        let urls = pane.selected.map(\.url)
        Group {
            Button("编辑文本／Markdown…") { if let url = pane.selected.first?.url { model.editText(url) } }.disabled(urls.count != 1 || pane.selected.first.map { !TextFileEngine.canEdit($0.url) } != false)
            Menu("图像与 PDF") { MediaMenu(urls: urls).environmentObject(model) }.disabled(!MediaAction.createPDF.accepts(urls))
            Button("创建替身") { model.createAliases() }.disabled(urls.isEmpty)
            Menu("文件图标") { Button("设置文件图标…") { model.chooseFileIcon(urls) }; Button("还原默认图标") { model.changeFileIcon(urls, source: nil) } }.disabled(urls.isEmpty)
        }
    }
}
