import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType { static let findxTab = UTType(exportedAs: "com.levyqian.findx.pane-tab") }
struct TabDragPayload: Codable {
    var workspace: UUID
    var tab: UUID
}

@MainActor final class TabDragSession: ObservableObject {
    static let shared = TabDragSession()
    @Published var draggingTab: UUID?
    @Published var sourcePane: UUID?
    @Published var draggingTitle: String?
    @Published var landedTab: UUID?
    private var cleanupTimer: Timer?
    private var landedWork: DispatchWorkItem?
    private var releasedTicks = 0

    func isSource(pane: UUID, tab: UUID) -> Bool {
        sourcePane == pane && draggingTab == tab
    }

    func begin(tab: UUID, pane: UUID, title: String) {
        draggingTab = tab
        sourcePane = pane
        draggingTitle = title
        releasedTicks = 0
        cleanupTimer?.invalidate()
        cleanupTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if (NSEvent.pressedMouseButtons & 1) == 0 {
                    self.releasedTicks += 1
                    if self.releasedTicks >= 2 {
                        self.end()
                    }
                } else {
                    self.releasedTicks = 0
                }
            }
        }
    }

    func end() {
        cleanupTimer?.invalidate()
        cleanupTimer = nil
        releasedTicks = 0
        draggingTab = nil
        sourcePane = nil
        draggingTitle = nil
    }

    func markLanded(_ tabID: UUID) {
        landedWork?.cancel()
        landedTab = tabID
        let work = DispatchWorkItem { [weak self] in
            if self?.landedTab == tabID {
                self?.landedTab = nil
            }
        }
        landedWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.38, execute: work)
    }
}

@MainActor func tabProvider(_ tab: TabState, pane: UUID, app: AppModel) -> NSItemProvider {
    app.capture()
    let title = tab.title ?? RemoteLocation.parse(tab.path)?.title ?? URL(fileURLWithPath: tab.path, isDirectory: true).lastPathComponent
    TabDragSession.shared.begin(tab: tab.id, pane: pane, title: title)
    let provider = NSItemProvider()
    provider.suggestedName = title
    let data = try? JSONEncoder().encode(TabDragPayload(workspace: app.workspace.id, tab: tab.id))
    provider.registerDataRepresentation(forTypeIdentifier: UTType.findxTab.identifier, visibility: .ownProcess) { completion in completion(data, nil); return nil }
    return provider
}

@MainActor func receiveTab(_ provider: NSItemProvider, app: AppModel, target: UUID, edge: PaneEdge?, before: UUID? = nil, copy: Bool) {
    let source = TabDragSession.shared.draggingTab
    provider.loadDataRepresentation(forTypeIdentifier: UTType.findxTab.identifier) { data, _ in
        Task { @MainActor in
            // Reveal the source only after committing the move, including failed drops.
            defer {
                if TabDragSession.shared.draggingTab == source { TabDragSession.shared.end() }
            }
            guard let data, let payload = try? JSONDecoder().decode(TabDragPayload.self, from: data) else { return }
            if payload.workspace == app.workspaceID {
                app.transferTab(payload.tab, to: target, edge: edge, before: before, copy: copy)
            } else {
                app.windowCoordinator?.transferTab(payload.tab, from: payload.workspace, to: app.workspaceID, pane: target, edge: edge, before: before, copy: copy)
            }
            let landedID = app.panes.first(where: { $0.id == target })?.state.activeTab ?? payload.tab
            TabDragSession.shared.markLanded(landedID)
        }
    }
}

