import Foundation

struct WindowRectangle: Codable, Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    init(_ rect: CGRect) { x = rect.origin.x; y = rect.origin.y; width = rect.size.width; height = rect.size.height }
    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    var isValid: Bool { [x,y,width,height].allSatisfy(\.isFinite) && width > 0 && height > 0 && width < 100_000 && height < 100_000 }
}
struct WorkspaceWindowRecord: Codable, Equatable, Identifiable {
    var id = UUID()
    var workspace: UUID
    var frame: WindowRectangle?
    var tabGroup: UUID?
    var tabIndex: Int?
    var minimized: Bool?
    var selected: Bool?
}
enum WindowSession {
    static func restoration(_ session: SessionState) -> [WorkspaceWindowRecord] {
        let valid = session.openWindows ?? []
        return valid.isEmpty ? [WorkspaceWindowRecord(workspace: session.currentWorkspace)] : valid
    }
    static func transfer(_ session: inout SessionState, tab: UUID, from source: UUID, to destination: UUID, pane: UUID, edge: PaneEdge? = nil, before: UUID? = nil, copy: Bool = false) throws {
        var candidate = session
        guard let sourceIndex = candidate.workspaces.firstIndex(where: { $0.id == source }), let destinationIndex = candidate.workspaces.firstIndex(where: { $0.id == destination }) else { throw FindxError.message("标签所属的工作区已移除。") }
        if source == destination {
            try WorkspaceGraph.transferTab(&candidate.workspaces[sourceIndex], tab: tab, to: pane, edge: edge, beforeTab: before, copy: copy)
        } else {
            let moved = try take(tab, from: &candidate.workspaces[sourceIndex], copy: copy)
            if let edge { _ = try WorkspaceGraph.split(&candidate.workspaces[destinationIndex], at: pane, edge: edge, tab: moved) }
            else {
                guard let index = candidate.workspaces[destinationIndex].panes.firstIndex(where: { $0.id == pane }) else { throw FindxError.message("目标窗格已关闭。") }
                let position = before.flatMap { id in candidate.workspaces[destinationIndex].panes[index].tabs.firstIndex { $0.id == id } } ?? candidate.workspaces[destinationIndex].panes[index].tabs.count
                candidate.workspaces[destinationIndex].panes[index].tabs.insert(moved, at: position)
                candidate.workspaces[destinationIndex].panes[index].activeTab = moved.id
                candidate.workspaces[destinationIndex].panes[index].minimized = false
                candidate.workspaces[destinationIndex].activePane = pane
            }
        }
        try candidate.validate(); session = candidate
    }
    static func detach(_ session: inout SessionState, tab: UUID, from source: UUID, copy: Bool = false) throws -> UUID {
        var candidate = session
        guard let sourceIndex = candidate.workspaces.firstIndex(where: { $0.id == source }) else { throw FindxError.message("标签所属的工作区已移除。") }
        let moved = try take(tab, from: &candidate.workspaces[sourceIndex], copy: copy)
        let title = moved.title ?? URL(fileURLWithPath: moved.path).lastPathComponent
        var destination = Workspace(name: title.isEmpty ? "新的工作区" : title, paths: [moved.path])
        destination.color = candidate.workspaces[sourceIndex].color
        destination.panes[0].tabs = [moved]; destination.panes[0].activeTab = moved.id
        candidate.workspaces.append(destination)
        try candidate.validate(); session = candidate; return destination.id
    }
    private static func take(_ id: UUID, from workspace: inout Workspace, copy: Bool) throws -> TabState {
        guard let pane = workspace.panes.firstIndex(where: { $0.tabs.contains(where: { $0.id == id }) }), let index = workspace.panes[pane].tabs.firstIndex(where: { $0.id == id }) else { throw FindxError.message("拖动的标签已关闭。") }
        var tab = workspace.panes[pane].tabs[index]
        if copy { tab.id = UUID(); tab.pinned = false; return tab }
        if workspace.panes[pane].tabs.count > 1 {
            workspace.panes[pane].tabs.remove(at: index)
            if workspace.panes[pane].activeTab == id { workspace.panes[pane].activeTab = workspace.panes[pane].tabs[min(index, workspace.panes[pane].tabs.count - 1)].id }
        } else if workspace.panes.count > 1 { try WorkspaceGraph.close(&workspace, pane: workspace.panes[pane].id, record: false) }
        else {
            var placeholder = DisplayOptions(tab, iconSize: 64).applying(to: TabState(path: tab.startPath ?? tab.path))
            placeholder.startPath = placeholder.path
            workspace.panes[pane].tabs = [placeholder]; workspace.panes[pane].activeTab = placeholder.id
        }
        return tab
    }
}
