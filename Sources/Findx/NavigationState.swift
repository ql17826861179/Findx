import Foundation

final class ScanCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func cancel() { lock.lock(); value = true; lock.unlock() }
}

enum GroupMode: String, Codable, CaseIterable, Identifiable {
    case none, tag, kind, modified, created, size, fileExtension
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: "不分组"
        case .tag: "标签"
        case .kind: "种类"
        case .modified: "修改日期"
        case .created: "创建日期"
        case .size: "文件体积"
        case .fileExtension: "扩展名"
        }
    }
    func directionLabel(descending: Bool) -> String {
        switch self {
        case .none: "默认"
        case .modified, .created: descending ? "最早在上" : "最新在上"
        case .size: descending ? "最大在上" : "最小在上"
        case .tag: descending ? "标签逆序（有标签优先）" : "标签顺序（有标签优先）"
        case .kind, .fileExtension: descending ? "Z → A" : "A → Z"
        }
    }
}
struct BrowseState: Codable, Equatable {
    var path: String
    var query = ""
    var mode: SearchMode = .words
    var recursive = false
    var selectedPaths: [String] = []
    var anchor: String?
}
struct TabNavigation: Codable, Equatable {
    var current: BrowseState?
    var back: [BrowseState] = []
    var forward: [BrowseState] = []
}
struct ClosedTab: Codable, Identifiable, Equatable {
    var tab: TabState
    var index: Int
    var id: UUID { tab.id }
}
struct TabGroup: Codable, Identifiable {
    var id = UUID()
    var name: String
    var tabs: [TabState]
    var activeIndex: Int
}
struct DisplayOptions: Codable, Equatable {
    var view: ViewMode = .list
    var sort: SortMode = .name
    var ascending = true
    var hidden = false
    var grouping: GroupMode = .none
    var textSize = 12.0
    var iconSize = 64.0
    init() {}
    init(_ tab: TabState, iconSize: Double) {
        view = tab.view; sort = tab.sort; ascending = tab.ascending; hidden = tab.showHidden
        grouping = tab.grouping ?? .none; textSize = tab.textSize ?? 12; self.iconSize = tab.iconSize ?? iconSize
    }
    func applying(to tab: TabState) -> TabState {
        var result = tab
        result.view = view; result.sort = sort; result.ascending = ascending; result.showHidden = hidden
        result.grouping = grouping; result.textSize = textSize.isFinite ? min(18, max(10, textSize)) : 12; result.iconSize = iconSize.isFinite ? min(120, max(40, iconSize)) : 64
        return result
    }
}
struct ViewProfile: Codable, Identifiable {
    var id = UUID()
    var name: String
    var options: DisplayOptions
}
struct NavigationLibrary: Codable {
    var groups: [TabGroup] = []
    var profiles: [ViewProfile] = []
    var folders: [String: DisplayOptions] = [:]
    var defaultDisplay: DisplayOptions?
    var folderSubtrees: Set<String>?
    var fileKinds: [FileKindRule]?
    func display(for path: String) -> DisplayOptions? {
        if let remote = RemoteLocation.parse(path) {
            return folders[remote.url.absoluteString] ?? defaultDisplay
        }
        let path = URL(fileURLWithPath: path).standardizedFileURL.path
        if let exact = folders[path] { return exact }
        let ancestor = (folderSubtrees ?? []).filter { path.hasPrefix($0 == "/" ? "/" : $0 + "/") && folders[$0] != nil }.max { $0.count < $1.count }
        return ancestor.flatMap { folders[$0] } ?? defaultDisplay
    }
}
enum PaneEdge: String, CaseIterable {
    case left, right, top, bottom
    var vertical: Bool { self == .top || self == .bottom }
    var before: Bool { self == .left || self == .top }
}
extension SplitTree {
    var renderKey: String {
        switch self {
        case .pane(let id): return id.uuidString
        case .split(let vertical, let children): return (vertical ? "v[" : "h[") + children.map(\.renderKey).joined(separator: ";") + "]"
        }
    }
    var layoutKey: String { (isVertical ? "v:" : "h:") + ids.map(\.uuidString).joined(separator: ",") }
    var isVertical: Bool { if case .split(let vertical, _) = self { return vertical }; return false }
    func filtering(_ visible: Set<UUID>) -> SplitTree? {
        switch self {
        case .pane(let id): return visible.contains(id) ? self : nil
        case .split(let vertical, let children):
            let kept = children.compactMap { $0.filtering(visible) }
            return kept.isEmpty ? nil : kept.count == 1 ? kept[0] : .split(vertical: vertical, children: kept)
        }
    }
    func exchanging(_ first: UUID, _ second: UUID) -> SplitTree {
        switch self {
        case .pane(let id): return .pane(id == first ? second : id == second ? first : id)
        case .split(let vertical, let children): return .split(vertical: vertical, children: children.map { $0.exchanging(first, second) })
        }
    }
    func cloning(ids replacement: [UUID: UUID]) -> SplitTree {
        switch self {
        case .pane(let id): return .pane(replacement[id] ?? id)
        case .split(let vertical, let children): return .split(vertical: vertical, children: children.map { $0.cloning(ids: replacement) })
        }
    }
}
enum LayoutWeights {
    static func normalized(_ values: [Double]?, count: Int) -> [Double] {
        guard count > 0 else { return [] }
        guard let values, values.count == count, values.allSatisfy({ $0.isFinite && $0 > 0 }), values.reduce(0,+).isFinite else { return Array(repeating: 1 / Double(count), count: count) }
        let sum = values.reduce(0,+)
        return values.map { $0 / sum }
    }
}
extension SessionState {
    // Check cross-references before any model can index tabs or build a split hierarchy.
    func validate() throws {
        try searchLibrary?.validate()
        guard version == 1, !workspaces.isEmpty, workspaces.contains(where: { $0.id == currentWorkspace }), Set(workspaces.map(\.id)).count == workspaces.count else { throw FindxError.message("配置包含无效或重复的工作区。") }
        if let windows = openWindows {
            guard Set(windows.map(\.id)).count == windows.count, Set(windows.map(\.workspace)).count == windows.count,
                  windows.allSatisfy({ window in workspaces.contains { $0.id == window.workspace } && window.frame?.isValid != false && (window.tabIndex ?? 0) >= 0 }),
                  activeWindow == nil || windows.contains(where: { $0.id == activeWindow }) else { throw FindxError.message("窗口配置包含无效或重复的工作区引用。") }
        }
        var tabIDs = Set<UUID>()
        for workspace in workspaces {
            let ids = workspace.panes.map(\.id)
            guard !ids.isEmpty, ids.count <= 12, Set(ids).count == ids.count, Set(workspace.tree.ids) == Set(ids), workspace.tree.ids.count == ids.count, ids.contains(workspace.activePane), workspace.panes.contains(where: { $0.minimized != true }) else { throw FindxError.message("工作区“\(workspace.name)”的窗格引用无效。") }
            for pane in workspace.panes {
                guard !pane.tabs.isEmpty, pane.tabs.contains(where: { $0.id == pane.activeTab }) else { throw FindxError.message("窗格缺少有效的当前标签。") }
                for tab in pane.tabs {
                    guard tabIDs.insert(tab.id).inserted, tab.path.hasPrefix("/") || RemoteLocation.parse(tab.path) != nil else { throw FindxError.message("标签标识重复或路径不是绝对路径。") }
                }
            }
        }
    }
}
