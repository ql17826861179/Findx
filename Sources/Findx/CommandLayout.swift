import SwiftUI

struct CommandChoice: Identifiable, Equatable {
    let id: String
    let title: String
    let icon: String
    init(_ id: String, _ title: String, _ icon: String) {
        self.id = id; self.title = title; self.icon = icon
    }
}

enum ContextMenuNodeKind: String, Codable, Equatable {
    case action, submenu, divider
}

struct ContextMenuNode: Codable, Identifiable, Equatable {
    var id: String
    var kind: ContextMenuNodeKind
    var commandID: String?
    var title: String?
    var icon: String?
    var children: [ContextMenuNode]?

    static func action(_ commandID: String, title: String? = nil) -> Self {
        Self(id: "act:" + commandID + ":" + UUID().uuidString, kind: .action, commandID: commandID, title: title)
    }

    static func submenu(_ title: String, icon: String = "folder", children: [Self] = []) -> Self {
        Self(id: "sub:" + UUID().uuidString, kind: .submenu, title: title, icon: icon, children: children)
    }

    static func divider() -> Self {
        Self(id: "div:" + UUID().uuidString, kind: .divider)
    }
}

enum CommandLayout {
    static let toolbar: [CommandChoice] = [
        .init("layout","布局","rectangle.split.2x2"), .init("new","新建文件","plus"),
        .init("terminal","终端","terminal"), .init("rename","重命名","character.cursor.ibeam"),
        .init("archive","归档","archivebox"), .init("sync","同步","arrow.triangle.2.circlepath"),
        .init("search","过滤","magnifyingglass"), .init("inspector","预览","sidebar.right"),
        .init("shelf","暂存架","tray"), .init("tasks","任务","list.bullet.rectangle"),
        .init("spotlight","Spotlight 搜索","sparkle.magnifyingglass"), .init("refresh","刷新","arrow.clockwise"),
        .init("hidden","隐藏项目","eye.slash"), .init("servers","服务器与云存储","network"),
        .init("split","左右拆分窗格","rectangle.split.2x1"), .init("balance","平衡窗格尺寸","equal"),
        .init("display","显示选项","slider.horizontal.3"), .init("quicklook","快速查看","eye")
    ]
    static let context: [CommandChoice] = [
        .init("open","打开","folder"), .init("quicklook","快速查看","eye"),
        .init("copy","复制","doc.on.doc"), .init("move","移动","arrow.right"),
        .init("rename","重命名","character.cursor.ibeam"), .init("stash","暂存架","tray"),
        .init("archive","归档","archivebox"), .init("hash","哈希","number"),
        .init("tag","访达标签","tag"), .init("link","链接与替身","link"),
        .init("trash","废纸篓","trash"),
        .init("editText","编辑文本／Markdown","doc.text"),
        .init("media","图像与 PDF","photo"),
        .init("fileIcon","文件图标","app.badge"),
        .init("quickLaunch","快捷启动","bolt"),
        .init("share","分享","square.and.arrow.up"),
        .init("icloudDownload","iCloud 立即下载","icloud.and.arrow.down")
    ]
    static func available(in state: SessionState, toolbar: Bool) -> [CommandChoice] {
        var choices = toolbar ? Self.toolbar : context
        for action in state.quickActions {
            choices.append(.init("action:" + action.id.uuidString, action.name, action.symbol))
        }
        if toolbar {
            for group in Set(state.bookmarks.map(\.group)).sorted() {
                choices.append(.init("bookmarks:" + group, group, "bookmark"))
            }
        }
        var seen = Set<String>()
        return choices.filter { seen.insert($0.id).inserted }
    }
    static func ordered(_ keys: [String], from available: [CommandChoice]) -> [CommandChoice] {
        var lookup = Dictionary(uniqueKeysWithValues: available.map { ($0.id, $0) })
        return keys.compactMap { lookup.removeValue(forKey: $0) }
    }
    static func visible(in state: SessionState, toolbar: Bool) -> [CommandChoice] {
        ordered(toolbar ? state.preferences.visibleTools : state.preferences.contextActions,
                from: available(in: state, toolbar: toolbar))
    }

    static let trailingContextIDs = ["editText", "media", "fileIcon", "quickLaunch", "share", "icloudDownload"]

