import Foundation

enum WorkspaceGraph {
    static func split(_ workspace: inout Workspace, at target: UUID, edge: PaneEdge, tab: TabState? = nil, source: UUID? = nil) throws -> UUID {
        guard workspace.panes.count < 12, workspace.tree.ids.contains(target), let original = workspace.panes.first(where: { $0.id == (source ?? target) }) else { throw FindxError.message("最多支持 12 个窗格。") }
        var pane = PaneState(path: tab?.path ?? original.tabs.first(where: { $0.id == original.activeTab })!.path)
        if let tab { pane.tabs = [tab]; pane.activeTab = tab.id }
        else {
            let options = DisplayOptions(original.tabs.first(where: { $0.id == original.activeTab })!, iconSize: 64)
            pane.tabs[0] = options.applying(to: pane.tabs[0]); pane.tabs[0].startPath = pane.tabs[0].path
        }
        let children: [SplitTree] = edge.before ? [.pane(pane.id), .pane(target)] : [.pane(target), .pane(pane.id)]
        workspace.tree = workspace.tree.replacing(target, with: .split(vertical: edge.vertical, children: children))
        workspace.panes.append(pane); workspace.activePane = pane.id
        return pane.id
    }
    static func addPane(_ workspace: inout Workspace, maximized: UUID? = nil) throws {
        let areas = frames(workspace)
        let active = workspace.activePane
        let ranked = areas.sorted { lhs, rhs in
            let a = lhs.value, b = rhs.value
            let areaA = (a.width * a.height * 1000).rounded()
            let areaB = (b.width * b.height * 1000).rounded()
            if areaA != areaB { return areaA > areaB }
            if lhs.key == active || rhs.key == active { return rhs.key != active }
            if a.minY != b.minY { return a.minY < b.minY }
            return a.maxX > b.maxX
        }
        guard let first = ranked.first else { throw FindxError.message("没有可用窗格。") }
        let target = maximized ?? (areas.count == 2 ? active : first.key)
        guard let rect = areas[target] else { throw FindxError.message("窗格已关闭。") }
        let edge: PaneEdge
        if maximized != nil || areas.count == 1 { edge = .right }
        else if areas.count == 2 { edge = rect.width < 1 ? .bottom : .right }
        else { edge = rect.width >= rect.height ? .right : .bottom }
        _ = try split(&workspace, at: target, edge: edge, source: active)
    }

