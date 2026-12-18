import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ViewMode: String, Codable, CaseIterable, Identifiable {
    case list, icons, columns, gallery
    var id: String { rawValue }
    var title: String { switch self { case .list: "列表"; case .icons: "图标"; case .columns: "分栏"; case .gallery: "画廊" } }
    var symbol: String { switch self { case .list: "list.bullet"; case .icons: "square.grid.2x2"; case .columns: "rectangle.split.3x1"; case .gallery: "rectangle.bottomthird.inset.filled" } }
}
enum SortMode: String, Codable, CaseIterable, Identifiable {
    case name, modified, size, kind
    var id: String { rawValue }
    var title: String { switch self { case .name: "名称"; case .modified: "修改日期"; case .size: "大小"; case .kind: "种类" } }
}
enum SortField: String, Codable, CaseIterable, Identifiable {
    case tag, name, size, modified, created, kind, fileExtension
    var id: String { rawValue }
    var title: String {
        switch self {
        case .tag: "标签"
        case .name: "名称"
        case .size: "文件体积"
        case .modified: "修改日期"
        case .created: "创建日期"
        case .kind: "文件种类"
        case .fileExtension: "扩展名"
        }
    }
    var defaultAscending: Bool {
        switch self {
        case .modified, .created, .size: false
        case .tag, .name, .kind, .fileExtension: true
        }
    }
    func directionLabel(ascending: Bool) -> String {
        switch self {
        case .modified, .created: ascending ? "最早在上" : "最新在上"
        case .size: ascending ? "最小在上" : "最大在上"
        case .tag: ascending ? "标签顺序（有标签优先）" : "标签逆序（有标签优先）"
        case .name, .kind, .fileExtension: ascending ? "A → Z" : "Z → A"
        }
    }
    var defaultBadge: String {
        switch self {
        case .modified, .created: "最新在上"
        case .size: "最大在上"
        case .tag: "有标签优先"
        case .name, .kind, .fileExtension: "A → Z"
        }
    }
}
struct SortRule: Codable, Equatable, Hashable, Identifiable {
    var id = UUID()
    var field: SortField
    var ascending: Bool
    var enabled: Bool = true
    init(id: UUID = UUID(), field: SortField, ascending: Bool? = nil, enabled: Bool = true) {
        self.id = id
        self.field = field
        self.ascending = ascending ?? field.defaultAscending
        self.enabled = enabled
    }
    static var defaults: [SortRule] {
        [
            SortRule(field: .tag, ascending: true),
            SortRule(field: .modified, ascending: false),
            SortRule(field: .name, ascending: true)
        ]
    }
}
enum SearchMode: String, CaseIterable, Codable {
    case words = "关键词", wildcard = "通配符", regex = "正则表达式"
    func matches(_ name: String, query: String) -> Bool { NameFilter(mode: self, query: query).matches(name) }
}
// Compile query syntax once per request, rather than once per directory entry.
struct NameFilter {
    private let words: [String]?
    private let expression: NSRegularExpression?
    private let empty: Bool
    init(mode: SearchMode, query: String) {
        empty = query.isEmpty
        words = mode == .words ? query.split(separator: " ").map(String.init) : nil
        let pattern = mode == .wildcard ? "^" + NSRegularExpression.escapedPattern(for: query).replacingOccurrences(of: "\\*", with: ".*").replacingOccurrences(of: "\\?", with: ".") + "$" : query
        expression = mode == .words ? nil : try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }
    func matches(_ name: String) -> Bool {
        if empty { return true }
        if let words { return words.allSatisfy { name.localizedCaseInsensitiveContains($0) } }
        return expression?.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }
}