    static func defaultContextTree(from legacyActions: [String]? = nil) -> [ContextMenuNode] {
        let base = legacyActions ?? Preferences().contextActions
        if base == Preferences().contextActions {
            let sections = [["open"], ["trash"], ["rename", "archive", "link", "quicklook"], ["copy", "move", "share", "tag"], ["stash", "hash", "editText", "media", "fileIcon", "quickLaunch", "icloudDownload"]]
            var result: [ContextMenuNode] = []
            for (index, section) in sections.enumerated() {
                if index > 0 { result.append(ContextMenuNode(id: "div:section-\(index)", kind: .divider)) }
                result += section.map { ContextMenuNode(id: "act:\($0)", kind: .action, commandID: $0) }
            }
            return result
        }
        var nodes = base.map { ContextMenuNode(id: "act:\($0)", kind: .action, commandID: $0) }
        let baseSet = Set(base)
        let extras = trailingContextIDs.filter { !baseSet.contains($0) }
        if !extras.isEmpty {
            nodes.append(ContextMenuNode(id: "div:default", kind: .divider))
            nodes.append(contentsOf: extras.map { ContextMenuNode(id: "act:\($0)", kind: .action, commandID: $0) })
        }
        return nodes
    }

    static func resolvedContextTree(in state: SessionState) -> [ContextMenuNode] {
        let validIDs = Set(available(in: state, toolbar: false).map(\.id))
        let raw = state.preferences.contextMenuTree ?? defaultContextTree(from: state.preferences.contextActions)
        return filterNodes(raw, validIDs: validIDs)
    }

    private static func filterNodes(_ nodes: [ContextMenuNode], validIDs: Set<String>) -> [ContextMenuNode] {
        nodes.compactMap { node in
            switch node.kind {
            case .divider:
                return node
            case .action:
                guard let cmd = node.commandID, validIDs.contains(cmd) else { return nil }
                return node
            case .submenu:
                var copy = node
                copy.children = filterNodes(node.children ?? [], validIDs: validIDs)
                return copy
            }
        }
    }

    static func usedCommandIDs(in nodes: [ContextMenuNode]) -> Set<String> {
        var result = Set<String>()
        for node in nodes {
            if node.kind == .action, let cmd = node.commandID { result.insert(cmd) }
            if let children = node.children { result.formUnion(usedCommandIDs(in: children)) }
        }
        return result
    }

    static func topLevelActionIDs(in nodes: [ContextMenuNode]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        func visit(_ list: [ContextMenuNode]) {
            for node in list {
                if node.kind == .action, let cmd = node.commandID, seen.insert(cmd).inserted { result.append(cmd) }
                if let children = node.children { visit(children) }
            }
        }
        visit(nodes)
        return result
    }

    static func allSubmenus(in nodes: [ContextMenuNode], depth: Int = 0) -> [(id: String, title: String, depth: Int)] {
        var result: [(id: String, title: String, depth: Int)] = []
        for node in nodes where node.kind == .submenu {
            result.append((node.id, node.title ?? "子菜单", depth))
            if let children = node.children {
                result.append(contentsOf: allSubmenus(in: children, depth: depth + 1))
            }
        }
        return result
    }

    static func containsNode(id: String, in nodes: [ContextMenuNode]) -> Bool {
        for node in nodes {
            if node.id == id { return true }
            if let children = node.children, containsNode(id: id, in: children) { return true }
        }
        return false
    }

    static func append(_ newNode: ContextMenuNode, toSubmenu submenuID: String?, in nodes: [ContextMenuNode]) -> [ContextMenuNode] {
        guard let submenuID else { return nodes + [newNode] }
        return nodes.map { node in
            var copy = node
            if copy.id == submenuID && copy.kind == .submenu {
                copy.children = (copy.children ?? []) + [newNode]
            } else if let children = copy.children {
                copy.children = append(newNode, toSubmenu: submenuID, in: children)
            }
            return copy
        }
    }

    static func remove(id: String, from nodes: [ContextMenuNode]) -> (nodes: [ContextMenuNode], removed: ContextMenuNode?) {
        var removed: ContextMenuNode?
        var out: [ContextMenuNode] = []
        for node in nodes {
            if node.id == id {
                removed = node
                continue
            }
            var copy = node
            if let children = copy.children {
                let res = remove(id: id, from: children)
                copy.children = res.nodes
                if let found = res.removed { removed = found }
            }
            out.append(copy)
        }
        return (out, removed)
    }

    static func moveInParent(id: String, delta: Int, in nodes: [ContextMenuNode]) -> [ContextMenuNode] {
        if let idx = nodes.firstIndex(where: { $0.id == id }) {
            let target = idx + delta
            guard nodes.indices.contains(target) else { return nodes }
            var copy = nodes
            copy.swapAt(idx, target)
            return copy
        }
        return nodes.map { node in
            var copy = node
            if let children = copy.children { copy.children = moveInParent(id: id, delta: delta, in: children) }
            return copy
        }
    }

