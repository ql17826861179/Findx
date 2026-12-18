import AppKit
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers
import QuickLookThumbnailing

struct MainView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(spacing: 0) {
            FindxToolbar(app: app, controls: app.activePane.controls)
                .zIndex(1)
            WorkspaceSidebarContainer(
                sidebar: app.sidebar,
                sidebarWidth: CGFloat(min(280, max(160, app.preferences.sidebarWidth ?? 194))),
                onResize: { app.preferences.sidebarWidth = $0 },
                reduceMotion: reduceMotion,
                appID: ObjectIdentifier(app),
                sidebarContent: AnyView(ActiveSidebarView().environmentObject(app)),
                detailContent: AnyView(WorkspaceDetailView().environmentObject(app))
            )
            .clipped()
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 900, minHeight: 580)
        .tint(app.accent)
        .sheet(item: $app.editorDocument) { document in TextEditorPane(document: document, documents: app.hub.editors) { app.editorDocument = nil }.environmentObject(app).frame(width: 900, height: 650) }
        .sheet(item: $app.sheet) { sheet in
            Group {
                switch sheet {
                case .rename: RenameTool()
                case .shelfRename: RenameTool(shelfInputs: app.shelfRenameInputs)
                case .archive: ArchiveTool()
                case .sync: SyncTool()
                case .servers: ServerTool()
                case .settings: SettingsTool()
                case .toolbar: SettingsTool(page: "顶部栏")
                case .sortSettings: SettingsTool(page: "路径")
                case .display: DisplayOptionsTool(pane: app.activePane)
                case .media: MediaTool()
                case .hashes: DigestTool(inputs: app.hashInputs)
                case .tasks: TasksTool()
                }
            }.environmentObject(app)
        }
        .sheet(isPresented: Binding(get: { app.detailText != nil }, set: { if !$0 { app.detailText = nil } })) {
            VStack(alignment: .leading, spacing: 16) {
                HStack { Text(app.detailTitle).font(.title2.bold()); Spacer(); Button("完成") { app.detailText = nil }.keyboardShortcut(.defaultAction) }
                ScrollView { Text(app.detailText ?? "").font(.system(.body, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                Button("复制文本") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(app.detailText ?? "", forType: .string) }
            }.padding(24).frame(width: 760, height: 550)
        }
        .alert("Findx", isPresented: Binding(get: { app.notice != nil }, set: { if !$0 { app.notice = nil } })) { Button("好") { app.notice = nil } } message: { Text(app.notice ?? "") }
    }
}

private struct ActiveSidebarView: View {
    @EnvironmentObject var app: AppModel
    var body: some View {
        SidebarView(controls: app.activePane.controls)
    }
}

private struct WorkspaceDetailView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                splitContent
                if app.panes.contains(where: { $0.state.minimized == true }) { minimizedPanes }
                if app.preferences.showShelf { ShelfView().transition(.move(edge: .bottom)) }
            }
            .clipped()
            if app.preferences.showInspector {
                InspectorView(pane: app.activePane)
                    .frame(width: app.inlineEditor != nil ? 350 : 265)
                    .overlay(alignment: .leading) { Rectangle().fill(FindxAppearance.divider).frame(width: FindxAppearance.dividerWidth).allowsHitTesting(false) }
                    .transition(.move(edge: .trailing))
            }
        }
        .background(FindxAppearance.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(FindxAppearance.divider, lineWidth: 1).allowsHitTesting(false))
        .padding([.horizontal, .bottom], 6)
        .background(FindxAppearance.sidebar)
        .animation(reduceMotion ? nil : FindxAppearance.panel, value: app.preferences.showInspector)
        .animation(reduceMotion ? nil : FindxAppearance.panel, value: app.preferences.showShelf)
    }
    var splitContent: some View {
        Group {
            if let id = app.maximized, let pane = app.panes.first(where: { $0.id == id }) { FilePaneView(pane: pane) }
            else if let tree = app.workspace.tree.filtering(Set(app.visiblePanes.map(\.id))) { treeView(tree) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
    }
    func treeView(_ tree: SplitTree) -> AnyView {
        switch tree {
        case .pane(let id):
            if let pane = app.panes.first(where: { $0.id == id }) { return AnyView(FilePaneView(pane: pane).frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity).clipped()) }
            return AnyView(EmptyView())
        case .split(let vertical, let children):
            let key = tree.layoutKey, workspaceID = app.workspace.id, revision = app.layoutRevision
            return AnyView(NativeSplitView(stacked: vertical, contentRevision: app.layoutRevision, children: children.map { ($0.renderKey, AnyView(treeView($0).environmentObject(app))) }, weights: app.workspace.splitWeights?[key]) { weights in
                guard app.workspace.id == workspaceID else { return }
                app.rememberDivider(weights, key: key, revision: revision)
            })
        }
    }
    var minimizedPanes: some View {
        MinimizedPanesBar()
    }
}

private struct MinimizedPanesBar: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.controlActiveState) private var controlActiveState
    var body: some View {
        let windowActive = controlActiveState != .inactive
        ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 8) {
            Text("已最小化").font(.caption).foregroundStyle(windowActive ? AnyShapeStyle(.secondary) : AnyShapeStyle(FindxAppearance.iconInactive))
            ForEach(app.panes.filter { $0.state.minimized == true }) { pane in
                Button { app.minimize(pane.id, false) } label: { Label(pane.tab.title ?? pane.url.lastPathComponent, systemImage: "rectangle.expand.vertical") }
                    .buttonStyle(.bordered).controlSize(.small)
            }
        }.padding(.horizontal, 12) }.frame(height: 30)
    }
}

private struct WorkspaceSidebarContainer: View {
    @ObservedObject var sidebar: SidebarState
    let sidebarWidth: CGFloat
    let onResize: (CGFloat) -> Void
    let reduceMotion: Bool
    let appID: ObjectIdentifier
    let sidebarContent: AnyView
    let detailContent: AnyView

    var body: some View {
        SidebarSplitRepresentable(
            sidebarVisible: sidebar.visible,
            sidebarWidth: sidebarWidth,
            onResize: onResize,
            animated: !reduceMotion,
            appID: appID,
            sidebarContent: sidebarContent,
            detailContent: detailContent
        )
    }
}

final class SidebarResizeHandle: NSView {
    private var origin: (x: CGFloat, width: CGFloat)?
    var dragging: Bool { origin != nil }
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }
    override func mouseDown(with event: NSEvent) {
        guard let container = superview as? SidebarContainerView else { return }
        origin = (event.locationInWindow.x, container.sidebarWidth)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let origin, let container = superview as? SidebarContainerView else { return }
        let width = (origin.width + event.locationInWindow.x - origin.x).rounded()
        container.setSidebarWidth(min(280, max(160, width)))
        container.layoutSubtreeIfNeeded()
    }
    override func mouseUp(with event: NSEvent) {
        guard let start = origin else { return }
        origin = nil
        guard let container = superview as? SidebarContainerView,
              container.sidebarWidth != start.width else { return }
        container.onResize?(container.sidebarWidth)
    }
}

final class SidebarContainerView: NSView {
    let resizeHandle = SidebarResizeHandle()
    var onResize: ((CGFloat) -> Void)?
    private let sidebarClip = NSView()
    private let sidebarHost: NSHostingView<AnyView>
    private let detailHost: NSHostingView<AnyView>
    var sidebarWidth: CGFloat
    var clipWidthConstraint: NSLayoutConstraint!
    var hostWidthConstraint: NSLayoutConstraint!
    var isSidebarVisible: Bool
    var appID: ObjectIdentifier
    private var link: CADisplayLink?
    private var startTime: CFTimeInterval = 0
    private var startWidth: CGFloat = 0

    init(visible: Bool, sidebarWidth: CGFloat, appID: ObjectIdentifier, sidebar: AnyView, detail: AnyView) {
        self.isSidebarVisible = visible
        self.sidebarWidth = sidebarWidth
        self.appID = appID
        self.sidebarHost = NSHostingView(rootView: sidebar)
        self.detailHost = NSHostingView(rootView: detail)
        super.init(frame: .zero)
        wantsLayer = true

        sidebarClip.wantsLayer = true
        sidebarClip.layer?.masksToBounds = true
        sidebarClip.translatesAutoresizingMaskIntoConstraints = false
        sidebarClip.isHidden = !visible

        sidebarHost.translatesAutoresizingMaskIntoConstraints = false
        sidebarHost.sizingOptions = []
        detailHost.translatesAutoresizingMaskIntoConstraints = false
        detailHost.sizingOptions = []

        addSubview(sidebarClip)
        sidebarClip.addSubview(sidebarHost)
        addSubview(detailHost)
        resizeHandle.translatesAutoresizingMaskIntoConstraints = false
        resizeHandle.isHidden = !visible
        addSubview(resizeHandle)

        clipWidthConstraint = sidebarClip.widthAnchor.constraint(equalToConstant: visible ? sidebarWidth : 0)
        hostWidthConstraint = sidebarHost.widthAnchor.constraint(equalToConstant: sidebarWidth)
        NSLayoutConstraint.activate([
            resizeHandle.centerXAnchor.constraint(equalTo: sidebarClip.trailingAnchor),
            resizeHandle.widthAnchor.constraint(equalToConstant: 8),
            resizeHandle.topAnchor.constraint(equalTo: topAnchor),
            resizeHandle.bottomAnchor.constraint(equalTo: bottomAnchor),
            sidebarClip.leadingAnchor.constraint(equalTo: leadingAnchor),
            sidebarClip.topAnchor.constraint(equalTo: topAnchor),
            sidebarClip.bottomAnchor.constraint(equalTo: bottomAnchor),
            clipWidthConstraint,

            sidebarHost.trailingAnchor.constraint(equalTo: sidebarClip.trailingAnchor),
            sidebarHost.topAnchor.constraint(equalTo: sidebarClip.topAnchor),
            sidebarHost.bottomAnchor.constraint(equalTo: sidebarClip.bottomAnchor),
            hostWidthConstraint,

            detailHost.leadingAnchor.constraint(equalTo: sidebarClip.trailingAnchor),
            detailHost.trailingAnchor.constraint(equalTo: trailingAnchor),
            detailHost.topAnchor.constraint(equalTo: topAnchor),
            detailHost.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { finishSlide() }
        super.viewWillMove(toWindow: newWindow)
    }

    func updateContent(appID: ObjectIdentifier, sidebar: AnyView, detail: AnyView) {
        guard self.appID != appID else { return }
        self.appID = appID
        sidebarHost.rootView = sidebar
        detailHost.rootView = detail
    }

    func setSidebarWidth(_ width: CGFloat) {
        guard abs(sidebarWidth - width) > 0.25 else { return }
        sidebarWidth = width
        hostWidthConstraint.constant = width
        if isSidebarVisible && link == nil {
            clipWidthConstraint.constant = width
        }
    }

    func setSidebarVisible(_ visible: Bool, animated: Bool) {
        guard visible != isSidebarVisible else {
            if !animated && link != nil { finishSlide() }
            return
        }
        isSidebarVisible = visible
        resizeHandle.isHidden = true
        guard animated, window != nil else { finishSlide(); return }
        // Keep the rail at full width. Reversing starts at the last displayed edge.
        sidebarClip.isHidden = false
        startWidth = clipWidthConstraint.constant
        startTime = CACurrentMediaTime()
        if link == nil {
            let clock = displayLink(target: self, selector: #selector(slide(_:)))
            link = clock
            clock.add(to: .main, forMode: .common)
        }
    }

    @objc private func slide(_ clock: CADisplayLink) {
        let t = max(0, (clock.targetTimestamp - startTime) / FindxAppearance.panelDuration)
        guard t < 1 else { finishSlide(); return }
        let target = isSidebarVisible ? sidebarWidth : 0
        let width = startWidth + (target - startWidth) * FindxAppearance.panelCurve.value(at: t)
        let scale = window?.backingScaleFactor ?? 1
        let edge = (width * scale).rounded() / scale
        if clipWidthConstraint.constant != edge {
            clipWidthConstraint.constant = edge
            layoutSubtreeIfNeeded()
        }
    }

    func finishSlide() {
        link?.invalidate()
        link = nil
        clipWidthConstraint.constant = isSidebarVisible ? sidebarWidth : 0
        resizeHandle.isHidden = !isSidebarVisible
        sidebarClip.isHidden = !isSidebarVisible
    }
}

private struct SidebarSplitRepresentable: NSViewRepresentable {
    let sidebarVisible: Bool
    let sidebarWidth: CGFloat
    let onResize: (CGFloat) -> Void
    let animated: Bool
    let appID: ObjectIdentifier
    let sidebarContent: AnyView
    let detailContent: AnyView

    func makeNSView(context: Context) -> SidebarContainerView {
        SidebarContainerView(visible: sidebarVisible, sidebarWidth: sidebarWidth, appID: appID, sidebar: sidebarContent, detail: detailContent)
    }

    func updateNSView(_ view: SidebarContainerView, context: Context) {
        view.updateContent(appID: appID, sidebar: sidebarContent, detail: detailContent)
        view.onResize = onResize
        if !view.resizeHandle.dragging { view.setSidebarWidth(sidebarWidth) }
        view.setSidebarVisible(sidebarVisible, animated: animated)
    }

    static func dismantleNSView(_ view: SidebarContainerView, coordinator: ()) {
        view.finishSlide()
    }
}
struct ToolbarDragArea: NSViewRepresentable {
    final class Surface: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 1 { window?.performDrag(with: event) }
            else if event.clickCount == 2 { titlebarDoubleClick() }
        }
        private func titlebarDoubleClick() {
            let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
            if action == "Minimize" { window?.performMiniaturize(nil) }
            else if action != "None" { window?.performZoom(nil) }
        }
    }
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {}
}

private struct PanelGlyph: View {
    var open: Bool
    var trailing = false

