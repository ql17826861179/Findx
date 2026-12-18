import AppKit
import Combine
import SwiftUI

@MainActor final class WorkspaceWindows: ObservableObject {
    let hub: SessionHub
    let initialWindow: UUID
    let floatingShelf = FloatingShelf()
    let desktopOverlay = DesktopOverlayController()
    @Published var activeModel: AppModel {
        didSet { if oldValue !== activeModel { floatingShelf.bind(activeModel) } }
    }
    private(set) var models: [UUID: AppModel] = [:]
    private var windows: [UUID: WeakWorkspaceWindow] = [:]
    private var touchBars: [UUID: FindxTouchBarController] = [:]
    private var observations: [UUID: [NSObjectProtocol]] = [:]
    private nonisolated(unsafe) var titlebarClickMonitor: Any?
    private var geometryWork: DispatchWorkItem?
    var openWindow: ((UUID) -> Void)?
    private var pendingEditor: TextEditorDocument?
    private var pendingSearch: (FileItem,SearchRevealDestination)?
    private var pendingSelections: [UUID:URL] = [:]
    private var restored = false
    private var issuedDefault = false
    private var restoringWindows = true
    private var awaitingWindows: Set<UUID>
    private let loadDirectories: Bool
    var terminating = false
    private var reconciling = false