    static func close(_ workspace: inout Workspace, pane id: UUID, record: Bool = true) throws {
        guard workspace.panes.count > 1, let pane = workspace.panes.first(where: { $0.id == id }), let tree = workspace.tree.removing(id) else { throw FindxError.message("必须保留至少一个窗格。") }
        if record { var closed = workspace.closedPanes ?? []; closed.append(pane); workspace.closedPanes = Array(closed.suffix(20)) }
        workspace.tree = tree; workspace.panes.removeAll { $0.id == id }
        if workspace.panes.allSatisfy({ $0.minimized == true }) { workspace.panes[0].minimized = false }
        if workspace.activePane == id { workspace.activePane = workspace.panes.first(where: { $0.minimized != true })!.id }
    }
    static func transferTab(_ workspace: inout Workspace, tab id: UUID, to target: UUID, edge: PaneEdge?, beforeTab: UUID? = nil, copy: Bool) throws {
        var candidate = workspace
        try transferTabUnchecked(&candidate, tab: id, to: target, edge: edge, beforeTab: beforeTab, copy: copy)
        workspace = candidate
    }
    private static func transferTabUnchecked(_ workspace: inout Workspace, tab id: UUID, to target: UUID, edge: PaneEdge?, beforeTab: UUID?, copy: Bool) throws {
        guard let sourceIndex = workspace.panes.firstIndex(where: { $0.tabs.contains(where: { $0.id == id }) }), workspace.panes.contains(where: { $0.id == target }) else { throw FindxError.message("拖动的标签已关闭。") }
        let sourceID = workspace.panes[sourceIndex].id
        guard let tabIndex = workspace.panes[sourceIndex].tabs.firstIndex(where: { $0.id == id }) else { return }
        if !copy && sourceID == target && edge != nil && workspace.panes[sourceIndex].tabs.count == 1 { return }
        if !copy && sourceID == target && edge == nil && (beforeTab == nil || beforeTab == id) { return }
        var tab = workspace.panes[sourceIndex].tabs[tabIndex]
        if copy { tab.id = UUID(); tab.pinned = false }
        else if workspace.panes[sourceIndex].tabs.count == 1 { try close(&workspace, pane: sourceID, record: false) }
        else {
            workspace.panes[sourceIndex].tabs.remove(at: tabIndex)
            if workspace.panes[sourceIndex].activeTab == id { workspace.panes[sourceIndex].activeTab = workspace.panes[sourceIndex].tabs[min(tabIndex, workspace.panes[sourceIndex].tabs.count - 1)].id }
        }
        if let edge { _ = try split(&workspace, at: target, edge: edge, tab: tab) }
        else if let destination = workspace.panes.firstIndex(where: { $0.id == target }) {
            let index = beforeTab.flatMap { before in workspace.panes[destination].tabs.firstIndex(where: { $0.id == before }) } ?? workspace.panes[destination].tabs.count
            workspace.panes[destination].tabs.insert(tab, at: index); workspace.panes[destination].activeTab = tab.id
            workspace.panes[destination].minimized = false; workspace.activePane = target
        }
        sortPanes(&workspace)
    }
    static func setMinimized(_ workspace: inout Workspace, pane id: UUID, minimized: Bool) throws {
        guard let i = workspace.panes.firstIndex(where: { $0.id == id }) else { return }
        if minimized && workspace.panes.filter({ $0.minimized != true }).count <= 1 { throw FindxError.message("必须保留至少一个可见窗格。") }
        workspace.panes[i].minimized = minimized
        if minimized && workspace.activePane == id { workspace.activePane = workspace.panes.first(where: { $0.minimized != true })!.id }
        if !minimized { workspace.activePane = id }
    }
    static func merge(_ workspace: inout Workspace) {
        guard let current = workspace.panes.first(where: { $0.id == workspace.activePane }) else { return }
        var pane = current
        pane.minimized = false
        pane.tabs += workspace.tree.ids.filter { $0 != current.id }.flatMap { id in workspace.panes.first(where: { $0.id == id })?.tabs ?? [] }
        workspace.panes = [pane]; workspace.tree = .pane(pane.id); workspace.splitWeights = [:]
    }
    static func clone(_ workspace: Workspace, name: String) -> Workspace {
        var result = workspace; result.id = UUID(); result.name = name; result.closedPanes = nil; result.splitWeights = nil
        var replacements: [UUID: UUID] = [:]
        result.panes = workspace.panes.map { original in
            var pane = original; pane.id = UUID(); replacements[original.id] = pane.id; pane.closedTabs = nil
            pane.tabs = original.tabs.map { originalTab in var tab = originalTab; tab.id = UUID(); if originalTab.id == original.activeTab { pane.activeTab = tab.id }; return tab }
            return pane
        }
        result.tree = workspace.tree.cloning(ids: replacements); result.activePane = replacements[workspace.activePane]!
        if let weights = workspace.splitWeights {
            func copy(_ old: SplitTree, _ new: SplitTree) {
                if let value = weights[old.layoutKey] { if result.splitWeights == nil { result.splitWeights = [:] }; result.splitWeights?[new.layoutKey] = value }
                if case .split(_, let oldChildren) = old, case .split(_, let newChildren) = new { for (a,b) in zip(oldChildren, newChildren) { copy(a,b) } }
            }
            copy(workspace.tree, result.tree)
        }
        return result
    }
    static func frames(_ workspace: Workspace) -> [UUID: CGRect] {
        var result: [UUID: CGRect] = [:]
        func visit(_ tree: SplitTree, rect: CGRect) {
            switch tree {
            case .pane(let id): result[id] = rect
            case .split(let vertical, let children):
                let weights = LayoutWeights.normalized(workspace.splitWeights?[tree.layoutKey], count: children.count)
                var offset = 0.0
                for (index, child) in children.enumerated() {
                    let length = weights[index]
                    let area = vertical ? CGRect(x: rect.minX, y: rect.minY + offset * rect.height, width: rect.width, height: length * rect.height) : CGRect(x: rect.minX + offset * rect.width, y: rect.minY, width: length * rect.width, height: rect.height)
                    visit(child, rect: area); offset += length
                }
            }
        }
        let visible = Set(workspace.panes.filter { $0.minimized != true }.map(\.id))
        if let tree = workspace.tree.filtering(visible) { visit(tree, rect: CGRect(x: 0, y: 0, width: 1, height: 1)) }
        return result
    }
    static func neighbor(_ workspace: Workspace, pane id: UUID, direction: PaneEdge) -> UUID? {
        let areas = frames(workspace); guard let own = areas[id] else { return nil }
        return areas.filter { candidate, rect in
            guard candidate != id else { return false }
            switch direction { case .left: return rect.midX < own.midX - 0.001; case .right: return rect.midX > own.midX + 0.001; case .top: return rect.midY < own.midY - 0.001; case .bottom: return rect.midY > own.midY + 0.001 }
        }.min { a,b in
            func score(_ rect: CGRect) -> Double { direction.vertical ? abs(rect.midY - own.midY) + 2 * abs(rect.midX - own.midX) : abs(rect.midX - own.midX) + 2 * abs(rect.midY - own.midY) }
            return score(a.value) < score(b.value)
        }?.key
    }
    static func sortPanes(_ workspace: inout Workspace) {
        let byID = Dictionary(uniqueKeysWithValues: workspace.panes.map { ($0.id, $0) })
        workspace.panes = workspace.tree.ids.compactMap { byID[$0] }
    }
}