    var body: some View {
        RoundedRectangle(cornerRadius: 2)
            .strokeBorder(lineWidth: 1.2)
            .frame(width: 13, height: 12)
            .overlay(alignment: trailing ? .trailing : .leading) {
                Rectangle().frame(width: open ? 3.6 : 1, height: 10)
                    .padding(trailing ? .trailing : .leading, open ? 1 : 4)
            }
    }
}

private struct SidebarToggle: View {
    @ObservedObject var state: SidebarState
    var body: some View {
        Button { state.visible.toggle() } label: { PanelGlyph(open: state.visible) }
            .help("显示／隐藏边栏").accessibilityLabel("显示／隐藏边栏")
            .accessibilityValue(state.visible ? "已展开" : "已折叠")
    }
}

struct FindxToolbar: View {
    @ObservedObject var app: AppModel
    @ObservedObject var controls: PaneControls
    @Environment(\.controlActiveState) private var controlActiveState
    var body: some View {
        let tools = CommandLayout.visible(in: app.session, toolbar: true)
        let panelIDs: Set<String> = ["inspector", "shelf", "tasks"]
        let actionTools = tools.filter { $0.id != "search" && !panelIDs.contains($0.id) }
        let panelTools = tools.filter { panelIDs.contains($0.id) }
        let pane = app.activePane
        let showSidebarToggle = app.preferences.toolbarShowSidebarToggle != false
        let showAddPane = app.preferences.toolbarShowAddPane != false
        let showResetDesktop = app.preferences.toolbarShowResetDesktop != false
        let showPaneActions = app.preferences.toolbarShowPaneActions != false
        let showDisplayMenu = app.preferences.toolbarShowDisplayMenu != false
        let hasLayoutTool = actionTools.contains { $0.id == "layout" }
        return HStack(spacing: 3) {
            if showSidebarToggle {
                SidebarToggle(state: app.sidebar)
            }
            Spacer(minLength: 12)
            if !hasLayoutTool {
                if showAddPane {
                    Button { app.addPane() } label: { PaneGridIcon(mark: .add) }
                        .disabled(app.panes.count >= 12)
                        .help("新建窗格").accessibilityLabel("新建窗格")
                }
                if showResetDesktop {
                    Button { app.resetPanesToDesktop() } label: { PaneGridIcon(mark: .reset) }
                        .help("关闭当前工作区的所有窗格和标签页，回到桌面")
                        .accessibilityLabel("重置为单个桌面窗格")
                }
            }
            ForEach(actionTools) { tool in
                if tool.id == "layout" {
                    if showAddPane {
                        Button { app.addPane() } label: {
                            PaneGridIcon(mark: .add)
                        }
                        .disabled(app.panes.count >= 12)
                        .help("新建窗格").accessibilityLabel("新建窗格")
                    }
                    if showResetDesktop {
                        Button { app.resetPanesToDesktop() } label: {
                            PaneGridIcon(mark: .reset)
                        }
                        .help("关闭当前工作区的所有窗格和标签页，回到桌面")
                        .accessibilityLabel("重置为单个桌面窗格")
                    }
                }
                control(tool)
            }
            if showPaneActions {
                ToolbarMenuButton(help: "窗格操作", accessibilityTitle: "窗格操作", buildMenu: { buildPaneActionsMenu(for: pane) }) {
                    Image(systemName: "ellipsis")
                }
            }
            if showDisplayMenu {
                ToolbarMenuButton(help: "显示选项", accessibilityTitle: "显示选项", buildMenu: { buildDisplayMenu(for: pane) }) {
                    Image(systemName: controls.view.symbol)
                }
            }
            ForEach(panelTools) { tool in control(tool) }
            Button { app.sheet = .settings } label: { Label("设置", systemImage: "gearshape") }
                .help("设置").contextMenu { Button("自定义顶部栏…") { app.sheet = .toolbar } }
            if let searchTool = tools.first(where: { $0.id == "search" }) { control(searchTool) }
        }
        .labelStyle(.iconOnly).buttonStyle(FindxFlatButton()).menuStyle(.borderlessButton)
        .tint(controlActiveState == .inactive ? FindxAppearance.iconInactive : FindxAppearance.icon)
        .font(.system(size: 14, weight: .regular))
        .padding(.leading, 88).padding(.trailing, 8).frame(height: FinderMetrics.toolbarHeight)
        .background(ToolbarDragArea())
        .background(FindxAppearance.sidebar)
    }
    @ViewBuilder private func control(_ tool: CommandChoice) -> some View {
        Group {
            if tool.id == "layout" {
                LayoutPicker(tool: tool, app: app)
            } else if tool.id == "inspector" {
                Button { invoke(tool.id) } label: { PanelGlyph(open: app.preferences.showInspector, trailing: true) }
                    .accessibilityLabel(tool.title)
                    .accessibilityValue(app.preferences.showInspector ? "已展开" : "已折叠")
            } else if tool.id == "new" {
                ToolbarMenuButton(
                    help: tool.title,
                    accessibilityTitle: tool.title,
                    buildMenu: { buildNewMenu() },
                    buildContextMenu: { buildToolContextMenu(tool) }
                ) {
                    Image(systemName: tool.icon)
                }
            } else if tool.id.hasPrefix("bookmarks:") {
                ToolbarMenuButton(
                    help: tool.title,
                    accessibilityTitle: tool.title,
                    buildMenu: { buildBookmarksMenu(group: tool.title) },
                    buildContextMenu: { buildToolContextMenu(tool) }
                ) {
                    Image(systemName: tool.icon)
                }
            } else {
                Button { invoke(tool.id) } label: { Label(tool.title, systemImage: tool.icon) }
                    .disabled((tool.id == "rename" || tool.id == "quicklook") && !controls.hasSelection)
            }
        }.help(tool.title).contextMenu {
            Button("自定义顶部栏…") { app.sheet = .toolbar }
            Button("移除“" + tool.title + "”") { app.preferences.visibleTools.removeAll { $0 == tool.id } }
        }
    }
    private func invoke(_ id: String) {
        let target = app.activePane
        switch id {
        case "terminal": app.launch(terminal: true)
        case "rename": app.sheet = .rename
        case "archive": app.sheet = .archive
        case "sync": app.sheet = .sync
        case "search": target.searchVisible.toggle()
        case "shelf": app.preferences.showShelf.toggle()
        case "inspector": app.preferences.showInspector.toggle()
        case "tasks": app.sheet = .tasks
        case "spotlight": app.openSpotlight()
        case "refresh": target.reload()
        case "hidden": target.tab.showHidden.toggle(); target.reload()
        case "servers": app.sheet = .servers
        case "split": app.split(vertical: false)
        case "balance": app.balancePanes()
        case "display": app.sheet = .display
        case "quicklook": PreviewController.shared.show(target.selected.map(\.url))
        default:
            if let action = app.session.quickActions.first(where: { "action:" + $0.id.uuidString == id }) { app.run(action) }
        }
    }
    private func addMenuItem(_ title: String, to menu: NSMenu, checked: Bool = false, enabled: Bool = true, symbol: String? = nil, action: @escaping () -> Void) {
        let item = FileMenuItem(title: title, callback: action)
        item.state = checked ? .on : .off
        item.isEnabled = enabled
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        menu.addItem(item)
    }
    private func addSubmenu(_ title: String, to menu: NSMenu, build: (NSMenu) -> Void) {
        let sub = NSMenu(title: title)
        sub.autoenablesItems = false
        build(sub)
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = sub
        menu.addItem(item)
    }
    private func buildToolContextMenu(_ tool: CommandChoice) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        addMenuItem("自定义顶部栏…", to: menu) { app.sheet = .toolbar }
        addMenuItem("移除“" + tool.title + "”", to: menu) { app.preferences.visibleTools.removeAll { $0 == tool.id } }
        return menu
    }
    private func buildNewMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        addMenuItem("新建文件夹…", to: menu) { app.create(directory: true) }
        for template in FileTemplate.visible(app.session.templates) {
            addMenuItem(template.name, to: menu) { app.create(directory: false, template: template) }
        }
        return menu
    }
    private func buildBookmarksMenu(group: String) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for bookmark in app.session.bookmarks.filter({ $0.group == group }) {
            addMenuItem(bookmark.name, to: menu, symbol: bookmark.symbol) {
                app.activePane.navigate(URL(fileURLWithPath: bookmark.path, isDirectory: true))
            }
        }
        return menu
    }
    private func buildPaneActionsMenu(for pane: PaneModel) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        addMenuItem(controls.locked ? "解锁位置" : "锁定当前位置", to: menu) { pane.tab.locked.toggle() }
        addMenuItem("收藏文件夹", to: menu) { app.addBookmark(pane.url) }
        addMenuItem("最大化／恢复", to: menu) { app.maximized = app.maximized == nil ? pane.id : nil }
        addMenuItem("最小化窗格", to: menu, enabled: app.visiblePanes.count > 1) { app.minimize(pane.id) }
        addSubmenu("移动窗格", to: menu) { sub in
            addMenuItem("向左", to: sub) { app.movePane(pane.id, direction: .left) }
            addMenuItem("向右", to: sub) { app.movePane(pane.id, direction: .right) }
            addMenuItem("向上", to: sub) { app.movePane(pane.id, direction: .top) }
            addMenuItem("向下", to: sub) { app.movePane(pane.id, direction: .bottom) }
        }
        addMenuItem("平衡窗格尺寸", to: menu) { app.balancePanes() }
        addMenuItem("将所有窗格合并为标签", to: menu, enabled: app.panes.count > 1) { app.mergePanes() }
        addMenuItem("左右拆分", to: menu) { app.focus(pane); app.split(vertical: false) }
        addMenuItem("上下拆分", to: menu) { app.focus(pane); app.split(vertical: true) }
        addMenuItem("关闭窗格", to: menu, enabled: app.panes.count > 1) { app.closePane(pane.id) }
        return menu
    }
    private func buildDisplayMenu(for pane: PaneModel) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for view in ViewMode.allCases {
            addMenuItem(view.title, to: menu, checked: pane.tab.view == view, symbol: view.symbol) { pane.setView(view) }
        }
        menu.addItem(.separator())
        addSubmenu("排序", to: menu) { sub in
            let usingCustom = app.preferences.customSortEnabled == true && !app.activeCustomSortRules.isEmpty
            if usingCustom || !(app.preferences.customSortRules ?? []).isEmpty {
                addMenuItem("自定义多级排序", to: sub, checked: usingCustom) {
                    app.preferences.customSortEnabled = !(app.preferences.customSortEnabled == true)
                }
                sub.addItem(.separator())
            }
            for sort in SortMode.allCases {
                addMenuItem(sort.title, to: sub, checked: !usingCustom && pane.tab.sort == sort) {
                    app.preferences.customSortEnabled = false
                    pane.tab.sort = sort
                }
            }
            if !usingCustom {
                sub.addItem(.separator())
                addMenuItem("升序排列", to: sub, checked: pane.tab.ascending) { pane.tab.ascending = true }
                addMenuItem("降序排列", to: sub, checked: !pane.tab.ascending) { pane.tab.ascending = false }
            }
            sub.addItem(.separator())
            addMenuItem("自定义排序与分组…", to: sub) { app.sheet = .sortSettings }
        }
        addSubmenu("分组", to: menu) { sub in
            let current = pane.tab.grouping ?? .none
            for mode in GroupMode.allCases {
                addMenuItem(mode.title, to: sub, checked: current == mode) { pane.setGrouping(mode) }
            }
            if current != .none {
                sub.addItem(.separator())
                addMenuItem("展开所有分组", to: sub) { pane.tab.collapsedGroups = [] }
                addMenuItem("收起所有分组", to: sub) { pane.tab.collapsedGroups = Set(pane.displayedGroups.map(\.id)) }
            }
        }
        addMenuItem(pane.tab.showHidden ? "隐藏隐藏项目" : "显示隐藏项目", to: menu) {
            pane.tab.showHidden.toggle(); pane.reload()
        }
        menu.addItem(.separator())
        addSubmenu("视图样式", to: menu) { sub in
            for profile in app.library.profiles {
                addMenuItem(profile.name, to: sub) { pane.applyDisplay(profile.options) }
            }
            if !app.library.profiles.isEmpty { sub.addItem(.separator()) }
            addMenuItem("保存当前样式…", to: sub) { app.saveViewProfile(pane) }
        }
        addMenuItem("显示选项…", to: menu) { app.focus(pane); app.sheet = .display }
        return menu
    }
}