    init(state: SessionState? = nil, persist: Bool = true, loadDirectories: Bool = true) {
        let hub = SessionHub(state: state, persist: persist)
        let records = WindowSession.restoration(hub.state)
        let primary = records.first(where: { $0.id == hub.state.activeWindow }) ?? records[0]
        self.hub = hub; initialWindow = primary.id; self.loadDirectories = loadDirectories; awaitingWindows = Set(records.map(\.id))
        let model = AppModel(loadDirectories: loadDirectories, hub: hub, workspaceID: primary.workspace)
        activeModel = model; models[primary.id] = model
        hub.state.openWindows = records; hub.state.activeWindow = primary.id
        model.windowCoordinator = self
        hub.onSaveError = { [weak self] error in self?.activeModel.notice = error }
        hub.refreshWindows = { [weak self] in self?.models.values.forEach { $0.refresh() }; self?.hub.searchPanel?.refreshAfterFileOperation() }
        hub.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        if persist {
            FindxScriptBridge.coordinator = self
            GlobalHotkeyManager.shared.handler = { [weak self] action in self?.handleGlobalHotkey(action) }
            GlobalHotkeyManager.shared.apply(preferences: hub.state.preferences)
            floatingShelf.updateExternalMonitoring(enabled: hub.state.preferences.externalDragShelf != false) { [weak self] in self?.activeModel }
            desktopOverlay.configure(coordinator: self, preferences: hub.state.preferences)
            hub.configurationChanged.sink { [weak self] state in
                guard let self else { return }
                self.floatingShelf.updateExternalMonitoring(enabled: state.preferences.externalDragShelf != false) { [weak self] in self?.activeModel }
                self.desktopOverlay.configure(coordinator: self, preferences: state.preferences)
            }.store(in: &subscriptions)
            titlebarClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
                self?.handleTitlebarDoubleClick(event)
                return event
            }
        }
    }
    deinit {
        if let titlebarClickMonitor { NSEvent.removeMonitor(titlebarClickMonitor) }
    }
    func handleGlobalHotkey(_ action: GlobalHotkeyAction) {
        switch action {
        case .summonApp:
            if NSApp.isActive, let key = NSApp.keyWindow, windows.values.contains(where: { $0.value === key }) {
                NSApp.hide(nil)
            } else {
                reopen()
                NSApp.activate(ignoringOtherApps: true)
            }
        case .globalSpotlight:
            activeModel.openSpotlight()
        case .globalShelf:
            floatingShelf.toggle(activeModel)
        case .toggleDesktop:
            let next = !(hub.state.preferences.desktopShowIcons ?? true)
            hub.state.preferences.desktopShowIcons = next
        }
    }
    private var subscriptions: Set<AnyCancellable> = []
    func defaultWindowID() -> UUID {
        if !issuedDefault { issuedDefault = true; return initialWindow }
        return createWindowRecord(from: activeModel)
    }
    func model(for id: UUID) -> AppModel {
        if let existing = models[id] { return existing }
        let workspace = hub.state.openWindows?.first(where: { $0.id == id })?.workspace ?? hub.state.currentWorkspace
        let model = AppModel(loadDirectories: loadDirectories, hub: hub, workspaceID: workspace); model.windowCoordinator = self; models[id] = model
        return model
    }
    func restoreAdditionalWindows() {
        guard !restored, openWindow != nil else { return }; restored = true
        for record in hub.state.openWindows ?? [] where record.id != initialWindow { openWindow?(record.id) }
    }
    func register(_ window: NSWindow, id: UUID) {
        guard windows[id]?.value !== window else { return }
        windows[id] = WeakWorkspaceWindow(window)
        window.identifier = NSUserInterfaceItemIdentifier("Findx-workspace-" + id.uuidString)
        window.tabbingIdentifier = "com.levyqian.Findx.workspace"; window.tabbingMode = .automatic
        window.styleMask.insert(.fullSizeContentView)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbar = nil
        // Allow window managers to animate position changes through Accessibility.
        // ToolbarDragArea handles the window drag gesture explicitly.
        window.isMovable = true
        let barController = FindxTouchBarController(model: model(for: id))
        touchBars[id] = barController
        window.touchBar = barController.makeTouchBar()
        if let record = hub.state.openWindows?.first(where: { $0.id == id }) {
            if let frame = record.frame { window.setFrame(visibleFrame(frame.rect), display: false) }
            if record.minimized == true { DispatchQueue.main.async { window.miniaturize(nil) } }
        }
        let center = NotificationCenter.default
        var tokens: [NSObjectProtocol] = []
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            tokens.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.queueGeometry() } })
        }
        tokens.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.becameKey(id) } })
        tokens.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.closed(id) } })
        // Correct the entire group after AppKit lays out all three buttons, before
        // returning from the resize. The update hook covers titlebar-only changes.
        for name in [NSWindow.didResizeNotification, NSWindow.didExitFullScreenNotification, NSWindow.didUpdateNotification] {
            tokens.append(center.addObserver(forName: name, object: window, queue: nil) { [weak window] _ in
                MainActor.assumeIsolated { if let window { Self.alignWindowButtons(window) } }
            })
        }
        Self.alignWindowButtons(window)
        observations[id] = tokens
        if restoringWindows {
            restoreTabGroups(); awaitingWindows.remove(id)
            if awaitingWindows.isEmpty { DispatchQueue.main.async { [weak self] in self?.finishRestoration() } }
        } else if window.isKeyWindow { becameKey(id) }
        if let document = pendingEditor { pendingEditor = nil; models[id]?.editorDocument = document; window.makeKeyAndOrderFront(nil) }
        if let selected = pendingSelections.removeValue(forKey:id), let model = models[id] { model.activePane.selection = [selected]; model.capture() }
        if let pending = pendingSearch, let model = models[id] { pendingSearch = nil; revealSearchResult(pending.0,destination:pending.1,from:model) }
    }
    private final class TrafficLightAlignerView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() {
            super.layout()
            if let window { WorkspaceWindows.alignWindowButtons(window) }
        }
        override func viewWillDraw() {
            super.viewWillDraw()
            if let window { WorkspaceWindows.alignWindowButtons(window) }
        }
    }

    private static func alignWindowButtons(_ window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen),
              let close = window.standardWindowButton(.closeButton) else { return }
        if let container = close.superview,
           !container.subviews.contains(where: { $0 is TrafficLightAlignerView }) {
            let aligner = TrafficLightAlignerView(frame: container.bounds)
            aligner.autoresizingMask = [.width, .height]
            container.addSubview(aligner)
        }
        // Align each traffic light horizontally and center it vertically inside the toolbar.
        // Snap origins to whole points so NSSheetEffectDimmingView's tiled masks never split on a half pixel.
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let targetMidY = (window.frame.height - FinderMetrics.toolbarHeight / 2).rounded()
        var moves: [(NSButton, NSPoint)] = []
        for (index, kind) in kinds.enumerated() {
            guard let button = window.standardWindowButton(kind),
                  let container = button.superview else { continue }
            let rect = button.convert(button.bounds, to: nil)
            let dx = CGFloat(24 + 23 * index) - rect.midX
            let dy = targetMidY - rect.midY
            let targetWindowRect = NSRect(x: (rect.origin.x + dx).rounded(), y: (rect.origin.y + dy).rounded(), width: rect.width, height: rect.height)
            let targetOrigin = container.convert(targetWindowRect, from: nil).origin
            let snapped = NSPoint(x: targetOrigin.x.rounded(), y: targetOrigin.y.rounded())
            if abs(snapped.x - button.frame.origin.x) > 0.25 || abs(snapped.y - button.frame.origin.y) > 0.25 {
                moves.append((button, snapped))
            }
        }
        guard !moves.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (button, origin) in moves {
            button.setFrameOrigin(origin)
        }
    }
    private func visibleFrame(_ saved: CGRect) -> CGRect {
        let screen = NSScreen.screens.max { $0.visibleFrame.intersection(saved).width * $0.visibleFrame.intersection(saved).height < $1.visibleFrame.intersection(saved).width * $1.visibleFrame.intersection(saved).height } ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return saved }
        let width = min(area.width, max(900, saved.width)), height = min(area.height, max(580, saved.height))
        return CGRect(x: max(area.minX, min(saved.minX, area.maxX - width)), y: max(area.minY, min(saved.minY, area.maxY - height)), width: width, height: height)
    }
    func model(for window: NSWindow?) -> AppModel? {
        guard let window else { return nil }
        return windows.first(where: { $0.value.value === window || $0.value.value === window.sheetParent }).flatMap { models[$0.key] }
    }
    func id(for model: AppModel) -> UUID? { models.first { $0.value === model }?.key }

    func handleTitlebarDoubleClick(_ event: NSEvent) {
        guard event.type == .leftMouseUp,
              event.clickCount == 2,
              event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
              let window = event.window,
              windows.values.contains(where: { $0.value === window }),
              Self.shouldZoomTitlebarClick(at: event.locationInWindow, in: window)
        else { return }
        let wasZoomed = window.isZoomed
        let wasMiniaturized = window.isMiniaturized
        let beforeFrame = window.frame
        DispatchQueue.main.async { [weak window] in
            guard let window,
                  !window.isMiniaturized,
                  window.isMiniaturized == wasMiniaturized,
                  window.isZoomed == wasZoomed,
                  window.frame == beforeFrame
            else { return }
            window.performZoom(nil)
        }
    }

    static func shouldZoomTitlebarClick(at locationInWindow: NSPoint, in window: NSWindow) -> Bool {
        guard window.styleMask.contains(.titled),
              window.styleMask.contains(.resizable),
              !window.isSheet,
              window.sheets.isEmpty
        else { return false }
        if window.titleVisibility == .hidden, let theme = window.contentView?.superview {
            return theme.hitTest(locationInWindow) is ToolbarDragArea.Surface
        }
        let titlebarMinY: CGFloat
        if window.contentLayoutRect.maxY < window.frame.height - 1 {
            titlebarMinY = window.contentLayoutRect.maxY
        } else if let container = window.contentView?.superview?.subviews.first(where: { String(describing: type(of: $0)).contains("NSTitlebarContainerView") }) {
            titlebarMinY = container.frame.minY
        } else {
            return false
        }
        guard locationInWindow.y >= titlebarMinY,
              locationInWindow.y <= window.frame.height,
              locationInWindow.x >= 0,
              locationInWindow.x <= window.frame.width
        else { return false }
        // The window controls remain native even when the toolbar is custom.
        for kind: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            if let button = window.standardWindowButton(kind),
               button.convert(button.bounds, to: nil).insetBy(dx: -3, dy: -3).contains(locationInWindow) {
                return false
            }
        }
        guard let theme = window.contentView?.superview,
              let hit = theme.hitTest(locationInWindow)
        else { return false }
        var cursor: NSView? = hit
        while let view = cursor, view !== theme {
            if let field = view as? NSTextField {
                if field.isEditable || field.isSelectable { return false }
            } else if view is NSControl {
                return false
            }
            let className = String(describing: type(of: view))
            if className.contains("ToolbarItemHostingView") || className.contains("ThemeWidget") {
                return false
            }
            cursor = view.superview
        }
        return true
    }
    private func becameKey(_ id: UUID) {
        guard !reconciling, !terminating, !restoringWindows, let model = models[id] else { return }
        if activeModel !== model { activeModel = model }
        if hub.state.currentWorkspace != model.workspaceID || hub.state.activeWindow != id {
            var state = hub.state; state.currentWorkspace = model.workspaceID; state.activeWindow = id; hub.state = state
        }
        captureWindows()
    }
    private func queueGeometry() {
        guard !terminating, !reconciling, !restoringWindows else { return }
        geometryWork?.cancel(); let work = DispatchWorkItem { [weak self] in self?.captureWindows() }
        geometryWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }
    func captureWindows() {
        guard !reconciling, !restoringWindows else { return }
        var records = hub.state.openWindows ?? []
        var groupIDs: [String: UUID] = [:]
        for index in records.indices {
            guard let window = windows[records[index].id]?.value else { continue }
            records[index].workspace = models[records[index].id]?.workspaceID ?? records[index].workspace
            if !window.isMiniaturized, !window.styleMask.contains(.fullScreen) { records[index].frame = WindowRectangle(window.frame) }
            records[index].minimized = window.isMiniaturized
            let siblings = (window.tabbedWindows ?? []).compactMap { sibling in windows.first(where: { $0.value.value === sibling })?.key }
            if siblings.count > 1 {
                let key = siblings.map(\.uuidString).sorted().joined(separator: ",")
                let group = groupIDs[key] ?? records[index].tabGroup ?? UUID(); groupIDs[key] = group
                records[index].tabGroup = group; records[index].tabIndex = siblings.firstIndex(of: records[index].id)
                records[index].selected = window.tabGroup?.selectedWindow === window
            } else { records[index].tabGroup = nil; records[index].tabIndex = nil; records[index].selected = nil }
        }
        if records != hub.state.openWindows { hub.state.openWindows = records }
    }
    func captureAll() { models.values.forEach { $0.capture() }; captureWindows() }
    private func restoreTabGroups() {
        let groups = Dictionary(grouping: (hub.state.openWindows ?? []).filter { $0.tabGroup != nil }, by: { $0.tabGroup! })
        for records in groups.values {
            let ordered = records.sorted { ($0.tabIndex ?? 0) < ($1.tabIndex ?? 0) }.compactMap { windows[$0.id]?.value }
            guard var previous = ordered.first else { continue }
            for window in ordered.dropFirst() {
                if previous.tabGroup !== window.tabGroup || previous.tabGroup == nil { previous.addTabbedWindow(window, ordered: .above) }
                previous = window
            }
        }
    }
    private func finishRestoration() {
        guard restoringWindows, awaitingWindows.isEmpty else { return }
        for record in hub.state.openWindows ?? [] where record.selected == true { if let window = windows[record.id]?.value { window.tabGroup?.selectedWindow = window } }
        if let id = hub.state.activeWindow, let window = windows[id]?.value, !window.isMiniaturized { window.makeKeyAndOrderFront(nil) }
        restoringWindows = false
        if let id = hub.state.activeWindow { becameKey(id) }
    }
    private func closed(_ id: UUID) {
        observations.removeValue(forKey: id)?.forEach(NotificationCenter.default.removeObserver)
        if !terminating && !reconciling {
            models[id]?.capture()
            var state = hub.state; state.openWindows?.removeAll { $0.id == id }
            if state.activeWindow == id { state.activeWindow = state.openWindows?.first?.id }
            if let other = state.openWindows?.first { state.currentWorkspace = other.workspace }
            hub.state = state
        }
        models[id]?.suspendWindow(); windows.removeValue(forKey: id); models.removeValue(forKey: id); touchBars.removeValue(forKey: id)
        if let other = models.values.first { activeModel = other } else { floatingShelf.close() }
    }
    func switchWorkspace(_ workspace: UUID, from model: AppModel) {
        guard hub.state.workspaces.contains(where: { $0.id == workspace }) else { return }
        if let owner = hub.state.openWindows?.first(where: { $0.workspace == workspace }), models[owner.id] !== model { present(owner.id); return }
        model.switchWorkspaceLocally(workspace)
        if let id = id(for: model), let index = hub.state.openWindows?.firstIndex(where: { $0.id == id }) { hub.state.openWindows?[index].workspace = workspace }
        activeModel = model
    }
    func openWorkspace(_ workspace: UUID) {
        guard hub.state.workspaces.contains(where: { $0.id == workspace }) else { return }
        if let existing = hub.state.openWindows?.first(where: { $0.workspace == workspace }) { present(existing.id); return }
        let record = WorkspaceWindowRecord(workspace: workspace)
        hub.state.openWindows = (hub.state.openWindows ?? []) + [record]; present(record.id)
    }
    private func present(_ id: UUID) {
        if let window = windows[id]?.value { if window.isMiniaturized { window.deminiaturize(nil) }; window.makeKeyAndOrderFront(nil) }
        else { openWindow?(id) }
    }
    func reopen() {
        if let id = hub.state.activeWindow ?? hub.state.openWindows?.first?.id { present(id) }
        else { openWorkspace(hub.state.currentWorkspace) }
    }
    func showDocument(_ document: TextEditorDocument, from model: AppModel) {
        if let id = id(for: model) { model.editorDocument = document; present(id) }
        else { pendingEditor = document; reopen() }
    }
    func newWindow(from model: AppModel, at url: URL? = nil, selecting selected: URL? = nil) {
        let id = createWindowRecord(from:model,at:url)
        if let selected { pendingSelections[id] = selected }; present(id)
    }
    func revealSearchResult(_ file: FileItem, destination: SearchRevealDestination, from source: AppModel) {
        let target = id(for:source) != nil ? source : activeModel
        let folder = file.isFolder ? file.url : file.url.deletingLastPathComponent()
        if destination == .window { newWindow(from:target,at:folder,selecting:file.isFolder ? nil : file.url); return }
        guard let id = id(for:target) else { pendingSearch = (file,destination); reopen(); return }
        if destination == .tab { target.activePane.newTab(folder) } else { target.activePane.navigate(folder) }
        if !file.isFolder { target.activePane.selection = [file.url] }; target.capture(); present(id)
    }
    private func createWindowRecord(from model: AppModel, at url: URL? = nil) -> UUID {
        model.capture()
        var workspace = Workspace(name: "工作区 \(hub.state.workspaces.count + 1)", paths: [(url ?? model.activePane.url).path])
        workspace.color = model.workspace.color
        workspace.panes[0].tabs[0] = DisplayOptions(model.activePane.tab, iconSize: model.preferences.iconSize).applying(to: workspace.panes[0].tabs[0])
        let record = WorkspaceWindowRecord(workspace: workspace.id)
        hub.state.workspaces.append(workspace); hub.state.openWindows = (hub.state.openWindows ?? []) + [record]
        return record.id
    }
    func transferTab(_ tab: UUID, from source: UUID, to destination: UUID, pane: UUID, edge: PaneEdge? = nil, before: UUID? = nil, copy: Bool = false) {
        captureAll(); var candidate = hub.state
        do {
            try WindowSession.transfer(&candidate, tab: tab, from: source, to: destination, pane: pane, edge: edge, before: before, copy: copy)
            hub.state = candidate
            for model in models.values where model.workspaceID == source || model.workspaceID == destination { model.buildPanes() }
        } catch { activeModel.notice = error.localizedDescription }
    }
    func moveTab(_ tab: UUID, from source: AppModel, to destination: UUID) {
        guard let workspace = hub.state.workspaces.first(where: { $0.id == destination }) else { return }
        transferTab(tab, from: source.workspaceID, to: destination, pane: workspace.activePane); openWorkspace(destination)
    }
    func detachTab(_ tab: UUID, from source: AppModel, copy: Bool = false) {
        captureAll(); var candidate = hub.state
        do {
            let workspace = try WindowSession.detach(&candidate, tab: tab, from: source.workspaceID, copy: copy)
            hub.state = candidate; source.buildPanes(); openWorkspace(workspace)
        } catch { source.notice = error.localizedDescription }
    }
    func removeWorkspace(_ workspace: UUID, from requester: AppModel) {
        guard hub.state.workspaces.count > 1 else { return }; captureAll()
        let owner = hub.state.openWindows?.first { $0.workspace == workspace }
        if let owner, let model = models[owner.id], model.sheet != nil || model.detailText != nil || model.editorDocument != nil { requester.notice = "请先完成该工作区中打开的面板。"; return }
        reconciling = true
        if let owner { windows[owner.id]?.value?.performClose(nil) }
        var state = hub.state; state.workspaces.removeAll { $0.id == workspace }; state.openWindows?.removeAll { $0.workspace == workspace }
        if state.currentWorkspace == workspace { state.currentWorkspace = state.workspaces[0].id }
        if state.activeWindow == owner?.id { state.activeWindow = state.openWindows?.first?.id }
        hub.state = state; reconciling = false
        if models.isEmpty { openWorkspace(state.currentWorkspace) }
    }
    func importSession(_ imported: SessionState, from source: AppModel) throws {
        try imported.validate()
        guard !hub.jobs.contains(where: { !$0.finished }), let sourceID = id(for: source) else { throw FindxError.message("请等待文件任务完成后再导入配置。") }
        guard models.values.allSatisfy({ $0 === source || $0.sheet == nil && $0.detailText == nil && $0.editorDocument == nil }) else { throw FindxError.message("请先完成其他窗口中打开的面板。") }
        captureAll(); reconciling = true
        for (id, window) in Array(windows) where id != sourceID { window.value?.performClose(nil) }
        for (id, model) in Array(models) where id != sourceID { model.suspendWindow(); models.removeValue(forKey: id) }
        var state = imported, records = WindowSession.restoration(imported)
        let primary = records.firstIndex(where: { $0.id == imported.activeWindow }) ?? 0
        for index in records.indices { records[index].id = index == primary ? sourceID : UUID() }
        state.openWindows = records; state.activeWindow = sourceID; state.currentWorkspace = records[primary].workspace
        hub.state = state; source.workspaceID = state.currentWorkspace; source.maximized = nil; source.buildPanes(); activeModel = source
        reconciling = false
        for record in records where record.id != sourceID { present(record.id) }
        queueGeometry()
    }
}
private final class WeakWorkspaceWindow {
    weak var value: NSWindow?
    init(_ value: NSWindow) { self.value = value }
}