struct FileItem: Identifiable, Hashable {
    let url: URL
    let name: String
    let isDirectory: Bool
    let isPackage: Bool
    let isSymlink: Bool
    let size: Int64
    let modified: Date
    let created: Date
    let kind: String
    let tags: [String]
    let isHidden: Bool
    let cloudStatus: String?
    let isRemote: Bool
    var id: URL { url }
    var isFolder: Bool { isDirectory && !isPackage }
    var sizeText: String { isDirectory ? "—" : ByteCountFormatter.string(fromByteCount: size, countStyle: .file) }
    var remoteItem: RemoteItem {
        let relative = url.remoteLocation?.path ?? name
        let formatter = ISO8601DateFormatter()
        let mod = modified == .distantPast ? nil : formatter.string(from: modified)
        return RemoteItem(Path: relative, Name: name, Size: size, IsDir: isDirectory, ModTime: mod)
    }
    static let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey, .localizedTypeDescriptionKey, .isHiddenKey]
    init(_ url: URL) {
        self.init(url, rich: false)
    }
    init(_ url: URL, rich: Bool, readTags: Bool = false) {
        self.url = url
        self.isRemote = url.isRemoteFindx
        if url.isRemoteFindx {
            let loc = url.remoteLocation
            name = loc?.title ?? url.lastPathComponent
            isDirectory = url.hasDirectoryPath
            isPackage = false
            isSymlink = false
            size = 0
            modified = .distantPast
            created = .distantPast
            kind = isDirectory ? "远程文件夹" : "远程文件"
            tags = []
            isHidden = name.hasPrefix(".")
            cloudStatus = nil
            return
        }
        let keys = rich ? Self.keys.union([.tagNamesKey, .labelNumberKey, .ubiquitousItemDownloadingStatusKey]) : readTags ? Self.keys.union([.tagNamesKey, .labelNumberKey]) : Self.keys
        let v = try? url.resourceValues(forKeys: keys)
        name = url.lastPathComponent
        isDirectory = v?.isDirectory ?? false
        isPackage = v?.isPackage ?? false
        isSymlink = v?.isSymbolicLink ?? false
        size = Int64(v?.fileSize ?? 0)
        modified = v?.contentModificationDate ?? .distantPast
        created = v?.creationDate ?? .distantPast
        kind = v?.localizedTypeDescription ?? url.pathExtension.uppercased()
        let rawTags = v?.tagNames ?? []
        if rawTags.isEmpty, (rich || readTags), let label = v?.labelNumber, label > 0, let tag = FinderTag(rawValue: label) {
            tags = [tag.displayName]
        } else {
            tags = rawTags
        }
        isHidden = v?.isHidden ?? name.hasPrefix(".")
        cloudStatus = v?.ubiquitousItemDownloadingStatus?.rawValue
    }
    init(remote: RemoteLocation, item: RemoteItem) {
        self.url = remote.child(item.Name).url
        self.name = item.Name
        self.isDirectory = item.IsDir
        self.isPackage = false
        self.isSymlink = false
        self.size = item.IsDir ? 0 : item.Size
        self.modified = RemoteLocation.parseDate(item.ModTime) ?? .distantPast
        self.created = self.modified
        let ext = URL(fileURLWithPath: item.Name).pathExtension.uppercased()
        self.kind = item.IsDir ? "远程文件夹" : (ext.isEmpty ? "远程文件" : "\(ext) 文件")
        self.tags = []
        self.isHidden = item.Name.hasPrefix(".")
        self.cloudStatus = nil
        self.isRemote = true
    }
    static func sorted(_ items: [FileItem], by mode: SortMode, ascending: Bool, foldersFirst: Bool, cancelled: () -> Bool = { false }) -> [FileItem] {
        var comparisons = 0
        return (try? items.sorted {
            comparisons += 1
            if comparisons & 255 == 0 && cancelled() { throw CancellationError() }
            if foldersFirst && $0.isFolder != $1.isFolder { return $0.isFolder }
            let comparison: ComparisonResult
            switch mode {
            case .name: comparison = $0.name.localizedStandardCompare($1.name)
            case .modified: comparison = $0.modified == $1.modified ? .orderedSame : $0.modified < $1.modified ? .orderedAscending : .orderedDescending
            case .size: comparison = $0.size == $1.size ? .orderedSame : $0.size < $1.size ? .orderedAscending : .orderedDescending
            case .kind: comparison = $0.kind.localizedStandardCompare($1.kind)
            }
            if comparison == .orderedSame { return ascending ? $0.url.path < $1.url.path : $0.url.path > $1.url.path }
            return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
        }) ?? []
    }
    static func sorted(_ items: [FileItem], rules: [SortRule], foldersFirst: Bool, cancelled: () -> Bool = { false }) -> [FileItem] {
        let active = rules.filter(\.enabled)
        guard !active.isEmpty else { return sorted(items, by: .name, ascending: true, foldersFirst: foldersFirst, cancelled: cancelled) }
        var comparisons = 0
        return (try? items.sorted { lhs, rhs in
            comparisons += 1
            if comparisons & 255 == 0 && cancelled() { throw CancellationError() }
            if foldersFirst && lhs.isFolder != rhs.isFolder { return lhs.isFolder }
            for rule in active {
                let result = compare(lhs, rhs, field: rule.field, ascending: rule.ascending)
                if result != .orderedSame { return result == .orderedAscending }
            }
            let fallback = lhs.name.localizedStandardCompare(rhs.name)
            if fallback != .orderedSame { return fallback == .orderedAscending }
            return lhs.url.path < rhs.url.path
        }) ?? []
    }
    private static func compare(_ lhs: FileItem, _ rhs: FileItem, field: SortField, ascending: Bool) -> ComparisonResult {
        switch field {
        case .tag:
            let lt = lhs.tags.filter { !$0.isEmpty }
            let rt = rhs.tags.filter { !$0.isEmpty }
            if lt.isEmpty && rt.isEmpty { return .orderedSame }
            // Keep untagged items at the bottom regardless of ascending/descending (like Excel blanks).
            if lt.isEmpty != rt.isEmpty { return lt.isEmpty ? .orderedDescending : .orderedAscending }
            let count = min(lt.count, rt.count)
            for i in 0..<count {
                let cmp = compareTagName(lt[i], rt[i])
                if cmp != .orderedSame { return ascending ? cmp : flipped(cmp) }
            }
            if lt.count != rt.count {
                let cmp: ComparisonResult = lt.count < rt.count ? .orderedAscending : .orderedDescending
                return ascending ? cmp : flipped(cmp)
            }
            return .orderedSame
        case .name:
            let cmp = lhs.name.localizedStandardCompare(rhs.name)
            return ascending ? cmp : flipped(cmp)
        case .size:
            if lhs.size == rhs.size { return .orderedSame }
            let cmp: ComparisonResult = lhs.size < rhs.size ? .orderedAscending : .orderedDescending
            return ascending ? cmp : flipped(cmp)
        case .modified:
            if lhs.modified == rhs.modified { return .orderedSame }
            let cmp: ComparisonResult = lhs.modified < rhs.modified ? .orderedAscending : .orderedDescending
            return ascending ? cmp : flipped(cmp)
        case .created:
            if lhs.created == rhs.created { return .orderedSame }
            let cmp: ComparisonResult = lhs.created < rhs.created ? .orderedAscending : .orderedDescending
            return ascending ? cmp : flipped(cmp)
        case .kind:
            let cmp = lhs.kind.localizedStandardCompare(rhs.kind)
            return ascending ? cmp : flipped(cmp)
        case .fileExtension:
            let le = lhs.isFolder ? "" : lhs.url.pathExtension.lowercased()
            let re = rhs.isFolder ? "" : rhs.url.pathExtension.lowercased()
            if le.isEmpty && re.isEmpty { return .orderedSame }
            if le.isEmpty != re.isEmpty { return le.isEmpty ? .orderedDescending : .orderedAscending }
            let cmp = le.localizedStandardCompare(re)
            return ascending ? cmp : flipped(cmp)
        }
    }
    private static func compareTagName(_ lhs: String, _ rhs: String) -> ComparisonResult {
        switch (FinderTag.colorRank(lhs), FinderTag.colorRank(rhs)) {
        case let (l?, r?):
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
            return .orderedSame
        case (_?, nil):
            return .orderedAscending
        case (nil, _?):
            return .orderedDescending
        case (nil, nil):
            return lhs.localizedStandardCompare(rhs)
        }
    }
    private static func flipped(_ result: ComparisonResult) -> ComparisonResult {
        switch result {
        case .orderedAscending: .orderedDescending
        case .orderedDescending: .orderedAscending
        case .orderedSame: .orderedSame
        }
    }
}
struct TabState: Codable, Identifiable, Equatable {
    var id = UUID()
    var path: String
    var pinned = false
    var title: String?
    var view: ViewMode = .list
    var sort: SortMode = .name
    var ascending = true
    var showHidden = false
    var locked = false
    var navigation: TabNavigation?
    var startPath: String?
    var color: String?
    var grouping: GroupMode?
    var textSize: Double?
    var iconSize: Double?
    var scrollAnchor: String?
    var collapsedGroups: Set<String>?
}
struct PaneState: Codable, Identifiable, Equatable {
    var id = UUID()
    var tabs: [TabState]
    var activeTab: UUID
    var minimized: Bool?
    var closedTabs: [ClosedTab]?
    init(path: String) {
        let tab = TabState(path: path)
        tabs = [tab]; activeTab = tab.id
    }
}
// A recursive split tree supports arbitrary splits as well as the twelve presets.
struct PanePreset {
    let label: String
    let rowsPerColumn: [Int]