private struct ToolbarMenuButton<LabelContent: View>: View {
    let help: String
    let accessibilityTitle: String
    let buildMenu: () -> NSMenu
    var buildContextMenu: (() -> NSMenu)? = nil
    @ViewBuilder let label: () -> LabelContent
    @State private var hovering = false
    @Environment(\.controlActiveState) private var controlActiveState

    var body: some View {
        let windowActive = controlActiveState != .inactive
        label()
        .frame(width: 28, height: 28)
        .foregroundStyle(!windowActive ? FindxAppearance.iconInactive : (hovering ? FindxAppearance.iconActive : FindxAppearance.icon))
        .background(Color.primary.opacity(windowActive && hovering ? 0.065 : 0), in: Circle())
        .padding(.horizontal, 1)
        .contentShape(Rectangle())
        .animation(FindxAppearance.feedback, value: hovering)
        .overlay {
            ToolbarMenuTrigger(
                help: help,
                hovering: $hovering,
                buildMenu: buildMenu,
                buildContextMenu: buildContextMenu
            )
        }
        .accessibilityLabel(accessibilityTitle)
    }
}

private struct ToolbarMenuTrigger: NSViewRepresentable {
    let help: String
    @Binding var hovering: Bool
    let buildMenu: () -> NSMenu
    var buildContextMenu: (() -> NSMenu)? = nil

    final class TriggerView: NSView {
        var buildMenu: (() -> NSMenu)?
        var buildContextMenu: (() -> NSMenu)?
        var onHover: ((Bool) -> Void)?
        private var tracking: NSTrackingArea?

        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }
        override func mouseEntered(with event: NSEvent) { onHover?(true) }
        override func mouseExited(with event: NSEvent) { onHover?(false) }
        override func menu(for event: NSEvent) -> NSMenu? { buildContextMenu?() }
        override func mouseDown(with event: NSEvent) {
            guard let menu = buildMenu?() else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY + 4), in: self)
            if let window {
                let loc = convert(window.mouseLocationOutsideOfEventStream, from: nil)
                onHover?(bounds.contains(loc))
            }
        }
    }

    func makeNSView(context: Context) -> TriggerView {
        let view = TriggerView()
        view.toolTip = help
        view.buildMenu = buildMenu
        view.buildContextMenu = buildContextMenu
        view.onHover = { hovering = $0 }
        return view
    }
    func updateNSView(_ view: TriggerView, context: Context) {
        view.toolTip = help
        view.buildMenu = buildMenu
        view.buildContextMenu = buildContextMenu
        view.onHover = { hovering = $0 }
    }
}

struct PaneGridIcon: View {
    enum Mark { case add, reset, layout }
    let mark: Mark

    var body: some View {
        Path { path in
            // All three symbols share three cells and both dividers on the same pixel grid.
            path.move(to: CGPoint(x: 8, y: 1))
            path.addArc(tangent1End: CGPoint(x: 1, y: 1), tangent2End: CGPoint(x: 1, y: 7), radius: 2)
            path.addArc(tangent1End: CGPoint(x: 1, y: 13), tangent2End: CGPoint(x: 8, y: 13), radius: 2)
            path.addArc(tangent1End: CGPoint(x: 15, y: 13), tangent2End: CGPoint(x: 15, y: 7), radius: 2)
            path.addLine(to: CGPoint(x: 15, y: 7))
            path.addLine(to: CGPoint(x: 1, y: 7))
            path.move(to: CGPoint(x: 8, y: 1))
            path.addLine(to: CGPoint(x: 8, y: 13))

            switch mark {
            case .add:
                path.move(to: CGPoint(x: 10, y: 3))
                path.addLine(to: CGPoint(x: 14, y: 3))
                path.move(to: CGPoint(x: 12, y: 1))
                path.addLine(to: CGPoint(x: 12, y: 5))
            case .reset:
                path.move(to: CGPoint(x: 10.3, y: 1.3))
                path.addLine(to: CGPoint(x: 13.7, y: 4.7))
                path.move(to: CGPoint(x: 13.7, y: 1.3))
                path.addLine(to: CGPoint(x: 10.3, y: 4.7))
            case .layout:
                path.move(to: CGPoint(x: 8, y: 1))
                path.addArc(tangent1End: CGPoint(x: 15, y: 1), tangent2End: CGPoint(x: 15, y: 7), radius: 2)
                path.addLine(to: CGPoint(x: 15, y: 7))
            }
        }
        .stroke(style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
        .frame(width: 16, height: 14)
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }
}

private struct LayoutPicker: View {
    let tool: CommandChoice
    @ObservedObject var app: AppModel
    @State private var showing = false
    @State private var hovered: Int?

    var body: some View {
        Button { showing.toggle() } label: {
            PaneGridIcon(mark: .layout)
        }
        .accessibilityLabel(tool.title)
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(76), spacing: 6), count: 4), spacing: 6) {
                ForEach(PanePreset.all.indices, id: \.self) { index in
                    let preset = PanePreset.all[index]
                    let highlighted = hovered == index
                    Button {
                        showing = false
                        app.preset(index)
                    } label: {
                        HStack(spacing: 3) {
                            ForEach(preset.rowsPerColumn.indices, id: \.self) { column in
                                VStack(spacing: 3) {
                                    ForEach(0..<preset.rowsPerColumn[column], id: \.self) { _ in
                                        RoundedRectangle(cornerRadius: 2)
                                            .fill((highlighted ? app.accent : Color.primary).opacity(highlighted ? 0.28 : 0.09))
                                            .strokeBorder(highlighted ? app.accent : Color.secondary, lineWidth: 1)
                                    }
                                }
                            }
                        }
                        .frame(width: 60, height: 42)
                        .padding(8)
                        .background(app.accent.opacity(highlighted ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 9))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(NoPressDimButtonStyle())
                    .accessibilityLabel(preset.label)
                    .onHover { inside in
                        if inside { hovered = index }
                        else if hovered == index { hovered = nil }
                    }
                }
            }
            .frame(width: 322)
            .padding(10)
            .onDisappear { hovered = nil }
        }
    }
}

struct JobBadge: View {
    @ObservedObject var job: FileJob
    var body: some View { HStack(spacing: 6) { ProgressView().controlSize(.mini); Text(job.title).lineLimit(1).font(.caption) }.foregroundStyle(.secondary) }
}
struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    func makeNSView(context: Context) -> NSVisualEffectView { let v = NSVisualEffectView(); v.material = material; v.blendingMode = .behindWindow; v.state = .active; return v }
    func updateNSView(_ view: NSVisualEffectView, context: Context) { if view.material != material { view.material = material } }
}
private struct SidebarTabShortcut: ViewModifier {
    let open: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState

    func body(content: Content) -> some View {
        let visible = hovered && controlActiveState != .inactive
        content
            .overlay(alignment: .trailing) {
                Button(action: open) {
                    Image(systemName: "plus").font(.system(size: 12))
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(NoPressDimButtonStyle())
                .foregroundStyle(FindxAppearance.icon)
                .help("在新标签页中打开")
                .accessibilityLabel("在新标签页中打开")
                .padding(.trailing, 5)
                .opacity(visible ? 1 : 0)
                .allowsHitTesting(visible)
                .animation(reduceMotion ? nil : FindxAppearance.feedback, value: visible)
            }
            .onHover { hovered = $0 }
    }
}

enum SidebarReorder {
    static let defaultSections = ["workspaces", "favorites", "bookmarks", "addBookmark", "devices", "quickActions", "recent"]

    static func ordered<T>(_ items: [T], savedOrder: [String]?, id: (T) -> String) -> [T] {
        guard let savedOrder, !savedOrder.isEmpty else { return items }
        let rank = Dictionary(uniqueKeysWithValues: savedOrder.enumerated().map { ($1, $0) })
        return items.enumerated().sorted { lhs, rhs in
            let lRank = rank[id(lhs.element)] ?? Int.max
            let rRank = rank[id(rhs.element)] ?? Int.max
            if lRank != rRank { return lRank < rRank }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    @discardableResult
    static func move<T>(_ items: inout [T], from sourceID: String, to targetID: String, id: (T) -> String) -> Bool {
        guard sourceID != targetID,
              let fromIndex = items.firstIndex(where: { id($0) == sourceID }),
              let toIndex = items.firstIndex(where: { id($0) == targetID }) else { return false }
        let item = items.remove(at: fromIndex)
        items.insert(item, at: toIndex)
        return true
    }
}

enum SidebarDragItem: Equatable {
    case section(String)
    case workspace(UUID)
    case location(String)
    case bookmarkGroup(String)
    case bookmark(UUID)
    case volume(String)
    case connection(UUID)
    case quickAction(UUID)
    case recent(String)
}

@MainActor final class SidebarDragSession: ObservableObject {
    static let shared = SidebarDragSession()
    @Published var dragging: SidebarDragItem?
    private var monitor: Timer?
    private var releasedTicks = 0

    func begin(_ item: SidebarDragItem) -> NSItemProvider {
        dragging = item
        releasedTicks = 0
        monitor?.invalidate()
        monitor = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.dragging != nil else { return }
                if NSEvent.pressedMouseButtons & 1 == 0 {
                    self.releasedTicks += 1
                    if self.releasedTicks >= 3 { self.end() }
                } else {
                    self.releasedTicks = 0
                }
            }
        }
        return NSItemProvider(object: "findx-sidebar-reorder" as NSString)
    }

    func end() {
        dragging = nil
        releasedTicks = 0
        monitor?.invalidate()
        monitor = nil
    }
}

private struct SidebarReorderDropDelegate: DropDelegate {
    let target: SidebarDragItem
    let reduceMotion: Bool
    let canAccept: (SidebarDragItem) -> Bool
    let onMove: (SidebarDragItem) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        guard let source = SidebarDragSession.shared.dragging else { return false }
        return canAccept(source)
    }

    func dropEntered(info: DropInfo) {
        guard let source = SidebarDragSession.shared.dragging, source != target, canAccept(source) else { return }
        if reduceMotion {
            onMove(source)
        } else {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                onMove(source)
            }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard let source = SidebarDragSession.shared.dragging, canAccept(source) else { return DropProposal(operation: .forbidden) }
        return DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        guard let source = SidebarDragSession.shared.dragging, canAccept(source) else { return false }
        SidebarDragSession.shared.end()
        return true
    }
}