struct WorkspaceWindowRoot: View {
    @ObservedObject var coordinator: WorkspaceWindows
    @StateObject var model: AppModel
    let id: UUID
    @Environment(\.openWindow) private var openWindow
    init(id: UUID, coordinator: WorkspaceWindows) {
        self.id = id; self.coordinator = coordinator; _model = StateObject(wrappedValue: coordinator.model(for: id))
    }
    var body: some View {
        MainView().environmentObject(model)
            .preferredColorScheme(model.preferences.appearance == "dark" ? .dark : model.preferences.appearance == "light" ? .light : nil)
            .background(WorkspaceWindowReader { window in coordinator.register(window, id: id) })
            .onAppear { coordinator.openWindow = { id in openWindow(id: "workspace", value: id) }; coordinator.restoreAdditionalWindows() }
    }
}
private struct WorkspaceWindowReader: NSViewRepresentable {
    var found: (NSWindow) -> Void
    func makeNSView(context: Context) -> WindowProbe { let view = WindowProbe(); view.found = found; return view }
    func updateNSView(_ view: WindowProbe, context: Context) { view.found = found; view.reportWindow() }
    final class WindowProbe: NSView {
        var found: ((NSWindow) -> Void)?
        private weak var reportedWindow: NSWindow?
        func reportWindow() { guard let window, reportedWindow !== window else { return }; reportedWindow = window; DispatchQueue.main.async { [weak self] in self?.found?(window) } }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); reportWindow() }
    }
}