    init(_ label: String, _ rows: [Int]) {
        self.label = label
        rowsPerColumn = rows
    }

    static let all: [PanePreset] = [
        .init("单窗格", [1]), .init("左右双栏", [1,1]), .init("上下双栏", [2]),
        .init("左右三栏", [1,1,1]), .init("上下三栏", [3]), .init("四宫格", [2,2]),
        .init("左一右二", [1,2]), .init("左二右一", [2,1]), .init("左一右三", [1,3]),
        .init("左三右一", [3,1]), .init("六宫格 · 三列", [2,2,2]), .init("六宫格 · 两列", [3,3])
    ]
}

indirect enum SplitTree: Codable, Equatable {
    case pane(UUID)
    case split(vertical: Bool, children: [SplitTree])
    var ids: [UUID] { switch self { case .pane(let id): [id]; case .split(_, let children): children.flatMap(\.ids) } }
    func replacing(_ id: UUID, with replacement: SplitTree) -> SplitTree {
        switch self { case .pane(let own): return own == id ? replacement : self
        case .split(let vertical, let children): return .split(vertical: vertical, children: children.map { $0.replacing(id, with: replacement) }) }
    }
    func removing(_ id: UUID) -> SplitTree? {
        switch self {
        case .pane(let own): return own == id ? nil : self
        case .split(let vertical, let children):
            let remaining = children.compactMap { $0.removing(id) }
            return remaining.isEmpty ? nil : remaining.count == 1 ? remaining[0] : .split(vertical: vertical, children: remaining)
        }
    }
}
struct Workspace: Codable, Identifiable {
    var id = UUID()
    var name: String
    var color = "blue"
    var panes: [PaneState]
    var tree: SplitTree
    var activePane: UUID
    var splitWeights: [String: [Double]]?
    var closedPanes: [PaneState]?
    init(name: String, paths: [String]) {
        self.name = name
        panes = paths.map(PaneState.init)
        activePane = panes[0].id
        tree = panes.count == 1 ? .pane(panes[0].id) : .split(vertical: false, children: panes.map { .pane($0.id) })
    }
}
struct Bookmark: Codable, Identifiable {
    var id = UUID()
    var name: String
    var path: String
    var symbol = "folder"
    var color = "blue"
    var group = "收藏"
}
struct FileTemplate: Codable, Identifiable {
    var id = UUID()
    var name: String
    var filename: String
    var content: String
    static let defaults: [FileTemplate] = [
        FileTemplate(name: ".txt", filename: "未命名.txt", content: ""),
        FileTemplate(name: ".md", filename: "未命名.md", content: "# 标题\n\n"),
        FileTemplate(name: ".docx", filename: "未命名.docx", content: ""),
        FileTemplate(name: ".xlsx", filename: "未命名.xlsx", content: ""),
        FileTemplate(name: ".ppt", filename: "未命名.ppt", content: "")
    ]
    static let officeExtensions: Set<String> = ["docx", "xlsx", "ppt"]
    static let legacyDefaultFilenames: [String] = ["未命名.txt", "未命名.md", "未命名.json", "未命名.py"]
    var fileExtension: String { URL(fileURLWithPath: filename).pathExtension.lowercased() }
    static func isExtensionSupportedLocally(_ ext: String) -> Bool {
        let normalized = ext.lowercased()
        guard officeExtensions.contains(normalized) else { return true }
        guard let type = UTType(filenameExtension: normalized) else { return false }
        if !NSWorkspace.shared.urlsForApplications(toOpen: type).isEmpty { return true }
        return NSWorkspace.shared.urlForApplication(toOpen: type) != nil
    }
    static func visible(_ templates: [FileTemplate], supported: (String) -> Bool = isExtensionSupportedLocally) -> [FileTemplate] {
        templates.filter { template in
            let ext = template.fileExtension
            return !officeExtensions.contains(ext) || supported(ext)
        }
    }
    func resolvedFilename(date: Date = Date()) -> String {
        var result = filename
        if let regex = try? NSRegularExpression(pattern: #"\$date\(([^)]+)\)"#) {
            for match in regex.matches(in: filename, range: NSRange(filename.startIndex..., in: filename)).reversed() {
                if let full = Range(match.range, in: result), let format = Range(match.range(at: 1), in: filename) {
                    let f = DateFormatter(); f.dateFormat = String(filename[format]); result.replaceSubrange(full, with: f.string(from: date))
                }
            }
        }
        return result
    }
}
struct ColorRule: Codable, Identifiable, Equatable {
    var minWidth: Int?
    var minHeight: Int?
    var minSeconds: Int?
    var id = UUID()
    var name: String
    var extensions: String
    var pattern = ""
    var color = "blue"
    var minimumSize: Int64 = 0
    func matches(_ item: FileItem) -> Bool {
        let ext = extensions.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        return (ext.isEmpty || ext.contains(item.url.pathExtension.lowercased())) && (pattern.isEmpty || SearchMode.regex.matches(item.name, query: pattern)) && item.size >= minimumSize
    }
}
struct QuickAction: Codable, Identifiable {
    var id = UUID()
    var name: String
    var executable: String
    var arguments: String // One argument per line, no shell interpolation.
    var symbol = "bolt"
}
struct Preferences: Codable {
    var appearance = "system"
    var foldersFirst = true
    var showInspector = false
    var showShelf = true
    var iconSize = 64.0
    var colorRules = false
    var colorRulesUserConfigured: Bool? = nil
    var autoSave = true
    var terminal = "/System/Applications/Utilities/Terminal.app"
    var editor = "/System/Applications/TextEdit.app"
    var visibleTools = ["new", "layout", "inspector", "shelf"]
    var contextActions = ["open", "quicklook", "copy", "move", "rename", "stash", "archive", "hash", "tag", "link", "trash"]
    var contextMenuTree: [ContextMenuNode]? = nil
    var shortcuts: [String: String] = [:]
    var keyBindings: [String: KeyBinding]? = nil
    var globalHotkeys: [String: KeyBinding]? = nil
    var externalDragShelf: Bool? = nil
    var desktopEnabled: Bool? = nil
    var desktopShowIcons: Bool? = nil
    var desktopSort: SortMode? = nil
    var desktopAscending: Bool? = nil
    var desktopFoldersFirst: Bool? = nil
    var desktopIconSize: Double? = nil
    var toolbarShowSidebarToggle: Bool? = nil
    var toolbarShowAddPane: Bool? = nil
    var toolbarShowResetDesktop: Bool? = nil
    var toolbarShowPaneActions: Bool? = nil
    var toolbarShowDisplayMenu: Bool? = nil
    var sidebarWidth: Double? = nil
    var sidebarShowWorkspaces: Bool? = nil
    var sidebarShowFavorites: Bool? = nil
    var sidebarHiddenLocations: [String]? = nil
    var sidebarSectionOrder: [String]? = nil
    var sidebarLocationOrder: [String]? = nil
    var sidebarBookmarkGroupOrder: [String]? = nil
    var sidebarVolumeOrder: [String]? = nil
    var sidebarShowBookmarks: Bool? = nil
    var sidebarShowAddBookmark: Bool? = nil
    var sidebarShowDevices: Bool? = nil
    var sidebarShowQuickActions: Bool? = nil
    var sidebarShowRecent: Bool? = nil
    var sidebarRecentLimit: Int? = nil
    var defaultNewTabPath: String? = nil
    var newTabUsesCurrentPath: Bool? = nil
    var showListColumns: Bool? = nil
    var showPathBar: Bool? = nil
    var statusBarMode: String? = nil
    var arrowKeyNavigation: Bool? = nil
    var customSortEnabled: Bool? = nil
    var customSortRules: [SortRule]? = nil
    var defaultGrouping: GroupMode? = nil
    var groupingDescending: Bool? = nil
}
struct StashedLink: Codable, Identifiable, Equatable {
    var id = UUID()
    var url: String
    var title: String
    var addedAt = Date()
}
struct SessionState: Codable {
    var version = 1
    var workspaces: [Workspace]
    var currentWorkspace: UUID
    var bookmarks: [Bookmark] = []
    var stash: [String] = []
    var stashLinks: [StashedLink]? = nil
    var recent: [String] = []
    var templates = FileTemplate.defaults
    var colorRules = [ColorRule(name: "文档", extensions: "pdf,doc,docx,txt,md", color: "blue"), ColorRule(name: "表格", extensions: "xls,xlsx,csv", color: "green"), ColorRule(name: "归档", extensions: "zip,7z,rar,tar,gz", color: "orange")]
    var quickActions: [QuickAction] = []
    var renamePresets: [RenameRecipe] = []
    var connections: [RemoteConnection] = []
    var preferences = Preferences()
    var navigationLibrary: NavigationLibrary?
    var searchLibrary: SearchLibrary?
    var openWindows: [WorkspaceWindowRecord]?
    var activeWindow: UUID?
    static func initial() -> SessionState {
        let home = ProcessInfo.processInfo.environment["FINDX_DEMO_ROOT"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser
        let w = Workspace(name: "我的工作区", paths: [home.path, home.appendingPathComponent("Downloads").path])
        return SessionState(workspaces: [w], currentWorkspace: w.id)
    }
}
enum Palette {
    static let names = ["blue", "cyan", "green", "orange", "pink", "purple", "red", "gray"]
    static func color(_ name: String) -> Color { switch name { case "cyan": .cyan; case "green": .green; case "orange": .orange; case "pink": .pink; case "purple": .purple; case "red": .red; case "gray": .gray; default: .blue } }
}