struct SidebarView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var controls: PaneControls
    @ObservedObject private var dragSession = SidebarDragSession.shared
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let home = FileManager.default.homeDirectoryForCurrentUser
    @State private var volumes: [URL] = []
    @State private var hasCloud = false
    var body: some View {
        let hiddenLocations = Set(app.preferences.sidebarHiddenLocations ?? [])
        let builtinLocations: [(String, String, URL, Bool)] = [
            ("个人", "house", home, true),
            ("桌面", "menubar.dock.rectangle", home.appendingPathComponent("Desktop"), true),
            ("下载", "arrow.down.circle", home.appendingPathComponent("Downloads"), true),
            ("文稿", "doc", home.appendingPathComponent("Documents"), true),
            ("图片", "photo", home.appendingPathComponent("Pictures"), true),
            ("应用程序", "square.grid.2x2", URL(fileURLWithPath: "/Applications"), true),
            ("iCloud Drive", "icloud", home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs"), hasCloud)
        ]
        let orderedBuiltins = SidebarReorder.ordered(builtinLocations, savedOrder: app.preferences.sidebarLocationOrder, id: \.0)
        let visibleBuiltins = orderedBuiltins.filter { $0.3 && !hiddenLocations.contains($0.0) }
        let orderedVolumes = SidebarReorder.ordered(volumes, savedOrder: app.preferences.sidebarVolumeOrder, id: \.path)
        let orderedBookmarkGroups = SidebarReorder.ordered(
            Array(Set(app.session.bookmarks.map(\.group))).sorted(),
            savedOrder: app.preferences.sidebarBookmarkGroupOrder,
            id: { $0 }
        )
        let orderedSections = SidebarReorder.ordered(
            SidebarReorder.defaultSections,
            savedOrder: app.preferences.sidebarSectionOrder,
            id: { $0 }
        )
        let recentLimit = max(1, min(20, app.preferences.sidebarRecentLimit ?? 5))
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(orderedSections, id: \.self) { sectionID in
                    sectionBlock(
                        sectionID,
                        allBuiltinNames: orderedBuiltins.map(\.0),
                        visibleBuiltins: visibleBuiltins,
                        orderedBookmarkGroups: orderedBookmarkGroups,
                        orderedVolumes: orderedVolumes,
                        recentLimit: recentLimit
                    )
                }
            }.padding(.horizontal, 8).padding(.vertical, 12)
        }
        .background(FindxAppearance.sidebar, ignoresSafeAreaEdges: [])
        .buttonStyle(SidebarButtonStyle())
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in receiveFiles(providers) { urls in urls.forEach { app.addBookmark($0) } }; return true }
        .task { await refreshDevices() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in Task { await refreshDevices() } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in Task { await refreshDevices() } }
    }

    @ViewBuilder private func sectionBlock(
        _ sectionID: String,
        allBuiltinNames: [String],
        visibleBuiltins: [(String, String, URL, Bool)],
        orderedBookmarkGroups: [String],
        orderedVolumes: [URL],
        recentLimit: Int
    ) -> some View {
        switch sectionID {
        case "workspaces":
            workspacesSection(sectionID)
        case "favorites":
            favoritesSection(sectionID, allBuiltinNames, visibleBuiltins)
        case "bookmarks":
            bookmarksSection(sectionID, orderedBookmarkGroups)
        case "addBookmark":
            if app.preferences.sidebarShowAddBookmark != false {
                let dragItem = SidebarDragItem.section(sectionID)
                Button { app.addBookmark() } label: { row("收藏当前文件夹", symbol: "star") }
                    .opacity(dragSession.dragging == dragItem ? 0.35 : 1)
                    .contentShape(.dragPreview, RoundedRectangle(cornerRadius: 8))
                    .onDrag { dragSession.begin(dragItem) }
                    .onDrop(of: [.plainText], delegate: sectionDropDelegate(for: sectionID))
            }
        case "devices":
            devicesSection(sectionID, orderedVolumes)
        case "quickActions":
            if app.preferences.sidebarShowQuickActions != false && !app.session.quickActions.isEmpty {
                section("快捷启动", sectionID: sectionID) {
                    ForEach(app.session.quickActions) { a in
                        let dragItem = SidebarDragItem.quickAction(a.id)
                        Button { app.run(a) } label: { row(a.name, symbol: a.symbol) }
                            .opacity(dragSession.dragging == dragItem ? 0.35 : 1)
                            .contentShape(.dragPreview, RoundedRectangle(cornerRadius: 8))
                            .onDrag { dragSession.begin(dragItem) }
                            .onDrop(of: [.plainText], delegate: SidebarReorderDropDelegate(
                                target: dragItem,
                                reduceMotion: reduceMotion,
                                canAccept: { if case .quickAction = $0 { return true }; return false },
                                onMove: { source in
                                    guard case .quickAction(let sourceID) = source else { return }
                                    if SidebarReorder.move(&app.session.quickActions, from: sourceID.uuidString, to: a.id.uuidString, id: { $0.id.uuidString }) {
                                        app.changed()
                                    }
                                }
                            ))
                    }
                }
            }
        case "recent":
            if app.preferences.sidebarShowRecent != false && !app.session.recent.isEmpty {
                section("最近访问", sectionID: sectionID) {
                    ForEach(Array(app.session.recent.prefix(recentLimit)), id: \.self) { path in
                        recentButton(path)
                    }
                }
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder private func workspacesSection(_ sectionID: String) -> some View {
        if app.preferences.sidebarShowWorkspaces != false {
            section("工作区", sectionID: sectionID) {
                ForEach(app.session.workspaces) { w in
                    let selected = w.id == app.workspace.id
                    let item = SidebarDragItem.workspace(w.id)
                    Button { app.switchWorkspace(w.id) } label: { row(w.name, symbol: "rectangle.split.2x2", marker: w.color, selected: selected) }
                        .opacity(dragSession.dragging == item ? 0.35 : 1)
                        .contentShape(.dragPreview, RoundedRectangle(cornerRadius: 8))
                        .onDrag { dragSession.begin(item) }
                        .onDrop(of: [.plainText], delegate: SidebarReorderDropDelegate(
                            target: item,
                            reduceMotion: reduceMotion,
                            canAccept: { if case .workspace = $0 { return true }; return false },
                            onMove: { source in
                                guard case .workspace(let sourceID) = source else { return }
                                if SidebarReorder.move(&app.session.workspaces, from: sourceID.uuidString, to: w.id.uuidString, id: { $0.id.uuidString }) {
                                    app.changed()
                                }
                            }
                        ))
                        .contextMenu {
                            Button("在窗口中打开") { app.windowCoordinator?.openWorkspace(w.id) }
                            Button("重命名…") { if let n = app.prompt("工作区名称", initial: w.name), let i = app.session.workspaces.firstIndex(where: { $0.id == w.id }) { app.session.workspaces[i].name = n; app.changed() } }
                            Menu("颜色") { ForEach(Palette.names, id: \.self) { c in Button(c) { if let i = app.session.workspaces.firstIndex(where: { $0.id == w.id }) { app.session.workspaces[i].color = c; app.changed() } } } }
                            if app.session.workspaces.count > 1 { Button("移除工作区") { app.removeWorkspace(w.id) } }
                        }
                }
                Button { app.addWorkspace() } label: { row("新建工作区", symbol: "plus") }
            }
        }
    }

    @ViewBuilder private func favoritesSection(_ sectionID: String, _ allBuiltinNames: [String], _ visibleBuiltins: [(String, String, URL, Bool)]) -> some View {
        if app.preferences.sidebarShowFavorites != false && !visibleBuiltins.isEmpty {
            section("常用位置", sectionID: sectionID) {
                ForEach(visibleBuiltins, id: \.0) { item in
                    let dragItem = SidebarDragItem.location(item.0)
                    location(item.0, item.1, item.2)
                        .opacity(dragSession.dragging == dragItem ? 0.35 : 1)
                        .contentShape(.dragPreview, RoundedRectangle(cornerRadius: 8))
                        .onDrag { dragSession.begin(dragItem) }
                        .onDrop(of: [.plainText], delegate: SidebarReorderDropDelegate(
                            target: dragItem,
                            reduceMotion: reduceMotion,
                            canAccept: { if case .location = $0 { return true }; return false },
                            onMove: { source in
                                guard case .location(let sourceName) = source else { return }
                                var order = allBuiltinNames
                                if SidebarReorder.move(&order, from: sourceName, to: item.0, id: { $0 }) {
                                    app.preferences.sidebarLocationOrder = order
                                }
                            }
                        ))
                }
            }
        }
    }

    @ViewBuilder private func bookmarksSection(_ sectionID: String, _ orderedBookmarkGroups: [String]) -> some View {
        if app.preferences.sidebarShowBookmarks != false && !orderedBookmarkGroups.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(orderedBookmarkGroups, id: \.self) { group in
                    let groupDrag = SidebarDragItem.bookmarkGroup(group)
                    SidebarSection(title: group, onHeaderDrag: { dragSession.begin(groupDrag) }, content:
                        ForEach(app.session.bookmarks.filter { $0.group == group }) { b in
                            bookmarkButton(b)
                        }
                    )
                    .opacity(dragSession.dragging == groupDrag ? 0.35 : 1)
                    .onDrop(of: [.plainText], delegate: SidebarReorderDropDelegate(
                        target: groupDrag,
                        reduceMotion: reduceMotion,
                        canAccept: { if case .bookmarkGroup = $0 { return true }; return false },
                        onMove: { source in
                            guard case .bookmarkGroup(let sourceGroup) = source else { return }
                            var order = orderedBookmarkGroups
                            if SidebarReorder.move(&order, from: sourceGroup, to: group, id: { $0 }) {
                                app.preferences.sidebarBookmarkGroupOrder = order
                            }
                        }
                    ))
                }
            }
            .opacity(dragSession.dragging == .section(sectionID) ? 0.35 : 1)
            .onDrop(of: [.plainText], delegate: sectionDropDelegate(for: sectionID))
        }
    }

    @ViewBuilder private func devicesSection(_ sectionID: String, _ orderedVolumes: [URL]) -> some View {
        if app.preferences.sidebarShowDevices != false {
            section("设备与连接", sectionID: sectionID) {
                ForEach(orderedVolumes, id: \.path) { url in
                    let dragItem = SidebarDragItem.volume(url.path)
                    location(url.lastPathComponent, "externaldrive", url)
                        .opacity(dragSession.dragging == dragItem ? 0.35 : 1)
                        .contentShape(.dragPreview, RoundedRectangle(cornerRadius: 8))
                        .onDrag { dragSession.begin(dragItem) }
                        .onDrop(of: [.plainText], delegate: SidebarReorderDropDelegate(
                            target: dragItem,
                            reduceMotion: reduceMotion,
                            canAccept: { if case .volume = $0 { return true }; return false },
                            onMove: { source in
                                guard case .volume(let sourcePath) = source else { return }
                                var order = orderedVolumes.map(\.path)
                                if SidebarReorder.move(&order, from: sourcePath, to: url.path, id: { $0 }) {
                                    app.preferences.sidebarVolumeOrder = order
                                }
                            }
                        ))
                }
                ForEach(app.session.connections) { conn in
                    let remoteURL = RemoteLocation(remote: conn.remote, path: "").url
                    let selected = RemoteLocation.parse(controls.path)?.remote == conn.remote
                    let dragItem = SidebarDragItem.connection(conn.id)
                    Button { app.activePane.navigate(remoteURL) } label: {
                        row(conn.name, symbol: "externaldrive.connected.to.line.below", selected: selected)
                    }
                    .opacity(dragSession.dragging == dragItem ? 0.35 : 1)
                    .contentShape(.dragPreview, RoundedRectangle(cornerRadius: 8))
                    .onDrag { dragSession.begin(dragItem) }
                    .onDrop(of: [.plainText], delegate: SidebarReorderDropDelegate(
                        target: dragItem,
                        reduceMotion: reduceMotion,
                        canAccept: { if case .connection = $0 { return true }; return false },
                        onMove: { source in
                            guard case .connection(let sourceID) = source else { return }
                            if SidebarReorder.move(&app.session.connections, from: sourceID.uuidString, to: conn.id.uuidString, id: { $0.id.uuidString }) {
                                app.changed()
                            }
                        }
                    ))
                    .contextMenu {
                        Button("在新标签页中打开") { app.activePane.newTab(remoteURL) }
                        Button("在新窗口中打开") { app.windowCoordinator?.newWindow(from: app, at: remoteURL) }
                        Button("管理服务器与云存储…") { app.sheet = .servers }
                    }
                }
                Button { app.sheet = .servers } label: { row("服务器与云存储", symbol: "network") }
            }
        }
    }

    private func bookmarkButton(_ b: Bookmark) -> some View {
        let selected = b.path == controls.path
        let dragItem = SidebarDragItem.bookmark(b.id)
        return Button { app.activePane.navigate(URL(fileURLWithPath: b.path)) } label: { row(b.name, symbol: b.symbol, marker: b.color, selected: selected) }
            .opacity(dragSession.dragging == dragItem ? 0.35 : 1)
            .contentShape(.dragPreview, RoundedRectangle(cornerRadius: 8))
            .onDrag { dragSession.begin(dragItem) }
            .onDrop(of: [.plainText], delegate: SidebarReorderDropDelegate(
                target: dragItem,
                reduceMotion: reduceMotion,
                canAccept: { if case .bookmark = $0 { return true }; return false },
                onMove: { source in
                    guard case .bookmark(let sourceID) = source else { return }
                    if let sourceIndex = app.session.bookmarks.firstIndex(where: { $0.id == sourceID }),
                       app.session.bookmarks[sourceIndex].group != b.group {
                        app.session.bookmarks[sourceIndex].group = b.group
                    }
                    if SidebarReorder.move(&app.session.bookmarks, from: sourceID.uuidString, to: b.id.uuidString, id: { $0.id.uuidString }) {
                        app.changed()
                    }
                }
            ))
            .contextMenu {
                bookmarkMenu(b)
            }
    }

    @ViewBuilder private func bookmarkMenu(_ b: Bookmark) -> some View {
        Button("在新标签页中打开") { app.activePane.newTab(URL(fileURLWithPath: b.path)) }
        Button("编辑名称…") { if let name = app.prompt("名称", initial: b.name), let i = app.session.bookmarks.firstIndex(where: { $0.id == b.id }) { app.session.bookmarks[i].name = name; app.changed() } }
        Button("更改分组…") { if let group = app.prompt("分组", initial: b.group), let i = app.session.bookmarks.firstIndex(where: { $0.id == b.id }) { app.session.bookmarks[i].group = group; app.changed() } }
        Menu("颜色") { ForEach(Palette.names, id: \.self) { color in Button(color) { if let i = app.session.bookmarks.firstIndex(where: { $0.id == b.id }) { app.session.bookmarks[i].color = color; app.changed() } } } }
        Button("移除收藏") { app.session.bookmarks.removeAll { $0.id == b.id }; app.changed() }
    }

    private func recentButton(_ path: String) -> some View {
        Button { app.openPaths([URL(fileURLWithPath: path, isDirectory: false)], in: app.activePane) } label: { row(URL(fileURLWithPath: path, isDirectory: false).lastPathComponent, symbol: "clock") }.help(path)
            .opacity(dragSession.dragging == .recent(path) ? 0.35 : 1)
            .contentShape(.dragPreview, RoundedRectangle(cornerRadius: 8))
            .onDrag { dragSession.begin(.recent(path)) }
            .onDrop(of: [.plainText], delegate: SidebarReorderDropDelegate(
                target: .recent(path),
                reduceMotion: reduceMotion,
                canAccept: { if case .recent = $0 { return true }; return false },
                onMove: { source in
                    guard case .recent(let origin) = source else { return }
                    if SidebarReorder.move(&app.session.recent, from: origin, to: path, id: { $0 }) {
                        app.changed()
                    }
                }
            ))
    }

    private func sectionDropDelegate(for sectionID: String) -> SidebarReorderDropDelegate {
        SidebarReorderDropDelegate(
            target: .section(sectionID),
            reduceMotion: reduceMotion,
            canAccept: { if case .section = $0 { return true }; return false },
            onMove: { source in
                guard case .section(let sourceSection) = source else { return }
                var order = SidebarReorder.ordered(
                    SidebarReorder.defaultSections,
                    savedOrder: app.preferences.sidebarSectionOrder,
                    id: { $0 }
                )
                if SidebarReorder.move(&order, from: sourceSection, to: sectionID, id: { $0 }) {
                    app.preferences.sidebarSectionOrder = order
                }
            }
        )
    }

    func refreshDevices() async {
        let cloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        let result = await Task.detached {
            let vols = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsBrowsableKey], options: [.skipHiddenVolumes]) ?? []).filter { (try? $0.resourceValues(forKeys: [.volumeIsBrowsableKey]).volumeIsBrowsable) != false }
            let hasCloud = FileManager.default.fileExists(atPath: cloud.path)
            let remotes = (try? RemoteEngine.remotes()) ?? []
            return (vols, hasCloud, remotes)
        }.value
        volumes = result.0; hasCloud = result.1
        var added = false
        for name in result.2 where !app.session.connections.contains(where: { $0.remote == name }) {
            app.session.connections.append(RemoteConnection(name: name, remote: name))
            added = true
        }
        if added { app.changed() }
    }
    func section<C: View>(_ title: String, sectionID: String, @ViewBuilder content: () -> C) -> some View {
        let dragItem = SidebarDragItem.section(sectionID)
        return SidebarSection(title: title, onHeaderDrag: { dragSession.begin(dragItem) }, content: content())
            .opacity(dragSession.dragging == dragItem ? 0.35 : 1)
            .onDrop(of: [.plainText], delegate: sectionDropDelegate(for: sectionID))
    }
    func location(_ name: String, _ symbol: String, _ url: URL) -> some View {
        let selected = controls.path == url.path
        return Button { app.activePane.navigate(url) } label: { row(name, symbol: symbol, selected: selected, shortcut: true) }
            .modifier(SidebarTabShortcut { app.activePane.newTab(url) })
            .contextMenu { Button("在新标签页中打开") { app.activePane.newTab(url) }; Button("在新窗口中打开") { app.windowCoordinator?.newWindow(from: app, at: url) }; Button("添加到收藏") { app.addBookmark(url) } }
    }
    func row(_ text: String, symbol: String, marker: String? = nil, selected: Bool = false, shortcut: Bool = false) -> some View {
        let windowActive = controlActiveState != .inactive
        return HStack(spacing: 8) {
            Image(systemName: symbol).symbolRenderingMode(.monochrome).symbolVariant(.none)
                .font(FinderMetrics.sidebarSymbol).frame(width: 20)
                .foregroundStyle(windowActive ? (selected ? FinderMetrics.selectedSidebarBlue : FinderMetrics.sidebarBlue) : FindxAppearance.iconInactive)
            Text(text).lineLimit(1).truncationMode(.middle)
                .font(FinderMetrics.sidebarText(selected: selected))
                .foregroundStyle(windowActive ? Color.primary : FindxAppearance.textInactive)
            Spacer(minLength: 0)
            if let marker, marker != "blue" { Circle().fill(windowActive ? Palette.color(marker) : FindxAppearance.iconInactive).frame(width: 6, height: 6) }
        }
        .padding(.leading, 9).padding(.trailing, shortcut ? 28 : 9).frame(height: 32)
        .background(Color.primary.opacity(selected ? (windowActive ? 0.065 : 0.045) : 0), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(selected ? (windowActive ? 0.055 : 0.03) : 0), lineWidth: 1).allowsHitTesting(false))
        .contentShape(Rectangle()).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