    static func renameSubmenu(id: String, title: String, in nodes: [ContextMenuNode]) -> [ContextMenuNode] {
        nodes.map { node in
            var copy = node
            if copy.id == id && copy.kind == .submenu { copy.title = title }
            if let children = copy.children { copy.children = renameSubmenu(id: id, title: title, in: children) }
            return copy
        }
    }

    static func moveNode(id: String, intoSubmenu targetSubmenuID: String?, in nodes: [ContextMenuNode]) -> [ContextMenuNode] {
        let extracted = remove(id: id, from: nodes)
        guard let item = extracted.removed else { return nodes }
        if let targetSubmenuID, item.id == targetSubmenuID || containsNode(id: targetSubmenuID, in: item.children ?? []) {
            return nodes
        }
        return append(item, toSubmenu: targetSubmenuID, in: extracted.nodes)
    }
}

struct CommandLayoutEditor: View {
    @EnvironmentObject var app: AppModel
    let toolbar: Bool
    private func save(_ choices: [CommandChoice]) {
        let ids = choices.map(\.id)
        if toolbar { app.preferences.visibleTools = ids }
        else { app.preferences.contextActions = ids }
    }
    var body: some View {
        if toolbar {
            toolbarEditor
        } else {
            ContextMenuTreeEditor()
        }
    }
    var toolbarEditor: some View {
        let choices = CommandLayout.available(in: app.session, toolbar: true)
        let active = CommandLayout.ordered(app.preferences.visibleTools, from: choices)
        let ids = Set(active.map(\.id))
        return VStack(spacing: 10) {
            List {
                Section("已显示") {
                    ForEach(active) { choice in
                        HStack {
                            Label(choice.title, systemImage: choice.icon)
                            Spacer()
                            Button { save(active.filter { $0.id != choice.id }) } label: {
                                Image(systemName: "minus.circle")
                            }.help("隐藏" + choice.title)
                            Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.onMove { source, destination in
                        var next = active
                        next.move(fromOffsets: source, toOffset: destination)
                        save(next)
                    }
                }
                Section("可添加") {
                    ForEach(choices.filter { !ids.contains($0.id) }) { choice in
                        Button { save(active + [choice]) } label: {
                            HStack { Label(choice.title, systemImage: choice.icon); Spacer(); Image(systemName: "plus.circle") }
                            .contentShape(Rectangle())
                        }
                    }
                }
            }.buttonStyle(.borderless).listStyle(.inset)
            HStack {
                Spacer()
                Button("恢复默认") {
                    let defaults = Preferences()
                    save(CommandLayout.ordered(defaults.visibleTools, from: choices))
                }
            }.padding(.horizontal, 16).padding(.bottom, 12)
        }
    }
}

private struct FlatContextRow: Identifiable {
    let id: String
    let node: ContextMenuNode
    let depth: Int
    let parentSubmenuID: String?
    let indexInParent: Int
    let siblingCount: Int
}

struct ContextMenuTreeEditor: View {
    @EnvironmentObject var app: AppModel
    @State private var targetSubmenuID: String? = nil

    private var tree: [ContextMenuNode] { CommandLayout.resolvedContextTree(in: app.session) }
    private var choicesByID: [String: CommandChoice] {
        Dictionary(uniqueKeysWithValues: CommandLayout.available(in: app.session, toolbar: false).map { ($0.id, $0) })
    }

    private func saveTree(_ nodes: [ContextMenuNode]) {
        app.preferences.contextMenuTree = nodes
        app.preferences.contextActions = CommandLayout.topLevelActionIDs(in: nodes)
    }

    private func flattened(_ nodes: [ContextMenuNode], depth: Int = 0, parent: String? = nil) -> [FlatContextRow] {
        var result: [FlatContextRow] = []
        for (index, node) in nodes.enumerated() {
            result.append(FlatContextRow(id: node.id, node: node, depth: depth, parentSubmenuID: parent, indexInParent: index, siblingCount: nodes.count))
            if node.kind == .submenu, let children = node.children {
                result.append(contentsOf: flattened(children, depth: depth + 1, parent: node.id))
            }
        }
        return result
    }

    var body: some View {
        let current = tree
        let rows = flattened(current)
        let submenus = CommandLayout.allSubmenus(in: current)
        let used = CommandLayout.usedCommandIDs(in: current)
        let unused = CommandLayout.available(in: app.session, toolbar: false).filter { !used.contains($0.id) }
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Picker("添加目标", selection: $targetSubmenuID) {
                    Text("根级菜单").tag(String?.none)
                    ForEach(submenus, id: \.id) { sub in
                        Text(String(repeating: "  ", count: sub.depth) + "↳ " + sub.title).tag(Optional(sub.id))
                    }
                }.frame(maxWidth: 280)
                Button("新建子菜单…") {
                    guard let name = app.prompt("子菜单名称", initial: "更多操作")?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return }
                    let created = ContextMenuNode.submenu(name)
                    saveTree(CommandLayout.append(created, toSubmenu: targetSubmenuID, in: current))
                    targetSubmenuID = created.id
                }
                Button("添加分隔线") {
                    saveTree(CommandLayout.append(.divider(), toSubmenu: targetSubmenuID, in: current))
                }
                Spacer()
            }.padding(.horizontal, 16).padding(.top, 10)

            List {
                Section("右键菜单结构（支持多级嵌套）") {
                    ForEach(rows) { row in
                        rowView(row, current: current, submenus: submenus)
                    }
                }
                if !unused.isEmpty {
                    Section("可添加项目") {
                        ForEach(unused) { choice in
                            Button {
                                saveTree(CommandLayout.append(.action(choice.id), toSubmenu: targetSubmenuID, in: current))
                            } label: {
                                HStack { Label(choice.title, systemImage: choice.icon); Spacer(); Image(systemName: "plus.circle") }
                                .contentShape(Rectangle())
                            }
                        }
                    }
                }
            }.buttonStyle(.borderless).listStyle(.inset)

            HStack {
                Spacer()
                Button("恢复默认") {
                    app.preferences.contextMenuTree = nil
                    app.preferences.contextActions = Preferences().contextActions
                    targetSubmenuID = nil
                }
            }.padding(.horizontal, 16).padding(.bottom, 12)
        }
    }

    @ViewBuilder
    private func rowView(_ row: FlatContextRow, current: [ContextMenuNode], submenus: [(id: String, title: String, depth: Int)]) -> some View {
        let node = row.node
        HStack(spacing: 8) {
            if row.depth > 0 {
                Spacer().frame(width: CGFloat(row.depth) * 18)
            }
            switch node.kind {
            case .divider:
                Image(systemName: "minus").foregroundStyle(.secondary)
                Text("分隔线").foregroundStyle(.secondary).font(.caption)
            case .submenu:
                Image(systemName: node.icon ?? "folder.fill").foregroundStyle(app.accent)
                Text(node.title ?? "子菜单").fontWeight(.medium)
                Text("(\(node.children?.count ?? 0))").font(.caption).foregroundStyle(.secondary)
            case .action:
                let choice = node.commandID.flatMap { choicesByID[$0] }
                Label(node.title ?? choice?.title ?? (node.commandID ?? ""), systemImage: choice?.icon ?? "bolt")
            }
            Spacer()
            if node.kind == .submenu {
                Button {
                    if let name = app.prompt("重命名子菜单", initial: node.title ?? ""), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        saveTree(CommandLayout.renameSubmenu(id: node.id, title: name.trimmingCharacters(in: .whitespacesAndNewlines), in: current))
                    }
                } label: { Image(systemName: "pencil") }.help("重命名子菜单")
            }
            Menu {
                if row.parentSubmenuID != nil {
                    Button("移到根级菜单") {
                        saveTree(CommandLayout.moveNode(id: node.id, intoSubmenu: nil, in: current))
                    }
                }
                ForEach(submenus.filter { $0.id != node.id && !CommandLayout.containsNode(id: $0.id, in: node.children ?? []) }, id: \.id) { sub in
                    Button("移入「\(sub.title)」") {
                        saveTree(CommandLayout.moveNode(id: node.id, intoSubmenu: sub.id, in: current))
                    }
                }
            } label: { Image(systemName: "arrow.right.to.line") }.menuStyle(.borderlessButton).fixedSize().help("移动到子菜单")
            Button { saveTree(CommandLayout.moveInParent(id: node.id, delta: -1, in: current)) } label: { Image(systemName: "chevron.up") }
                .disabled(row.indexInParent == 0)
            Button { saveTree(CommandLayout.moveInParent(id: node.id, delta: 1, in: current)) } label: { Image(systemName: "chevron.down") }
                .disabled(row.indexInParent >= row.siblingCount - 1)
            Button {
                if targetSubmenuID == node.id { targetSubmenuID = nil }
                saveTree(CommandLayout.remove(id: node.id, from: current).nodes)
            } label: { Image(systemName: "minus.circle") }.help("移除")
        }.contentShape(Rectangle())
    }
}