struct PaneDropDelegate: DropDelegate {
    let app: AppModel
    let pane: PaneModel
    @Binding var fileTargeted: Bool
    @Binding var tabTargeted: Bool
    @Binding var copyMode: Bool
    @Binding var insertBeforeTab: UUID?

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.findxTab, .fileURL, .findxRemote])
    }

    func dropEntered(info: DropInfo) {
        updateTarget(info: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if info.hasItemsConforming(to: [.findxTab]) {
            guard TabDragSession.shared.draggingTab != nil else {
                tabTargeted = false
                fileTargeted = false
                copyMode = false
                insertBeforeTab = nil
                return DropProposal(operation: .cancel)
            }
            if insertBeforeTab != nil { insertBeforeTab = nil }
            let isCopy = NSEvent.modifierFlags.contains(.option)
            if copyMode != isCopy { copyMode = isCopy }
            if TabDragSession.shared.sourcePane == pane.id {
                if tabTargeted { tabTargeted = false }
                return DropProposal(operation: .move)
            }
            if !tabTargeted {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                    tabTargeted = true
                    fileTargeted = false
                }
            }
            return DropProposal(operation: isCopy ? .copy : .move)
        }
        updateTarget(info: info)
        let modifiers = NSEvent.modifierFlags
        let move = modifiers.contains(.command) && !modifiers.contains(.option)
        return DropProposal(operation: move ? .move : .copy)
    }

    func dropExited(info: DropInfo) {
        if fileTargeted || tabTargeted || copyMode || insertBeforeTab != nil {
            withAnimation(.spring(response: 0.20, dampingFraction: 0.88)) {
                fileTargeted = false
                tabTargeted = false
                copyMode = false
                insertBeforeTab = nil
            }
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        let isCopy = NSEvent.modifierFlags.contains(.option)
        withAnimation(.spring(response: 0.20, dampingFraction: 0.88)) {
            fileTargeted = false
            tabTargeted = false
            copyMode = false
            insertBeforeTab = nil
        }
        if info.hasItemsConforming(to: [.findxTab]) {
            guard let provider = info.itemProviders(for: [.findxTab]).first else { return false }
            receiveTab(provider, app: app, target: pane.id, edge: nil, before: nil, copy: isCopy)
            return true
        }
        let modifiers = NSEvent.modifierFlags
        let move = modifiers.contains(.command) && !modifiers.contains(.option)
        let destination = pane.url
        let remoteProviders = info.itemProviders(for: [.findxRemote])
        if let remoteProvider = remoteProviders.first {
            let remoteDestination = destination.remoteLocation
            remoteProvider.loadDataRepresentation(forTypeIdentifier: RemoteDrag.type) { data, _ in
                Task { @MainActor in
                    guard let data, let source = app.hub.remoteDrag.take(data) else { return }
                    if let remoteDestination { app.dropRemote(source, to: remoteDestination, move: move) }
                    else { app.downloadRemote(source, to: destination, move: move) }
                }
            }
            return true
        }
        let fileProviders = info.itemProviders(for: [.fileURL])
        guard !fileProviders.isEmpty else { return false }
        receiveFiles(fileProviders) { urls in app.dropFiles(urls, to: destination, modifiers: modifiers) }
        return true
    }

    private func updateTarget(info: DropInfo) {
        if info.hasItemsConforming(to: [.findxTab]) {
            guard TabDragSession.shared.draggingTab != nil else {
                tabTargeted = false
                fileTargeted = false
                insertBeforeTab = nil
                return
            }
            let isCopy = NSEvent.modifierFlags.contains(.option)
            if insertBeforeTab != nil { insertBeforeTab = nil }
            if TabDragSession.shared.sourcePane == pane.id {
                if tabTargeted || fileTargeted {
                    tabTargeted = false
                    fileTargeted = false
                }
                return
            }
            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                tabTargeted = true
                fileTargeted = false
                copyMode = isCopy
            }
        } else if info.hasItemsConforming(to: [.fileURL, .findxRemote]) {
            if !fileTargeted || tabTargeted {
                fileTargeted = true
                tabTargeted = false
            }
        }
    }
}