private final class PureGaussianBackdropView: NSView {
    private let backdrop: CALayer
    private let edgeMask = CAGradientLayer()
    init(radius: CGFloat) {
        if let cls = NSClassFromString("CABackdropLayer") as? CALayer.Type {
            let layer = cls.init()
            if let filterCls = NSClassFromString("CAFilter") as? NSObject.Type {
                let selector = NSSelectorFromString("filterWithType:")
                if filterCls.responds(to: selector),
                   let filter = filterCls.perform(selector, with: "gaussianBlur")?.takeUnretainedValue() as? NSObject {
                    filter.setValue(radius, forKey: "inputRadius")
                    filter.setValue(true, forKey: "inputNormalizeEdges")
                    layer.filters = [filter]
                }
            }
            self.backdrop = layer
        } else {
            self.backdrop = CALayer()
        }
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        // AppKit's unflipped layer starts at the bottom. Fade the blur itself
        // over the last 12 points, including 6 points below the strip.
        edgeMask.startPoint = CGPoint(x: 0.5, y: 0)
        edgeMask.endPoint = CGPoint(x: 0.5, y: 1)
        edgeMask.colors = [0, 0.15, 0.5, 0.85, 1].map { NSColor.black.withAlphaComponent($0).cgColor }
        backdrop.mask = edgeMask
        layer?.addSublayer(backdrop)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.frame = bounds
        edgeMask.frame = bounds
        edgeMask.endPoint.y = 12 / max(12, bounds.height)
        CATransaction.commit()
    }
}

private struct TabBackdropBlur: NSViewRepresentable {
    var radius: CGFloat = 7
    func makeNSView(context: Context) -> PureGaussianBackdropView { PureGaussianBackdropView(radius: radius) }
    func updateNSView(_ nsView: PureGaussianBackdropView, context: Context) {}
}

struct FilePaneView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var pane: PaneModel
    @ObservedObject private var tabDrag = TabDragSession.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState
    @State var targeted = false
    @State var tabTargeted = false
    @State private var tabCopyDrop = false
    @State private var dropInsertBefore: UUID?
    @FocusState var addressFocus: Bool
    @FocusState var searchFocus: Bool
    private var windowActive: Bool { controlActiveState != .inactive }
    var active: Bool { app.focusedPane == pane.id }
    var visible: [FileItem] { pane.displayedItems }
    private var shouldShowStatusBar: Bool {
        switch app.preferences.statusBarMode ?? "active" {
        case "all": return true
        case "hidden": return false
        default: return active
        }
    }
    private var shouldShowBottomBar: Bool {
        showPathBar || shouldShowStatusBar
    }
    var body: some View {
        VStack(spacing: 0) {
            if !scrollUnderTabs { Color.clear.frame(height: Self.tabAreaHeight) }
            if pane.editingAddress { addressEditor }
            if pane.renderedSearch { searchBar.disabled(pane.transitioning) }
            fileArea.allowsHitTesting(!pane.transitioning)
            if shouldShowBottomBar {
                statusBar
                    .overlay(alignment: .top) {
                        Rectangle().fill(FindxAppearance.divider).frame(height: FindxAppearance.dividerWidth).allowsHitTesting(false)
                    }
                    .contentShape(Rectangle())
                    .contextMenu { FolderMenuContents(pane: pane, folder: pane.url) }
            }
        }
        .background(.background, ignoresSafeAreaEdges: [])
        .overlay(alignment: .top) { tabBar }
        .overlay { PaneScrollMonitor(app: app).allowsHitTesting(false).accessibilityHidden(true) }
        .overlay { if targeted { Rectangle().strokeBorder(app.accent, lineWidth: 2).allowsHitTesting(false) } }
        .onDrop(of: [.findxTab, .fileURL, .findxRemote], delegate: PaneDropDelegate(app: app, pane: pane, fileTargeted: $targeted, tabTargeted: $tabTargeted, copyMode: $tabCopyDrop, insertBeforeTab: $dropInsertBefore))
        .simultaneousGesture(TapGesture().onEnded { app.focus(pane) })
        .onChange(of: pane.editingAddress) { _, value in if value { addressFocus = true } }
        .onChange(of: pane.searchVisible) { _, value in if value { searchFocus = true } else { pane.query = "" } }
        .onChange(of: tabDrag.draggingTab) { _, activeDrag in
            if activeDrag == nil {
                tabTargeted = false
                tabCopyDrop = false
                dropInsertBefore = nil
            }
        }
        .onChange(of: pane.state.tabs.map(\.id)) { _, _ in
            if tabDrag.draggingTab == nil {
                tabTargeted = false
                tabCopyDrop = false
                dropInsertBefore = nil
            }
        }
    }
    @State private var hoveredTab: UUID?
    @State private var tabsOverflow = false
    @Environment(\.colorScheme) private var tabScheme

    private static let tabHeight: CGFloat = 24
    private static let tabRim: CGFloat = 2
    private static let tabSpacing: CGFloat = 2
    private static let tabInset: CGFloat = 6
    private static let tabBackdropHeight = tabInset + tabHeight + 2 * tabRim
    private static let tabAreaHeight = tabBackdropHeight + 3
    private var showPathBar: Bool {
        app.preferences.showPathBar == true
    }
    private var scrollUnderTabs: Bool {
        guard !visible.isEmpty, pane.renderedError == nil, !pane.editingAddress, !pane.renderedSearch else { return false }
        switch pane.renderedTab.view {
        case .icons, .columns: return true
        case .list: return app.preferences.showListColumns != true
        case .gallery: return false
        }
    }

    private func tabButton(_ tab: TabState, width: CGFloat?, divider: Bool) -> some View {
        let selected = tab.id == pane.renderedTab.id
        let hovered = hoveredTab == tab.id
        let isDragging = tabDrag.isSource(pane: pane.id, tab: tab.id)
        let isLanded = tabDrag.landedTab == tab.id
        let isInsertTarget = tabDrag.draggingTab != nil && dropInsertBefore == tab.id
        let remote = RemoteLocation.parse(tab.path)
        let title = tab.title ?? remote?.title ?? URL(fileURLWithPath: tab.path, isDirectory: true).lastPathComponent
        let fill = tabScheme == .dark ? Color(white: 0.34) : Color.white
        let label = HStack(spacing: 4) {
            if tab.pinned { Image(systemName: "pin.fill") }
            if remote != nil { Image(systemName: "network") }
            if let color = tab.color { Circle().fill(windowActive ? Palette.color(color) : FindxAppearance.iconInactive).frame(width: 6, height: 6) }
            Text(title).lineLimit(1).truncationMode(.middle)
            if tab.locked { Image(systemName: "lock.fill") }
        }
        .font(FinderMetrics.caption)
        .padding(.horizontal, min(21, (width ?? 140) * 0.15))
        .frame(minWidth: width, maxWidth: width ?? .infinity, minHeight: Self.tabHeight, maxHeight: Self.tabHeight)
        return label
        .foregroundStyle(
            !windowActive
                ? FindxAppearance.textInactive
                : (selected && active
                    ? (tabScheme == .dark ? Color.white : Color.black)
                    : Color(white: tabScheme == .dark ? 0.72 : 0.50))
        )
        .background(selected ? fill : Color.primary.opacity(windowActive && hovered ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(windowActive ? 0.055 : 0.03), lineWidth: 1).allowsHitTesting(false)
            }
            if isLanded {
                RoundedRectangle(cornerRadius: 6).strokeBorder(app.accent.opacity(0.85), lineWidth: 1.5).allowsHitTesting(false)
            }
        }
        .overlay(alignment: .leading) {
            if isInsertTarget {
                RoundedRectangle(cornerRadius: 1).fill(app.accent).frame(width: 2.5, height: 18).padding(.leading, 1).allowsHitTesting(false)
            }
        }
        .overlay(alignment: .trailing) {
            if divider { Rectangle().fill(FindxAppearance.divider).frame(width: FindxAppearance.dividerWidth, height: 15).allowsHitTesting(false) }
        }
        // Keep drag geometry and the drop target alive without painting a second tab.
        .opacity(isDragging ? 0 : 1)
        .animation(nil, value: isDragging)
        .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82), value: isLanded)
        .animation(reduceMotion ? nil : .spring(response: 0.18, dampingFraction: 0.86), value: isInsertTarget)
        .contentShape(Rectangle())
        .onTapGesture { app.focus(pane); pane.activate(tab.id) }
        .contentShape(.dragPreview, RoundedRectangle(cornerRadius: 6))
        .onDrag { tabProvider(tab, pane: pane.id, app: app) } preview: {
            label
                .foregroundStyle(.primary)
                .background(FindxAppearance.surface, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(FindxAppearance.divider, lineWidth: 1))
                .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .contentShape(.dragPreview, RoundedRectangle(cornerRadius: 6))
        }
        .overlay(alignment: .leading) {
            if !isDragging && !tab.pinned && pane.state.tabs.count > 1 {
                Button {
                    if hoveredTab == tab.id { hoveredTab = nil }
                    pane.closeTab(tab.id)
                } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .medium))
                        .frame(width: 20, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(TabCloseButtonStyle())
                .padding(.leading, 2)
                .opacity(hovered ? 1 : 0)
                .allowsHitTesting(hovered)
                .accessibilityLabel("关闭标签")
            }
        }
        .onHover { inside in
            if inside { hoveredTab = tab.id }
            else if hoveredTab == tab.id { hoveredTab = nil }
        }
        .help(tab.path)
        .onDrop(of: [.findxTab], delegate: TabItemDropDelegate(app: app, pane: pane, tab: tab.id, tabTargeted: $tabTargeted, copyMode: $tabCopyDrop, insertBeforeTab: $dropInsertBefore))
        .contextMenu {
            Button(tab.pinned ? "取消固定" : "固定标签") { if let i = pane.state.tabs.firstIndex(where: { $0.id == tab.id }) { pane.state.tabs[i].pinned.toggle() } }
            Button("重命名标签…") { if let n = app.prompt("标签名称", initial: tab.title ?? ""), let i = pane.state.tabs.firstIndex(where: { $0.id == tab.id }) { pane.state.tabs[i].title = n.isEmpty ? nil : n } }
            Button("复制标签") { pane.duplicateTab(tab.id) }
            Button("移至新窗口") { app.windowCoordinator?.detachTab(tab.id, from: app) }
            Menu("移至工作区") { ForEach(app.session.workspaces.filter { $0.id != app.workspaceID }) { workspace in Button(workspace.name) { app.windowCoordinator?.moveTab(tab.id, from: app, to: workspace.id) } } }
            Button("返回起始位置") { app.focus(pane); pane.activate(tab.id); pane.goToStart() }
            Menu("标签颜色") { ForEach(Palette.names, id: \.self) { color in Button(color) { if let i = pane.state.tabs.firstIndex(where: { $0.id == tab.id }) { pane.state.tabs[i].color = color } } }; Button("默认") { if let i = pane.state.tabs.firstIndex(where: { $0.id == tab.id }) { pane.state.tabs[i].color = nil } } }
            Menu("移至窗格") { ForEach(app.panes.filter { $0.id != pane.id }) { target in Button(target.tab.title ?? target.url.lastPathComponent) { app.transferTab(tab.id, to: target.id) } } }
            Button("保存当前标签组…") { app.saveTabGroup(pane) }
            Menu("恢复标签组") { ForEach(app.library.groups) { group in Button(group.name) { app.restoreTabGroup(group, in: pane) } } }
            Button("重新打开关闭的标签") { pane.reopenTab() }.disabled((pane.state.closedTabs ?? []).isEmpty)
            Button("关闭标签") { pane.closeTab(tab.id) }.disabled(tab.pinned || pane.state.tabs.count == 1)
        }
    }

    private func ghostTabButton(title: String, width: CGFloat?) -> some View {
        HStack(spacing: 4) {
            Image(systemName: tabCopyDrop ? "plus.rectangle.on.rectangle" : "arrow.right.to.line")
                .font(.system(size: 10, weight: .medium))
            Text(title).lineLimit(1).truncationMode(.middle)
        }
        .font(FinderMetrics.caption)
        .foregroundStyle(app.accent)
        .padding(.horizontal, 14)
        .frame(minWidth: width, maxWidth: width ?? .infinity, minHeight: Self.tabHeight, maxHeight: Self.tabHeight)
        .background(app.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(app.accent.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        )
        .allowsHitTesting(false)
    }

    private func tabStripRow(tabs: [TabState], selected: UUID, showGhost: Bool, width: CGFloat?) -> some View {
        HStack(spacing: Self.tabSpacing) {
            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                let next = index + 1 < tabs.count ? tabs[index + 1].id : nil
                let divider = next != nil && next != selected && tab.id != selected
                    && next != hoveredTab && tab.id != hoveredTab
                tabButton(tab, width: width, divider: divider).id(tab.id)
            }
            if showGhost {
                ghostTabButton(title: tabDrag.draggingTitle ?? "新标签页", width: width)
                    .id("ghost-tab")
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.84), value: tabs.map(\.id))
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.84), value: showGhost)
    }

    private var tabStrip: some View {
        let tabs = visibleTabs
        let selected = pane.renderedTab.id
        let showGhost = tabDrag.draggingTab != nil && tabTargeted && tabDrag.sourcePane != pane.id && dropInsertBefore == nil
        let total = max(1, tabs.count + (showGhost ? 1 : 0))
        return Group {
            if tabsOverflow && total > 1 {
                ScrollViewReader { scroll in
                    ScrollView(.horizontal, showsIndicators: false) {
                        tabStripRow(tabs: tabs, selected: selected, showGhost: showGhost, width: 76)
                    }
                    .onChange(of: selected, initial: true) { _, id in scroll.scrollTo(id) }
                    .onChange(of: showGhost) { _, shown in if shown { scroll.scrollTo("ghost-tab") } }
                }
            } else {
                tabStripRow(tabs: tabs, selected: selected, showGhost: showGhost, width: nil)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.tabHeight)
        .onGeometryChange(for: Bool.self) { proxy in
            total > 1 && proxy.size.width + 0.5 < CGFloat(total) * 76 + CGFloat(total - 1) * Self.tabSpacing
        } action: { tabsOverflow = $0 }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .padding(Self.tabRim)
    }

    var tabBar: some View {
        tabStrip
            .background(tabDrag.sourcePane == pane.id ? Color.clear : Color(white: tabScheme == .dark ? 0.16 : 0.91), in: RoundedRectangle(cornerRadius: 8))
            .padding([.top, .horizontal], Self.tabInset)
            .frame(height: Self.tabAreaHeight, alignment: .top)
            .background(alignment: .top) {
                if scrollUnderTabs {
                    TabBackdropBlur(radius: 7)
                        .overlay(
                            LinearGradient(
                                stops: [
                                    .init(color: FindxAppearance.surface.opacity(0.65), location: 0),
                                    .init(color: FindxAppearance.surface.opacity(0.21), location: 0.7),
                                    .init(color: .clear, location: 1)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(height: Self.tabBackdropHeight + 6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .onDrop(of: [.findxTab, .fileURL], delegate: TabBarDropDelegate(app: app, pane: pane, tabTargeted: $tabTargeted, copyMode: $tabCopyDrop, insertBeforeTab: $dropInsertBefore))
    }
    private var visibleTabs: [TabState] {
        let rendered = pane.renderedTab
        return pane.state.tabs.map { $0.id == rendered.id ? rendered : $0 }.sorted { $0.pinned && !$1.pinned }
    }
    var addressEditor: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                TextField("路径（支持 ~、相对路径或远程连接）", text: $pane.address).textFieldStyle(.plain).focused($addressFocus)
                    .onAppear { addressFocus = false; DispatchQueue.main.async { addressFocus = true } }
                    .onSubmit { let url = pane.resolvedAddress(knownRemotes: app.session.connections.map(\.remote)); pane.editingAddress = false; pane.navigate(url) }
                    .onExitCommand { pane.editingAddress = false }
                Button("✕") { pane.editingAddress = false }.buttonStyle(NoPressDimButtonStyle())
            }
            ForEach(pane.completions, id: \.path) { url in
                Button { pane.address = url.path + "/" } label: { Text(url.path).font(.system(size: 11)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading) }.buttonStyle(NoPressDimButtonStyle())
            }
        }.padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 7)).padding(.horizontal, 8).padding(.bottom, 4)
    }
    var searchBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("过滤当前文件夹", text: Binding(get: { pane.renderedQuery }, set: { pane.query = $0 })).textFieldStyle(.plain).focused($searchFocus)
                    .onAppear { searchFocus = false; DispatchQueue.main.async { searchFocus = true } }
                Button { pane.query = ""; pane.searchVisible = false } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(NoPressDimButtonStyle())
            }
            HStack { Picker("模式", selection: $pane.searchMode) { ForEach(SearchMode.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().controlSize(.mini).frame(maxWidth: 210); Toggle("子文件夹", isOn: $pane.recursive).toggleStyle(.checkbox).font(.system(size: 10)).onChange(of: pane.recursive) { _, _ in pane.reload() } }
        }.font(.system(size: 11)).padding(8).background((windowActive ? app.accent : Color.primary).opacity(0.05), ignoresSafeAreaEdges: [])
    }
    @ViewBuilder var fileArea: some View {
        Group {
            if let error = pane.renderedError {
                ContentUnavailableView { Label("无法打开此位置", systemImage: "folder.badge.questionmark") } description: { Text(error).font(.caption) } actions: { Button("选择其他文件夹") { app.focus(pane); app.chooseFolder() }; Button("重试") { pane.reload() } }
            } else if visible.isEmpty && !pane.transitioning && pane.presentationRevision == 0 && (pane.loading || pane.presenting) {
                Color.clear
            }
            else if visible.isEmpty { ContentUnavailableView(pane.renderedQuery.isEmpty ? "空文件夹" : "没有匹配的项目", systemImage: pane.renderedQuery.isEmpty ? "folder" : "magnifyingglass") }
            else {
                switch pane.renderedTab.view {
                case .list: listView
                case .icons: iconView
                case .columns: ColumnsView(pane: pane, topClearance: scrollUnderTabs ? Self.tabAreaHeight : 0).id(pane.renderedTab.id)
                case .gallery: galleryView
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .contextMenu {
            if visible.isEmpty || (pane.renderedTab.view != .list && pane.renderedTab.view != .columns) {
                FolderMenuContents(pane: pane, folder: pane.url)
            }
        }
    }
    var listView: some View {
        NativeFileList(
            pane: pane,
            topInset: scrollUnderTabs ? 0 : FinderMetrics.fileTopInset,
            tabClearance: scrollUnderTabs ? Self.tabAreaHeight : 0,
            pathHeader: nil
        )
    }
    var iconView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(pane.displayedGroups) { group in
                    if group.id != "all" { FileGroupHeader(group: group, pane: pane).padding(.horizontal, 4) }
                    if pane.tab.collapsedGroups?.contains(group.id) != true {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: FinderMetrics.gridIcon + 42), spacing: 8)], spacing: 12) {
                            ForEach(group.items) { item in iconCell(item) }
                        }
                    }
                }
            }.padding(10).padding(.top, scrollUnderTabs ? Self.tabAreaHeight : 0)
        }
        .focusable().onKeyPress(.upArrow) { moveSelection(-1); return .handled }.onKeyPress(.downArrow) { moveSelection(1); return .handled }
    }
    func iconCell(_ item: FileItem) -> some View {
        let isSelected = pane.renderedSelection.contains(item.url)
        return VStack(spacing: 7) {
            if item.isRemote || item.isFolder { FileIcon(url: item.url, size: FinderMetrics.gridIcon, isFolder: item.isFolder, revision: pane.presentationRevision) }
            else { FileThumbnail(url: item.url, size: FinderMetrics.gridIcon, revision: item.modified) }
            if pane.renameURL == item.url {
                InlineRename(pane: pane, item: item, size: FinderMetrics.gridText).frame(maxWidth: .infinity).frame(height: FinderMetrics.gridText * 2.5)
            } else {
                Text(item.name).font(.system(size: FinderMetrics.gridText, weight: .regular)).lineLimit(2).multilineTextAlignment(.center).frame(height: FinderMetrics.gridText * 2.5).fileTint(app.colors(for:item))
            }
        }
        .padding(8).frame(maxWidth: .infinity).background(isSelected ? (windowActive ? app.accent.opacity(0.18) : FindxAppearance.inactiveSelection) : .clear, in: RoundedRectangle(cornerRadius: 9)).opacity(item.isHidden ? 0.5 : 1).contentShape(Rectangle())
        .fileClick(item.url, select: { select(item) }, open: { app.open(item, pane: pane) })
        .onDrag { provider(item) }.contextMenu { FileContextMenu(pane: pane, urls: isSelected ? Array(pane.selection) : [item.url]) }
    }
    var galleryView: some View {
        VStack(spacing: 0) {
            if let item = pane.firstVisibleSelection.map({ visible[$0] }) ?? visible.first {
                Group {
                    if item.isRemote || item.isFolder { FileIcon(url: item.url, size: 96, isFolder: item.isFolder, revision: pane.presentationRevision) }
                    else { QuickLookView(url: item.url, revision: item.modified).id(item.url) }
                }
                .contextMenu { FileContextMenu(pane: pane, urls: pane.renderedSelection.contains(item.url) ? Array(pane.selection) : [item.url]) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            ScrollView(.horizontal) {
                LazyHStack(spacing: 10) {
                    ForEach(visible) { item in
                        let isSelected = pane.renderedSelection.contains(item.url)
                        VStack {
                            if item.isRemote || item.isFolder { FileIcon(url: item.url, size: FinderMetrics.galleryIcon, isFolder: item.isFolder, revision: pane.presentationRevision) }
                            else { FileThumbnail(url: item.url, size: FinderMetrics.galleryIcon, revision: item.modified) }
                            if pane.renameURL == item.url {
                                InlineRename(pane: pane, item: item, size: 11).frame(width: 80, height: 18)
                            } else {
                                Text(item.name).font(FinderMetrics.caption).lineLimit(1).fileTint(app.colors(for:item)).frame(width: 80)
                            }
                        }.padding(7).background(isSelected ? (windowActive ? app.accent.opacity(0.15) : FindxAppearance.inactiveSelection) : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .fileClick(item.url, select: { select(item) }, open: { app.open(item, pane: pane) })
                        .contextMenu { FileContextMenu(pane: pane, urls: isSelected ? Array(pane.selection) : [item.url]) }
                    }
                }.padding(8)
            }.frame(height: 110)
        }
    }
    var statusBar: some View {
        HStack(spacing: 12) {
            if showPathBar {
                PathBreadcrumbBar(pane: pane, showTopDivider: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Spacer(minLength: 4)
            }
            if shouldShowStatusBar {
                HStack(spacing: 10) {
                    Text(pane.renderedSelection.isEmpty ? "\(visible.count)" : "\(pane.renderedSelection.count)/\(visible.count)")
                        .lineLimit(1)
                    if pane.occupiedDeferred {
                        Button("计算大小") { pane.calculateOccupiedNow() }
                            .buttonStyle(NoPressDimButtonStyle())
                            .disabled(pane.transitioning)
                            .help("递归统计文件夹大小，可能需要授权访问子文件夹")
                    } else if pane.calculatingOccupied && pane.occupiedBytes == 0 {
                        Text("计算中…").lineLimit(1)
                    } else {
                        Text(Self.statusSize(pane.occupiedBytes) + (pane.calculatingOccupied ? "…" : "")).lineLimit(1)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .font(FinderMetrics.caption)
        .foregroundStyle(windowActive ? AnyShapeStyle(.secondary) : AnyShapeStyle(FindxAppearance.iconInactive))
        .padding(.leading, showPathBar ? 0 : 15)
        .padding(.trailing, 15)
        .frame(height: 28)
    }
    static func statusSize(_ bytes: Int64) -> String {
        if bytes < 1000 { return "\(bytes)B" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            .filter { !$0.isWhitespace }
    }

    func select(_ item: FileItem) {
        app.focus(pane)
        if NSEvent.modifierFlags.contains(.command) { if pane.selection.contains(item.url) { pane.selection.remove(item.url) } else { pane.selection.insert(item.url) } }
        else if NSEvent.modifierFlags.contains(.shift), let selected = pane.firstVisibleSelection, let end = pane.visiblePosition(item.url) { pane.selection.formUnion(visible[min(selected, end)...max(selected, end)].map(\.url)) }
        else { pane.selection = [item.url] }
    }
    func moveSelection(_ delta: Int) { guard !visible.isEmpty else { return }; let i = pane.firstVisibleSelection ?? -1; pane.selection = [visible[min(max(i + delta, 0), visible.count - 1)].url] }
    func provider(_ item: FileItem) -> NSItemProvider {
        app.focus(pane); app.windowCoordinator?.floatingShelf.beginDrag(from: app)
        if !pane.selection.contains(item.url) { pane.selection = [item.url] }
        if item.isRemote, let loc = pane.remoteLocation {
            let provider = NSItemProvider(); provider.suggestedName = item.name
            let files = pane.selected.map(\.remoteItem)
            app.hub.remoteDrag.register(RemoteSelection(remote: loc.remote, path: loc.path, files: files), on: provider)
            return provider
        }
        return NSItemProvider(object: item.url as NSURL)
    }
}
private struct PathWidthPreference: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
private struct PathBreadcrumbBar: View {
    @ObservedObject var pane: PaneModel
    var showTopDivider: Bool
    @Environment(\.controlActiveState) private var controlActiveState
    @State private var position = ScrollPosition(edge: .trailing)
    var body: some View {
        let windowActive = controlActiveState != .inactive
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(pane.breadcrumbs.enumerated()), id: \.offset) { index, crumb in
                    if index > 0 {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(windowActive ? AnyShapeStyle(.tertiary) : AnyShapeStyle(FindxAppearance.iconInactive))
                    }
                    BreadcrumbMenu(url: crumb, pane: pane)
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            .frame(height: 28)
        }
        .defaultScrollAnchor(.trailing, for: .initialOffset)
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            max(0, geometry.contentSize.width - geometry.containerSize.width)
        } action: { _, overflow in
            if overflow > 0 { position.scrollTo(edge: .trailing) }
        }
        .onChange(of: pane.renderedTab.path) { position.scrollTo(edge: .trailing) }
        .frame(height: 28)
        .overlay(alignment: .top) {
            if showTopDivider {
                Rectangle().fill(FindxAppearance.divider).frame(height: FindxAppearance.dividerWidth).allowsHitTesting(false)
            }
        }
    }
}
struct BreadcrumbMenu: NSViewRepresentable {
    @EnvironmentObject var app: AppModel
    @Environment(\.controlActiveState) private var controlActiveState
    let url: URL
    var pane: PaneModel
    func makeCoordinator() -> Coordinator { Coordinator(url: url, pane: pane, isActive: controlActiveState != .inactive) }
    func makeNSView(context: Context) -> NSButton {
        let button = BreadcrumbDropButton(frame: .zero)
        button.registerForDraggedTypes([.fileURL, RemoteDrag.pasteboardType])
        let c = context.coordinator
        button.onFiles = { [weak c, weak app] urls, move in guard let c, let app else { return }; app.focus(c.pane); app.transfer(urls, to: c.url, move: move) }
        button.onRemoteTicket = { [weak c, weak app] data, move in
            guard let c, let app, let selection = app.hub.remoteDrag.take(data) else { return }
            app.focus(c.pane)
            if let remoteDest = c.url.remoteLocation { app.transferRemote(selection, to: remoteDest, move: move) }
            else { app.downloadRemote(selection, to: c.url, move: move) }
        }
        button.isBordered = false; button.controlSize = .small; button.setButtonType(.momentaryChange)
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.target = context.coordinator; button.action = #selector(Coordinator.go)
        button.setContentHuggingPriority(.required, for: .horizontal)
        // Left click goes straight to the folder; right click lists its subfolders.
        let menu = NSMenu(); menu.delegate = context.coordinator; button.menu = menu
        context.coordinator.fill(menu); context.coordinator.style(button); context.coordinator.loadIcon(for: button); return button
    }
    func updateNSView(_ button: NSButton, context: Context) {
        let c = context.coordinator; c.pane = pane
        let active = controlActiveState != .inactive
        if c.url != url {
            c.url = url; c.isActive = active; c.folders = nil; c.loading = false; c.fill(button.menu!); c.style(button); c.loadIcon(for: button)
        } else if c.isActive != active {
            c.isActive = active; c.style(button); c.applyIcon(to: button)
        }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSButton, context: Context) -> CGSize? { nsView.intrinsicContentSize }
    @MainActor final class Coordinator: NSObject, NSMenuDelegate {
        var url: URL
        var pane: PaneModel
        var isActive: Bool
        var folders: [URL]?
        var loading = false
        private var rawIcon: NSImage?
        private var iconTask: Task<Void, Never>?
        init(url: URL, pane: PaneModel, isActive: Bool) { self.url = url; self.pane = pane; self.isActive = isActive }
        deinit { iconTask?.cancel() }
        var title: String { url.remoteLocation?.title ?? (url.path == "/" ? "Mac" : url.lastPathComponent) }
        func style(_ button: NSButton) {
            button.attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: isActive ? NSColor.labelColor : FindxAppearance.textInactiveNSColor])
            button.invalidateIntrinsicContentSize()
        }
        func applyIcon(to button: NSButton) {
            guard let source = rawIcon else { button.image = nil; return }
            let size = NSSize(width: 15, height: 15)
            let alpha: CGFloat = isActive ? 1.0 : 0.55
            button.image = NSImage(size: size, flipped: false) { rect in
                source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: alpha)
                return true
            }
            button.invalidateIntrinsicContentSize()
        }
        func loadIcon(for button: NSButton) {
            iconTask?.cancel()
            let targetURL = url
            // Reserve the leading icon before the bottom bar measures the path.
            rawIcon = IconCache.cached(targetURL) ?? NSImage(size: NSSize(width: 15, height: 15))
            applyIcon(to: button)
            iconTask = Task { [weak self, weak button] in
                let base = await IconCache.load(targetURL, isFolder: true)
                let tag: FinderTag? = (targetURL.isFileURL && targetURL.path != "/") ? await FinderTag.read(targetURL).first : nil
                guard !Task.isCancelled, let self, self.url == targetURL, let button else { return }
                self.rawIcon = tag?.folderIcon(base, size: 15) ?? base
                self.applyIcon(to: button)
            }
        }
        @objc func go() { pane.navigate(url) }
        func fill(_ menu: NSMenu) {
            menu.removeAllItems()
            menu.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
            menu.addItem(FileMenuItem(title: "打开此位置") { [weak self] in guard let self else { return }; pane.navigate(url) })
            if let folders, !folders.isEmpty {
                menu.addItem(.separator())
                for folder in folders { let item = FileMenuItem(title: folder.lastPathComponent) { [weak self] in self?.pane.navigate(folder) }; item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil); menu.addItem(item) }
            }
        }
        func menuNeedsUpdate(_ menu: NSMenu) {
            guard folders == nil, !loading else { return }; loading = true; let url = url
            Task {
                let result: [URL]
                if let remote = url.remoteLocation {
                    result = await Task.detached(priority: .userInitiated) {
                        ((try? RemoteEngine.list(remote: remote.remote, path: remote.path)) ?? []).filter(\.IsDir).map { remote.child($0.Name).url }
                    }.value
                } else {
                    result = await Task.detached(priority: .userInitiated) { DirectoryNames.folders(in: url) }.value
                }
                guard self.url == url else { return }; folders = result; loading = false; fill(menu)
            }
        }
    }
}
struct FileContextMenu: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var pane: PaneModel
    let urls: [URL]
    var columnItem: FileItem? = nil
    func focus() {
        app.focus(pane)
        if let columnItem { pane.selectColumnItem(columnItem) }
        else { pane.selection = Set(urls) }
    }
    var body: some View {
        Group {
            if pane.isRemote, let loc = pane.remoteLocation {
                let items = pane.items.filter { urls.contains($0.url) }
                let selection = RemoteSelection(remote: loc.remote, path: loc.path, files: items.map(\.remoteItem))
                Button("打开") { focus(); app.openPaths(urls, in: pane) }
                if app.panes.count > 1 {
                    Button("复制到另一窗格") { focus(); app.opposite(move: false) }
                    Button("移动到另一窗格") { focus(); app.opposite(move: true) }
                }
                Button("下载到…") { focus(); app.chooseFolder { app.downloadRemote(selection, to: $0) } }
                Divider()
                Button("复制") { focus(); app.copy() }
                Button("剪切") { focus(); app.copy(move: true) }
                if items.count == 1 { Button("重命名…") { focus(); app.renameRemoteSelection(pane) } }
                Button("复制远程路径") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(items.map { RemoteEngine.endpoint(loc.remote, RemoteEngine.child(loc.path, $0.name)) }.joined(separator: "\n"), forType: .string)
                }
                Divider()
                Button("删除远程项目…", role: .destructive) { focus(); app.trash(urls) }
            } else {
                ContextMenuNodesView(nodes: CommandLayout.resolvedContextTree(in: app.session), renderAction: { id in action(id) })
            }
        }.disabled(urls.isEmpty)
    }
    @ViewBuilder private func action(_ id: String) -> some View {
        switch id {
        case "open":
            Button("打开") { focus(); app.openPaths(urls, in: pane) }
            if urls.count == 1, let url = urls.first, columnItem?.isFolder ?? (pane.visiblePosition(url).map { pane.displayedItems[$0].isFolder } ?? false) {
                Button("在新标签页中打开") { focus(); pane.newTab(url) }
            } else if urls.count == 1, let url = urls.first {
                Menu("打开方式") {
                    ForEach(NSWorkspace.shared.urlsForApplications(toOpen: url), id: \.self) { target in
                        Button(target.deletingPathExtension().lastPathComponent) { focus(); app.openItem(url, with: target) }
                    }
                    Divider()
                    Button("其他…") { focus(); app.openItem(url, with: nil) }
                }
            }
            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
            Button("显示简介") { focus(); app.showItemInfo(urls) }
        case "quicklook": Button("快速查看") { focus(); PreviewController.shared.show(urls) }
        case "copy": Button("制作副本") { focus(); app.duplicateItems(urls) }; Button("复制") { focus(); app.copy() }; Button("复制到另一窗格") { focus(); app.opposite(move: false) }; Button("复制到…") { focus(); app.chooseFolder { app.transfer(urls, to: $0, move: false) } }; Button("复制路径") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string) }
        case "move": Button("剪切") { focus(); app.copy(move: true) }; Button("移动到…") { focus(); app.chooseFolder { app.transfer(urls, to: $0, move: true) } }
        case "rename": Button(urls.count == 1 ? "重命名" : "批量重命名…") {
            focus()
            if urls.count == 1 { app.beginInlineRename() } else { app.sheet = .rename }
        }
        case "stash": Button("添加到暂存架") { app.stash(urls) }
        case "archive": Button("压缩／浏览归档…") { focus(); app.sheet = .archive }
        case "hash": Button("计算与比较哈希值…") { focus(); app.hashes(urls) }
        case "link": Button("创建符号链接") { focus(); app.link() }; Button("制作替身") { focus(); app.createAliases() }
        case "tag": Menu("访达标签") { ForEach(["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray"], id: \.self) { t in Button(t) { focus(); app.setTag(t) } }; Button("移除标签") { focus(); app.setTag(nil) } }
        case "trash": Button("移到废纸篓", role: .destructive) { focus(); app.trash(urls) }
        case "editText": if urls.count == 1, let url = urls.first, TextFileEngine.canEdit(url) { Button("编辑文本／Markdown…") { focus(); app.editText(url) } }
        case "media": if MediaAction.allCases.contains(where: { $0.accepts(urls) }) { Menu("图像与 PDF") { MediaMenu(urls: urls) } }
        case "fileIcon": Menu("文件图标") { Button("设置文件图标…") { focus(); app.chooseFileIcon(urls) }; Button("还原默认图标") { focus(); app.changeFileIcon(urls, source: nil) } }
        case "quickLaunch": Menu("快捷启动") { Button("在终端打开") { focus(); app.launch(terminal: true) }; Button("在编辑器打开") { focus(); app.launch(terminal: false) }; ForEach(app.session.quickActions) { action in Button(action.name) { focus(); app.run(action) } } }
        case "share": if !urls.isEmpty { ShareLink(items: urls) { Label("分享…", systemImage: "square.and.arrow.up") } }
        case "icloudDownload": if let url = urls.first, url.path.contains("/Library/Mobile Documents/") { Button("iCloud 立即下载") { Task { do { try await Task.detached { try FileManager.default.startDownloadingUbiquitousItem(at: url) }.value } catch { app.notice = error.localizedDescription } } } }
        default:
            if let command = app.session.quickActions.first(where: { "action:" + $0.id.uuidString == id }) {
                Button(command.name) { focus(); app.run(command) }
            }
        }
    }
}
private struct ContextMenuNodesView<ActionView: View>: View {
    let nodes: [ContextMenuNode]
    @ViewBuilder let renderAction: (String) -> ActionView
    var body: some View {
        ForEach(nodes) { node in
            switch node.kind {
            case .divider:
                Divider()
            case .submenu:
                let children = node.children ?? []
                if !children.isEmpty {
                    Menu(node.title ?? "子菜单") {
                        ContextMenuNodesView(nodes: children, renderAction: renderAction)
                    }
                }
            case .action:
                if let commandID = node.commandID {
                    renderAction(commandID)
                }
            }
        }
    }
}
@MainActor func receiveFiles(_ providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
    let group = DispatchGroup(); let lock = NSLock(); var result: [URL] = []
    for provider in providers where provider.canLoadObject(ofClass: NSURL.self) {
        group.enter(); _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
            if let url = object as? URL, url.isFileURL { lock.lock(); result.append(url); lock.unlock() }; group.leave()
        }
    }
    group.notify(queue: .main) { completion(result) }
}
@MainActor enum IconCache {
    static let cache: NSCache<NSURL, NSImage> = { let cache = NSCache<NSURL, NSImage>(); cache.countLimit = 512; cache.totalCostLimit = 32 * 1024 * 1024; return cache }()
    struct Pending { var token: UUID; var task: Task<NSImage, Never> }
    static var pending: [URL: Pending] = [:]
    static func cached(_ url: URL) -> NSImage? { cache.object(forKey: url as NSURL) }
    static func load(_ url: URL, isFolder: Bool = false) async -> NSImage {
        if let image = cached(url) { return image }
        if url.isRemoteFindx {
            let type: UTType = isFolder ? .folder : (UTType(filenameExtension: url.pathExtension) ?? .data)
            let image = NSWorkspace.shared.icon(for: type)
            cache.setObject(image, forKey: url as NSURL, cost: 4096)
            return image
        }
        if let request = pending[url] { return await request.task.value }
        let request = Task.detached(priority: .userInitiated) { NSWorkspace.shared.icon(forFile: url.path) }
        let token = UUID(); pending[url] = Pending(token: token, task: request); let image = await request.value
        guard pending[url]?.token == token else { return cache.object(forKey: url as NSURL) ?? image }; pending[url] = nil
        cache.setObject(image, forKey: url as NSURL, cost: max(4096, Int(image.size.width * image.size.height * 4))); return image
    }
}
@MainActor final class IconChanges: ObservableObject {
    static let shared = IconChanges()
    @Published private(set) var generation = 0
    func invalidate(_ urls: [URL]) {
        for url in urls { IconCache.cache.removeObject(forKey: url as NSURL); IconCache.pending.removeValue(forKey: url)?.task.cancel() }
        generation += 1
    }
}
struct FileIcon: View {
    let url: URL
    var size: CGFloat
    var isFolder: Bool = false
    var revision: Int = 0
    @State private var icon: NSImage?
    @ObservedObject private var changes = IconChanges.shared
    @Environment(\.controlActiveState) private var active
    struct Key: Hashable { var url: URL; var generation: Int; var revision: Int; var size: CGFloat; var active: Bool }
    var body: some View {
        Group {
            if let image = icon ?? IconCache.cached(url) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                Image(systemName: isFolder ? "folder.fill" : "doc").resizable().scaledToFit().foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .task(id: Key(url: url, generation: changes.generation, revision: isFolder ? revision : 0,
                      size: size, active: isFolder && active != .inactive)) {
            let image = await IconCache.load(url, isFolder: isFolder)
            let tag = isFolder ? await FinderTag.read(url).first : nil
            if !Task.isCancelled { icon = tag?.folderIcon(image, size: size) ?? image }
        }
    }
}
@MainActor final class Thumbnail: ObservableObject {
    @Published var image: NSImage?
    var request: QLThumbnailGenerator.Request?
    private var generation = UUID()
    private static let cache: NSCache<NSString, NSImage> = { let cache = NSCache<NSString, NSImage>(); cache.countLimit = 256; cache.totalCostLimit = 64 * 1024 * 1024; return cache }()
    private static func key(_ url: URL, size: CGFloat, revision: Date?) -> String { "\(url.absoluteString)|\(size)|\(revision?.timeIntervalSince1970 ?? 0)|\(IconChanges.shared.generation)" }
    static func cached(_ url: URL, size: CGFloat, revision: Date?) -> NSImage? { cache.object(forKey: key(url, size: size, revision: revision) as NSString) }
    func cancel() { generation = UUID(); if let request { QLThumbnailGenerator.shared.cancel(request) }; request = nil }
    func load(_ url: URL, size: CGFloat, revision: Date?) {
        if let request { QLThumbnailGenerator.shared.cancel(request) }
        let token = UUID(); generation = token
        let key = Self.key(url, size: size, revision: revision)
        image = Self.cache.object(forKey: key as NSString)
        if image != nil { request = nil; return }
        let r = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size), scale: 2, representationTypes: .thumbnail); request = r
        QLThumbnailGenerator.shared.generateBestRepresentation(for: r) { [weak self] result, _ in if let result { Task { @MainActor in if self?.generation == token { Self.cache.setObject(result.nsImage, forKey: key as NSString, cost: result.cgImage.width * result.cgImage.height * 4); self?.image = result.nsImage; self?.request = nil } } } }
    }
    deinit { if let request { QLThumbnailGenerator.shared.cancel(request) } }
}
struct FileThumbnail: View {
    var url: URL
    var size: CGFloat
    var revision: Date? = nil
    struct Key: Hashable { var url: URL; var size: CGFloat; var revision: Date? }
    @StateObject var thumbnail = Thumbnail()
    var previewEligible: Bool { guard let type = UTType(filenameExtension: url.pathExtension) else { return false }; return type.conforms(to: .image) || type.conforms(to: .movie) || type.conforms(to: .pdf) }
    var body: some View { Group { if previewEligible, let image = thumbnail.image { Image(nsImage: image).resizable().scaledToFit().frame(width: size, height: size).background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 5)) } else { FileIcon(url: url, size: size) } }.task(id: Key(url: url, size: size, revision: revision)) { if previewEligible { if Thumbnail.cached(url, size: size, revision: revision) != nil { thumbnail.load(url, size: size, revision: revision); return }; let metadata = await Task.detached { FileItem(url, rich: true) }.value; guard !Task.isCancelled else { return }; if metadata.cloudStatus == nil || metadata.cloudStatus == URLUbiquitousItemDownloadingStatus.current.rawValue { thumbnail.load(url, size: size, revision: revision) } } }.onDisappear { thumbnail.cancel() } }
}