struct TabItemDropDelegate: DropDelegate {
    let app: AppModel
    let pane: PaneModel
    let tab: UUID
    @Binding var tabTargeted: Bool
    @Binding var copyMode: Bool
    @Binding var insertBeforeTab: UUID?

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.findxTab])
    }

    func dropEntered(info: DropInfo) {
        updateHover()
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard TabDragSession.shared.draggingTab != nil else {
            insertBeforeTab = nil
            tabTargeted = false
            copyMode = false
            return DropProposal(operation: .cancel)
        }
        updateHover()
        return DropProposal(operation: NSEvent.modifierFlags.contains(.option) ? .copy : .move)
    }

    func dropExited(info: DropInfo) {
        if insertBeforeTab == tab || tabTargeted {
            withAnimation(.spring(response: 0.20, dampingFraction: 0.88)) {
                if insertBeforeTab == tab { insertBeforeTab = nil }
                if tabTargeted { tabTargeted = false }
            }
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        let isCopy = NSEvent.modifierFlags.contains(.option)
        let samePane = TabDragSession.shared.sourcePane == pane.id
        let before: UUID? = (samePane || pane.state.tabs.count > 1) ? tab : nil
        withAnimation(.spring(response: 0.20, dampingFraction: 0.88)) {
            insertBeforeTab = nil
            tabTargeted = false
            copyMode = false
        }
        guard let provider = info.itemProviders(for: [.findxTab]).first else { return false }
        receiveTab(provider, app: app, target: pane.id, edge: nil, before: before, copy: isCopy)
        return true
    }

    private func updateHover() {
        guard TabDragSession.shared.draggingTab != nil else {
            if insertBeforeTab != nil || tabTargeted {
                insertBeforeTab = nil
                tabTargeted = false
            }
            return
        }
        let isCopy = NSEvent.modifierFlags.contains(.option)
        let samePane = TabDragSession.shared.sourcePane == pane.id
        let nextInsert: UUID? = samePane ? (tab == TabDragSession.shared.draggingTab ? nil : tab) : (pane.state.tabs.count > 1 ? tab : nil)
        let nextTargeted = !samePane
        if insertBeforeTab != nextInsert || tabTargeted != nextTargeted || copyMode != isCopy {
            withAnimation(.spring(response: 0.20, dampingFraction: 0.85)) {
                insertBeforeTab = nextInsert
                tabTargeted = nextTargeted
                copyMode = isCopy
            }
        }
    }
}

struct TabBarDropDelegate: DropDelegate {
    let app: AppModel
    let pane: PaneModel
    @Binding var tabTargeted: Bool
    @Binding var copyMode: Bool
    @Binding var insertBeforeTab: UUID?

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.findxTab, .fileURL])
    }

    func dropEntered(info: DropInfo) {
        guard TabDragSession.shared.draggingTab != nil else { return }
        if info.hasItemsConforming(to: [.findxTab]), TabDragSession.shared.sourcePane != pane.id {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                tabTargeted = true
                copyMode = NSEvent.modifierFlags.contains(.option)
                insertBeforeTab = nil
            }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if info.hasItemsConforming(to: [.findxTab]) {
            guard TabDragSession.shared.draggingTab != nil else {
                tabTargeted = false
                copyMode = false
                insertBeforeTab = nil
                return DropProposal(operation: .cancel)
            }
            let isCopy = NSEvent.modifierFlags.contains(.option)
            if TabDragSession.shared.sourcePane != pane.id {
                if !tabTargeted || copyMode != isCopy || insertBeforeTab != nil {
                    withAnimation(.spring(response: 0.20, dampingFraction: 0.85)) {
                        tabTargeted = true
                        copyMode = isCopy
                        insertBeforeTab = nil
                    }
                }
                return DropProposal(operation: isCopy ? .copy : .move)
            }
            return DropProposal(operation: .move)
        }
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        if tabTargeted || copyMode || insertBeforeTab != nil {
            withAnimation(.spring(response: 0.20, dampingFraction: 0.88)) {
                tabTargeted = false
                copyMode = false
                insertBeforeTab = nil
            }
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        let isCopy = NSEvent.modifierFlags.contains(.option)
        withAnimation(.spring(response: 0.20, dampingFraction: 0.88)) {
            tabTargeted = false
            copyMode = false
            insertBeforeTab = nil
        }
        if info.hasItemsConforming(to: [.findxTab]) {
            guard let provider = info.itemProviders(for: [.findxTab]).first else { return false }
            receiveTab(provider, app: app, target: pane.id, edge: nil, before: nil, copy: isCopy)
            return true
        }
        let fileProviders = info.itemProviders(for: [.fileURL])
        guard !fileProviders.isEmpty else { return false }
        receiveFiles(fileProviders) { urls in
            for url in urls where FileItem(url).isFolder { pane.newTab(url) }
        }
        return true
    }
}
